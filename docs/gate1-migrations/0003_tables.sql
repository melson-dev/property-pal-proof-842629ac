-- Gate 1 / 0003_tables.sql
-- v5.3-adjusted (review-only)
--
-- Creates Gate 1 tables, then IMMEDIATELY enables RLS and revokes the
-- baseline grants. No table is ever readable/writable by anon/authenticated
-- between creation and policy attachment. Specific GRANTs land in 0008.

------------------------------------------------------------------
-- profiles
------------------------------------------------------------------
create table if not exists public.profiles (
  id           uuid primary key references auth.users(id) on delete cascade,
  display_name text null,
  locale       text not null default 'tr',
  timezone     text not null default 'Europe/Istanbul',
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  constraint profiles_locale_check
    check (locale in ('tr','en')),
  constraint profiles_display_name_check
    check (display_name is null
           or (char_length(display_name) between 1 and 120))
);

------------------------------------------------------------------
-- workspaces
------------------------------------------------------------------
create table if not exists public.workspaces (
  id             uuid primary key default extensions.gen_random_uuid(),
  slug           text not null unique,
  name           text not null,
  owner_user_id  uuid not null references auth.users(id) on delete restrict,
  is_personal    boolean not null default false,
  currency       text not null default 'TRY',
  locale         text not null default 'tr',
  timezone       text not null default 'Europe/Istanbul',
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  constraint workspaces_slug_check
    check (slug ~ '^ws_[a-f0-9]{12}$'),
  constraint workspaces_name_check
    check (char_length(name) between 1 and 120),
  constraint workspaces_currency_check
    check (currency in ('TRY','USD','EUR')),
  constraint workspaces_locale_check
    check (locale in ('tr','en'))
);

create unique index if not exists workspaces_one_personal_per_owner
  on public.workspaces (owner_user_id)
  where is_personal;

------------------------------------------------------------------
-- workspace_members
------------------------------------------------------------------
create table if not exists public.workspace_members (
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  user_id      uuid not null references auth.users(id) on delete cascade,
  role         public.workspace_role not null,
  created_at   timestamptz not null default now(),
  primary key (workspace_id, user_id)
);

create index if not exists workspace_members_user_idx
  on public.workspace_members (user_id);
create index if not exists workspace_members_ws_role_idx
  on public.workspace_members (workspace_id, role);

------------------------------------------------------------------
-- platform_admins
------------------------------------------------------------------
create table if not exists public.platform_admins (
  user_id    uuid primary key references auth.users(id) on delete cascade,
  granted_at timestamptz not null default now(),
  granted_by uuid null references auth.users(id) on delete set null,
  reason     text not null,
  constraint platform_admins_reason_check check (char_length(reason) >= 3)
);

------------------------------------------------------------------
-- platform_admin_audit  (append-only, NO FKs on actor/target)
------------------------------------------------------------------
-- target_user_id / actor_user_id are raw UUIDs WITHOUT FKs so that
-- ON DELETE SET NULL cannot mutate audit rows (which would conflict
-- with the append-only trigger). The audit row is preserved verbatim.
create table if not exists public.platform_admin_audit (
  id             bigserial primary key,
  action         public.platform_admin_audit_action not null,
  target_user_id uuid null,
  actor_user_id  uuid null,
  reason         text not null,
  created_at     timestamptz not null default now()
);

create index if not exists platform_admin_audit_target_idx
  on public.platform_admin_audit (target_user_id, created_at desc);

------------------------------------------------------------------
-- Immediate lockdown: RLS on + baseline REVOKE on all Gate 1 tables.
------------------------------------------------------------------
alter table public.profiles              enable row level security;
alter table public.workspaces            enable row level security;
alter table public.workspace_members     enable row level security;
alter table public.platform_admins       enable row level security;
alter table public.platform_admin_audit  enable row level security;

revoke all on public.profiles              from public, anon, authenticated;
revoke all on public.workspaces            from public, anon, authenticated;
revoke all on public.workspace_members     from public, anon, authenticated;
revoke all on public.platform_admins       from public, anon, authenticated;
revoke all on public.platform_admin_audit  from public, anon, authenticated;

revoke all on sequence public.platform_admin_audit_id_seq
  from public, anon, authenticated;
