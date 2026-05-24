-- Gate 4B — RLS policies + grants for public.properties
-- REVIEW ONLY. Do NOT copy into supabase/migrations yet.
--
-- Rules:
--   - Owner can SELECT own `private` properties.
--   - Workspace members can SELECT `workspace`-visible properties (UI does
--     not surface workspace visibility in v1; the predicate stays for
--     future-proofing).
--   - No platform-admin escape hatch.
--   - No client INSERT/UPDATE/DELETE on public.properties; mutations are
--     service-role-only via 0077 RPC pack.
--
-- Grants posture (do NOT rely on Supabase defaults):
--   - SELECT explicitly GRANTed to `authenticated`. RLS filters which
--     rows are visible.
--   - Full defensive REVOKE of INSERT, UPDATE, DELETE, TRUNCATE,
--     REFERENCES, TRIGGER, MAINTAIN from `anon`, `authenticated`,
--     and `PUBLIC`.
--   - SELECT explicitly REVOKEd from `anon`.
--   - service_role retains default ALL grants (server RPCs in 0077).
--
-- Pre-flight: require the canonical workspace-membership helper. The
-- RLS predicate references public.current_user_is_workspace_member(uuid)
-- by name; if the helper is absent or signature-drifted, this migration
-- MUST abort rather than silently fall back to auth.uid().

BEGIN;

DO $gate4b_rls_pre$
BEGIN
  IF to_regprocedure('public.current_user_is_workspace_member(uuid)') IS NULL THEN
    RAISE EXCEPTION 'gate4b.helper_missing: public.current_user_is_workspace_member(uuid) is required for properties RLS';
  END IF;
END;
$gate4b_rls_pre$;

-- Read-only policies (split mirrors Gate 4A customer_requests for clarity).
CREATE POLICY properties_select_owner_private
  ON public.properties
  FOR SELECT TO authenticated
  USING (
    deleted_at IS NULL
    AND visibility = 'private'
    AND owner_user_id = auth.uid()
    AND public.current_user_is_workspace_member(workspace_id)
  );

CREATE POLICY properties_select_workspace_visible
  ON public.properties
  FOR SELECT TO authenticated
  USING (
    deleted_at IS NULL
    AND visibility = 'workspace'
    AND public.current_user_is_workspace_member(workspace_id)
  );

-- Grants.
GRANT  SELECT ON public.properties TO authenticated;

REVOKE INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN
  ON public.properties FROM anon, authenticated, PUBLIC;

REVOKE SELECT ON public.properties FROM anon;

COMMIT;

-- End of Gate 4B RLS + grants (review-only). No DML grants exist for
-- any client role on public.properties.
