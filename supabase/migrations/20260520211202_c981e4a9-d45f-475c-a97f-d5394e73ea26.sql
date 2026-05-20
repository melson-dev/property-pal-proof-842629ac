-- =====================================================================
-- 0010_gate2_storage_buckets.sql
-- =====================================================================

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'property-photos', 'property-photos', false, 15 * 1024 * 1024,
  array['image/jpeg','image/png','image/webp','image/heic','image/heif']
)
on conflict (id) do update
  set public = excluded.public,
      file_size_limit = excluded.file_size_limit,
      allowed_mime_types = excluded.allowed_mime_types;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'generated-documents', 'generated-documents', false, 25 * 1024 * 1024,
  array['application/pdf']
)
on conflict (id) do update
  set public = excluded.public,
      file_size_limit = excluded.file_size_limit,
      allowed_mime_types = excluded.allowed_mime_types;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'temp-uploads', 'temp-uploads', false, 25 * 1024 * 1024,
  array['image/jpeg','image/png','image/webp','image/heic','image/heif','application/pdf']
)
on conflict (id) do update
  set public = excluded.public,
      file_size_limit = excluded.file_size_limit,
      allowed_mime_types = excluded.allowed_mime_types;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'public-assets', 'public-assets', true, 5 * 1024 * 1024,
  array['image/jpeg','image/png','image/webp','image/svg+xml','font/woff2','text/css']
)
on conflict (id) do update
  set public = excluded.public,
      file_size_limit = excluded.file_size_limit,
      allowed_mime_types = excluded.allowed_mime_types;

-- =====================================================================
-- 0011_gate2_storage_helpers.sql
-- =====================================================================

create or replace function private._internal_storage_workspace_id(name text)
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  parts text[];
  ws_text text;
  ws_uuid uuid;
begin
  if name is null then return null; end if;
  if char_length(name) = 0 or char_length(name) > 1024 then return null; end if;
  if right(name, 1) = '/' then return null; end if;
  if position('..' in name) > 0 then return null; end if;
  if position('//' in name) > 0 then return null; end if;
  if position(E'\\' in name) > 0 then return null; end if;
  if left(name, 10) <> 'workspace/' then return null; end if;

  parts := string_to_array(name, '/');
  if array_length(parts, 1) is null or array_length(parts, 1) < 3 then
    return null;
  end if;

  ws_text := parts[2];
  if ws_text !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    return null;
  end if;

  if parts[3] is null or char_length(parts[3]) = 0 then
    return null;
  end if;

  begin
    ws_uuid := ws_text::uuid;
  exception when invalid_text_representation then
    return null;
  end;

  return ws_uuid;
end;
$$;

revoke all on function private._internal_storage_workspace_id(text) from public;
revoke all on function private._internal_storage_workspace_id(text) from anon, authenticated;

