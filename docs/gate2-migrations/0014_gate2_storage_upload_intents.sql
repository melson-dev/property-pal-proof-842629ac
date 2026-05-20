-- 0014_gate2_storage_upload_intents.sql  (REVIEW-ONLY, NOT APPLIED)
--
-- storage_upload_intents v5: server-only state machine that pairs every
-- signed upload URL with a validated intent row.
-- See .lovable/plan.md §6.
--
-- Codex clarifications:
--   * UUID generation is schema-qualified: extensions.gen_random_uuid().
--   * temp_bucket_id is DB-pinned to 'temp-uploads'.
--   * target_kind is DB-pinned to 'workspace_temp_upload' for Gate 2.
--   * temp_object_key length cap (1024) matches the path parser cap.
--   * NO FK to workspaces or auth.users (matches app_events posture; intent
--     rows must outlive subjects for audit/cleanup integrity).

create table if not exists public.storage_upload_intents (
  id                   uuid primary key default extensions.gen_random_uuid(),
  workspace_id         uuid not null,
  temp_bucket_id       text not null
                        check (temp_bucket_id = 'temp-uploads'),
  temp_object_key      text not null unique
                        check (char_length(temp_object_key) <= 1024),
  target_kind          text not null
                        check (target_kind = 'workspace_temp_upload'),
  target_payload       jsonb not null default '{}'::jsonb,
  actor_user_id        uuid null,
  expected_mime        text not null,
  expected_size_bytes  bigint not null
                        check (expected_size_bytes > 0),
  status               text not null
                        check (status in ('initialized','validated','failed','expired')),
  app_expires_at       timestamptz not null,
  created_at           timestamptz not null default now(),
  validated_at         timestamptz null,
  failure_reason       text null
);

create index if not exists storage_upload_intents_ws_status_idx
  on public.storage_upload_intents (workspace_id, status, created_at desc);

create index if not exists storage_upload_intents_status_expiry_idx
  on public.storage_upload_intents (status, app_expires_at);

-- Cleanup helper index: lets cleanupTemp find stale 'validated' rows quickly.
create index if not exists storage_upload_intents_validated_age_idx
  on public.storage_upload_intents (status, validated_at);

alter table public.storage_upload_intents enable row level security;

-- NO client policies in Gate 2 (no SELECT, no INSERT, no UPDATE, no DELETE).
-- All access is via supabaseAdmin in server functions.
