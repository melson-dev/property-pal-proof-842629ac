-- Gate 1 / 0004_functions_private.sql
-- v5.3-adjusted (review-only)
--
-- Internal helpers + trigger bodies. All live in `private` and are never
-- granted to anon/authenticated. Public-facing wrappers live in 0005.
--
-- SECURITY DEFINER + `SET search_path = ''` is intentional: callers must
-- fully-qualify all relations. Function owner is the migration role
-- (NOT subject to RLS on the Gate 1 tables — we do NOT use FORCE ROW
-- LEVEL SECURITY), so helpers can read freely without re-triggering
-- policy evaluation. This is what prevents helper -> policy -> helper
-- recursion (verified by test 34).

------------------------------------------------------------------
-- updated_at maintenance
------------------------------------------------------------------
create or replace function private.tg_set_updated_at()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  new.updated_at := now();
  return new;
end;
$$;

------------------------------------------------------------------
-- workspaces: block changes to immutable columns
------------------------------------------------------------------
create or replace function private.tg_workspaces_immutable()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.id            is distinct from old.id            then raise exception 'workspaces.id is immutable'; end if;
  if new.slug          is distinct from old.slug          then raise exception 'workspaces.slug is immutable'; end if;
  if new.owner_user_id is distinct from old.owner_user_id then raise exception 'workspaces.owner_user_id is immutable'; end if;
  if new.is_personal   is distinct from old.is_personal   then raise exception 'workspaces.is_personal is immutable'; end if;
  if new.created_at    is distinct from old.created_at    then raise exception 'workspaces.created_at is immutable'; end if;
  return new;
end;
$$;

------------------------------------------------------------------
-- profiles: block changes to immutable columns (id, created_at)
------------------------------------------------------------------
create or replace function private.tg_profiles_immutable()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.id         is distinct from old.id         then raise exception 'profiles.id is immutable'; end if;
  if new.created_at is distinct from old.created_at then raise exception 'profiles.created_at is immutable'; end if;
  return new;
end;
$$;

------------------------------------------------------------------
-- workspace_members: block immutable cols + last-owner invariant
------------------------------------------------------------------
create or replace function private.tg_workspace_members_immutable()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.workspace_id is distinct from old.workspace_id then
    raise exception 'workspace_members.workspace_id is immutable';
  end if;
  if new.user_id is distinct from old.user_id then
    raise exception 'workspace_members.user_id is immutable';
  end if;
  return new;
end;
$$;

create or replace function private.tg_workspace_members_protect_owner()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_is_personal boolean;
  v_owner_count integer;
  v_old_role    public.workspace_role := old.role;
  v_new_role    public.workspace_role := case when tg_op = 'UPDATE' then new.role else null end;
  v_ws_id       uuid := old.workspace_id;
  v_user_id     uuid := old.user_id;
begin
  -- Lock the workspace row so concurrent role changes serialize.
  select is_personal
    into v_is_personal
    from public.workspaces
    where id = v_ws_id
    for update;

  -- Personal workspace: owner membership is fully immutable.
  if v_is_personal and v_old_role = 'owner' then
    if tg_op = 'DELETE' then
      raise exception 'cannot remove owner of a personal workspace';
    elsif tg_op = 'UPDATE' and v_new_role is distinct from 'owner' then
      raise exception 'cannot change role of personal workspace owner';
    end if;
  end if;

  -- Last-owner invariant for any workspace.
  if v_old_role = 'owner' and (
       tg_op = 'DELETE'
       or (tg_op = 'UPDATE' and v_new_role is distinct from 'owner')
     ) then
    select count(*) into v_owner_count
      from public.workspace_members
      where workspace_id = v_ws_id
        and role = 'owner'
        and not (workspace_id = v_ws_id and user_id = v_user_id);
    if v_owner_count = 0 then
      raise exception 'cannot remove or demote the last owner of workspace %', v_ws_id;
    end if;
  end if;

  if tg_op = 'DELETE' then return old; else return new; end if;
end;
$$;

------------------------------------------------------------------
-- platform_admin_audit: append-only
------------------------------------------------------------------
create or replace function private.tg_platform_admin_audit_append_only()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  raise exception 'platform_admin_audit is append-only';
end;
$$;

------------------------------------------------------------------
-- Slug generation helper (12 lowercase hex chars)
------------------------------------------------------------------
create or replace function private.gen_workspace_slug()
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_bytes bytea;
begin
  v_bytes := extensions.gen_random_bytes(6);
  return 'ws_' || encode(v_bytes, 'hex');
end;
$$;

------------------------------------------------------------------
-- Signup handler: profile + personal workspace + owner membership.
-- Idempotent. Retries ONLY on workspaces_slug_key collisions; any other
-- unique_violation (e.g. workspaces_one_personal_per_owner) is re-raised.
------------------------------------------------------------------
create or replace function private.tg_on_auth_user_created()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_slug         text;
  v_ws_id        uuid;
  v_attempts     int := 0;
  v_max_attempts int := 5;
  v_display_name text;
  v_constraint   text;
begin
  -- 1) profile
  v_display_name := coalesce(
    new.raw_user_meta_data ->> 'display_name',
    new.raw_user_meta_data ->> 'name',
    split_part(new.email, '@', 1)
  );
  if v_display_name is not null and char_length(v_display_name) > 120 then
    v_display_name := left(v_display_name, 120);
  end if;

  insert into public.profiles (id, display_name)
  values (new.id, v_display_name)
  on conflict (id) do nothing;

  -- 2) personal workspace (one per user; enforced by partial unique idx)
  if not exists (
    select 1 from public.workspaces
    where owner_user_id = new.id and is_personal
  ) then
    loop
      v_attempts := v_attempts + 1;
      v_slug := private.gen_workspace_slug();
      begin
        insert into public.workspaces (slug, name, owner_user_id, is_personal)
        values (v_slug, 'Personal', new.id, true)
        returning id into v_ws_id;
        exit;
      exception
        when unique_violation then
          get stacked diagnostics v_constraint = constraint_name;
          if v_constraint = 'workspaces_slug_key' then
            if v_attempts >= v_max_attempts then
              raise exception 'unable to allocate unique workspace slug after % attempts', v_attempts;
            end if;
            -- retry with a new slug
          else
            -- e.g. workspaces_one_personal_per_owner — re-raise immediately
            raise;
          end if;
      end;
    end loop;

    -- 3) owner membership
    insert into public.workspace_members (workspace_id, user_id, role)
    values (v_ws_id, new.id, 'owner')
    on conflict (workspace_id, user_id) do nothing;
  end if;

  return new;
end;
$$;
