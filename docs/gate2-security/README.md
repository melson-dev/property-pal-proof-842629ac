# Gate 2 — Security Notes (review-only)

This file collects security posture statements that the migrations and server
functions in Gate 2 implement. Anything inconsistent between code and this
file is a release blocker.

## 1. Buckets

- Private by default: `property-photos`, `generated-documents`, `temp-uploads`.
- Public: `public-assets` only. Verified post-apply by T57.
- MIME allow-lists and size caps are bucket-pinned at the Supabase Storage
  layer AND re-validated at the server-function input layer.

## 2. Temp-uploads are STAGING ONLY (Codex clarification)

- `temp-uploads` objects are never final workspace documents or property
  photos.
- Gate 2 has no promotion flow. Validated bytes remain temp bytes and are
  reaped by `cleanupTemp` after 24h.
- The path `workspace/{ws}/uploads/{actor}/{nanoid}.{ext}` is the only shape
  the server will mint. Object keys never embed PII.

## 3. Signed URLs

- Service-role-only issuance. Clients never call
  `createSignedUrl` / `createSignedUploadUrl` directly.
- Read TTL ≤ 3600s (default 300s).
- Upload signed URL is `temp-uploads` only, with a parallel app-level
  `app_expires_at` of 900s on `storage_upload_intents`. Provider bearer
  validity (~2h) is documented and accepted; impact is bounded by
  `temp-uploads`-only scope.
- **`signedReadUrl` for `temp-uploads` is actor-bound + intent/path
  consistent** (Codex):
  - requires a matching `storage_upload_intents` row,
  - `actor_user_id` must equal `auth.uid()`,
  - `parsed_workspace_id(object_key) = intent.workspace_id`,
  - `intent.temp_bucket_id = 'temp-uploads'` and
    `intent.target_kind = 'workspace_temp_upload'`,
  - same-workspace agents cannot read each other's temp uploads,
  - platform admin cannot get signed read URLs for `temp-uploads` by default.
- The same intent/path consistency check is enforced by `commitUpload` and
  `deleteTempUpload`. A manually-inserted intent pointing at another
  workspace's key cannot grant access, validate, or delete.
- For `property-photos` and `generated-documents`, `signedReadUrl` remains
  workspace-member based. No final writes exist in Gate 2, so practically
  no objects live there yet.

## 4. Deletes

- No generic `deleteObject({bucket, object_key})` API.
- `deleteTempUpload` is the only client-callable delete path. It is
  **actor-bound** (Codex):
  - requires a matching intent,
  - `actor_user_id` must equal `auth.uid()`,
  - same-workspace agents cannot delete each other's temp uploads,
  - platform admin cannot delete by default.
- Final-bucket deletes have no Gate 2 API.

## 5. Cleanup

- `cleanupTemp` (HMAC cron route) deletes:
  - expired `initialized` intents and their objects,
  - **`validated` intents older than 24h and their objects** (Codex), with
    `failure_reason='validated_unclaimed_ttl'`,
  - orphan `temp-uploads` objects older than 24h with no intent.

## 6. Audit (`app_events`)

- Append-only via trigger; UPDATE/DELETE rejected even for service-role.
- `workspace_id` and `actor_user_id` are durable UUIDs with **no FK**, so
  audit rows survive any future workspace or user hard-delete.
- SELECT policy:
  - workspace members see their workspace rows,
  - platform admin sees everything (including `workspace_id IS NULL`),
  - normal users see ZERO global rows.
- Metadata allow-list per event_type is enforced server-side in
  `recordEvent`. URLs and PII are never logged.

## 7. SQL hygiene

- All `SECURITY DEFINER` functions use `SET search_path = ''`.
- All UUID generation uses **schema-qualified**
  `extensions.gen_random_uuid()`. Especially `storage_upload_intents.id`
  (T63).
- All bucket arguments in server code are compile-time string literals,
  never derived from caller input.

## 8. Service-role import-graph hygiene

- `@/integrations/supabase/client.server` may only be imported from files
  matching `*.server.ts` or `*.functions.ts` (T47).
- No `process.env.SUPABASE_SERVICE_ROLE_KEY` in shared/UI/loader code.

## 9. Rate limits

- Workspace-scoped only in Gate 2.
- Wrapper `public.server_consume_rate_limit` is callable only by
  `service_role`; rejects unknown keys, non-positive `_limit`, and
  `_window_seconds` outside `(0, 86400]`.

## 10. Ownership-bound DDL on `storage.objects` (Codex clarification)

We intentionally do NOT run ownership-bound DDL against `storage.objects` in
managed Supabase. The migration role is not the owner of `storage.objects`
and such statements fail with `42501: must be owner of table objects`.

Specifically, the following are NOT executed by Gate 2 migrations:

- `alter table storage.objects enable row level security;`
- `revoke insert, update, delete on storage.objects from anon, authenticated;`

Gate 2 close instead proves the equivalent posture through tests:

- **T71**: `select relrowsecurity from pg_class where oid = 'storage.objects'::regclass;`
  must return `true` (Supabase's default).
- **T68**: full `pg_policies` inventory on `storage.objects` — no
  `INSERT`/`UPDATE`/`DELETE` policy may apply to any Gate 2 bucket
  (`property-photos`, `generated-documents`, `temp-uploads`, `public-assets`).
  SELECT-only posture for Gate 2 buckets.
- **T70**: real `anon` and `authenticated` Supabase Storage clients attempt
  direct `upload`, `update`/`upsert`, and `remove` against each Gate 2 bucket
  and must be denied. Service-role bypasses RLS and remains the only writer.

## 11. Out of scope reminders

No final-bucket writes, no PDF pipeline, no AI, no billing, no admin/support
UI, no business CRM tables, no avatars, no AV scan, no SHA-256 verification,
no temp→final promotion. See `.lovable/plan.md` §15.