create or replace function private._internal_can_access_workspace_object(name text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when private._internal_storage_workspace_id(name) is null then false
    else private._internal_is_workspace_member(
           private._internal_storage_workspace_id(name),
           auth.uid()
         )
  end;
$$;

revoke all on function private._internal_can_access_workspace_object(text) from public;
revoke all on function private._internal_can_access_workspace_object(text) from anon, authenticated;

-- =====================================================================
-- 0012_gate2_storage_policies.sql (patched: no ALTER TABLE ENABLE RLS)
-- =====================================================================
-- NOTE: storage.objects RLS is enabled by Supabase by default. We intentionally
-- do NOT run `alter table storage.objects enable row level security;` here
-- because the migration role is not the owner of storage.objects. T71 verifies
-- relrowsecurity = true post-apply.

drop policy if exists property_photos_select_member on storage.objects;
create policy property_photos_select_member
  on storage.objects for select to authenticated
  using (bucket_id = 'property-photos' and private._internal_can_access_workspace_object(name));

drop policy if exists property_photos_select_platform_admin on storage.objects;
create policy property_photos_select_platform_admin
  on storage.objects for select to authenticated
  using (bucket_id = 'property-photos' and public.current_user_is_platform_admin());

drop policy if exists generated_documents_select_member on storage.objects;
create policy generated_documents_select_member
  on storage.objects for select to authenticated
  using (bucket_id = 'generated-documents' and private._internal_can_access_workspace_object(name));

drop policy if exists generated_documents_select_platform_admin on storage.objects;
create policy generated_documents_select_platform_admin
  on storage.objects for select to authenticated
  using (bucket_id = 'generated-documents' and public.current_user_is_platform_admin());

drop policy if exists temp_uploads_select_member on storage.objects;
create policy temp_uploads_select_member
  on storage.objects for select to authenticated
  using (bucket_id = 'temp-uploads' and private._internal_can_access_workspace_object(name));

drop policy if exists temp_uploads_select_platform_admin on storage.objects;
create policy temp_uploads_select_platform_admin
  on storage.objects for select to authenticated
  using (bucket_id = 'temp-uploads' and public.current_user_is_platform_admin());

drop policy if exists public_assets_select_all on storage.objects;
create policy public_assets_select_all
  on storage.objects for select to anon, authenticated
  using (bucket_id = 'public-assets');

-- =====================================================================
-- 0013_gate2_app_events.sql
-- =====================================================================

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

drop policy if exists app_events_select on public.app_events;
create policy app_events_select
  on public.app_events for select to authenticated
  using (
    ( workspace_id is not null
      and public.current_user_is_workspace_member(workspace_id) )
    or public.current_user_is_platform_admin()
  );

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

-- =====================================================================
-- 0014_gate2_storage_upload_intents.sql
-- =====================================================================

create table if not exists public.storage_upload_intents (
  id                   uuid primary key default extensions.gen_random_uuid(),
  workspace_id         uuid not null,
  temp_bucket_id       text not null check (temp_bucket_id = 'temp-uploads'),
  temp_object_key      text not null unique check (char_length(temp_object_key) <= 1024),
  target_kind          text not null check (target_kind = 'workspace_temp_upload'),
  target_payload       jsonb not null default '{}'::jsonb,
  actor_user_id        uuid null,
  expected_mime        text not null,
  expected_size_bytes  bigint not null check (expected_size_bytes > 0),
  status               text not null check (status in ('initialized','validated','failed','expired')),
  app_expires_at       timestamptz not null,
  created_at           timestamptz not null default now(),
  validated_at         timestamptz null,
  failure_reason       text null
);

create index if not exists storage_upload_intents_ws_status_idx
  on public.storage_upload_intents (workspace_id, status, created_at desc);
create index if not exists storage_upload_intents_status_expiry_idx
  on public.storage_upload_intents (status, app_expires_at);
create index if not exists storage_upload_intents_validated_age_idx
  on public.storage_upload_intents (status, validated_at);

alter table public.storage_upload_intents enable row level security;

-- =====================================================================
-- 0015_gate2_rate_limit.sql
-- =====================================================================

create table if not exists public.rate_limit_counters (
  workspace_id uuid not null,
  key          text not null,
  window_start timestamptz not null,
  count        int  not null,
  primary key (workspace_id, key, window_start)
);

alter table public.rate_limit_counters enable row level security;

create or replace function private._internal_rate_check(
  _ws uuid, _key text, _limit int, _window_seconds int
) returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  win_start timestamptz;
  new_count int;
begin
  win_start := date_trunc('second', now())
             - make_interval(secs => (extract(epoch from now())::bigint % _window_seconds));

  insert into public.rate_limit_counters as r (workspace_id, key, window_start, count)
  values (_ws, _key, win_start, 1)
  on conflict (workspace_id, key, window_start)
    do update set count = r.count + 1
  returning count into new_count;

  return new_count <= _limit;
end;
$$;

revoke all on function private._internal_rate_check(uuid, text, int, int) from public;
revoke all on function private._internal_rate_check(uuid, text, int, int) from anon, authenticated;

create or replace function public.server_consume_rate_limit(
  _ws uuid, _key text, _limit int, _window_seconds int
) returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if _ws is null then
    raise exception 'server_consume_rate_limit: _ws is required';
  end if;
  if _key is null or _key not in (
    'storage.signed_url.read',
    'storage.signed_url.write',
    'storage.upload_init'
  ) then
    raise exception 'server_consume_rate_limit: unknown key %', _key;
  end if;
  if _limit is null or _limit <= 0 then
    raise exception 'server_consume_rate_limit: invalid _limit';
  end if;
  if _window_seconds is null or _window_seconds <= 0 or _window_seconds > 86400 then
    raise exception 'server_consume_rate_limit: invalid _window_seconds';
  end if;

  return private._internal_rate_check(_ws, _key, _limit, _window_seconds);
end;
$$;

revoke all on function public.server_consume_rate_limit(uuid, text, int, int) from public;
revoke all on function public.server_consume_rate_limit(uuid, text, int, int) from anon, authenticated;
grant execute on function public.server_consume_rate_limit(uuid, text, int, int) to service_role;

-- =====================================================================
-- 0016_gate2_grants.sql (patched: no REVOKE on storage.objects)
-- =====================================================================
-- NOTE: we intentionally do NOT run
--   `revoke insert, update, delete on storage.objects from anon, authenticated;`
-- here. The migration role does not own storage.objects in managed Supabase.
-- Client-DML-denied posture proved by tests T68 (policy inventory) and T70
-- (real anon/authenticated direct write/delete attempts).

revoke all on public.app_events from anon, authenticated;
grant select on public.app_events to authenticated;

revoke all on public.storage_upload_intents from anon, authenticated;
revoke all on public.rate_limit_counters from anon, authenticated;

revoke all on function private._internal_storage_workspace_id(text)
  from public, anon, authenticated;
revoke all on function private._internal_can_access_workspace_object(text)
  from public, anon, authenticated;

revoke all on function private._internal_rate_check(uuid, text, int, int)
  from public, anon, authenticated;
revoke all on function public.server_consume_rate_limit(uuid, text, int, int)
  from public, anon, authenticated;
grant execute on function public.server_consume_rate_limit(uuid, text, int, int)
  to service_role;

revoke all on function private._internal_app_events_append_only()
  from public, anon, authenticated;
