-- 0016_gate2_grants.sql  (REVIEW-ONLY, NOT APPLIED)
--
-- Consolidated grants/revokes for Gate 2 objects. Defensive: re-apply even if
-- earlier files already set them, so the final posture is explicit.

-- app_events: stricter baseline (Codex). Revoke EVERYTHING from clients,
-- then grant only SELECT to authenticated (RLS still gates which rows).
-- anon has zero privilege on this table.
revoke all on public.app_events from anon, authenticated;
grant select on public.app_events to authenticated;

-- service_role writes audit rows via recordEventBestEffort / recordEventStrict
-- in src/lib/app-events.server.ts. It needs INSERT on the table and USAGE on
-- the bigserial id sequence so the default `nextval('app_events_id_seq')`
-- succeeds. SELECT is intentionally NOT granted: the server modules call
-- `.insert(row)` without `.select()`, and the append-only trigger blocks
-- UPDATE/DELETE even for service_role. Sequence name verified via
-- pg_get_serial_sequence('public.app_events','id') = public.app_events_id_seq.
grant insert on table public.app_events to service_role;
grant usage on sequence public.app_events_id_seq to service_role;

-- storage.objects: we intentionally do NOT run
--   `revoke insert, update, delete on storage.objects from anon, authenticated;`
-- here. The migration role does not own storage.objects in managed Supabase
-- (would fail with 42501). The client-DML-denied posture is proved by
-- Gate 2 tests T68 (policy inventory: no INSERT/UPDATE/DELETE policies for
-- Gate 2 buckets) and T70 (real anon/authenticated upload/update/remove
-- attempts fail) instead of ownership-bound DDL.

-- storage_upload_intents: NO client access at all in Gate 2.
revoke all on public.storage_upload_intents from anon, authenticated;

-- rate_limit_counters: NO client access.
revoke all on public.rate_limit_counters from anon, authenticated;

-- Private storage helpers: never grantable to clients.
revoke all on function private._internal_storage_workspace_id(text)
  from public, anon, authenticated;
revoke all on function private._internal_can_access_workspace_object(text)
  from public, anon, authenticated;

-- Rate-limit helpers.
revoke all on function private._internal_rate_check(uuid, text, int, int)
  from public, anon, authenticated;
revoke all on function public.server_consume_rate_limit(uuid, text, int, int)
  from public, anon, authenticated;
grant execute on function public.server_consume_rate_limit(uuid, text, int, int)
  to service_role;

-- App-events append-only trigger function: not a callable surface.
revoke all on function private._internal_app_events_append_only()
  from public, anon, authenticated;
