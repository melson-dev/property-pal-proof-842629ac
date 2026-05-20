-- Gate 1 / 0007_rls_policies.sql
-- v5.3-adjusted (review-only)
--
-- RLS is already enabled and tables already REVOKEd in 0003. This file
-- attaches policies only. Minimal GRANTs land in 0008.

------------------------------------------------------------------
-- profiles
------------------------------------------------------------------
drop policy if exists profiles_select_self_or_admin on public.profiles;
create policy profiles_select_self_or_admin
  on public.profiles
  for select
  to authenticated
  using (id = auth.uid() or public.current_user_is_platform_admin());

drop policy if exists profiles_update_self on public.profiles;
create policy profiles_update_self
  on public.profiles
  for update
  to authenticated
  using (id = auth.uid())
  with check (id = auth.uid());

-- No INSERT / DELETE policies => denied for authenticated.
-- Inserts happen only via the signup trigger (SECURITY DEFINER, bypasses RLS).
-- Deletes happen only via CASCADE from auth.users.

------------------------------------------------------------------
-- workspaces
------------------------------------------------------------------
drop policy if exists workspaces_select_member_or_admin on public.workspaces;
create policy workspaces_select_member_or_admin
  on public.workspaces
  for select
  to authenticated
  using (
    public.is_workspace_member(id, auth.uid())
    or public.current_user_is_platform_admin()
  );

-- UPDATE restricted to workspace admins/owners. Platform admin is
-- INTENTIONALLY EXCLUDED here — platform admins can read but not silently
-- mutate tenant workspaces. Immutable fields are blocked by trigger.
drop policy if exists workspaces_update_admin on public.workspaces;
create policy workspaces_update_admin
  on public.workspaces
  for update
  to authenticated
  using (public.has_min_workspace_role(id, auth.uid(), 'admin'))
  with check (public.has_min_workspace_role(id, auth.uid(), 'admin'));

-- No INSERT / DELETE policies in Gate 1.

------------------------------------------------------------------
-- workspace_members
------------------------------------------------------------------
drop policy if exists workspace_members_select_member_or_admin on public.workspace_members;
create policy workspace_members_select_member_or_admin
  on public.workspace_members
  for select
  to authenticated
  using (
    public.is_workspace_member(workspace_id, auth.uid())
    or public.current_user_is_platform_admin()
  );

-- No INSERT/UPDATE/DELETE policies in Gate 1.

------------------------------------------------------------------
-- platform_admins
------------------------------------------------------------------
drop policy if exists platform_admins_select_admin on public.platform_admins;
create policy platform_admins_select_admin
  on public.platform_admins
  for select
  to authenticated
  using (public.current_user_is_platform_admin());

-- No write policies. Bootstrap row inserted by reviewed seed SQL run as
-- the migration owner (bypasses RLS). Future grant/revoke RPCs will be
-- SECURITY DEFINER and run as the function owner.

------------------------------------------------------------------
-- platform_admin_audit
------------------------------------------------------------------
drop policy if exists platform_admin_audit_select_admin on public.platform_admin_audit;
create policy platform_admin_audit_select_admin
  on public.platform_admin_audit
  for select
  to authenticated
  using (public.current_user_is_platform_admin());

-- No write policies. Append-only at the trigger level.
