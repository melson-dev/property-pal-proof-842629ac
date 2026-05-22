-- Gate 4A — app_events event_type CHECK migration (COLLATE "C" fix)
-- Extends public.app_events_event_type_check to accept the 9 Gate 4A
-- customer_request.* event types. Preserves all 15 existing event types.
-- Exact-set parsing uses COLLATE "C" to get binary ASCII ordering,
-- independent of the database's default collation (which sorts '_' before '.').
-- No INSERT, no SAVEPOINT, no ROLLBACK TO SAVEPOINT. No sequence advanced.
-- No RLS/grants/functions/views/triggers changed.

-- ---------------------------------------------------------------------------
-- Phase A — Pre-flight: exact-set validation of EXISTING CHECK
-- ---------------------------------------------------------------------------
DO $aec_pre$
DECLARE
  v_count           int;
  v_def             text;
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
    'storage.cleanup_temp',
    'storage.delete',
    'storage.signed_url_issued',
    'storage.upload_init',
    'storage.upload_validated'
  ];
  v_new_slugs       text[] := ARRAY[
    'customer_request.areas_set',
    'customer_request.created',
    'customer_request.features_set',
    'customer_request.restored',
    'customer_request.status_changed',
    'customer_request.trashed',
    'customer_request.updated',
    'customer_request.visibility_changed',
    'customer_request.vocab_set'
  ];
  v_actual_current  text[];
  v_already_present text[];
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
      'gate4a_app_events.check_missing_or_ambiguous: expected exactly 1 CHECK app_events_event_type_check on public.app_events; got count=%, def=%',
      v_count, v_def;
  END IF;

  SELECT array_agg(DISTINCT m[1] COLLATE "C" ORDER BY m[1] COLLATE "C")
    INTO v_actual_current
  FROM regexp_matches(v_def, '''([^'']+)''', 'g') AS m;

  IF v_actual_current IS DISTINCT FROM v_expected_current THEN
    RAISE EXCEPTION
      'gate4a_app_events.current_set_drift: existing CHECK event type set does not match expected baseline. expected=%, actual=%, def=%',
      v_expected_current, v_actual_current, v_def;
  END IF;

  SELECT array_agg(s ORDER BY s)
    INTO v_already_present
  FROM unnest(v_new_slugs) AS s
  WHERE s = ANY (v_actual_current);

  IF v_already_present IS NOT NULL THEN
    RAISE EXCEPTION
      'gate4a_app_events.new_types_already_present: new event types already in CHECK (double-apply?): %',
      v_already_present;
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
    'customer_request.vocab_set'::text
  ]));

-- ---------------------------------------------------------------------------
-- Phase C — Post-flight: exact-set validation of NEW CHECK. No inserts.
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
    'storage.cleanup_temp',
    'storage.delete',
    'storage.signed_url_issued',
    'storage.upload_init',
    'storage.upload_validated'
  ];
  v_actual_all     text[];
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
      'gate4a_app_events.post_check_missing_or_ambiguous: count=%, def=%',
      v_count, v_def;
  END IF;

  SELECT array_agg(DISTINCT m[1] COLLATE "C" ORDER BY m[1] COLLATE "C")
    INTO v_actual_all
  FROM regexp_matches(v_def, '''([^'']+)''', 'g') AS m;

  IF v_actual_all IS DISTINCT FROM v_expected_all THEN
    RAISE EXCEPTION
      'gate4a_app_events.post_set_drift: resulting CHECK event type set does not match target 24-element set. expected=%, actual=%, def=%',
      v_expected_all, v_actual_all, v_def;
  END IF;
END;
$aec_post$;