# `cleanupTemp` — cron route contract (review-only)

**File (planned):** `src/routes/api/public/cron/cleanup-temp-uploads.ts`
**Auth:** HMAC-verified via `CRON_HMAC_SECRET` request header. Not
user-callable. `requireSupabaseAuth` is NOT used (no user session).

## Trigger

External scheduler (or pg_cron via outbound HTTP) hits the route with the
expected HMAC. Invalid HMAC → `401`, no work performed.

## Behavior (in one transaction-batched pass)

1. **Expired `initialized` intents.** For every `storage_upload_intents` row
   with `status='initialized' AND app_expires_at < now()`:
   - `supabaseAdmin.storage.from('temp-uploads').remove([temp_object_key])`.
   - Update status → `'expired'`, `failure_reason='app_expired'`.
2. **Stale `validated` intents (Codex clarification).** For every row with
   `status='validated' AND validated_at < now() - interval '24 hours'`:
   - `supabaseAdmin.storage.from('temp-uploads').remove([temp_object_key])`.
   - Update status → `'expired'`,
     `failure_reason='validated_unclaimed_ttl'`.
   - Rationale: Gate 2 has no promotion/claim flow; validated-but-unclaimed
     staging files must not accumulate.
3. **Orphan objects.** Any object in `temp-uploads` with `created_at <
   now() - interval '24 hours'` and no `storage_upload_intents` row → remove.
4. `recordEvent('storage.cleanup_temp', { deleted_objects, expired_intents, validated_reaped })`
   with `workspace_id = NULL` (cron is a global / platform-admin event).

## Output

```ts
{ deleted_objects: number, expired_intents: number, validated_reaped: number }
```

## Rejections

- missing/invalid HMAC → `401`, no work, no event.

## Tests covering this fn

T10, T45, plus new T62 (validated > 24h gets reaped) — see
`docs/gate2-tests/`.
