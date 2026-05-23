-- Gate 4A — RLS policies & grants for customer_requests + join tables
-- REVIEW ONLY. Do NOT copy into supabase/migrations yet.
--
-- Rules:
--   - Owner can SELECT own `private` Talep.
--   - Workspace members can SELECT `workspace`-visible Talep (read-only).
--   - No platform-admin escape hatch in customer_requests RLS.
--   - No client INSERT/UPDATE/DELETE on any 4A table; mutations via
--     service-role RPCs only (RPC defs in 0046_rpc_contracts.md).
--   - Join-table RLS MIRRORS the parent visibility predicate explicitly
--     (Option B from planning §6.2) — no SECURITY DEFINER existence helper.
--   - Linked-customer trash does NOT affect core RLS; default-list helper
--     (separate, server-side) filters trashed-customer rows from default
--     lists. Core RLS keeps owner access intact.
--
-- Grants posture (do NOT rely on Supabase defaults):
--   - SELECT explicitly GRANTed to `authenticated` on all 10 tables.
--     RLS still filters which rows are visible.
--   - Full defensive REVOKE of INSERT, UPDATE, DELETE, TRUNCATE,
--     REFERENCES, TRIGGER, MAINTAIN from `anon`, `authenticated`,
--     and `PUBLIC` on all 10 tables. TRUNCATE bypasses RLS; PG17
--     MAINTAIN (VACUUM/ANALYZE/CLUSTER/REINDEX/LOCK TABLE) is a
--     tenant-wide DoS surface and is not a client capability.
--   - SELECT explicitly REVOKEd from `anon` on all 10 tables.
--     anon must see nothing and write nothing.
--   - service_role retains default ALL grants (server RPCs in 0052+).
--
-- For already-replayed environments, the corrective migration
-- 0051_gate4a_revoke_client_table_write_privileges.sql applies the
-- same defensive revoke without re-running this whole file.

BEGIN;

-------------------------------------------------------------------------------
-- customer_requests
-------------------------------------------------------------------------------
CREATE POLICY customer_requests_select_owner_private
  ON public.customer_requests
  FOR SELECT TO authenticated
  USING (
    deleted_at IS NULL
    AND visibility = 'private'
    AND owner_user_id = auth.uid()
    AND public.current_user_is_workspace_member(workspace_id)
  );

CREATE POLICY customer_requests_select_workspace_visible
  ON public.customer_requests
  FOR SELECT TO authenticated
  USING (
    deleted_at IS NULL
    AND visibility = 'workspace'
    AND public.current_user_is_workspace_member(workspace_id)
  );

GRANT  SELECT                         ON public.customer_requests TO authenticated;
REVOKE INSERT, UPDATE, DELETE         ON public.customer_requests FROM PUBLIC, authenticated;
REVOKE SELECT, INSERT, UPDATE, DELETE ON public.customer_requests FROM anon;

-------------------------------------------------------------------------------
-- Join tables — mirrored parent visibility predicate
-- (Option B from planning §6.2)
-------------------------------------------------------------------------------
-- Reusable predicate (textual template, repeated explicitly per table):
--   EXISTS (
--     SELECT 1 FROM public.customer_requests r
--     WHERE r.id = <child>.request_id
--       AND r.deleted_at IS NULL
--       AND (
--         (r.visibility = 'private'
--            AND r.owner_user_id = auth.uid()
--            AND public.current_user_is_workspace_member(r.workspace_id))
--         OR
--         (r.visibility = 'workspace'
--            AND public.current_user_is_workspace_member(r.workspace_id))
--       )
--   )

CREATE POLICY crap_select_mirror
  ON public.customer_request_areas_preferred
  FOR SELECT TO authenticated
  USING (EXISTS (
    SELECT 1 FROM public.customer_requests r
    WHERE r.id = customer_request_areas_preferred.request_id
      AND r.deleted_at IS NULL
      AND ((r.visibility = 'private'  AND r.owner_user_id = auth.uid() AND public.current_user_is_workspace_member(r.workspace_id))
        OR (r.visibility = 'workspace' AND public.current_user_is_workspace_member(r.workspace_id)))
  ));
GRANT  SELECT                         ON public.customer_request_areas_preferred TO authenticated;
REVOKE INSERT, UPDATE, DELETE         ON public.customer_request_areas_preferred FROM PUBLIC, authenticated;
REVOKE SELECT, INSERT, UPDATE, DELETE ON public.customer_request_areas_preferred FROM anon;

CREATE POLICY crae_select_mirror
  ON public.customer_request_areas_excluded
  FOR SELECT TO authenticated
  USING (EXISTS (
    SELECT 1 FROM public.customer_requests r
    WHERE r.id = customer_request_areas_excluded.request_id
      AND r.deleted_at IS NULL
      AND ((r.visibility = 'private'  AND r.owner_user_id = auth.uid() AND public.current_user_is_workspace_member(r.workspace_id))
        OR (r.visibility = 'workspace' AND public.current_user_is_workspace_member(r.workspace_id)))
  ));
GRANT  SELECT                         ON public.customer_request_areas_excluded TO authenticated;
REVOKE INSERT, UPDATE, DELETE         ON public.customer_request_areas_excluded FROM PUBLIC, authenticated;
REVOKE SELECT, INSERT, UPDATE, DELETE ON public.customer_request_areas_excluded FROM anon;

CREATE POLICY crpt_select_mirror
  ON public.customer_request_property_types
  FOR SELECT TO authenticated
  USING (EXISTS (
    SELECT 1 FROM public.customer_requests r
    WHERE r.id = customer_request_property_types.request_id
      AND r.deleted_at IS NULL
      AND ((r.visibility = 'private'  AND r.owner_user_id = auth.uid() AND public.current_user_is_workspace_member(r.workspace_id))
        OR (r.visibility = 'workspace' AND public.current_user_is_workspace_member(r.workspace_id)))
  ));
