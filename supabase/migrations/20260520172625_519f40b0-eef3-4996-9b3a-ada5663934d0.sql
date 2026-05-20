-- =============================================================================
-- 0009_gate1_corrective_spec_alignment.sql
-- Gate 1 v5.4 — corrective migration (aligns dev DB with v5.3-adjusted spec)
-- =============================================================================

-- 1) PRIVATE INTERNAL HELPERS
create or replace function private._internal_is_workspace_member(
  _workspace_id uuid, _user_id uuid
) returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.workspace_members
    where workspace_id = _workspace_id and user_id = _user_id
  );
$$;

create or replace function private._internal_has_workspace_role(
  _workspace_id uuid, _user_id uuid, _role public.workspace_role
) returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.workspace_members
    where workspace_id = _workspace_id and user_id = _user_id and role = _role
  );
$$;

create or replace function private._internal_has_min_workspace_role(
  _workspace_id uuid, _user_id uuid, _min public.workspace_role
) returns boolean language sql stable security definer set search_path = '' as $$
  with rank(role, weight) as (
    values
      ('viewer'::public.workspace_role, 1),
      ('agent'::public.workspace_role,  2),
      ('admin'::public.workspace_role,  3),
      ('owner'::public.workspace_role,  4)
  )
  select exists (
    select 1
    from public.workspace_members m
    join rank r_user on r_user.role = m.role
    join rank r_min  on r_min.role  = _min
    where m.workspace_id = _workspace_id
      and m.user_id      = _user_id
      and r_user.weight >= r_min.weight
  );
$$;

create or replace function private._internal_is_platform_admin(
  _user_id uuid
) returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.platform_admins where user_id = _user_id);
$$;

revoke all on function private._internal_is_workspace_member(uuid, uuid)                           from public, anon, authenticated;
revoke all on function private._internal_has_workspace_role(uuid, uuid, public.workspace_role)     from public, anon, authenticated;
revoke all on function private._internal_has_min_workspace_role(uuid, uuid, public.workspace_role) from public, anon, authenticated;
revoke all on function private._internal_is_platform_admin(uuid)                                   from public, anon, authenticated;

-- 2) PUBLIC current_user_* WRAPPERS
create or replace function public.current_user_is_workspace_member(
  _workspace_id uuid
) returns boolean language sql stable security definer set search_path = '' as $$
  select private._internal_is_workspace_member(_workspace_id, auth.uid());
$$;

create or replace function public.current_user_has_workspace_role(
  _workspace_id uuid, _role public.workspace_role
) returns boolean language sql stable security definer set search_path = '' as $$
  select private._internal_has_workspace_role(_workspace_id, auth.uid(), _role);
$$;

create or replace function public.current_user_has_min_workspace_role(
  _workspace_id uuid, _min public.workspace_role
) returns boolean language sql stable security definer set search_path = '' as $$
  select private._internal_has_min_workspace_role(_workspace_id, auth.uid(), _min);
$$;

create or replace function public.current_user_is_platform_admin()
returns boolean language sql stable security definer set search_path = '' as $$
  select private._internal_is_platform_admin(auth.uid());
$$;

revoke all on function public.current_user_is_workspace_member(uuid)                               from public, anon, authenticated;
revoke all on function public.current_user_has_workspace_role(uuid, public.workspace_role)         from public, anon, authenticated;
revoke all on function public.current_user_has_min_workspace_role(uuid, public.workspace_role)     from public, anon, authenticated;
revoke all on function public.current_user_is_platform_admin()                                     from public, anon, authenticated;

grant execute on function public.current_user_is_workspace_member(uuid)                            to authenticated;
grant execute on function public.current_user_has_workspace_role(uuid, public.workspace_role)      to authenticated;
grant execute on function public.current_user_has_min_workspace_role(uuid, public.workspace_role)  to authenticated;
grant execute on function public.current_user_is_platform_admin()                                  to authenticated;

-- 3) REWRITE RLS POLICIES TO current_user_* WRAPPERS
drop policy if exists workspaces_select_member_or_admin on public.workspaces;
create policy workspaces_select_member_or_admin on public.workspaces
  for select to authenticated
  using (public.current_user_is_workspace_member(id) or public.current_user_is_platform_admin());

