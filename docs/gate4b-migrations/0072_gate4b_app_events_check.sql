-- Gate 4B — app_events event_type CHECK extension (REVIEW ONLY)
-- STATUS: DO NOT APPLY. DO NOT COPY TO supabase/migrations/.
--
-- Purpose:
--   Extend public.app_events_event_type_check to accept the SIX Gate 4B
--   canonical past-tense property.* event types. Preserve all existing
--   event types from Gate 2 + Gate 3 + Gate 4A (24 baseline entries).
--
-- New event types added (locked by Gate 4B planning v4 §2.7 / §9):
--   property.created
--   property.updated
--   property.status_changed
--   property.trashed
--   property.restored
--   property.visibility_changed   (future-proof; emitted only when the
--                                  set_visibility RPC is called, even
--                                  though UI never calls it in v1)
--
-- Stale verbs MUST NOT be added (drift would silently let them through):
--   property.create / property.update / property.change_visibility /
--   property.trash  / property.restore
--
-- Hard side-effect guarantees:
--   * Zero INSERT INTO public.app_events in this migration.
--   * Zero SAVEPOINT / ROLLBACK TO SAVEPOINT.
--   * No app_events sequence advancement.
--   * No RLS / grants / functions / views / triggers changed.
--
-- Validation method (mirrors Gate 4A 0050):
--   Phase A and Phase C parse pg_get_constraintdef(...) by extracting all
--   single-quoted literals via regexp_matches, deduping, sorting under
--   COLLATE "C", and comparing to the expected sorted array EXACTLY.

BEGIN;

-- ---------------------------------------------------------------------------
-- Phase A — Pre-flight: exact-set validation of EXISTING CHECK
-- ---------------------------------------------------------------------------
DO $aec_pre$
DECLARE
  v_count            int;
  v_def              text;
  v_expected_current text[] := ARRAY[
    'contact.created',
    'contact.restored',
    'contact.trashed',
    'contact.updated',
    'customer.assigned',
    'customer.created',
    'customer.restored',
    'customer.status_changed',
    'customer.trashed',
    'customer.updated',
    'customer_request.areas_set',
    'customer_request.created',
    'customer_request.features_set',
    'customer_request.restored',
    'customer_request.status_changed',
    'customer_request.trashed',
    'customer_request.updated',
    'customer_request.visibility_changed',
    'customer_request.vocab_set',
    'storage.cleanup_temp',
    'storage.delete',
    'storage.signed_url_issued',
    'storage.upload_init',
    'storage.upload_validated'
  ];  -- sorted ASC, 24 entries (Gate 2/3 + Gate 4A 0050 post-state)
  v_new_slugs        text[] := ARRAY[
    'property.created',
    'property.restored',
    'property.status_changed',
    'property.trashed',
    'property.updated',
    'property.visibility_changed'
  ];  -- sorted ASC
  v_stale_verbs      text[] := ARRAY[
    'property.change_visibility',
    'property.create',
    'property.restore',
    'property.trash',
    'property.update'
  ];  -- must NEVER appear pre or post
  v_actual_current   text[];
  v_already_present  text[];
  v_stale_present    text[];
BEGIN
  SELECT count(*), max(pg_get_constraintdef(c.oid))
    INTO v_count, v_def
  FROM pg_constraint c
  JOIN pg_class    t ON t.oid = c.conrelid
  JOIN pg_namespace n ON n.oid = t.relnamespace
  WHERE n.nspname = 'public'
    AND t.relname = 'app_events'
    AND c.conname = 'app_events_event_type_check'
    AND c.contype = 'c';

  IF v_count <> 1 OR v_def IS NULL THEN
    RAISE EXCEPTION
      'gate4b_app_events.check_missing_or_ambiguous: expected exactly 1 CHECK app_events_event_type_check on public.app_events; got count=%, def=%',
      v_count, v_def;
  END IF;

  SELECT array_agg(DISTINCT m[1] COLLATE "C" ORDER BY m[1] COLLATE "C")
    INTO v_actual_current
  FROM regexp_matches(v_def, '''([^'']+)''', 'g') AS m;

  IF v_actual_current IS DISTINCT FROM v_expected_current THEN
    RAISE EXCEPTION
      'gate4b_app_events.current_set_drift: existing CHECK event type set does not match expected 24-baseline. expected=%, actual=%, def=%',
      v_expected_current, v_actual_current, v_def;
  END IF;

  -- Double-apply guard for the 6 new slugs.
  SELECT array_agg(s ORDER BY s)
    INTO v_already_present
  FROM unnest(v_new_slugs) AS s
  WHERE s = ANY (v_actual_current);

  IF v_already_present IS NOT NULL THEN
    RAISE EXCEPTION
      'gate4b_app_events.new_types_already_present: new property.* event types already in CHECK (double-apply?): %',
      v_already_present;
  END IF;

  -- Hard reject of any stale verb that might have been smuggled in.
  SELECT array_agg(s ORDER BY s)
    INTO v_stale_present
  FROM unnest(v_stale_verbs) AS s
  WHERE s = ANY (v_actual_current);

  IF v_stale_present IS NOT NULL THEN
    RAISE EXCEPTION
      'gate4b_app_events.stale_verbs_present: stale property verbs must not exist: %',
      v_stale_present;
  END IF;
