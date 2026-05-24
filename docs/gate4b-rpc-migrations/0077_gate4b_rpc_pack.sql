-- REVIEW-ONLY. Do NOT copy into supabase/migrations/.
-- Gate 4B — Consolidated RPC pack (helpers + cores + wrappers + grants
-- + invariants), applied as ONE atomic transaction. Mirrors the Gate 4A
-- RPC pack apply posture: a partial install of the public wrapper
-- surface is NOT acceptable.
--
-- Hardening rules (per docs/gate4b-sql-plan/README.md §5 + §0):
--   * Every SECURITY DEFINER body uses SET search_path = ''.
--   * Every table/type/function reference is fully schema-qualified.
--   * PL/pgSQL terminator: `end;` BEFORE the dollar-quote close.
--   * Helpers and cores live in `private`, ungranted to client roles.
--   * Public wrappers are immediately REVOKE'd from
--     PUBLIC/anon/authenticated and GRANT EXECUTE'd to service_role
--     right after each CREATE — not deferred to the invariant block.
--   * Mutation RPCs accept _actor_user_id uuid as arg 1.
--   * Create RPC accepts _workspace_id uuid explicitly and re-validates
--     actor membership inside the SECURITY DEFINER body.
--   * SQL RPCs return DTOs only — no INSERT INTO public.app_events
--     anywhere in this file.
--   * No `auth.uid()` in any RPC body (helpers, cores, or wrappers).
--   * default_list uses limit+offset, clamps 1..100, returns
--     `{ ok, items, next_offset }`; predicate matches the RLS read
--     predicate; count(*) is computed AFTER the filter.

BEGIN;

-- ===========================================================================
-- Pre-flight helper checks (typed errors on missing dependencies).
-- ===========================================================================
DO $gate4b_rpc_pre$
DECLARE
  v_oid       oid;
  v_argnames  text[];
  v_argtypes  oidvector;
BEGIN
  -- Gate 1 explicit-arg membership helper (used inside RPC bodies because
  -- service_role bypasses auth.uid()). Assert by oid AND by name+order so a
  -- silent reorder of (uuid, uuid) arguments cannot drift past this check.
  v_oid := to_regprocedure('private._internal_is_workspace_member(uuid, uuid)');
  IF v_oid IS NULL THEN
    RAISE EXCEPTION 'gate4b.helper_missing: private._internal_is_workspace_member(uuid, uuid) is required';
  END IF;
  SELECT proargnames, proargtypes INTO v_argnames, v_argtypes
    FROM pg_proc WHERE oid = v_oid;
  IF v_argnames IS NULL
     OR array_length(v_argnames, 1) <> 2
     OR v_argnames[1] NOT IN ('_workspace_id', 'workspace_id')
     OR v_argnames[2] NOT IN ('_user_id', 'user_id', '_actor_user_id', 'actor_user_id') THEN
    RAISE EXCEPTION 'gate4b.helper_signature_drift: private._internal_is_workspace_member arg names/order unexpected: %', v_argnames;
  END IF;
  -- RLS-level helper (used by 0074 read predicate; sanity-checked here too).
  IF to_regprocedure('public.current_user_is_workspace_member(uuid)') IS NULL THEN
    RAISE EXCEPTION 'gate4b.helper_missing: public.current_user_is_workspace_member(uuid) is required';
  END IF;
  -- Areas table must exist; helper _gate4b_assert_area_active depends on it.
  IF to_regclass('public.areas') IS NULL THEN
    RAISE EXCEPTION 'gate4b.table_missing: public.areas must exist before applying the RPC pack';
  END IF;
  -- Properties table must exist.
  IF to_regclass('public.properties') IS NULL THEN
    RAISE EXCEPTION 'gate4b.table_missing: public.properties must exist before applying the RPC pack';
  END IF;
  -- property_status seed must be present (default-create resolves 'active').
  IF NOT EXISTS (
    SELECT 1 FROM public.vocabulary_terms
     WHERE category = 'property_status' AND slug = 'active' AND deprecated_at IS NULL
  ) THEN
    RAISE EXCEPTION 'gate4b.status_default_missing: active property_status slug not seeded';
  END IF;
END;
$gate4b_rpc_pre$;

-- ===========================================================================
-- §A. Helpers (private)
-- ===========================================================================

-- Typed error raiser. ERRCODE='P0001'; MESSAGE='gate4b.<code>'.
CREATE OR REPLACE FUNCTION private._gate4b_raise(_code text) RETURNS void
  LANGUAGE plpgsql IMMUTABLE
  SET search_path = ''
AS $$
BEGIN
  RAISE EXCEPTION 'gate4b.%', _code USING ERRCODE = 'P0001';
END;
$$;

-- Workspace membership assertion using the explicit-arg Gate 1 helper.
CREATE OR REPLACE FUNCTION private._gate4b_assert_workspace_member(
  _actor_user_id uuid,
  _workspace_id  uuid
) RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = ''
AS $$
BEGIN
  IF _actor_user_id IS NULL OR _workspace_id IS NULL THEN
    PERFORM private._gate4b_raise('not_workspace_member');
  END IF;
  IF NOT private._internal_is_workspace_member(_workspace_id, _actor_user_id) THEN
    PERFORM private._gate4b_raise('not_workspace_member');
  END IF;
END;
$$;

-- Approved property_status slugs allowed in event metadata.
CREATE OR REPLACE FUNCTION private._gate4b_is_approved_status_slug(_slug text)
  RETURNS boolean
  LANGUAGE sql IMMUTABLE
  SET search_path = ''
AS $$
  SELECT _slug IN ('active','passive','sold','rented','archived')
$$;

-- Resolve a property_status slug to an active vocabulary_terms.id.
-- Raises gate4b.status_unknown for missing/deprecated/unknown.
CREATE OR REPLACE FUNCTION private._gate4b_resolve_status_term(_slug text)
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = ''
AS $$
DECLARE _id uuid; _depr timestamptz;
BEGIN
  IF _slug IS NULL THEN
    PERFORM private._gate4b_raise('status_unknown');
  END IF;
  SELECT id, deprecated_at INTO _id, _depr
    FROM public.vocabulary_terms
   WHERE category = 'property_status' AND slug = _slug
   LIMIT 1;
  IF _id IS NULL THEN PERFORM private._gate4b_raise('status_unknown'); END IF;
  IF _depr IS NOT NULL THEN PERFORM private._gate4b_raise('status_unknown'); END IF;
  RETURN _id;
END;
$$;

-- Resolve the default 'active' status term, used when caller omits a slug.
-- Raises gate4b.status_default_missing if the seed regressed.
CREATE OR REPLACE FUNCTION private._gate4b_default_status_term()
  RETURNS uuid
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = ''
AS $$
DECLARE _id uuid;
BEGIN
  SELECT id INTO _id
    FROM public.vocabulary_terms
   WHERE category = 'property_status'
     AND slug = 'active'
     AND deprecated_at IS NULL
   LIMIT 1;
  IF _id IS NULL THEN
    PERFORM private._gate4b_raise('status_default_missing');
  END IF;
  RETURN _id;
END;
$$;

-- Reverse lookup: slug for a property_status term_id (returns NULL when
-- the term id is not a property_status row). Used by status_changed
-- metadata builder.
CREATE OR REPLACE FUNCTION private._gate4b_status_slug_for(_term_id uuid)
  RETURNS text
  LANGUAGE sql STABLE
  SECURITY DEFINER
  SET search_path = ''
AS $$
  SELECT slug
    FROM public.vocabulary_terms
   WHERE id = _term_id
     AND category = 'property_status'
