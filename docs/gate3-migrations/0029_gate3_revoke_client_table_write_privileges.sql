-- REVIEW-ONLY corrective migration for already-replayed environments.
-- Gate 3 / Sub-gate 3C - corrective grant cleanup.
--
-- Context:
--   Supabase's default privileges on the `public` schema grant ALL table
--   privileges (including TRUNCATE, REFERENCES, TRIGGER) to anon,
--   authenticated, and PUBLIC on every newly created table via
--   ALTER DEFAULT PRIVILEGES. 0026_gate3_rls.sql only revoked
--   INSERT/UPDATE/DELETE, leaving TRUNCATE/REFERENCES/TRIGGER in place.
--
--   TRUNCATE bypasses Row-Level Security entirely. Any authenticated user
--   could TRUNCATE public.contacts / public.customers and wipe tenant data
--   despite the "SELECT-only for clients" posture. REFERENCES and TRIGGER
--   are lower-risk but still violate the "no client write surface" rule.
--
-- Defensive form: revoke INSERT/UPDATE/DELETE as well, even if current
--   discovery does not show them. Costs nothing if they are already absent
--   (REVOKE is idempotent), and prevents a future default-privileges drift
--   from silently re-granting them.
--
-- Scope: contacts + customers only. Discovery query confirmed no Gate 1
--   or Gate 2 public tables are affected.
--
-- Safety:
--   - No RLS policy changes.
--   - No schema/data changes.
--   - service_role privileges untouched (default ALL remains).
--   - Client SELECT is preserved (granted explicitly in 0026).
--   - Server flows go through service_role, so approved app/server paths
--     are not affected.
--   - Idempotent: REVOKE on already-revoked privileges is a no-op.

REVOKE INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER
  ON TABLE public.contacts, public.customers
  FROM anon, authenticated, PUBLIC;