drop policy if exists workspaces_update_admin on public.workspaces;
create policy workspaces_update_admin on public.workspaces
  for update to authenticated
  using      (public.current_user_has_min_workspace_role(id, 'admin'::public.workspace_role))
  with check (public.current_user_has_min_workspace_role(id, 'admin'::public.workspace_role));

drop policy if exists workspace_members_select_member_or_admin on public.workspace_members;
create policy workspace_members_select_member_or_admin on public.workspace_members
  for select to authenticated
  using (public.current_user_is_workspace_member(workspace_id) or public.current_user_is_platform_admin());

drop policy if exists profiles_select_self_or_admin on public.profiles;
create policy profiles_select_self_or_admin on public.profiles
  for select to authenticated
  using (id = auth.uid() or public.current_user_is_platform_admin());

drop policy if exists platform_admins_select_admin on public.platform_admins;
create policy platform_admins_select_admin on public.platform_admins
  for select to authenticated
  using (public.current_user_is_platform_admin());

drop policy if exists platform_admin_audit_select_admin on public.platform_admin_audit;
create policy platform_admin_audit_select_admin on public.platform_admin_audit
  for select to authenticated
  using (public.current_user_is_platform_admin());

-- 4) REVOKE + DROP LEGACY PUBLIC PARAMETERIZED HELPERS
revoke all on function public.is_workspace_member(uuid, uuid)                            from public, anon, authenticated;
revoke all on function public.has_workspace_role(uuid, uuid, public.workspace_role)      from public, anon, authenticated;
revoke all on function public.has_min_workspace_role(uuid, uuid, public.workspace_role)  from public, anon, authenticated;
revoke all on function public.is_platform_admin(uuid)                                    from public, anon, authenticated;

drop function if exists public.is_workspace_member(uuid, uuid);
drop function if exists public.has_workspace_role(uuid, uuid, public.workspace_role);
drop function if exists public.has_min_workspace_role(uuid, uuid, public.workspace_role);
drop function if exists public.is_platform_admin(uuid);

-- 5) REPLACE private.tg_on_auth_user_created() WITH STRICT APPROVED BODY
create or replace function private.tg_on_auth_user_created()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_slug         text;
  v_ws_id        uuid;
  v_attempts     int := 0;
  v_max_attempts int := 8;
  v_display_name text;
  v_ws_name      text;
  v_constraint   text;
begin
  -- 1) display_name (no email-local-part fallback)
  v_display_name := coalesce(
    nullif(trim(new.raw_user_meta_data ->> 'display_name'), ''),
    nullif(trim(new.raw_user_meta_data ->> 'name'), '')
  );
  if v_display_name is not null and char_length(v_display_name) > 100 then
    v_display_name := left(v_display_name, 100);
  end if;

  -- 2) profile (no ON CONFLICT — must succeed atomically)
  insert into public.profiles (id, display_name) values (new.id, v_display_name);

  -- 3) workspace name
  if v_display_name is not null then
    v_ws_name := v_display_name || ' Workspace';
  else
    v_ws_name := 'My Workspace';
  end if;

  -- 4) personal workspace with targeted slug-collision retry
  loop
    v_attempts := v_attempts + 1;
    v_slug := private.gen_workspace_slug();
    begin
      insert into public.workspaces (slug, name, owner_user_id, is_personal)
      values (v_slug, v_ws_name, new.id, true)
      returning id into v_ws_id;
      exit;
    exception
      when unique_violation then
        get stacked diagnostics v_constraint = constraint_name;
        if v_constraint = 'workspaces_slug_key' then
          if v_attempts >= v_max_attempts then
            raise exception 'unable to allocate unique workspace slug after % attempts', v_attempts;
          end if;
        else
          raise;
        end if;
    end;
  end loop;

  -- 5) owner membership (no ON CONFLICT — must succeed atomically)
  insert into public.workspace_members (workspace_id, user_id, role)
  values (v_ws_id, new.id, 'owner'::public.workspace_role);

  return new;
end;
$$;