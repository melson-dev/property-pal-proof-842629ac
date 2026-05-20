# `storage.signedReadUrl` — server function contract (review-only)

**File (planned):** `src/lib/storage.functions.ts`
**Auth:** `requireSupabaseAuth`.
**Method:** `POST`.

## Input (zod-validated)

```ts
{
  bucket: 'property-photos' | 'generated-documents' | 'temp-uploads',
  object_key: string,        // must pass path parser
  ttl_seconds?: number       // default 300, max 3600
}
```

`public-assets` is rejected (those objects are publicly readable; no signed
URL needed).

## Behavior

1. zod validation: `bucket` is one of the three tenant buckets;
   `ttl_seconds` ∈ (0, 3600].
2. Run `private._internal_storage_workspace_id(object_key)` — reject on null.
3. **Authorization** (branches by bucket):
   - **`temp-uploads` (actor-bound + intent/path consistency, Codex):**
     - Load `storage_upload_intents` row by `(temp_bucket_id='temp-uploads',
       temp_object_key=object_key)`.
     - Reject if no intent exists.
     - Reject if `intent.actor_user_id <> auth.uid()`. Same-workspace agents
       (A2) cannot read each other's temp uploads.
     - **Reject unless ALL of the following hold** (prevents a bad/manual
       intent row from authorizing a key under another workspace):
       - `private._internal_storage_workspace_id(object_key) = intent.workspace_id`
       - `intent.temp_bucket_id = 'temp-uploads'`
       - `intent.target_kind = 'workspace_temp_upload'`
     - Platform admin shortcut is **NOT** honored for `temp-uploads`.
   - **`property-photos` / `generated-documents` (workspace-member):**
     - Reject unless `current_user_is_workspace_member(parsed_workspace_id)`.
     - Platform admin is **NOT** allowed to obtain signed read URLs for
       tenant private files in Gate 2 (metadata-only visibility; T8/T32).
4. `public.server_consume_rate_limit(parsed_workspace_id,
   'storage.signed_url.read', 600, 3600)` → reject `429` on false.
5. `supabaseAdmin.storage.from(bucket).createSignedUrl(object_key, ttl_seconds)`.
6. `recordEvent('storage.signed_url_issued', { workspace_id, bucket_id, object_key, ttl_seconds })`.
   **URL never logged.**

## Output

```ts
{ url: string, expires_at: string /* ISO */ }
```

## Rejections

- malformed `object_key` (path parser null) → `403`, no event.
- `temp-uploads` request without matching intent → `403`.
- `temp-uploads` request where `actor_user_id <> auth.uid()` → `403`.
- non-member request for `property-photos` / `generated-documents` → `403`.
- platform admin request for any tenant bucket → `403`.
- `ttl_seconds > 3600` → `400` (zod).
- rate budget exceeded → `429`.

## Tests covering this fn

T4, T5, T7, T8, T32, T55, T56, plus new actor-bound tests (T59, T61) — see
`docs/gate2-tests/`.
