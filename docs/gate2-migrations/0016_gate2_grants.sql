-- 0016_gate2_grants.sql  (REVIEW-ONLY, NOT APPLIED)
--
-- Consolidated grants/revokes for Gate 2 objects. Defensive: re-apply even if
-- earlier files already set them, so the final posture is explicit.

-- app_events: clients get authenticated SELECT only; writes are server-only.
REVOKE ALL ON TABLE public.app_events
  FROM anon, authenticated, PUBLIC;

-- Explicit service_role revokes so the baseline self-heals from any prior
-- manual experiments that may have granted broader privileges. Posture:
-- service_role gets INSERT only (no SELECT/UPDATE/DELETE).
REVOKE SELECT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN
  ON TABLE public.app_events FROM service_role;

GRANT SELECT ON TABLE public.app_events
  TO authenticated;

-- service_role writes audit rows via recordEventBestEffort / recordEventStrict.
-- No SELECT is granted because app-events.server.ts uses .insert(row) without .select().
GRANT INSERT ON TABLE public.app_events
  TO service_role;

REVOKE ALL ON SEQUENCE public.app_events_id_seq
  FROM anon, authenticated, PUBLIC;

REVOKE SELECT, UPDATE
  ON SEQUENCE public.app_events_id_seq FROM service_role;

GRANT USAGE ON SEQUENCE public.app_events_id_seq
  TO service_role;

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
