# `storage.commitUpload` (alias `storage.validateUpload`) — server function contract (review-only)

**File (planned):** `src/lib/storage.functions.ts`
**Auth:** `requireSupabaseAuth`.
**Method:** `POST`.
**Idempotency:** second call on an already-`validated` intent is rejected and
does NOT emit a second event.

Both names invoke the same handler. Internally we prefer the `validateUpload`
name to match the v5 status word; `commitUpload` is kept as alias for
contract continuity.

## Input (zod-validated)

```ts
{ temp_object_key: string }
```

## Behavior

1. Load `storage_upload_intents` row by `temp_object_key`. Reject if missing.
2. Reject if `status <> 'initialized'`.
3. **Intent/path consistency (Codex):** reject unless ALL hold —
   - `private._internal_storage_workspace_id(temp_object_key) = intent.workspace_id`
   - `intent.temp_bucket_id = 'temp-uploads'`
   - `intent.target_kind = 'workspace_temp_upload'`
4. Reject if `app_expires_at < now()`. Transition intent to `expired` with
   `failure_reason='app_expired'`. Schedule object removal (cleanupTemp will
   reap; or remove inline).
4. Reject if `intent.actor_user_id <> auth.uid()` (cross-actor block; T52,
   T58). Same-workspace agents cannot validate each other's intents.
5. Reject unless caller still has role ≥ `agent` in `intent.workspace_id`.
6. HEAD the object in `temp-uploads`:
   - `content-type` must equal `intent.expected_mime` (exact match).
   - `content-length` must be ≤ `intent.expected_size_bytes`.
7. On success:
   - Update intent: `status='validated'`, `validated_at = now()`.
   - `recordEvent('storage.upload_validated', { workspace_id, bucket_id: 'temp-uploads', object_key, size, mime })`.
   - Return `{ ok: true, size, mime }`. **No `sha256`.**
8. On HEAD/MIME/size failure:
   - `supabaseAdmin.storage.from('temp-uploads').remove([temp_object_key])`.
   - Update intent: `status='failed'`, `failure_reason=...`.
   - No `upload_validated` event.

## Output

```ts
{ ok: true, size: number, mime: string }
```

No `sha256` field, ever.

## No promotion

This function does NOT move bytes to `property-photos` or
`generated-documents`. Gate 2 has no promotion flow. "validated" means the
temp upload passed MIME/size HEAD checks — it is still a staging object and
will be reaped by `cleanupTemp` after 24h if no later gate claims it.

## Tests covering this fn

T20, T21, T22, T23, T27, T28, T29, T52, T54, T58.
