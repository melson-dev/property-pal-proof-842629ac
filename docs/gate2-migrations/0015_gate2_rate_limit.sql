-- 0015_gate2_rate_limit.sql  (REVIEW-ONLY, NOT APPLIED)
--
-- Workspace-scoped rate limits. See .lovable/plan.md §8.

create table if not exists public.rate_limit_counters (
  workspace_id uuid not null,
  key          text not null,
  window_start timestamptz not null,
  count        int  not null,
  primary key (workspace_id, key, window_start)
);

alter table public.rate_limit_counters enable row level security;
-- No client policies. service-role only.

-- Internal UPSERT-RETURNING; not exposed to clients.
create or replace function private._internal_rate_check(
  _ws uuid,
  _key text,
  _limit int,
  _window_seconds int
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

-- Public-schema wrapper callable ONLY by service_role. Validates inputs.
create or replace function public.server_consume_rate_limit(
  _ws uuid,
  _key text,
  _limit int,
  _window_seconds int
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