$$;

-- Sanitize a candidate status slug for metadata. Returns slug if approved,
-- else NULL (DTO layer wraps NULL into { slug_redacted: true }).
CREATE OR REPLACE FUNCTION private._gate4b_safe_status_slug(_slug text)
  RETURNS text
  LANGUAGE sql IMMUTABLE
  SET search_path = ''
AS $$
  SELECT CASE
    WHEN _slug IS NOT NULL
     AND _slug IN ('active','passive','sold','rented','archived')
    THEN _slug ELSE NULL
  END
$$;

-- Validate optional owner_contact_id: must exist, belong to the same
-- workspace, and not be soft-trashed.
CREATE OR REPLACE FUNCTION private._gate4b_assert_owner_contact(
  _workspace_id     uuid,
  _owner_contact_id uuid
) RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = ''
AS $$
DECLARE _ws uuid; _deleted timestamptz;
BEGIN
  IF _owner_contact_id IS NULL THEN
    RETURN;
  END IF;
  SELECT c.workspace_id, c.deleted_at
    INTO _ws, _deleted
    FROM public.contacts c
   WHERE c.id = _owner_contact_id
   LIMIT 1;
  IF _ws IS NULL THEN
    PERFORM private._gate4b_raise('owner_contact_not_found');
  END IF;
  IF _ws <> _workspace_id THEN
    PERFORM private._gate4b_raise('owner_contact_wrong_workspace');
  END IF;
  IF _deleted IS NOT NULL THEN
    PERFORM private._gate4b_raise('owner_contact_trashed');
  END IF;
END;
$$;

-- Defense in depth: re-assert the data validations enforced by CHECK
-- constraints, so RPC callers get a typed `gate4b.*` code instead of a
-- raw check_violation when they provide invalid combinations.
CREATE OR REPLACE FUNCTION private._gate4b_validate_data(
  _price        numeric,
  _gross_sqm    numeric,
  _net_sqm      numeric,
  _floor        int,
  _total_floors int,
  _floor_label  text
) RETURNS void
  LANGUAGE plpgsql IMMUTABLE
  SET search_path = ''
AS $$
BEGIN
  IF _price IS NOT NULL AND _price < 0 THEN
    PERFORM private._gate4b_raise('price_negative');
  END IF;
  IF _gross_sqm IS NOT NULL AND _gross_sqm < 0 THEN
    PERFORM private._gate4b_raise('gross_sqm_negative');
  END IF;
  IF _net_sqm IS NOT NULL AND _net_sqm < 0 THEN
    PERFORM private._gate4b_raise('net_sqm_negative');
  END IF;
  IF _net_sqm IS NOT NULL AND _gross_sqm IS NOT NULL AND _net_sqm > _gross_sqm THEN
    PERFORM private._gate4b_raise('net_gt_gross');
  END IF;
  IF _total_floors IS NOT NULL AND _total_floors < 0 THEN
    PERFORM private._gate4b_raise('total_floors_negative');
  END IF;
  IF _floor IS NOT NULL AND _total_floors IS NOT NULL
     AND _floor >= 0 AND _floor > _total_floors THEN
    PERFORM private._gate4b_raise('floor_gt_total');
  END IF;
  IF _floor_label IS NOT NULL AND length(btrim(_floor_label)) > 64 THEN
    PERFORM private._gate4b_raise('floor_label_too_long');
  END IF;
END;
$$;

-- Validate optional area_id: must exist and not be soft-deleted. NULL is OK.
-- Raises gate4b.area_unknown when the id doesn't resolve, and
-- gate4b.area_inactive when the row exists but was soft-deleted.
CREATE OR REPLACE FUNCTION private._gate4b_assert_area_active(_area_id uuid)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = ''
AS $$
DECLARE _deleted timestamptz; _found boolean;
BEGIN
  IF _area_id IS NULL THEN
    RETURN;
  END IF;
  SELECT true, a.deleted_at
    INTO _found, _deleted
    FROM public.areas a
   WHERE a.id = _area_id
   LIMIT 1;
  IF NOT COALESCE(_found, false) THEN
    PERFORM private._gate4b_raise('area_unknown');
  END IF;
  IF _deleted IS NOT NULL THEN
    PERFORM private._gate4b_raise('area_inactive');
  END IF;
END;
$$;

