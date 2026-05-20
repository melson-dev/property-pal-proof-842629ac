-- Gate 1 / 0007_rls_policies.sql (v5.3-adjusted)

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

drop policy if exists workspaces_select_member_or_admin on public.workspaces;
create policy workspaces_select_member_or_admin
  on public.workspaces
  for select
  to authenticated
  using (
    public.is_workspace_member(id, auth.uid())
    or public.current_user_is_platform_admin()
  );

drop policy if exists workspaces_update_admin on public.workspaces;
create policy workspaces_update_admin
  on public.workspaces
  for update
  to authenticated
  using (public.has_min_workspace_role(id, auth.uid(), 'admin'))
  with check (public.has_min_workspace_role(id, auth.uid(), 'admin'));

drop policy if exists workspace_members_select_member_or_admin on public.workspace_members;
create policy workspace_members_select_member_or_admin
  on public.workspace_members
  for select
  to authenticated
  using (
    public.is_workspace_member(workspace_id, auth.uid())
    or public.current_user_is_platform_admin()
  );

drop policy if exists platform_admins_select_admin on public.platform_admins;
create policy platform_admins_select_admin
  on public.platform_admins
  for select
  to authenticated
  using (public.current_user_is_platform_admin());

drop policy if exists platform_admin_audit_select_admin on public.platform_admin_audit;
create policy platform_admin_audit_select_admin
  on public.platform_admin_audit
  for select
  to authenticated
  using (public.current_user_is_platform_admin());