-- Gate 4A — app_events event_type CHECK migration (REVIEW ONLY)
-- STATUS: DO NOT APPLY. DO NOT COPY TO supabase/migrations/.
--
-- Purpose:
--   Extend public.app_events_event_type_check to accept the 9 Gate 4A
--   customer_request.* event types. Preserve all 15 existing event types.
--   No row inserts. No RLS/grants change. No RPC. No UI.
--
-- Pattern: hardened named-CHECK replacement, same as previous gates.
-- DO blocks use `END;` before the dollar-quote terminator (Gate 4A seed
-- parse lesson applied).

BEGIN;

-- ---------------------------------------------------------------------------
-- Phase A — Pre-flight assertions
-- ---------------------------------------------------------------------------
DO $aec_pre$
DECLARE
  v_count            int;
  v_def              text;
  v_current_slugs    text[] := ARRAY[
    'storage.upload_init',
    'storage.signed_url_issued',
    'storage.upload_validated',
    'storage.delete',
    'storage.cleanup_temp',
    'contact.created',
    'contact.updated',
    'contact.trashed',
    'contact.restored',
    'customer.created',
    'customer.updated',
    'customer.status_changed',
    'customer.assigned',
    'customer.trashed',
    'customer.restored'
  ];
  v_new_slugs        text[] := ARRAY[
    'customer_request.created',
    'customer_request.updated',
    'customer_request.visibility_changed',
    'customer_request.status_changed',
    'customer_request.trashed',
    'customer_request.restored',
    'customer_request.areas_set',
    'customer_request.features_set',
    'customer_request.vocab_set'
  ];
  v_missing          text[] := ARRAY[]::text[];
  v_already_present  text[] := ARRAY[]::text[];
  s                  text;
BEGIN
  -- (A.1) Exactly one CHECK named app_events_event_type_check on public.app_events.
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

  -- (A.2) All 15 expected current slugs are present in the definition string.
  FOREACH s IN ARRAY v_current_slugs LOOP
    IF position(quote_literal(s) IN v_def) = 0 THEN
      v_missing := v_missing || s;
    END IF;
  END LOOP;

  IF array_length(v_missing, 1) IS NOT NULL THEN
    RAISE EXCEPTION
      'gate4a_app_events.current_set_drift: existing CHECK is missing expected current event types: %; def=%',
      v_missing, v_def;
  END IF;

  -- (A.3) None of the 9 new slugs already appear (double-apply guard).
  FOREACH s IN ARRAY v_new_slugs LOOP
    IF position(quote_literal(s) IN v_def) > 0 THEN
      v_already_present := v_already_present || s;
    END IF;
  END LOOP;

  IF array_length(v_already_present, 1) IS NOT NULL THEN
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
    -- existing 15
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
    -- new 9 (Gate 4A customer_request.*)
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
-- Phase C — Post-flight assertions (incl. accept/reject probe inside SAVEPOINT)
-- ---------------------------------------------------------------------------
DO $aec_post$
DECLARE
  v_count           int;
  v_def             text;
  v_expected_all    text[] := ARRAY[
    'storage.upload_init','storage.signed_url_issued','storage.upload_validated',
    'storage.delete','storage.cleanup_temp',
    'contact.created','contact.updated','contact.trashed','contact.restored',
    'customer.created','customer.updated','customer.status_changed',
    'customer.assigned','customer.trashed','customer.restored',
    'customer_request.created','customer_request.updated',
    'customer_request.visibility_changed','customer_request.status_changed',
    'customer_request.trashed','customer_request.restored',
    'customer_request.areas_set','customer_request.features_set',
    'customer_request.vocab_set'
  ];
  v_allowed_cr      text[] := ARRAY[
    'customer_request.created','customer_request.updated',
    'customer_request.visibility_changed','customer_request.status_changed',
    'customer_request.trashed','customer_request.restored',
    'customer_request.areas_set','customer_request.features_set',
    'customer_request.vocab_set'
  ];
  v_missing         text[] := ARRAY[]::text[];
  v_unexpected_cr   text[] := ARRAY[]::text[];
  s                 text;
  v_probe_ok        boolean;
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

  FOREACH s IN ARRAY v_expected_all LOOP
    IF position(quote_literal(s) IN v_def) = 0 THEN
      v_missing := v_missing || s;
    END IF;
  END LOOP;

  IF array_length(v_missing, 1) IS NOT NULL THEN
    RAISE EXCEPTION
      'gate4a_app_events.post_missing_slugs: new CHECK missing expected slugs: %; def=%',
      v_missing, v_def;
  END IF;

  -- Guard: no stray customer_request.* outside the approved 9.
  FOR s IN
    SELECT m[1]
    FROM regexp_matches(v_def, '''(customer_request\.[a-z_]+)''', 'g') AS m
  LOOP
    IF NOT (s = ANY (v_allowed_cr)) THEN
      v_unexpected_cr := v_unexpected_cr || s;
    END IF;
  END LOOP;

  IF array_length(v_unexpected_cr, 1) IS NOT NULL THEN
    RAISE EXCEPTION
      'gate4a_app_events.post_unexpected_customer_request_slug: stray customer_request.* slug(s) in CHECK: %',
      v_unexpected_cr;
  END IF;

  -- Accept/reject probe inside a savepoint so no row survives.
  -- NOTE: This is intentionally minimal; full RLS / metadata enforcement
  -- belongs to the future RPC PR. We only verify the CHECK accepts a new
  -- slug and rejects an obviously invalid one.
  BEGIN
    SAVEPOINT aec_probe;
    BEGIN
      INSERT INTO public.app_events (event_type, metadata)
      VALUES ('customer_request.created', '{}'::jsonb);
      v_probe_ok := true;
    EXCEPTION WHEN check_violation THEN
      v_probe_ok := false;
    END;
    ROLLBACK TO SAVEPOINT aec_probe;
    IF NOT v_probe_ok THEN
      RAISE EXCEPTION
        'gate4a_app_events.post_probe_accept_failed: customer_request.created rejected by new CHECK';
    END IF;

    SAVEPOINT aec_probe2;
    BEGIN
      INSERT INTO public.app_events (event_type, metadata)
      VALUES ('gate4a_app_events.__probe_invalid__', '{}'::jsonb);
      v_probe_ok := true;
    EXCEPTION WHEN check_violation THEN
      v_probe_ok := false;
    END;
    ROLLBACK TO SAVEPOINT aec_probe2;
    IF v_probe_ok THEN
      RAISE EXCEPTION
        'gate4a_app_events.post_probe_reject_failed: invalid event_type was accepted by new CHECK';
    END IF;
  END;
END;
$aec_post$;

COMMIT;

-- End of Gate 4A app_events CHECK migration (review-only).
-- No event rows persisted. No RLS/grants change. No RPC. No UI.
