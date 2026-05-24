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
-- Gate 4B property.* event. The 0016 baseline only granted SELECT to
-- authenticated; service_role inherited nothing usable for INSERT.
--
-- The bigserial sequence behind app_events.id is `public.app_events_id_seq`,
-- verified via:
--     SELECT pg_get_serial_sequence('public.app_events','id');
--     -> 'public.app_events_id_seq'
--
-- Grant posture (final)
-- ---------------------
--   Table public.app_events:
--     anon/authenticated/PUBLIC : revoked
--     authenticated             : SELECT
--     service_role              : INSERT (no SELECT/UPDATE/DELETE)
--   Sequence public.app_events_id_seq:
--     anon/authenticated/PUBLIC : revoked
--     service_role              : USAGE  (no SELECT/UPDATE)
--
-- The append-only trigger blocks UPDATE/DELETE even for service_role.
-- No SELECT is granted to service_role because app-events.server.ts uses
-- `.insert(row)` without `.select()`.

BEGIN;

-- Preflight: confirm the table + sequence still exist and the sequence is
-- the one backing app_events.id.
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
END;
$preflight$;

-- Table grants
REVOKE ALL ON TABLE public.app_events
  FROM anon, authenticated, PUBLIC;

-- Explicit service_role revokes so this migration self-heals from any prior
-- manual experiments that may have granted broader privileges.
REVOKE SELECT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN
  ON TABLE public.app_events FROM service_role;

GRANT SELECT ON TABLE public.app_events
  TO authenticated;

GRANT INSERT ON TABLE public.app_events
  TO service_role;

-- Sequence grants
REVOKE ALL ON SEQUENCE public.app_events_id_seq
  FROM anon, authenticated, PUBLIC;

REVOKE SELECT, UPDATE
  ON SEQUENCE public.app_events_id_seq FROM service_role;

GRANT USAGE ON SEQUENCE public.app_events_id_seq
  TO service_role;

DO $invariants$
DECLARE
  -- Forbidden table privileges for service_role (must all be absent):
  _table_forbidden text[] := ARRAY['SELECT','UPDATE','DELETE','TRUNCATE','REFERENCES','TRIGGER','MAINTAIN'];
  _seq_forbidden   text[] := ARRAY['SELECT','UPDATE'];

  _rel_oid oid;
  _seq_oid oid;

  _service_role_oid oid;
  _authenticated_oid oid;
  _anon_oid oid;

  _service_table_privs text[];
  _service_seq_privs   text[];
  _auth_table_privs    text[];
  _anon_table_privs    text[];
  _public_table_privs  text[];
  _anon_seq_privs      text[];
  _auth_seq_privs      text[];
  _public_seq_privs    text[];

  p text;
