-- REVIEW-ONLY corrective migration for already-replayed environments.
-- Gate 4B baseline — corrective grant cleanup for public.properties.
--
-- Context:
--   Supabase's default privileges on the `public` schema grant ALL
--   table privileges to anon, authenticated, and PUBLIC on newly
--   created tables. 0074_gate4b_rls_grants.sql already applies the
--   full defensive revoke; this file repeats the same revoke so it
--   may also be applied standalone against environments that were
--   replayed against an earlier draft.
--
--   TRUNCATE bypasses Row-Level Security entirely. PostgreSQL 17's
--   MAINTAIN covers VACUUM/ANALYZE/CLUSTER/REINDEX/LOCK TABLE — a
--   tenant-wide DoS surface. None of these are client capabilities.
--
--   Server flows (RPCs in 0077) go through service_role (bypasses RLS
--   and retains default ALL grants), so approved server flows are
--   unaffected by this revoke.
--
-- Safety:
--   - No RLS policy changes.
--   - No schema/data changes.
--   - service_role privileges untouched.
--   - Client SELECT preserved (granted explicitly in 0074).
--   - anon stays deny-by-default.
--   - Idempotent: REVOKE on already-revoked privileges is a no-op.

REVOKE INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN
  ON TABLE public.properties
  FROM anon, authenticated, PUBLIC;