-- Explicit revokes for every helper.
REVOKE ALL ON FUNCTION private._gate4b_raise(text)                                          FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private._gate4b_assert_workspace_member(uuid, uuid)                  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private._gate4b_is_approved_status_slug(text)                         FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private._gate4b_resolve_status_term(text)                             FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private._gate4b_default_status_term()                                 FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private._gate4b_status_slug_for(uuid)                                 FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private._gate4b_safe_status_slug(text)                                FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private._gate4b_assert_owner_contact(uuid, uuid)                      FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private._gate4b_validate_data(numeric, numeric, numeric, int, int, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private._gate4b_assert_area_active(uuid)                              FROM PUBLIC, anon, authenticated;

-- ===========================================================================
-- §B. Core RPCs (private) — return DTOs only, no app_events writes.
-- ===========================================================================

-- _internal_gate4b_property_create
CREATE OR REPLACE FUNCTION private._internal_gate4b_property_create(
  _actor_user_id          uuid,
  _workspace_id           uuid,
  _title                  text,
  _op_type                public.op_type,
  _currency_code          public.currency_code DEFAULT 'TRY',
  _status_slug            text                 DEFAULT NULL,   -- NULL => default 'active'
  _owner_contact_id       uuid                 DEFAULT NULL,
  _property_type_term_id  uuid                 DEFAULT NULL,
  _room_count_term_id     uuid                 DEFAULT NULL,
  _building_age_term_id   uuid                 DEFAULT NULL,
  _price                  numeric              DEFAULT NULL,
  _area_id                uuid                 DEFAULT NULL,
  _address_text           text                 DEFAULT NULL,
  _gross_sqm              numeric              DEFAULT NULL,
  _net_sqm                numeric              DEFAULT NULL,
  _floor                  int                  DEFAULT NULL,
  _floor_label            text                 DEFAULT NULL,
  _total_floors           int                  DEFAULT NULL,
  _visibility             public.visibility    DEFAULT 'private'
) RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = ''
AS $$
DECLARE
  _status_term uuid;
  _new_id      uuid;
BEGIN
  IF _actor_user_id IS NULL THEN PERFORM private._gate4b_raise('not_workspace_member'); END IF;
  IF _workspace_id  IS NULL THEN PERFORM private._gate4b_raise('workspace_required');   END IF;
  IF _title         IS NULL OR length(btrim(_title)) = 0
                            THEN PERFORM private._gate4b_raise('title_required');       END IF;
  IF length(btrim(_title)) > 200
                            THEN PERFORM private._gate4b_raise('title_too_long');       END IF;
  IF _op_type       IS NULL THEN PERFORM private._gate4b_raise('op_type_required');     END IF;
  IF _currency_code IS NULL THEN PERFORM private._gate4b_raise('currency_required');    END IF;

  PERFORM private._gate4b_assert_workspace_member(_actor_user_id, _workspace_id);
  PERFORM private._gate4b_assert_owner_contact(_workspace_id, _owner_contact_id);
  PERFORM private._gate4b_assert_area_active(_area_id);
  PERFORM private._gate4b_validate_data(_price, _gross_sqm, _net_sqm, _floor, _total_floors, _floor_label);

  IF _status_slug IS NULL THEN
    _status_term := private._gate4b_default_status_term();
  ELSE
    _status_term := private._gate4b_resolve_status_term(_status_slug);
  END IF;

  INSERT INTO public.properties(
    workspace_id, owner_user_id, owner_contact_id,
    title, op_type,
    property_type_term_id, currency_code, price,
    area_id, address_text,
    room_count_term_id, building_age_term_id,
    gross_sqm, net_sqm, floor, floor_label, total_floors,
    status_term_id, visibility,
    created_by, updated_by
  ) VALUES (
    _workspace_id, _actor_user_id, _owner_contact_id,
    btrim(_title), _op_type,
    _property_type_term_id, _currency_code, _price,
    _area_id, NULLIF(btrim(_address_text), ''),
    _room_count_term_id, _building_age_term_id,
    _gross_sqm, _net_sqm, _floor, NULLIF(btrim(_floor_label), ''), _total_floors,
    _status_term, COALESCE(_visibility, 'private'::public.visibility),
    _actor_user_id, _actor_user_id
  ) RETURNING id INTO _new_id;

  RETURN jsonb_build_object(
    'ok',           true,
    'property_id',  _new_id,
    'workspace_id', _workspace_id,
    'event_type',   'property.created',
    'subject_type', 'property',
    'subject_id',   _new_id,
    'metadata',     jsonb_build_object()  -- PII-safe: empty by design
  );
END;
$$;

-- _internal_gate4b_property_update
-- Pass NULL on any optional arg to leave it unchanged. Use _clear_fields
-- to explicitly NULL a clearable column.
CREATE OR REPLACE FUNCTION private._internal_gate4b_property_update(
  _actor_user_id          uuid,
  _property_id            uuid,
  _title                  text                 DEFAULT NULL,
  _op_type                public.op_type       DEFAULT NULL,
  _currency_code          public.currency_code DEFAULT NULL,
  _price                  numeric              DEFAULT NULL,
  _property_type_term_id  uuid                 DEFAULT NULL,
  _room_count_term_id     uuid                 DEFAULT NULL,
  _building_age_term_id   uuid                 DEFAULT NULL,
  _area_id                uuid                 DEFAULT NULL,
  _address_text           text                 DEFAULT NULL,
  _gross_sqm              numeric              DEFAULT NULL,
  _net_sqm                numeric              DEFAULT NULL,
  _floor                  int                  DEFAULT NULL,
  _floor_label            text                 DEFAULT NULL,
  _total_floors           int                  DEFAULT NULL,
  _owner_contact_id       uuid                 DEFAULT NULL,
  _clear_fields           text[]               DEFAULT '{}'
) RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = ''
AS $$
DECLARE
  _row          public.properties;
  _changed      text[] := '{}';
  _allowed_clear text[] := ARRAY[
    'price','property_type_term_id','room_count_term_id','building_age_term_id',
    'area_id','address_text','gross_sqm','net_sqm','floor','floor_label',
    'total_floors','owner_contact_id'
  ];
  f text;
BEGIN
  IF _actor_user_id IS NULL THEN PERFORM private._gate4b_raise('not_workspace_member'); END IF;
  IF _property_id   IS NULL THEN PERFORM private._gate4b_raise('property_required');    END IF;

  SELECT * INTO _row FROM public.properties WHERE id = _property_id FOR UPDATE;
  IF NOT FOUND THEN
    PERFORM private._gate4b_raise('property_not_found');
  END IF;
  IF _row.deleted_at IS NOT NULL THEN
    PERFORM private._gate4b_raise('property_in_trash');
  END IF;
  PERFORM private._gate4b_assert_workspace_member(_actor_user_id, _row.workspace_id);
  IF _row.owner_user_id <> _actor_user_id THEN
    PERFORM private._gate4b_raise('not_owner');
  END IF;

  -- Validate _clear_fields against the allow-list.
  FOREACH f IN ARRAY COALESCE(_clear_fields, '{}') LOOP
    IF NOT (f = ANY(_allowed_clear)) THEN
      PERFORM private._gate4b_raise('update_field_invalid');
    END IF;
  END LOOP;

  -- Apply explicit clears.
  -- NOTE: use array_append(...) instead of `_changed || 'literal'`. The `||`
  -- operator against an untyped string literal is ambiguous in plpgsql and PG
  -- attempts to coerce the right-hand side into a text[] array literal,
  -- producing `22P02 malformed array literal: "title"`. array_append takes a
  -- scalar element of the array's element type and is unambiguous.
  IF 'price'                  = ANY(_clear_fields) AND _row.price                  IS NOT NULL THEN _row.price                  := NULL; _changed := array_append(_changed, 'price');                  END IF;
  IF 'property_type_term_id'  = ANY(_clear_fields) AND _row.property_type_term_id  IS NOT NULL THEN _row.property_type_term_id  := NULL; _changed := array_append(_changed, 'property_type_term_id');  END IF;
  IF 'room_count_term_id'     = ANY(_clear_fields) AND _row.room_count_term_id     IS NOT NULL THEN _row.room_count_term_id     := NULL; _changed := array_append(_changed, 'room_count_term_id');     END IF;
  IF 'building_age_term_id'   = ANY(_clear_fields) AND _row.building_age_term_id   IS NOT NULL THEN _row.building_age_term_id   := NULL; _changed := array_append(_changed, 'building_age_term_id');   END IF;
  IF 'area_id'                = ANY(_clear_fields) AND _row.area_id                IS NOT NULL THEN _row.area_id                := NULL; _changed := array_append(_changed, 'area_id');                END IF;
  IF 'address_text'           = ANY(_clear_fields) AND _row.address_text           IS NOT NULL THEN _row.address_text           := NULL; _changed := array_append(_changed, 'address_text');           END IF;
  IF 'gross_sqm'              = ANY(_clear_fields) AND _row.gross_sqm              IS NOT NULL THEN _row.gross_sqm              := NULL; _changed := array_append(_changed, 'gross_sqm');              END IF;
  IF 'net_sqm'                = ANY(_clear_fields) AND _row.net_sqm                IS NOT NULL THEN _row.net_sqm                := NULL; _changed := array_append(_changed, 'net_sqm');                END IF;
  IF 'floor'                  = ANY(_clear_fields) AND _row.floor                  IS NOT NULL THEN _row.floor                  := NULL; _changed := array_append(_changed, 'floor');                  END IF;
  IF 'floor_label'            = ANY(_clear_fields) AND _row.floor_label            IS NOT NULL THEN _row.floor_label            := NULL; _changed := array_append(_changed, 'floor_label');            END IF;
  IF 'total_floors'           = ANY(_clear_fields) AND _row.total_floors           IS NOT NULL THEN _row.total_floors           := NULL; _changed := array_append(_changed, 'total_floors');           END IF;
  IF 'owner_contact_id'       = ANY(_clear_fields) AND _row.owner_contact_id       IS NOT NULL THEN _row.owner_contact_id       := NULL; _changed := array_append(_changed, 'owner_contact_id');       END IF;

  -- Title: trim, reject empty / oversize, then compare normalized.
  IF _title IS NOT NULL THEN
    IF length(btrim(_title)) = 0 THEN
      PERFORM private._gate4b_raise('title_required');
    END IF;
    IF length(btrim(_title)) > 200 THEN
      PERFORM private._gate4b_raise('title_too_long');
    END IF;
  END IF;

  -- Apply non-null updates only when value differs. Normalize whitespace on
  -- text fields (title / address_text / floor_label) before compare so
  -- whitespace-only edits do not produce a false `changed_fields` entry or
  -- bump updated_at.
  IF _title                 IS NOT NULL AND btrim(_title)                              IS DISTINCT FROM _row.title                THEN _row.title                := btrim(_title);                              _changed := array_append(_changed, 'title');                END IF;
  IF _op_type               IS NOT NULL AND _op_type                                   IS DISTINCT FROM _row.op_type              THEN _row.op_type              := _op_type;                                   _changed := array_append(_changed, 'op_type');              END IF;
  IF _currency_code         IS NOT NULL AND _currency_code                             IS DISTINCT FROM _row.currency_code        THEN _row.currency_code        := _currency_code;                             _changed := array_append(_changed, 'currency_code');        END IF;
  IF _price                 IS NOT NULL AND _price                                     IS DISTINCT FROM _row.price                THEN _row.price                := _price;                                     _changed := array_append(_changed, 'price');                END IF;
  IF _property_type_term_id IS NOT NULL AND _property_type_term_id                     IS DISTINCT FROM _row.property_type_term_id THEN _row.property_type_term_id := _property_type_term_id;                     _changed := array_append(_changed, 'property_type_term_id'); END IF;
  IF _room_count_term_id    IS NOT NULL AND _room_count_term_id                        IS DISTINCT FROM _row.room_count_term_id   THEN _row.room_count_term_id   := _room_count_term_id;                        _changed := array_append(_changed, 'room_count_term_id');   END IF;
  IF _building_age_term_id  IS NOT NULL AND _building_age_term_id                      IS DISTINCT FROM _row.building_age_term_id THEN _row.building_age_term_id := _building_age_term_id;                      _changed := array_append(_changed, 'building_age_term_id'); END IF;
  IF _area_id               IS NOT NULL AND _area_id                                   IS DISTINCT FROM _row.area_id              THEN _row.area_id              := _area_id;                                   _changed := array_append(_changed, 'area_id');              END IF;
  IF _address_text          IS NOT NULL AND NULLIF(btrim(_address_text), '')           IS DISTINCT FROM _row.address_text         THEN _row.address_text         := NULLIF(btrim(_address_text), '');           _changed := array_append(_changed, 'address_text');         END IF;
  IF _gross_sqm             IS NOT NULL AND _gross_sqm                                 IS DISTINCT FROM _row.gross_sqm            THEN _row.gross_sqm            := _gross_sqm;                                 _changed := array_append(_changed, 'gross_sqm');            END IF;
  IF _net_sqm               IS NOT NULL AND _net_sqm                                   IS DISTINCT FROM _row.net_sqm              THEN _row.net_sqm              := _net_sqm;                                   _changed := array_append(_changed, 'net_sqm');              END IF;
  IF _floor                 IS NOT NULL AND _floor                                     IS DISTINCT FROM _row.floor                THEN _row.floor                := _floor;                                     _changed := array_append(_changed, 'floor');                END IF;
  IF _floor_label           IS NOT NULL AND NULLIF(btrim(_floor_label), '')            IS DISTINCT FROM _row.floor_label          THEN _row.floor_label          := NULLIF(btrim(_floor_label), '');            _changed := array_append(_changed, 'floor_label');          END IF;
  IF _total_floors          IS NOT NULL AND _total_floors                              IS DISTINCT FROM _row.total_floors         THEN _row.total_floors         := _total_floors;                              _changed := array_append(_changed, 'total_floors');         END IF;
  IF _owner_contact_id      IS NOT NULL AND _owner_contact_id                          IS DISTINCT FROM _row.owner_contact_id     THEN _row.owner_contact_id     := _owner_contact_id;                          _changed := array_append(_changed, 'owner_contact_id');     END IF;

  -- If owner_contact_id changed to a non-null value, re-validate it.
  IF 'owner_contact_id' = ANY(_changed) AND _row.owner_contact_id IS NOT NULL THEN
    PERFORM private._gate4b_assert_owner_contact(_row.workspace_id, _row.owner_contact_id);
  END IF;

  -- If area_id was assigned (changed to non-null), confirm it still exists
  -- and is not soft-deleted. NULL clears are skipped (area_id is optional).
  IF 'area_id' = ANY(_changed) AND _row.area_id IS NOT NULL THEN
    PERFORM private._gate4b_assert_area_active(_row.area_id);
  END IF;

  -- Re-validate numeric/sqm/floor invariants on the final row.
  PERFORM private._gate4b_validate_data(
    _row.price, _row.gross_sqm, _row.net_sqm,
    _row.floor, _row.total_floors, _row.floor_label
  );

  IF array_length(_changed, 1) IS NULL THEN
    RETURN jsonb_build_object(
      'ok',           true,
      'property_id',  _row.id,
      'workspace_id', _row.workspace_id,
      'event_type',   'property.updated',
      'subject_type', 'property',
      'subject_id',   _row.id,
      'metadata',     jsonb_build_object('no_op', true)
    );
  END IF;

  UPDATE public.properties
     SET title                 = _row.title,
         op_type               = _row.op_type,
         currency_code         = _row.currency_code,
         price                 = _row.price,
         property_type_term_id = _row.property_type_term_id,
         room_count_term_id    = _row.room_count_term_id,
         building_age_term_id  = _row.building_age_term_id,
         area_id               = _row.area_id,
         address_text          = _row.address_text,
         gross_sqm             = _row.gross_sqm,
         net_sqm               = _row.net_sqm,
         floor                 = _row.floor,
         floor_label           = _row.floor_label,
         total_floors          = _row.total_floors,
         owner_contact_id      = _row.owner_contact_id,
         updated_by            = _actor_user_id,
         updated_at            = now()
   WHERE id = _row.id;

  RETURN jsonb_build_object(
    'ok',           true,
    'property_id',  _row.id,
    'workspace_id', _row.workspace_id,
    'event_type',   'property.updated',
    'subject_type', 'property',
    'subject_id',   _row.id,
    'metadata',     jsonb_build_object('changed_fields', to_jsonb(_changed))
  );
END;
$$;

-- _internal_gate4b_property_set_status
CREATE OR REPLACE FUNCTION private._internal_gate4b_property_set_status(
  _actor_user_id uuid,
  _property_id   uuid,
  _status_slug   text
) RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = ''
AS $$
DECLARE
  _row       public.properties;
  _from_slug text;
  _to_term   uuid;
BEGIN
  IF _actor_user_id IS NULL THEN PERFORM private._gate4b_raise('not_workspace_member'); END IF;
  IF _property_id   IS NULL THEN PERFORM private._gate4b_raise('property_required');    END IF;

  SELECT * INTO _row FROM public.properties WHERE id = _property_id FOR UPDATE;
  IF NOT FOUND               THEN PERFORM private._gate4b_raise('property_not_found'); END IF;
  IF _row.deleted_at IS NOT NULL THEN PERFORM private._gate4b_raise('property_in_trash');  END IF;
  PERFORM private._gate4b_assert_workspace_member(_actor_user_id, _row.workspace_id);
  IF _row.owner_user_id <> _actor_user_id THEN PERFORM private._gate4b_raise('not_owner'); END IF;

  _to_term   := private._gate4b_resolve_status_term(_status_slug);
  _from_slug := private._gate4b_status_slug_for(_row.status_term_id);

  IF _to_term = _row.status_term_id THEN
    RETURN jsonb_build_object(
      'ok',           true,
      'property_id',  _row.id,
      'workspace_id', _row.workspace_id,
      'event_type',   'property.status_changed',
      'subject_type', 'property',
      'subject_id',   _row.id,
      'metadata',     jsonb_build_object('no_op', true)
    );
  END IF;

  UPDATE public.properties
     SET status_term_id = _to_term,
         updated_by     = _actor_user_id,
         updated_at     = now()
   WHERE id = _row.id;

  RETURN jsonb_build_object(
    'ok',           true,
    'property_id',  _row.id,
    'workspace_id', _row.workspace_id,
    'event_type',   'property.status_changed',
    'subject_type', 'property',
    'subject_id',   _row.id,
    'metadata', jsonb_build_object(
      'from_slug',
        CASE WHEN private._gate4b_safe_status_slug(_from_slug) IS NOT NULL
             THEN to_jsonb(_from_slug)
             ELSE jsonb_build_object('slug_redacted', true) END,
      'to_slug',
        CASE WHEN private._gate4b_safe_status_slug(_status_slug) IS NOT NULL
             THEN to_jsonb(_status_slug)
             ELSE jsonb_build_object('slug_redacted', true) END
    )
  );
END;
$$;

-- _internal_gate4b_property_set_visibility
CREATE OR REPLACE FUNCTION private._internal_gate4b_property_set_visibility(
  _actor_user_id uuid,
  _property_id   uuid,
  _visibility    public.visibility
) RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = ''
AS $$
DECLARE _row public.properties; _from public.visibility;
BEGIN
  IF _actor_user_id IS NULL THEN PERFORM private._gate4b_raise('not_workspace_member'); END IF;
  IF _property_id   IS NULL THEN PERFORM private._gate4b_raise('property_required');    END IF;
  IF _visibility    IS NULL THEN PERFORM private._gate4b_raise('visibility_required');  END IF;

  SELECT * INTO _row FROM public.properties WHERE id = _property_id FOR UPDATE;
  IF NOT FOUND                            THEN PERFORM private._gate4b_raise('property_not_found'); END IF;
  IF _row.deleted_at IS NOT NULL          THEN PERFORM private._gate4b_raise('property_in_trash');  END IF;
  PERFORM private._gate4b_assert_workspace_member(_actor_user_id, _row.workspace_id);
  IF _row.owner_user_id <> _actor_user_id THEN PERFORM private._gate4b_raise('not_owner');          END IF;

  _from := _row.visibility;
  IF _from = _visibility THEN
    RETURN jsonb_build_object(
      'ok',           true,
      'property_id',  _row.id,
      'workspace_id', _row.workspace_id,
      'event_type',   'property.visibility_changed',
      'subject_type', 'property',
      'subject_id',   _row.id,
      'metadata',     jsonb_build_object('no_op', true)
    );
  END IF;

  UPDATE public.properties
     SET visibility = _visibility,
         updated_by = _actor_user_id,
         updated_at = now()
   WHERE id = _row.id;

  RETURN jsonb_build_object(
    'ok',           true,
    'property_id',  _row.id,
    'workspace_id', _row.workspace_id,
    'event_type',   'property.visibility_changed',
    'subject_type', 'property',
    'subject_id',   _row.id,
    'metadata',     jsonb_build_object('from', _from::text, 'to', _visibility::text)
  );
END;
$$;

-- _internal_gate4b_property_trash
CREATE OR REPLACE FUNCTION private._internal_gate4b_property_trash(
  _actor_user_id uuid,
  _property_id   uuid,
  _reason        public.trash_reason
) RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = ''
AS $$
DECLARE _row public.properties;
BEGIN
  IF _actor_user_id IS NULL THEN PERFORM private._gate4b_raise('not_workspace_member'); END IF;
  IF _property_id   IS NULL THEN PERFORM private._gate4b_raise('property_required');    END IF;
  IF _reason        IS NULL THEN PERFORM private._gate4b_raise('trash_reason_required');END IF;

  SELECT * INTO _row FROM public.properties WHERE id = _property_id FOR UPDATE;
  IF NOT FOUND                            THEN PERFORM private._gate4b_raise('property_not_found');     END IF;
  IF _row.deleted_at IS NOT NULL          THEN PERFORM private._gate4b_raise('property_already_trashed'); END IF;
  PERFORM private._gate4b_assert_workspace_member(_actor_user_id, _row.workspace_id);
  IF _row.owner_user_id <> _actor_user_id THEN PERFORM private._gate4b_raise('not_owner');              END IF;

  UPDATE public.properties
     SET deleted_at  = now(),
         deleted_by  = _actor_user_id,
         purge_after = now() + interval '30 days',
         updated_by  = _actor_user_id,
         updated_at  = now()
   WHERE id = _row.id;

  RETURN jsonb_build_object(
    'ok',           true,
    'property_id',  _row.id,
    'workspace_id', _row.workspace_id,
    'event_type',   'property.trashed',
    'subject_type', 'property',
    'subject_id',   _row.id,
    'metadata',     jsonb_build_object('reason', _reason::text)
  );
END;
$$;

-- _internal_gate4b_property_restore
CREATE OR REPLACE FUNCTION private._internal_gate4b_property_restore(
  _actor_user_id uuid,
  _property_id   uuid
) RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = ''
AS $$
DECLARE _row public.properties;
BEGIN
  IF _actor_user_id IS NULL THEN PERFORM private._gate4b_raise('not_workspace_member'); END IF;
  IF _property_id   IS NULL THEN PERFORM private._gate4b_raise('property_required');    END IF;

  SELECT * INTO _row FROM public.properties WHERE id = _property_id FOR UPDATE;
  IF NOT FOUND                            THEN PERFORM private._gate4b_raise('property_not_found');  END IF;
  IF _row.deleted_at IS NULL              THEN PERFORM private._gate4b_raise('property_not_trashed');END IF;
  PERFORM private._gate4b_assert_workspace_member(_actor_user_id, _row.workspace_id);
  IF _row.owner_user_id <> _actor_user_id THEN PERFORM private._gate4b_raise('not_owner');           END IF;

  UPDATE public.properties
     SET deleted_at  = NULL,
         deleted_by  = NULL,
         purge_after = NULL,
         updated_by  = _actor_user_id,
         updated_at  = now()
   WHERE id = _row.id;

  RETURN jsonb_build_object(
    'ok',           true,
    'property_id',  _row.id,
    'workspace_id', _row.workspace_id,
    'event_type',   'property.restored',
    'subject_type', 'property',
    'subject_id',   _row.id,
    'metadata',     jsonb_build_object()
  );
END;
$$;

-- _internal_gate4b_property_default_list (read).
-- Predicate matches the 0074 RLS read predicate. Limit clamped 1..100.
-- count(*) is computed AFTER the filter so hidden-row counts never leak.
CREATE OR REPLACE FUNCTION private._internal_gate4b_property_default_list(
  _actor_user_id uuid,
  _workspace_id  uuid,
  _limit         int DEFAULT 50,
  _offset        int DEFAULT 0
) RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = ''
AS $$
DECLARE
  _items       jsonb;
  _eff_limit   int;
  _eff_offset  int;
  _returned    int;
  _next_offset int;
BEGIN
  IF _actor_user_id IS NULL THEN PERFORM private._gate4b_raise('not_workspace_member'); END IF;
  IF _workspace_id  IS NULL THEN PERFORM private._gate4b_raise('workspace_required');   END IF;
  PERFORM private._gate4b_assert_workspace_member(_actor_user_id, _workspace_id);

  _eff_limit  := LEAST(GREATEST(COALESCE(_limit, 50), 1), 100);
  _eff_offset := GREATEST(COALESCE(_offset, 0), 0);

  SELECT COALESCE(jsonb_agg(r), '[]'::jsonb) INTO _items FROM (
    SELECT jsonb_build_object(
        'id',                    p.id,
        'workspace_id',          p.workspace_id,
        'owner_user_id',         p.owner_user_id,
        'owner_contact_id',      p.owner_contact_id,
        'title',                 p.title,
        'op_type',               p.op_type,
        'property_type_term_id', p.property_type_term_id,
        'currency_code',         p.currency_code,
        'price',                 p.price,
        'area_id',               p.area_id,
        -- address_text intentionally omitted from default_list DTO (PII).
        'room_count_term_id',    p.room_count_term_id,
        'building_age_term_id',  p.building_age_term_id,
        'gross_sqm',             p.gross_sqm,
        'net_sqm',               p.net_sqm,
        'floor',                 p.floor,
        'floor_label',           p.floor_label,
        'total_floors',          p.total_floors,
        'status_term_id',        p.status_term_id,
        'visibility',            p.visibility,
        'created_at',            p.created_at,
        'updated_at',            p.updated_at
      ) AS r
      FROM public.properties p
     WHERE p.workspace_id = _workspace_id
       AND p.deleted_at IS NULL
       AND (
         (p.visibility = 'private'   AND p.owner_user_id = _actor_user_id)
         OR
         (p.visibility = 'workspace')
       )
     ORDER BY p.created_at DESC, p.id DESC
     LIMIT _eff_limit OFFSET _eff_offset
  ) s;

  _returned    := jsonb_array_length(_items);
  _next_offset := CASE WHEN _returned < _eff_limit
                       THEN NULL
                       ELSE _eff_offset + _returned
                  END;

  RETURN jsonb_build_object(
    'ok',          true,
    'items',       _items,
    'next_offset', _next_offset
  );
END;
$$;

-- Explicit revokes for every private core (no client grants).
REVOKE ALL ON FUNCTION private._internal_gate4b_property_create(
  uuid, uuid, text, public.op_type, public.currency_code, text,
  uuid, uuid, uuid, uuid, numeric, uuid, text, numeric, numeric,
  int, text, int, public.visibility
) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private._internal_gate4b_property_update(
  uuid, uuid, text, public.op_type, public.currency_code, numeric,
  uuid, uuid, uuid, uuid, text, numeric, numeric, int, text, int, uuid, text[]
) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private._internal_gate4b_property_set_status(uuid, uuid, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private._internal_gate4b_property_set_visibility(uuid, uuid, public.visibility) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private._internal_gate4b_property_trash(uuid, uuid, public.trash_reason) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private._internal_gate4b_property_restore(uuid, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private._internal_gate4b_property_default_list(uuid, uuid, int, int) FROM PUBLIC, anon, authenticated;

-- ===========================================================================
-- §C. Public wrappers (service_role-only). Immediate REVOKE + GRANT after
-- each CREATE so the wrapper surface is never briefly callable by
-- authenticated.
-- ===========================================================================

-- create
CREATE OR REPLACE FUNCTION public.server_gate4b_property_create(
  _actor_user_id          uuid,
  _workspace_id           uuid,
  _title                  text,
  _op_type                public.op_type,
  _currency_code          public.currency_code DEFAULT 'TRY',
  _status_slug            text                 DEFAULT NULL,
  _owner_contact_id       uuid                 DEFAULT NULL,
  _property_type_term_id  uuid                 DEFAULT NULL,
  _room_count_term_id     uuid                 DEFAULT NULL,
  _building_age_term_id   uuid                 DEFAULT NULL,
  _price                  numeric              DEFAULT NULL,
  _area_id                uuid                 DEFAULT NULL,
  _address_text           text                 DEFAULT NULL,
  _gross_sqm              numeric              DEFAULT NULL,
  _net_sqm                numeric              DEFAULT NULL,
  _floor                  int                  DEFAULT NULL,
  _floor_label            text                 DEFAULT NULL,
  _total_floors           int                  DEFAULT NULL,
  _visibility             public.visibility    DEFAULT 'private'
) RETURNS jsonb
  LANGUAGE sql SECURITY DEFINER SET search_path = ''
AS $$
  SELECT private._internal_gate4b_property_create(
    _actor_user_id, _workspace_id, _title, _op_type, _currency_code,
    _status_slug, _owner_contact_id,
    _property_type_term_id, _room_count_term_id, _building_age_term_id,
    _price, _area_id, _address_text,
    _gross_sqm, _net_sqm, _floor, _floor_label, _total_floors,
    _visibility)
$$;
REVOKE ALL ON FUNCTION public.server_gate4b_property_create(
  uuid, uuid, text, public.op_type, public.currency_code, text,
  uuid, uuid, uuid, uuid, numeric, uuid, text, numeric, numeric,
  int, text, int, public.visibility
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.server_gate4b_property_create(
  uuid, uuid, text, public.op_type, public.currency_code, text,
  uuid, uuid, uuid, uuid, numeric, uuid, text, numeric, numeric,
  int, text, int, public.visibility
) TO service_role;

-- update
CREATE OR REPLACE FUNCTION public.server_gate4b_property_update(
  _actor_user_id          uuid,
  _property_id            uuid,
  _title                  text                 DEFAULT NULL,
  _op_type                public.op_type       DEFAULT NULL,
  _currency_code          public.currency_code DEFAULT NULL,
  _price                  numeric              DEFAULT NULL,
  _property_type_term_id  uuid                 DEFAULT NULL,
  _room_count_term_id     uuid                 DEFAULT NULL,
  _building_age_term_id   uuid                 DEFAULT NULL,
  _area_id                uuid                 DEFAULT NULL,
  _address_text           text                 DEFAULT NULL,
  _gross_sqm              numeric              DEFAULT NULL,
  _net_sqm                numeric              DEFAULT NULL,
  _floor                  int                  DEFAULT NULL,
  _floor_label            text                 DEFAULT NULL,
  _total_floors           int                  DEFAULT NULL,
  _owner_contact_id       uuid                 DEFAULT NULL,
  _clear_fields           text[]               DEFAULT '{}'
) RETURNS jsonb
  LANGUAGE sql SECURITY DEFINER SET search_path = ''
AS $$
  SELECT private._internal_gate4b_property_update(
    _actor_user_id, _property_id, _title, _op_type, _currency_code, _price,
    _property_type_term_id, _room_count_term_id, _building_age_term_id,
    _area_id, _address_text,
    _gross_sqm, _net_sqm, _floor, _floor_label, _total_floors,
    _owner_contact_id, _clear_fields)
$$;
REVOKE ALL ON FUNCTION public.server_gate4b_property_update(
  uuid, uuid, text, public.op_type, public.currency_code, numeric,
  uuid, uuid, uuid, uuid, text, numeric, numeric, int, text, int, uuid, text[]
) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.server_gate4b_property_update(
  uuid, uuid, text, public.op_type, public.currency_code, numeric,
  uuid, uuid, uuid, uuid, text, numeric, numeric, int, text, int, uuid, text[]
) TO service_role;

-- set_status
CREATE OR REPLACE FUNCTION public.server_gate4b_property_set_status(
  _actor_user_id uuid, _property_id uuid, _status_slug text
) RETURNS jsonb
  LANGUAGE sql SECURITY DEFINER SET search_path = ''
AS $$
  SELECT private._internal_gate4b_property_set_status(_actor_user_id, _property_id, _status_slug)
$$;
REVOKE ALL ON FUNCTION public.server_gate4b_property_set_status(uuid, uuid, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.server_gate4b_property_set_status(uuid, uuid, text) TO service_role;

-- set_visibility (future-proof; UI never calls this in v1)
CREATE OR REPLACE FUNCTION public.server_gate4b_property_set_visibility(
  _actor_user_id uuid, _property_id uuid, _visibility public.visibility
) RETURNS jsonb
  LANGUAGE sql SECURITY DEFINER SET search_path = ''
AS $$
  SELECT private._internal_gate4b_property_set_visibility(_actor_user_id, _property_id, _visibility)
$$;
REVOKE ALL ON FUNCTION public.server_gate4b_property_set_visibility(uuid, uuid, public.visibility) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.server_gate4b_property_set_visibility(uuid, uuid, public.visibility) TO service_role;

-- trash
CREATE OR REPLACE FUNCTION public.server_gate4b_property_trash(
  _actor_user_id uuid, _property_id uuid, _reason public.trash_reason
) RETURNS jsonb
  LANGUAGE sql SECURITY DEFINER SET search_path = ''
AS $$
  SELECT private._internal_gate4b_property_trash(_actor_user_id, _property_id, _reason)
$$;
REVOKE ALL ON FUNCTION public.server_gate4b_property_trash(uuid, uuid, public.trash_reason) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.server_gate4b_property_trash(uuid, uuid, public.trash_reason) TO service_role;

-- restore
CREATE OR REPLACE FUNCTION public.server_gate4b_property_restore(
  _actor_user_id uuid, _property_id uuid
) RETURNS jsonb
  LANGUAGE sql SECURITY DEFINER SET search_path = ''
AS $$
  SELECT private._internal_gate4b_property_restore(_actor_user_id, _property_id)
$$;
REVOKE ALL ON FUNCTION public.server_gate4b_property_restore(uuid, uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.server_gate4b_property_restore(uuid, uuid) TO service_role;

-- default_list (READ)
CREATE OR REPLACE FUNCTION public.server_gate4b_property_default_list(
  _actor_user_id uuid, _workspace_id uuid,
  _limit int DEFAULT 50, _offset int DEFAULT 0
) RETURNS jsonb
  LANGUAGE sql SECURITY DEFINER SET search_path = ''
AS $$
  SELECT private._internal_gate4b_property_default_list(_actor_user_id, _workspace_id, _limit, _offset)
$$;
REVOKE ALL ON FUNCTION public.server_gate4b_property_default_list(uuid, uuid, int, int) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.server_gate4b_property_default_list(uuid, uuid, int, int) TO service_role;

-- ===========================================================================
-- §D. Idempotent re-REVOKE / re-GRANT — belt-and-braces.
-- ===========================================================================
DO $reapply_grants$
DECLARE r record;
BEGIN
  FOR r IN
    SELECT n.nspname, p.proname,
           pg_get_function_identity_arguments(p.oid) AS args
      FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public'
       AND p.proname LIKE 'server_gate4b\_%' ESCAPE '\'
  LOOP
    EXECUTE format(
      'revoke all on function %I.%I(%s) from public, anon, authenticated;',
      r.nspname, r.proname, r.args);
    EXECUTE format(
      'grant execute on function %I.%I(%s) to service_role;',
      r.nspname, r.proname, r.args);
  END LOOP;
END;
$reapply_grants$;

-- ===========================================================================
-- §E. Invariants — rolls back the whole pack on any violation.
-- ===========================================================================
DO $invariants$
DECLARE
  r              record;
  body           text;
  args           text;
  rettype        text;
  mutation_count int := 0;
  wrapper_count  int := 0;
  bad_grant      int;
  actual_public  text[];
  actual_private text[];
  expected_public  text[] := ARRAY[
    'server_gate4b_property_create',
    'server_gate4b_property_update',
    'server_gate4b_property_set_status',
    'server_gate4b_property_set_visibility',
    'server_gate4b_property_trash',
    'server_gate4b_property_restore',
    'server_gate4b_property_default_list'
  ];
  expected_private text[] := ARRAY[
    '_internal_gate4b_property_create',
    '_internal_gate4b_property_update',
    '_internal_gate4b_property_set_status',
    '_internal_gate4b_property_set_visibility',
    '_internal_gate4b_property_trash',
    '_internal_gate4b_property_restore',
    '_internal_gate4b_property_default_list'
  ];
  missing text[];
  extra   text[];
  bad     text;
BEGIN
  FOR r IN
    SELECT p.oid,
           p.proname,
           p.proacl,
           p.proowner,
           p.prosecdef,
           pg_get_functiondef(p.oid)              AS def,
           pg_get_function_identity_arguments(p.oid) AS args,
           t.typname                              AS rettype
      FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
      JOIN pg_type      t ON t.oid = p.prorettype
     WHERE n.nspname = 'public'
       AND p.proname LIKE 'server_gate4b\_%' ESCAPE '\'
  LOOP
    wrapper_count := wrapper_count + 1;
    body := r.def; args := r.args; rettype := r.rettype;

    -- INV-1: every wrapper returns jsonb.
    IF rettype <> 'jsonb' THEN
      RAISE EXCEPTION 'gate4b.invariant_return_type: %(%): %', r.proname, args, rettype;
    END IF;

    -- INV-2: every wrapper is SECURITY DEFINER.
    IF NOT r.prosecdef THEN
      RAISE EXCEPTION 'gate4b.invariant_not_security_definer: %', r.proname;
    END IF;

    -- INV-3: SECURITY DEFINER + empty search_path.
    IF NOT (
      SELECT COALESCE(bool_or(c = 'search_path=' OR c = 'search_path=""' OR c = 'search_path='''''), false)
        FROM pg_proc p2, unnest(p2.proconfig) c
       WHERE p2.oid = r.oid
    ) THEN
      RAISE EXCEPTION 'gate4b.invariant_search_path_not_empty: %(%)', r.proname, args;
    END IF;

    -- INV-4: no auth.uid() in wrapper body.
    IF body ~* '\mauth\.uid\s*\(' THEN
      RAISE EXCEPTION 'gate4b.invariant_auth_uid_in_wrapper: %', r.proname;
    END IF;
    -- INV-5: no public.current_user_* in wrapper body.
    IF body ~* '\mpublic\.current_user_' OR body ~* '\mcurrent_user_is_' OR body ~* '\mcurrent_user_has_' THEN
      RAISE EXCEPTION 'gate4b.invariant_current_user_helper_in_wrapper: %', r.proname;
    END IF;

    -- INV-6: every mutation wrapper has _actor_user_id uuid as first arg.
    --        default_list is a READ; exempt from "actor first" only in name,
    --        but its signature still happens to begin with _actor_user_id uuid,
    --        which the same check accepts.
    IF position('_actor_user_id uuid' IN lower(args)) <> 1 THEN
      RAISE EXCEPTION 'gate4b.invariant_first_arg: %(%)', r.proname, args;
    END IF;

    IF r.proname <> 'server_gate4b_property_default_list' THEN
      mutation_count := mutation_count + 1;
      -- INV-6b: create wrapper must declare _workspace_id uuid in its arg list.
      IF r.proname = 'server_gate4b_property_create'
         AND position('_workspace_id uuid' IN lower(args)) = 0 THEN
        RAISE EXCEPTION 'gate4b.invariant_create_workspace_arg_missing: %(%)', r.proname, args;
      END IF;
    END IF;

    -- INV-7: service_role-only EXECUTE.
    SELECT count(*) INTO bad_grant
      FROM pg_proc p2
      CROSS JOIN LATERAL aclexplode(COALESCE(p2.proacl, acldefault('f', p2.proowner))) ae
      LEFT JOIN pg_roles g ON g.oid = ae.grantee
     WHERE p2.oid = r.oid
       AND ae.privilege_type = 'EXECUTE'
       AND (ae.grantee = 0 OR g.rolname IN ('anon', 'authenticated'));
    IF bad_grant > 0 THEN
      RAISE EXCEPTION 'gate4b.invariant_grant_leak: %(%)', r.proname, args;
    END IF;
    IF NOT EXISTS (
      SELECT 1
        FROM pg_proc p2
        CROSS JOIN LATERAL aclexplode(COALESCE(p2.proacl, acldefault('f', p2.proowner))) ae
        JOIN pg_roles g ON g.oid = ae.grantee
       WHERE p2.oid = r.oid
         AND ae.privilege_type = 'EXECUTE'
         AND g.rolname = 'service_role'
    ) THEN
      RAISE EXCEPTION 'gate4b.invariant_service_role_missing: %(%)', r.proname, args;
    END IF;
  END LOOP;

  -- INV-8: exact wrapper / mutation counts.
  IF wrapper_count <> 7 THEN
    RAISE EXCEPTION 'gate4b.invariant_wrapper_count: expected 7, got %', wrapper_count;
  END IF;
  IF mutation_count <> 6 THEN
    RAISE EXCEPTION 'gate4b.invariant_mutation_count: expected 6 mutations, got %', mutation_count;
  END IF;

  -- INV-9: every private core fn is SECURITY DEFINER + empty search_path
  -- and ungranted to any client role; no auth.uid() / current_user_* /
  -- app_events writes anywhere in private cores.
  FOR r IN
    SELECT p.oid, p.proname, p.prosecdef, pg_get_functiondef(p.oid) AS def
      FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'private'
       AND (p.proname LIKE '_internal_gate4b\_%' ESCAPE '\'
         OR p.proname LIKE '_gate4b\_%' ESCAPE '\')
  LOOP
    IF r.def ~* '\mauth\.uid\s*\(' THEN
      RAISE EXCEPTION 'gate4b.invariant_auth_uid_in_core: %', r.proname;
    END IF;
    IF r.def ~* '\mpublic\.current_user_' OR r.def ~* '\mcurrent_user_is_' OR r.def ~* '\mcurrent_user_has_' THEN
      RAISE EXCEPTION 'gate4b.invariant_current_user_helper_in_core: %', r.proname;
    END IF;
    IF r.def ~* '\minsert\s+into\s+public\.app_events\M' THEN
      RAISE EXCEPTION 'gate4b.invariant_app_events_in_core: %', r.proname;
    END IF;
    IF r.prosecdef AND NOT (
      SELECT COALESCE(bool_or(c = 'search_path=' OR c = 'search_path=""' OR c = 'search_path='''''), false)
        FROM pg_proc p2, unnest(p2.proconfig) c
       WHERE p2.oid = r.oid
    ) THEN
      RAISE EXCEPTION 'gate4b.invariant_core_search_path_not_empty: %', r.proname;
    END IF;
    -- Cores must not be granted to client roles.
    SELECT count(*) INTO bad_grant
      FROM pg_proc p2
      CROSS JOIN LATERAL aclexplode(COALESCE(p2.proacl, acldefault('f', p2.proowner))) ae
      LEFT JOIN pg_roles g ON g.oid = ae.grantee
     WHERE p2.oid = r.oid
       AND ae.privilege_type = 'EXECUTE'
       AND (ae.grantee = 0 OR g.rolname IN ('anon', 'authenticated'));
    IF bad_grant > 0 THEN
      RAISE EXCEPTION 'gate4b.invariant_core_grant_leak: %', r.proname;
    END IF;
  END LOOP;

  -- INV-10: wrapper bodies must also not write app_events.
  FOR r IN
    SELECT p.proname, pg_get_functiondef(p.oid) AS def
      FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public'
       AND p.proname LIKE 'server_gate4b\_%' ESCAPE '\'
  LOOP
    IF r.def ~* '\minsert\s+into\s+public\.app_events\M' THEN
      RAISE EXCEPTION 'gate4b.invariant_app_events_in_wrapper: %', r.proname;
    END IF;
  END LOOP;

  -- INV-11: exact public wrapper name set.
  SELECT COALESCE(array_agg(p.proname ORDER BY p.proname), '{}') INTO actual_public
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public' AND p.proname LIKE 'server_gate4b\_%' ESCAPE '\';

  SELECT COALESCE(array_agg(x ORDER BY x), '{}') INTO missing
    FROM unnest(expected_public) x WHERE x <> ALL(actual_public);
  SELECT COALESCE(array_agg(x ORDER BY x), '{}') INTO extra
    FROM unnest(actual_public) x WHERE x <> ALL(expected_public);
  IF array_length(missing, 1) IS NOT NULL THEN
    RAISE EXCEPTION 'gate4b.invariant_public_wrapper_missing: %', missing;
  END IF;
  IF array_length(extra, 1) IS NOT NULL THEN
    RAISE EXCEPTION 'gate4b.invariant_public_wrapper_extra: %', extra;
  END IF;

  -- INV-12: exact private core name set.
  SELECT COALESCE(array_agg(p.proname ORDER BY p.proname), '{}') INTO actual_private
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'private' AND p.proname LIKE '_internal_gate4b_property\_%' ESCAPE '\';
  SELECT COALESCE(array_agg(x ORDER BY x), '{}') INTO missing
    FROM unnest(expected_private) x WHERE x <> ALL(actual_private);
  SELECT COALESCE(array_agg(x ORDER BY x), '{}') INTO extra
    FROM unnest(actual_private) x WHERE x <> ALL(expected_private);
  IF array_length(missing, 1) IS NOT NULL THEN
    RAISE EXCEPTION 'gate4b.invariant_private_core_missing: %', missing;
  END IF;
  IF array_length(extra, 1) IS NOT NULL THEN
    RAISE EXCEPTION 'gate4b.invariant_private_core_extra: %', extra;
  END IF;

  -- INV-13: Gate 1 membership helper resolves (signature stable).
  IF to_regprocedure('private._internal_is_workspace_member(uuid, uuid)') IS NULL THEN
    RAISE EXCEPTION 'gate4b.invariant_membership_helper_missing';
  END IF;

  -- INV-14: catalog-based SECURITY DEFINER + empty search_path enforcement
  -- for every Gate 4B function (public + private). Rejects any
  -- proconfig containing 'public' or 'private' as drift.
  FOR bad IN
    SELECT n.nspname || '.' || p.proname
      FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE (
            (n.nspname = 'public'  AND p.proname LIKE 'server_gate4b\_%'    ESCAPE '\')
         OR (n.nspname = 'private' AND p.proname LIKE '_internal_gate4b\_%' ESCAPE '\')
         OR (n.nspname = 'private' AND p.proname LIKE '_gate4b\_%'          ESCAPE '\')
           )
       AND p.prosecdef = true
       AND (
         p.proconfig IS NULL
         OR NOT EXISTS (
           SELECT 1 FROM unnest(p.proconfig) c
            WHERE c IN ('search_path=', 'search_path=""', 'search_path=''''')
         )
         OR EXISTS (
           SELECT 1 FROM unnest(p.proconfig) c
            WHERE c LIKE 'search_path=%'
              AND (lower(c) LIKE '%public%' OR lower(c) LIKE '%private%')
         )
       )
  LOOP
    RAISE EXCEPTION 'gate4b.invariant_proconfig_search_path: %', bad;
  END LOOP;
END;
$invariants$;

COMMIT;

-- End of Gate 4B consolidated RPC pack (review-only).
-- One outer transaction. Either every wrapper + core + grant + invariant
-- applies, or none do.
