-- Gate 1 / 0005_functions_public.sql
-- v5.3-adjusted (review-only)
--
-- Thin SECURITY DEFINER readers used by RLS policies. They run as the
-- function owner (migration role), which is NOT subject to RLS on the
-- Gate 1 tables, so policy -> helper -> table chains terminate.
--
-- Explicit role ranking via a CASE map (not enum ordering) for stability.

create or replace function public.is_workspace_member(_workspace_id uuid, _user_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.workspace_members
    where workspace_id = _workspace_id and user_id = _user_id
  );
$$;

create or replace function public.has_workspace_role(
  _workspace_id uuid, _user_id uuid, _role public.workspace_role
) returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.workspace_members
    where workspace_id = _workspace_id and user_id = _user_id and role = _role
  );
$$;

create or replace function public.has_min_workspace_role(
  _workspace_id uuid, _user_id uuid, _min public.workspace_role
) returns boolean
language sql
stable
security definer
set search_path = ''
as $$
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

create or replace function public.is_platform_admin(_user_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.platform_admins where user_id = _user_id
  );
$$;

create or replace function public.current_user_is_platform_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select public.is_platform_admin(auth.uid());
$$;

-- Lock down then grant only what's needed.
revoke all on function public.is_workspace_member(uuid, uuid)                      from public;
revoke all on function public.has_workspace_role(uuid, uuid, public.workspace_role) from public;
revoke all on function public.has_min_workspace_role(uuid, uuid, public.workspace_role) from public;
revoke all on function public.is_platform_admin(uuid)                              from public;
revoke all on function public.current_user_is_platform_admin()                     from public;

grant execute on function public.is_workspace_member(uuid, uuid)                      to authenticated;
grant execute on function public.has_workspace_role(uuid, uuid, public.workspace_role) to authenticated;
grant execute on function public.has_min_workspace_role(uuid, uuid, public.workspace_role) to authenticated;
grant execute on function public.is_platform_admin(uuid)                              to authenticated;
grant execute on function public.current_user_is_platform_admin()                     to authenticated;
