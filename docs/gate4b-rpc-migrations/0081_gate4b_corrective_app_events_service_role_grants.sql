-- 0081_gate4b_corrective_app_events_service_role_grants.sql  (REVIEW-ONLY, NOT APPLIED)
--
-- Forward-only corrective migration for the already-applied proof DB.
--
-- Root cause
-- ----------
-- The Gate 4B server-function smoke confirmed that
-- src/lib/app-events.server.ts -> recordEventBestEffort / recordEventStrict
-- (both call supabaseAdmin.from('app_events').insert(buildRow(args)) WITHOUT
-- .select()) silently failed with `permission denied for ...` for every
-- Gate 4B property.* event. Inspection of information_schema.role_table_grants
-- for public.app_events showed ZERO rows (the 0016 baseline only granted
-- SELECT to authenticated; service_role inherited nothing usable for INSERT).
--
-- The bigserial sequence behind app_events.id is `public.app_events_id_seq`,
-- verified via:
--     SELECT pg_get_serial_sequence('public.app_events','id');
--     -> 'public.app_events_id_seq'
--
-- Minimal grant posture
-- ---------------------
-- service_role MUST be able to:
--   * INSERT a row into public.app_events
--   * advance the id sequence (nextval)
-- service_role MUST NOT receive SELECT/UPDATE/DELETE here:
--   * .select() is never chained in app-events.server.ts
--   * the append-only trigger blocks UPDATE/DELETE for everyone (including
--     service_role bypass-RLS), so granting them would only be misleading.
-- anon/authenticated/PUBLIC remain unchanged (SELECT-to-authenticated only,
-- governed by app_events RLS policy from 0013_gate2_app_events.sql).

BEGIN;

-- Preflight: confirm the table + sequence still exist and the sequence is
-- the one backing app_events.id. If the sequence ever gets renamed, this
-- migration must be rewritten with the new name, not silently grant the
-- wrong sequence.
DO $preflight$
DECLARE
  _seq text;
BEGIN
  IF to_regclass('public.app_events') IS NULL THEN
    RAISE EXCEPTION 'corrective 0081: public.app_events not found';
  END IF;
  SELECT pg_get_serial_sequence('public.app_events','id') INTO _seq;
  IF _seq IS DISTINCT FROM 'public.app_events_id_seq' THEN
    RAISE EXCEPTION 'corrective 0081: unexpected app_events.id sequence: %', _seq;
  END IF;
END
$preflight$;

GRANT INSERT ON TABLE public.app_events     TO service_role;
GRANT USAGE  ON SEQUENCE public.app_events_id_seq TO service_role;

-- Defensive: ensure no SELECT/UPDATE/DELETE leaked in from earlier
-- experiments. INSERT-only is the contract.
REVOKE SELECT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER
  ON TABLE public.app_events FROM service_role;
-- Re-grant INSERT (the blanket REVOKE above does not touch INSERT, but be
-- explicit so a future copy-paste of this block stays correct).
GRANT INSERT ON TABLE public.app_events TO service_role;

-- Re-assert the client-role posture from 0016 so this corrective migration
-- is self-contained even if applied out of order with future grant edits.
REVOKE ALL ON TABLE public.app_events FROM anon, authenticated;
GRANT SELECT ON TABLE public.app_events TO authenticated;

DO $invariants$
DECLARE
  _has_insert boolean;
  _has_seq    boolean;
  _has_select_auth boolean;
  _anon_priv_count int;
BEGIN
  SELECT bool_or(privilege_type = 'INSERT') INTO _has_insert
    FROM information_schema.role_table_grants
   WHERE table_schema = 'public' AND table_name = 'app_events'
     AND grantee = 'service_role';
  IF NOT COALESCE(_has_insert, false) THEN
    RAISE EXCEPTION 'corrective 0081 invariants: service_role missing INSERT on public.app_events';
  END IF;

  SELECT bool_or(privilege_type = 'USAGE') INTO _has_seq
    FROM information_schema.role_usage_grants
   WHERE object_schema = 'public' AND object_name = 'app_events_id_seq'
     AND grantee = 'service_role';
  IF NOT COALESCE(_has_seq, false) THEN
    RAISE EXCEPTION 'corrective 0081 invariants: service_role missing USAGE on public.app_events_id_seq';
  END IF;

  SELECT bool_or(privilege_type = 'SELECT') INTO _has_select_auth
    FROM information_schema.role_table_grants
   WHERE table_schema = 'public' AND table_name = 'app_events'
     AND grantee = 'authenticated';
  IF NOT COALESCE(_has_select_auth, false) THEN
    RAISE EXCEPTION 'corrective 0081 invariants: authenticated lost SELECT on public.app_events';
  END IF;

  SELECT count(*) INTO _anon_priv_count
    FROM information_schema.role_table_grants
   WHERE table_schema = 'public' AND table_name = 'app_events'
     AND grantee = 'anon';
  IF _anon_priv_count <> 0 THEN
    RAISE EXCEPTION 'corrective 0081 invariants: anon has unexpected privileges (%) on public.app_events', _anon_priv_count;
  END IF;
END
$invariants$;

COMMIT;
