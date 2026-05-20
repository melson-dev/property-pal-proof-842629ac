# `storage.uploadInit` — server function contract (review-only)

**File (planned):** `src/lib/storage.functions.ts`
**Auth:** `requireSupabaseAuth` (workspace agent or higher).
**Method:** `POST`.

## Input (zod-validated)

```ts
{
  target_kind: 'workspace_temp_upload',   // ONLY accepted value in Gate 2
  target_payload: { workspace_id: string /* uuid */ },
  mime: string,
  size_bytes: number
}
```

Any other `target_kind` (including `'property_photo'`, `'document_pdf'`,
`'property-photos'`, `'generated-documents'`, and any unknown string) is
hard-rejected at the zod layer. No bucket parameter exists — the bucket is
the compile-time literal `'temp-uploads'` and is never read from input.

## Behavior

1. Validate input shape with zod (including UUID for `workspace_id`).
2. Verify caller has role ≥ `agent` in `workspace_id`.
3. Validate `mime` against the `temp-uploads` MIME allow-list (§1).
4. Validate `size_bytes` against the `temp-uploads` cap (25 MB).
5. `public.server_consume_rate_limit(workspace_id, 'storage.upload_init', 200, 3600)`
   → reject `429` on false.
6. Mint opaque key
   `workspace/{workspace_id}/uploads/{auth.uid()}/{nanoid}.{ext}`.
   **No PII** is ever embedded; `target_payload` only carries `workspace_id`.
7. Insert `storage_upload_intents` row:
   - `id` from `extensions.gen_random_uuid()`
   - `status = 'initialized'`
   - `target_kind = 'workspace_temp_upload'`
   - `temp_bucket_id = 'temp-uploads'`
   - `actor_user_id = auth.uid()`
   - `app_expires_at = now() + interval '900 seconds'`
8. `supabaseAdmin.storage.from('temp-uploads').createSignedUploadUrl(temp_object_key)`.
   Bucket arg is a compile-time literal.
9. `recordEvent('storage.upload_init', { workspace_id, bucket_id: 'temp-uploads', object_key, expected_mime, expected_size_bytes })`.
   **URL is never logged.**

## Output

```ts
{
  temp_bucket_id: 'temp-uploads',
  temp_object_key: string,
  signed_upload_url: string,
  expires_at_app: string,       // ISO; intent app_expires_at
  expires_at_provider: string,  // ISO; provider bearer (~2h, informational)
  max_bytes: number
}
```

## Rejections

- non-`workspace_temp_upload` `target_kind` → `400`, no intent, no event.
- missing/malformed `workspace_id` → `400`.
- caller not a workspace agent → `403`.
- disallowed MIME or `size_bytes > 25 MB` → `400`.
- rate budget exceeded → `429`.

## Tests covering this fn

T6, T11, T19, T24, T25, T26, T46, T48, T49 (see `docs/gate2-tests/`).
