-- 0016_gate2_grants.sql  (REVIEW-ONLY, NOT APPLIED)
--
-- Consolidated grants/revokes for Gate 2 objects. Defensive: re-apply even if
-- earlier files already set them, so the final posture is explicit.

-- app_events: no client write; SELECT governed by RLS only.
revoke insert, update, delete on public.app_events from anon, authenticated;
-- (SELECT is mediated entirely by the policy on app_events.)
grant select on public.app_events to authenticated;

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
