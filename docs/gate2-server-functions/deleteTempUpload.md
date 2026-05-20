# `storage.deleteTempUpload` — server function contract (review-only)

**File (planned):** `src/lib/storage.functions.ts`
**Auth:** `requireSupabaseAuth`.
**Method:** `POST`.

Generic `deleteObject({ bucket, object_key })` does not exist in Gate 2.
This function only operates on the `temp-uploads` bucket.

## Input (zod-validated)

```ts
{ temp_object_key: string }
```

## Behavior

1. Reject if `temp_object_key` fails the path parser, or does not begin with
   the temp-uploads `workspace/{uuid}/uploads/...` prefix. Keys that look
   like `property-photos`, `generated-documents`, or `public-assets` paths
   are rejected outright.
2. Load `storage_upload_intents` row by `temp_object_key`. Reject if missing.
3. **Intent/path consistency (Codex):** reject unless ALL hold —
   - `intent.temp_bucket_id = 'temp-uploads'` (defensive recheck)
   - `intent.target_kind = 'workspace_temp_upload'`
   - `private._internal_storage_workspace_id(temp_object_key) = intent.workspace_id`
4. **Actor-bound (Codex clarification):** Reject if
   `intent.actor_user_id <> auth.uid()`. Same-workspace agents cannot delete
   each other's temp uploads. Platform admin cannot delete by default.
5. Verify caller still has role ≥ `agent` in `intent.workspace_id` (defense
   in depth; the actor check is the primary gate).
6. `supabaseAdmin.storage.from('temp-uploads').remove([temp_object_key])`.
   Bucket arg is a compile-time literal.
7. If intent was `initialized`, transition to `expired` with
   `failure_reason='deleted_by_user'`. If already `validated` / `failed` /
   `expired`, leave status as-is.
8. `recordEvent('storage.delete', { workspace_id, bucket_id: 'temp-uploads', object_key })`.

## Output

```ts
{ ok: true }
```

## Rejections

- malformed key or non-`temp-uploads` shape → `400`/`403`, no object touched.
- no matching intent → `404`/`403`.
- actor mismatch → `403` (even for same-workspace agents).
- platform admin → `403` by default.

## Tests covering this fn

T50, T51, T53, plus new actor-bound test T60 (A2 cannot delete A's temp
upload) — see `docs/gate2-tests/`.
