-- 0080_gate4b_corrective_update_array_append.sql  (REVIEW-ONLY, NOT APPLIED)
--
-- Forward-only corrective migration for the already-applied proof DB.
--
-- Root cause
-- ----------
-- private._internal_gate4b_property_update declares
--     _changed text[] := '{}';
-- and appended scalar field names with
--     _changed := _changed || 'title';
-- In plpgsql, `text[] || <unknown string literal>` is ambiguous: PG attempts
-- to coerce the right-hand side into a text[] array literal via input
-- function, producing
--     ERROR  22P02  malformed array literal: "title"
-- whenever any field is supplied to the update RPC. The bug was discovered
-- by the Gate 4B server-function smoke run (handleUpdateProperty failed for
-- title, op_type, ...).
--
-- Fix
-- ---
-- Replace every `_changed := _changed || '<name>'` with
-- `_changed := array_append(_changed, '<name>')`. array_append takes a
-- scalar of the array element type and is unambiguous.
--
-- This migration replaces ONLY private._internal_gate4b_property_update.
-- The public wrapper public.server_gate4b_property_update is unchanged:
-- it forwards the same 18-argument signature to the internal function.
--
-- After replacement, EXECUTE on the private function is revoked from
-- PUBLIC/anon/authenticated again (CREATE OR REPLACE preserves grants in
-- most cases, but we re-assert for safety).

BEGIN;

-- Preflight: assert the function we are about to replace exists with the
-- exact 18-argument signature, so this migration cannot silently install a
-- second overload.
DO $preflight$
BEGIN
  IF to_regprocedure(
       'private._internal_gate4b_property_update('
       || 'uuid, uuid, text, public.op_type, public.currency_code, numeric, '
       || 'uuid, uuid, uuid, uuid, text, numeric, numeric, int, text, int, '
       || 'uuid, text[])'
     ) IS NULL THEN
    RAISE EXCEPTION
      'corrective 0080: target function private._internal_gate4b_property_update(18-arg) not found';
  END IF;
END;
$preflight$;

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

  FOREACH f IN ARRAY COALESCE(_clear_fields, '{}') LOOP
    IF NOT (f = ANY(_allowed_clear)) THEN
      PERFORM private._gate4b_raise('update_field_invalid');
    END IF;
  END LOOP;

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

  IF _title IS NOT NULL THEN
    IF length(btrim(_title)) = 0 THEN PERFORM private._gate4b_raise('title_required'); END IF;
    IF length(btrim(_title)) > 200 THEN PERFORM private._gate4b_raise('title_too_long'); END IF;
  END IF;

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

  IF 'owner_contact_id' = ANY(_changed) AND _row.owner_contact_id IS NOT NULL THEN
    PERFORM private._gate4b_assert_owner_contact(_row.workspace_id, _row.owner_contact_id);
  END IF;

  IF 'area_id' = ANY(_changed) AND _row.area_id IS NOT NULL THEN
    PERFORM private._gate4b_assert_area_active(_row.area_id);
  END IF;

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

-- Re-assert grant posture: private internals are not client-callable.
REVOKE ALL ON FUNCTION private._internal_gate4b_property_update(
  uuid, uuid, text, public.op_type, public.currency_code, numeric,
  uuid, uuid, uuid, uuid, text, numeric, numeric, int, text, int, uuid, text[]
) FROM PUBLIC, anon, authenticated;

-- The public wrapper public.server_gate4b_property_update is unchanged; its
-- existing GRANT EXECUTE TO service_role and REVOKE FROM PUBLIC/anon/authenticated
-- from 0077 still apply.

DO $invariants$
DECLARE
  _src text;
BEGIN
  SELECT pg_get_functiondef(p.oid) INTO _src
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'private'
     AND p.proname = '_internal_gate4b_property_update'
     AND pg_get_function_identity_arguments(p.oid) =
         '_actor_user_id uuid, _property_id uuid, _title text, _op_type public.op_type, '
         || '_currency_code public.currency_code, _price numeric, '
         || '_property_type_term_id uuid, _room_count_term_id uuid, '
         || '_building_age_term_id uuid, _area_id uuid, _address_text text, '
         || '_gross_sqm numeric, _net_sqm numeric, _floor integer, '
         || '_floor_label text, _total_floors integer, '
         || '_owner_contact_id uuid, _clear_fields text[]';
  IF _src IS NULL THEN
    RAISE EXCEPTION 'corrective 0080 invariants: replaced function not found with expected signature';
  END IF;
  IF _src LIKE '%_changed := _changed || ''%' THEN
    RAISE EXCEPTION 'corrective 0080 invariants: function body still contains forbidden `_changed := _changed || ''<lit>''` pattern';
  END IF;
  IF position('array_append(_changed' IN _src) = 0 THEN
    RAISE EXCEPTION 'corrective 0080 invariants: function body missing expected array_append(_changed, ...) calls';
  END IF;
END;
$invariants$;

COMMIT;
