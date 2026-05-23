-- Gate 4-0 — RLS and grants for vocabulary tables
-- STATUS: REVIEW ONLY. DO NOT APPLY. DO NOT COPY TO supabase/migrations/.
--
-- Posture (locked in r4 §3 / planning pack r4 §D):
--   * authenticated  -> SELECT active rows only. No write policy.
--   * anon           -> no policy on any vocabulary table => denied.
--   * service_role   -> bypasses RLS (Postgres default). Admin write
--                       RPCs perform writes and check
--                       private._internal_is_platform_admin(_actor_user_id)
--                       in the RPC body (approved Gate 1 helper).
--
-- Scope of "active" per table:
--   * areas             -> deleted_at IS NULL
--   * vocabulary_terms  -> deprecated_at IS NULL
--   * feature_tag       -> deprecated_at IS NULL

BEGIN;

-- ---------------------------------------------------------------------------
-- Enable RLS
-- ---------------------------------------------------------------------------

ALTER TABLE public.areas             ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.vocabulary_terms  ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.feature_tag       ENABLE ROW LEVEL SECURITY;

-- FORCE ROW LEVEL SECURITY is intentionally NOT used in Gate 4-0.
-- A seed/admin RPC owner with BYPASSRLS is not yet designed or
-- tested, and FORCE RLS would lock out the table owner (often the
-- same role used by migration tooling and admin RPCs). Standard
-- ENABLE RLS above is sufficient for the end-user posture; if a
-- dedicated owner-with-BYPASSRLS pattern is introduced later,
-- FORCE RLS can be added by a follow-up migration.


-- ---------------------------------------------------------------------------
-- Read policies for `authenticated`
-- ---------------------------------------------------------------------------

CREATE POLICY areas_read_authenticated
  ON public.areas
  FOR SELECT
  TO authenticated
  USING (deleted_at IS NULL);

CREATE POLICY vocabulary_terms_read_authenticated
  ON public.vocabulary_terms
  FOR SELECT
  TO authenticated
  USING (deprecated_at IS NULL);

CREATE POLICY feature_tag_read_authenticated
  ON public.feature_tag
  FOR SELECT
  TO authenticated
  USING (deprecated_at IS NULL);

-- ---------------------------------------------------------------------------
-- NO policies for `anon`
-- ---------------------------------------------------------------------------
-- Anon has no policy on any of the three tables. With RLS enabled and
-- no permissive policy, every operation (SELECT included) is denied
-- for anon. Asserted by tests V-A1 / V-A2.

-- ---------------------------------------------------------------------------
-- NO write policies for `authenticated`
-- ---------------------------------------------------------------------------
-- INSERT/UPDATE/DELETE by the `authenticated` role is denied by
-- default because no permissive write policy is created. Writes
-- happen only via service-role admin RPCs that verify the actor via
-- the approved Gate 1 private platform-admin helper
-- (private._internal_is_platform_admin(_actor_user_id)). Asserted
-- by V-W2.


-- ---------------------------------------------------------------------------
-- GRANTS
-- ---------------------------------------------------------------------------
-- SELECT is required for the RLS read policies to be effective for
-- the authenticated role. INSERT/UPDATE/DELETE are intentionally NOT
-- granted to authenticated. anon receives nothing.

GRANT SELECT ON public.areas             TO authenticated;
GRANT SELECT ON public.vocabulary_terms  TO authenticated;
GRANT SELECT ON public.feature_tag       TO authenticated;

REVOKE ALL ON public.areas             FROM anon;
REVOKE ALL ON public.vocabulary_terms  FROM anon;
REVOKE ALL ON public.feature_tag       FROM anon;

-- Explicit defense-in-depth: Supabase's default privileges on the
-- `public` schema grant ALL table privileges (including TRUNCATE,
-- REFERENCES, TRIGGER, and PostgreSQL 17's MAINTAIN) to anon,
-- authenticated, and PUBLIC on newly created tables. TRUNCATE
-- bypasses RLS entirely; MAINTAIN exposes VACUUM/ANALYZE/CLUSTER/
-- REINDEX/LOCK TABLE which is a tenant-wide DoS surface. None of
-- these are client capabilities. Server flows go through
-- service_role, which is unaffected by these revokes.
--
-- Already-replayed environments must apply
-- docs/gate4-0-migrations/0037_gate4_0_revoke_client_table_write_privileges.sql
-- as a forward-only corrective; this block is the fresh-replay path.
REVOKE INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN
  ON TABLE public.vocabulary_terms, public.areas, public.feature_tag
  FROM anon, authenticated, PUBLIC;

-- service_role is the implicit writer; no explicit grant is needed
-- because it bypasses RLS and already has table privileges via the
-- Supabase default grant pattern. Admin write RPCs (drafted in the
-- seed PR, not in 4-0) run as SECURITY DEFINER and verify the actor
-- with private._internal_is_platform_admin(_actor_user_id).

COMMIT;

-- Post-apply invariants (asserted by 0036 tests):
--   V-A1  anon cannot SELECT from areas / vocabulary_terms / feature_tag
--   V-A2  anon cannot INSERT/UPDATE/DELETE any of the three
--   V-W1  authenticated SELECT returns only active rows
--   V-W2  authenticated cannot INSERT/UPDATE/DELETE any of the three
