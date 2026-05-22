-- Gate 4A — app_events event_type CHECK migration (REVIEW ONLY)
-- STATUS: DO NOT APPLY. DO NOT COPY TO supabase/migrations/.
--
-- Purpose:
--   Extend public.app_events_event_type_check to accept the 9 Gate 4A
--   customer_request.* event types. Preserve all 15 existing event types.
--
-- Hard side-effect guarantees:
--   * Zero INSERT INTO public.app_events in this migration.
--   * Zero SAVEPOINT / ROLLBACK TO SAVEPOINT in this migration.
--   * No app_events sequence advancement.
--   * No RLS / grants / functions / views / triggers changed.
--   * Accept/reject behavior is validated by the POST-APPLY TEST SUITE
--     (see 0051_gate4a_app_events_tests.md, section AE-B), NOT here.
--
-- Validation method:
--   Phase A and Phase C parse pg_get_constraintdef(...) by extracting all
--   single-quoted literals via regexp_matches, deduping, sorting under
--   COLLATE "C" (binary/ASCII, collation-independent), and comparing to
--   the expected sorted array EXACTLY (no subset checks). Drift (missing
--   OR extra slugs) aborts with a typed error. COLLATE "C" is required
--   because the DB's default collation places '_' (0x5F) before '.' (0x2E),
--   which would otherwise reorder 'customer_request.*' relative to
--   'customer.*' and produce a false post_set_drift.
--
-- DO blocks use `END;` before the dollar-quote terminator (Gate 4A seed
-- parse lesson applied).

BEGIN;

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
  ];  -- sorted ASC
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
  ];  -- sorted ASC
  v_actual_current  text[];
  v_already_present text[];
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

  -- (A.2) Extract every single-quoted literal in the existing definition,
  -- dedupe + sort, and compare EXACTLY to the expected 15-element set.
  SELECT array_agg(DISTINCT m[1] COLLATE "C" ORDER BY m[1] COLLATE "C")
    INTO v_actual_current
  FROM regexp_matches(v_def, '''([^'']+)''', 'g') AS m;

  IF v_actual_current IS DISTINCT FROM v_expected_current THEN
    RAISE EXCEPTION
      'gate4a_app_events.current_set_drift: existing CHECK event type set does not match expected baseline. expected=%, actual=%, def=%',
      v_expected_current, v_actual_current, v_def;
  END IF;

  -- (A.3) Double-apply guard: none of the 9 new slugs may already appear.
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
  ];  -- sorted ASC, exactly 24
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

COMMIT;

-- End of Gate 4A app_events CHECK migration (review-only).
-- No INSERT, no SAVEPOINT, no ROLLBACK TO SAVEPOINT. No row persisted.
-- No sequence advanced. No RLS/grants/function/view/trigger changed.
-- Accept/reject behavior is validated by the post-apply test suite.