GRANT  SELECT                         ON public.customer_request_property_types TO authenticated;
REVOKE INSERT, UPDATE, DELETE         ON public.customer_request_property_types FROM PUBLIC, authenticated;
REVOKE SELECT, INSERT, UPDATE, DELETE ON public.customer_request_property_types FROM anon;

CREATE POLICY crrc_select_mirror
  ON public.customer_request_room_counts
  FOR SELECT TO authenticated
  USING (EXISTS (
    SELECT 1 FROM public.customer_requests r
    WHERE r.id = customer_request_room_counts.request_id
      AND r.deleted_at IS NULL
      AND ((r.visibility = 'private'  AND r.owner_user_id = auth.uid() AND public.current_user_is_workspace_member(r.workspace_id))
        OR (r.visibility = 'workspace' AND public.current_user_is_workspace_member(r.workspace_id)))
  ));
GRANT  SELECT                         ON public.customer_request_room_counts TO authenticated;
REVOKE INSERT, UPDATE, DELETE         ON public.customer_request_room_counts FROM PUBLIC, authenticated;
REVOKE SELECT, INSERT, UPDATE, DELETE ON public.customer_request_room_counts FROM anon;

CREATE POLICY crpu_select_mirror
  ON public.customer_request_purposes
  FOR SELECT TO authenticated
  USING (EXISTS (
    SELECT 1 FROM public.customer_requests r
    WHERE r.id = customer_request_purposes.request_id
      AND r.deleted_at IS NULL
      AND ((r.visibility = 'private'  AND r.owner_user_id = auth.uid() AND public.current_user_is_workspace_member(r.workspace_id))
        OR (r.visibility = 'workspace' AND public.current_user_is_workspace_member(r.workspace_id)))
  ));
GRANT  SELECT                         ON public.customer_request_purposes TO authenticated;
REVOKE INSERT, UPDATE, DELETE         ON public.customer_request_purposes FROM PUBLIC, authenticated;
REVOKE SELECT, INSERT, UPDATE, DELETE ON public.customer_request_purposes FROM anon;

CREATE POLICY crba_select_mirror
  ON public.customer_request_building_age_prefs
  FOR SELECT TO authenticated
  USING (EXISTS (
    SELECT 1 FROM public.customer_requests r
    WHERE r.id = customer_request_building_age_prefs.request_id
      AND r.deleted_at IS NULL
      AND ((r.visibility = 'private'  AND r.owner_user_id = auth.uid() AND public.current_user_is_workspace_member(r.workspace_id))
        OR (r.visibility = 'workspace' AND public.current_user_is_workspace_member(r.workspace_id)))
  ));
GRANT  SELECT                         ON public.customer_request_building_age_prefs TO authenticated;
REVOKE INSERT, UPDATE, DELETE         ON public.customer_request_building_age_prefs FROM PUBLIC, authenticated;
REVOKE SELECT, INSERT, UPDATE, DELETE ON public.customer_request_building_age_prefs FROM anon;

CREATE POLICY crfl_select_mirror
  ON public.customer_request_floor_prefs
  FOR SELECT TO authenticated
  USING (EXISTS (
    SELECT 1 FROM public.customer_requests r
    WHERE r.id = customer_request_floor_prefs.request_id
      AND r.deleted_at IS NULL
      AND ((r.visibility = 'private'  AND r.owner_user_id = auth.uid() AND public.current_user_is_workspace_member(r.workspace_id))
        OR (r.visibility = 'workspace' AND public.current_user_is_workspace_member(r.workspace_id)))
  ));
GRANT  SELECT                         ON public.customer_request_floor_prefs TO authenticated;
REVOKE INSERT, UPDATE, DELETE         ON public.customer_request_floor_prefs FROM PUBLIC, authenticated;
REVOKE SELECT, INSERT, UPDATE, DELETE ON public.customer_request_floor_prefs FROM anon;

CREATE POLICY crfr_select_mirror
  ON public.customer_request_features_required
  FOR SELECT TO authenticated
  USING (EXISTS (
    SELECT 1 FROM public.customer_requests r
    WHERE r.id = customer_request_features_required.request_id
      AND r.deleted_at IS NULL
      AND ((r.visibility = 'private'  AND r.owner_user_id = auth.uid() AND public.current_user_is_workspace_member(r.workspace_id))
        OR (r.visibility = 'workspace' AND public.current_user_is_workspace_member(r.workspace_id)))
  ));
GRANT  SELECT                         ON public.customer_request_features_required TO authenticated;
REVOKE INSERT, UPDATE, DELETE         ON public.customer_request_features_required FROM PUBLIC, authenticated;
REVOKE SELECT, INSERT, UPDATE, DELETE ON public.customer_request_features_required FROM anon;

CREATE POLICY crfe_select_mirror
  ON public.customer_request_features_excluded
  FOR SELECT TO authenticated
  USING (EXISTS (
    SELECT 1 FROM public.customer_requests r
    WHERE r.id = customer_request_features_excluded.request_id
      AND r.deleted_at IS NULL
      AND ((r.visibility = 'private'  AND r.owner_user_id = auth.uid() AND public.current_user_is_workspace_member(r.workspace_id))
        OR (r.visibility = 'workspace' AND public.current_user_is_workspace_member(r.workspace_id)))
  ));
GRANT  SELECT                         ON public.customer_request_features_excluded TO authenticated;
REVOKE INSERT, UPDATE, DELETE         ON public.customer_request_features_excluded FROM PUBLIC, authenticated;
REVOKE SELECT, INSERT, UPDATE, DELETE ON public.customer_request_features_excluded FROM anon;

COMMIT;
