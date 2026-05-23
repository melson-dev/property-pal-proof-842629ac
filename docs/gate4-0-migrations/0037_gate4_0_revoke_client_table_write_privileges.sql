-- REVIEW-ONLY corrective migration for already-replayed environments.
-- Gate 4-0 - corrective grant cleanup for vocabulary tables.
--
-- Context:
--   Supabase's default privileges on the `public` schema grant ALL
--   table privileges to anon, authenticated, and PUBLIC on newly
--   created tables. 0035_gate4_0_rls_grants.sql only revoked
--   INSERT/UPDATE/DELETE, so TRUNCATE, REFERENCES, TRIGGER, and
--   (on PG17) MAINTAIN leaked through on vocabulary_terms, areas,
--   and feature_tag.
--
--   TRUNCATE bypasses Row-Level Security entirely. PostgreSQL 17's
--   MAINTAIN covers VACUUM/ANALYZE/CLUSTER/REINDEX/LOCK TABLE - a
--   tenant-wide DoS surface. None of these are client capabilities.
--
--   Server flows go through service_role (bypasses RLS and retains
--   default ALL grants), so approved server/admin RPC paths are
--   unaffected by this revoke.
--
-- Safety:
--   - No RLS policy changes.
--   - No schema/data changes.
--   - service_role privileges untouched.
--   - Client SELECT preserved (granted explicitly in 0035).
--   - Idempotent: REVOKE on already-revoked privileges is a no-op.

REVOKE INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN
  ON TABLE public.vocabulary_terms, public.areas, public.feature_tag
  FROM anon, authenticated, PUBLIC;
