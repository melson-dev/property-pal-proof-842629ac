-- REVIEW-ONLY corrective migration for already-replayed environments.
-- Gate 3 / Sub-gate 3C - corrective grant cleanup (MAINTAIN).
--
-- Context:
--   PostgreSQL 17 introduces MAINTAIN as a first-class table privilege
--   (covering VACUUM, ANALYZE, CLUSTER, REFRESH MATERIALIZED VIEW,
--   REINDEX, and LOCK TABLE). Supabase's default privileges on the
--   `public` schema grant ALL table privileges to anon, authenticated,
--   and PUBLIC on newly created tables, so contacts/customers ended up
--   with MAINTAIN on top of the TRUNCATE/REFERENCES/TRIGGER set that
--   0029 already removed.
--
--   Client roles must not hold maintenance privileges on application
--   tables: MAINTAIN lets a role take heavy LOCK TABLE / VACUUM FULL /
--   CLUSTER / REINDEX, which is a tenant-wide DoS surface even though
--   it does not read or modify row data.
--
-- Safety:
--   - No RLS policy changes.
--   - No schema/data changes.
--   - service_role privileges untouched (default ALL remains); all
--     server-side mutation and maintenance flow through service_role.
--   - Client SELECT is preserved (granted explicitly in 0026).
--   - Defensive: re-includes INSERT/UPDATE/DELETE/TRUNCATE/REFERENCES/
--     TRIGGER so a future default-privileges drift cannot silently
--     re-open any client write or DDL-adjacent surface. REVOKE on
--     already-revoked privileges is a no-op (idempotent).
--   - 0029 stays in history exactly as applied; this file is the
--     forward-only corrective for the MAINTAIN privilege.

REVOKE INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN
  ON TABLE public.contacts, public.customers
  FROM anon, authenticated, PUBLIC;