END;
$aec_pre$;

-- ---------------------------------------------------------------------------
-- Phase B — Drop and recreate the same named CHECK with current + new slugs.
-- ---------------------------------------------------------------------------
ALTER TABLE public.app_events
  DROP CONSTRAINT app_events_event_type_check;

ALTER TABLE public.app_events
  ADD CONSTRAINT app_events_event_type_check
  CHECK (event_type = ANY (ARRAY[
    -- existing 24 (Gate 2 + Gate 3 + Gate 4A)
    'storage.upload_init'::text,
    'storage.signed_url_issued'::text,
    'storage.upload_validated'::text,
    'storage.delete'::text,
    'storage.cleanup_temp'::text,
    'contact.created'::text,
    'contact.updated'::text,
    'contact.trashed'::text,
    'contact.restored'::text,
    'customer.created'::text,
    'customer.updated'::text,
    'customer.status_changed'::text,
    'customer.assigned'::text,
    'customer.trashed'::text,
    'customer.restored'::text,
    'customer_request.created'::text,
    'customer_request.updated'::text,
    'customer_request.visibility_changed'::text,
    'customer_request.status_changed'::text,
    'customer_request.trashed'::text,
    'customer_request.restored'::text,
    'customer_request.areas_set'::text,
    'customer_request.features_set'::text,
    'customer_request.vocab_set'::text,
    -- new 6 (Gate 4B property.*)
    'property.created'::text,
    'property.updated'::text,
    'property.status_changed'::text,
    'property.trashed'::text,
    'property.restored'::text,
    'property.visibility_changed'::text
  ]));

-- ---------------------------------------------------------------------------
-- Phase C — Post-flight: exact-set validation of NEW CHECK.
-- ---------------------------------------------------------------------------
DO $aec_post$
DECLARE
  v_count          int;
  v_def            text;
  v_expected_all   text[] := ARRAY[
    'contact.created',
    'contact.restored',
    'contact.trashed',
    'contact.updated',
    'customer.assigned',
    'customer.created',
    'customer.restored',
    'customer.status_changed',
    'customer.trashed',
    'customer.updated',
    'customer_request.areas_set',
    'customer_request.created',
    'customer_request.features_set',
    'customer_request.restored',
    'customer_request.status_changed',
    'customer_request.trashed',
    'customer_request.updated',
    'customer_request.visibility_changed',
    'customer_request.vocab_set',
    'property.created',
    'property.restored',
    'property.status_changed',
    'property.trashed',
    'property.updated',
    'property.visibility_changed',
    'storage.cleanup_temp',
    'storage.delete',
    'storage.signed_url_issued',
    'storage.upload_init',
    'storage.upload_validated'
  ];  -- sorted ASC, exactly 30
  v_stale_verbs    text[] := ARRAY[
    'property.change_visibility',
    'property.create',
    'property.restore',
    'property.trash',
    'property.update'
  ];
  v_actual_all     text[];
  v_stale_present  text[];
BEGIN
  SELECT count(*), max(pg_get_constraintdef(c.oid))
    INTO v_count, v_def
  FROM pg_constraint c
  JOIN pg_class    t ON t.oid = c.conrelid
  JOIN pg_namespace n ON n.oid = t.relnamespace
  WHERE n.nspname = 'public'
    AND t.relname = 'app_events'
    AND c.conname = 'app_events_event_type_check'
    AND c.contype = 'c';

  IF v_count <> 1 OR v_def IS NULL THEN
    RAISE EXCEPTION
      'gate4b_app_events.post_check_missing_or_ambiguous: count=%, def=%',
      v_count, v_def;
  END IF;

  SELECT array_agg(DISTINCT m[1] COLLATE "C" ORDER BY m[1] COLLATE "C")
    INTO v_actual_all
  FROM regexp_matches(v_def, '''([^'']+)''', 'g') AS m;

  IF v_actual_all IS DISTINCT FROM v_expected_all THEN
    RAISE EXCEPTION
      'gate4b_app_events.post_set_drift: resulting CHECK event type set does not match target 30-element set. expected=%, actual=%, def=%',
      v_expected_all, v_actual_all, v_def;
  END IF;

  SELECT array_agg(s ORDER BY s)
    INTO v_stale_present
  FROM unnest(v_stale_verbs) AS s
  WHERE s = ANY (v_actual_all);

  IF v_stale_present IS NOT NULL THEN
    RAISE EXCEPTION
      'gate4b_app_events.post_stale_verbs_present: stale property verbs must not appear in post-state: %',
      v_stale_present;
  END IF;
END;
$aec_post$;

COMMIT;

-- End of Gate 4B app_events CHECK migration (review-only).
-- No INSERT, no SAVEPOINT, no ROLLBACK TO SAVEPOINT. No row persisted.
-- No sequence advanced. No RLS/grants/function/view/trigger changed.
