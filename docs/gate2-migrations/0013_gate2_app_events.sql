-- 0013_gate2_app_events.sql  (REVIEW-ONLY, NOT APPLIED)
--
-- Append-only audit log. Durable UUIDs, NO foreign keys to workspaces or
-- auth.users (see .lovable/plan.md §7a). UPDATE/DELETE blocked for everyone
-- (service-role bypasses RLS but the trigger still fires).

create table if not exists public.app_events (
  id            bigserial primary key,
  occurred_at   timestamptz not null default now(),
  workspace_id  uuid null,
  actor_user_id uuid null,
  event_type    text not null
                 check (event_type in (
                   'storage.upload_init',
                   'storage.signed_url_issued',
                   'storage.upload_validated',
                   'storage.delete',
                   'storage.cleanup_temp'
                 )),
  subject_type  text null,
  subject_id    text null,
  ip_hash       text null,
  user_agent    text null,
  metadata      jsonb not null default '{}'::jsonb
);

create index if not exists app_events_ws_occurred_idx
  on public.app_events (workspace_id, occurred_at desc);

create index if not exists app_events_type_occurred_idx
  on public.app_events (event_type, occurred_at desc);

alter table public.app_events enable row level security;

-- SELECT policy: workspace members see their workspace rows; platform admin
-- sees everything (including global / workspace_id IS NULL rows). Normal
-- users see ZERO global rows.
drop policy if exists app_events_select on public.app_events;
create policy app_events_select
  on public.app_events
  for select
  to authenticated
  using (
    ( workspace_id is not null
      and public.current_user_is_workspace_member(workspace_id) )
    or public.current_user_is_platform_admin()
  );

-- No client INSERT policy: inserts only via service-role (recordEvent).
-- No UPDATE / DELETE policy.

-- Append-only enforcement: trigger fires even for service-role.
create or replace function private._internal_app_events_append_only()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  raise exception 'app_events is append-only';
end;
$$;

revoke all on function private._internal_app_events_append_only()
  from public, anon, authenticated;

drop trigger if exists app_events_no_update on public.app_events;
create trigger app_events_no_update
  before update on public.app_events
  for each row execute function private._internal_app_events_append_only();

drop trigger if exists app_events_no_delete on public.app_events;
create trigger app_events_no_delete
  before delete on public.app_events
  for each row execute function private._internal_app_events_append_only();
