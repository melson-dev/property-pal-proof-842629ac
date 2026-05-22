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

REVOKE INSERT, UPDATE, DELETE ON public.customer_requests FROM PUBLIC, anon, authenticated;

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
REVOKE INSERT, UPDATE, DELETE ON public.customer_request_areas_preferred FROM PUBLIC, anon, authenticated;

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
REVOKE INSERT, UPDATE, DELETE ON public.customer_request_areas_excluded FROM PUBLIC, anon, authenticated;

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
REVOKE INSERT, UPDATE, DELETE ON public.customer_request_property_types FROM PUBLIC, anon, authenticated;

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
REVOKE INSERT, UPDATE, DELETE ON public.customer_request_room_counts FROM PUBLIC, anon, authenticated;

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
REVOKE INSERT, UPDATE, DELETE ON public.customer_request_purposes FROM PUBLIC, anon, authenticated;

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
REVOKE INSERT, UPDATE, DELETE ON public.customer_request_building_age_prefs FROM PUBLIC, anon, authenticated;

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
REVOKE INSERT, UPDATE, DELETE ON public.customer_request_floor_prefs FROM PUBLIC, anon, authenticated;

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
REVOKE INSERT, UPDATE, DELETE ON public.customer_request_features_required FROM PUBLIC, anon, authenticated;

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
REVOKE INSERT, UPDATE, DELETE ON public.customer_request_features_excluded FROM PUBLIC, anon, authenticated;

COMMIT;
