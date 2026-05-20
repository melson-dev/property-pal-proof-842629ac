-- Gate 1 / 0006_triggers.sql
-- v5.3-adjusted (review-only)

-- updated_at maintenance
drop trigger if exists profiles_set_updated_at on public.profiles;
create trigger profiles_set_updated_at
  before update on public.profiles
  for each row execute function private.tg_set_updated_at();

drop trigger if exists workspaces_set_updated_at on public.workspaces;
create trigger workspaces_set_updated_at
  before update on public.workspaces
  for each row execute function private.tg_set_updated_at();

-- profile immutability
drop trigger if exists profiles_block_immutable on public.profiles;
create trigger profiles_block_immutable
  before update on public.profiles
  for each row execute function private.tg_profiles_immutable();

-- workspace immutability
drop trigger if exists workspaces_block_immutable on public.workspaces;
create trigger workspaces_block_immutable
  before update on public.workspaces
  for each row execute function private.tg_workspaces_immutable();

-- workspace_members immutability + owner protection
drop trigger if exists workspace_members_block_immutable on public.workspace_members;
create trigger workspace_members_block_immutable
  before update on public.workspace_members
  for each row execute function private.tg_workspace_members_immutable();

drop trigger if exists workspace_members_protect_owner on public.workspace_members;
create trigger workspace_members_protect_owner
  before update or delete on public.workspace_members
  for each row execute function private.tg_workspace_members_protect_owner();

-- platform_admin_audit: append-only
drop trigger if exists platform_admin_audit_no_update on public.platform_admin_audit;
create trigger platform_admin_audit_no_update
  before update or delete on public.platform_admin_audit
  for each row execute function private.tg_platform_admin_audit_append_only();

-- Signup handler on auth.users (AFTER INSERT). The ONLY trigger attached
-- to an auth-schema table in Gate 1.
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function private.tg_on_auth_user_created();
