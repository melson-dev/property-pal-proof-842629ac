# Gate 2 — Server Function Contracts (review-only)

All under `src/lib/storage.functions.ts` (planned, not yet created), guarded by
`requireSupabaseAuth`, zod-validated, instrumented via `recordEvent`. Service-
role imports stay inside `*.server.ts` / `*.functions.ts` only (T47).

Files in this directory describe one server function each:

- `uploadInit.md`
- `signedReadUrl.md`
- `commitUpload.md`        (alias: `validateUpload`)
- `deleteTempUpload.md`
- `cleanupTemp.md`          (cron-only, HMAC route)

## Codex clarifications (apply across all contracts)

1. **Staging-only contract.** `temp-uploads` are temporary staging objects.
   They are not final workspace documents or property photos. No promotion
   flow exists in Gate 2.

2. **`signedReadUrl` for `temp-uploads` is actor-bound.** Requires a matching
   `storage_upload_intents` row AND `actor_user_id = auth.uid()`.
   Same-workspace agents cannot read each other's temp uploads. Platform
   admin cannot get signed read URLs for `temp-uploads` by default.

3. **`deleteTempUpload` is actor-bound.** Requires a matching intent AND
   `actor_user_id = auth.uid()`. No generic workspace-agent delete.
   Platform admin cannot delete by default.

4. **`cleanupTemp` reaps stale `validated` objects too.** Plus expired
   `initialized` intents and orphan temp objects with no intent.

5. **Final buckets**: `property-photos` and `generated-documents`
   `signedReadUrl` remain workspace-member-based (not actor-bound), but Gate
   2 has no final writes, so practically there are no objects to read there
   yet.