BEGIN
  SELECT c.oid INTO _rel_oid
    FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
   WHERE n.nspname = 'public' AND c.relname = 'app_events' AND c.relkind = 'r';
  IF _rel_oid IS NULL THEN
    RAISE EXCEPTION 'corrective 0081 invariants: public.app_events relation not found';
  END IF;

  SELECT c.oid INTO _seq_oid
    FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
   WHERE n.nspname = 'public' AND c.relname = 'app_events_id_seq' AND c.relkind = 'S';
  IF _seq_oid IS NULL THEN
    RAISE EXCEPTION 'corrective 0081 invariants: public.app_events_id_seq sequence not found';
  END IF;

  SELECT oid INTO _service_role_oid  FROM pg_roles WHERE rolname = 'service_role';
  SELECT oid INTO _authenticated_oid FROM pg_roles WHERE rolname = 'authenticated';
  SELECT oid INTO _anon_oid          FROM pg_roles WHERE rolname = 'anon';

  -- Collect privileges per (object, grantee) via aclexplode. PUBLIC grantee = 0.
  SELECT COALESCE(array_agg(DISTINCT ae.privilege_type), '{}')
    INTO _service_table_privs
    FROM pg_class c, aclexplode(c.relacl) ae
   WHERE c.oid = _rel_oid AND ae.grantee = _service_role_oid;

  SELECT COALESCE(array_agg(DISTINCT ae.privilege_type), '{}')
    INTO _auth_table_privs
    FROM pg_class c, aclexplode(c.relacl) ae
   WHERE c.oid = _rel_oid AND ae.grantee = _authenticated_oid;

  SELECT COALESCE(array_agg(DISTINCT ae.privilege_type), '{}')
    INTO _anon_table_privs
    FROM pg_class c, aclexplode(c.relacl) ae
   WHERE c.oid = _rel_oid AND ae.grantee = _anon_oid;

  SELECT COALESCE(array_agg(DISTINCT ae.privilege_type), '{}')
    INTO _public_table_privs
    FROM pg_class c, aclexplode(c.relacl) ae
   WHERE c.oid = _rel_oid AND ae.grantee = 0;

  SELECT COALESCE(array_agg(DISTINCT ae.privilege_type), '{}')
    INTO _service_seq_privs
    FROM pg_class c, aclexplode(c.relacl) ae
   WHERE c.oid = _seq_oid AND ae.grantee = _service_role_oid;

  SELECT COALESCE(array_agg(DISTINCT ae.privilege_type), '{}')
    INTO _anon_seq_privs
    FROM pg_class c, aclexplode(c.relacl) ae
   WHERE c.oid = _seq_oid AND ae.grantee = _anon_oid;

  SELECT COALESCE(array_agg(DISTINCT ae.privilege_type), '{}')
    INTO _auth_seq_privs
    FROM pg_class c, aclexplode(c.relacl) ae
   WHERE c.oid = _seq_oid AND ae.grantee = _authenticated_oid;

  SELECT COALESCE(array_agg(DISTINCT ae.privilege_type), '{}')
    INTO _public_seq_privs
    FROM pg_class c, aclexplode(c.relacl) ae
   WHERE c.oid = _seq_oid AND ae.grantee = 0;

  -- Table: service_role must have INSERT and nothing else.
  IF NOT ('INSERT' = ANY(_service_table_privs)) THEN
    RAISE EXCEPTION 'corrective 0081 invariants: service_role missing INSERT on public.app_events (have=%)', _service_table_privs;
  END IF;
  FOREACH p IN ARRAY _table_forbidden LOOP
    IF p = ANY(_service_table_privs) THEN
      RAISE EXCEPTION 'corrective 0081 invariants: service_role has forbidden table privilege % on public.app_events', p;
    END IF;
  END LOOP;

  -- Table: authenticated must have SELECT only.
  IF NOT ('SELECT' = ANY(_auth_table_privs)) THEN
    RAISE EXCEPTION 'corrective 0081 invariants: authenticated missing SELECT on public.app_events (have=%)', _auth_table_privs;
  END IF;
  IF array_length(_auth_table_privs, 1) <> 1 THEN
    RAISE EXCEPTION 'corrective 0081 invariants: authenticated has extra table privileges on public.app_events: %', _auth_table_privs;
  END IF;

  -- Table: anon and PUBLIC must have no privileges.
  IF array_length(_anon_table_privs, 1) IS NOT NULL THEN
    RAISE EXCEPTION 'corrective 0081 invariants: anon has unexpected table privileges on public.app_events: %', _anon_table_privs;
  END IF;
  IF array_length(_public_table_privs, 1) IS NOT NULL THEN
    RAISE EXCEPTION 'corrective 0081 invariants: PUBLIC has unexpected table privileges on public.app_events: %', _public_table_privs;
  END IF;

  -- Sequence: service_role must have USAGE and nothing else.
  IF NOT ('USAGE' = ANY(_service_seq_privs)) THEN
    RAISE EXCEPTION 'corrective 0081 invariants: service_role missing USAGE on public.app_events_id_seq (have=%)', _service_seq_privs;
  END IF;
  FOREACH p IN ARRAY _seq_forbidden LOOP
    IF p = ANY(_service_seq_privs) THEN
      RAISE EXCEPTION 'corrective 0081 invariants: service_role has forbidden sequence privilege % on public.app_events_id_seq', p;
    END IF;
  END LOOP;

  -- Sequence: anon/authenticated/PUBLIC must have no privileges.
  IF array_length(_anon_seq_privs, 1) IS NOT NULL THEN
    RAISE EXCEPTION 'corrective 0081 invariants: anon has unexpected sequence privileges: %', _anon_seq_privs;
  END IF;
  IF array_length(_auth_seq_privs, 1) IS NOT NULL THEN
    RAISE EXCEPTION 'corrective 0081 invariants: authenticated has unexpected sequence privileges: %', _auth_seq_privs;
  END IF;
  IF array_length(_public_seq_privs, 1) IS NOT NULL THEN
    RAISE EXCEPTION 'corrective 0081 invariants: PUBLIC has unexpected sequence privileges: %', _public_seq_privs;
  END IF;
END;
$invariants$;

COMMIT;
