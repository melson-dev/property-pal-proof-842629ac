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
-- Scope: contacts + customers only. Discovery query confirmed no Gate 1
--   or Gate 2 public tables are affected.
--
-- Safety:
--   - No RLS policy changes.
--   - No schema/data changes.
--   - service_role privileges untouched (default ALL remains).
--   - Idempotent: REVOKE on already-revoked privileges is a no-op.

revoke truncate, references, trigger
  on public.contacts, public.customers
  from anon, authenticated, public;
