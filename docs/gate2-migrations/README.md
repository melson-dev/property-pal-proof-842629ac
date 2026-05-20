# Gate 2 — Storage & Security Baseline (Migration Stage Docs, review-only)

**Status:** Staged review-only. **NOT applied.** No buckets created, no SQL run, no
secrets requested, no UI built, no business CRM tables.

These SQL files mirror the plan in `.lovable/plan.md` (Gate 2 v5) **plus** the
final Codex clarifications layered on top (this README is the source of truth
for the deltas; the SQL files implement them).

## Codex final clarifications carried into these docs

1. **Staging-only contract.** `temp-uploads` are temporary staging objects only.
   They are NOT final workspace documents or property photos. **No final bucket
   promotion exists in Gate 2.** Validated temp objects are still temp objects.

2. **`signedReadUrl` for `temp-uploads` is actor-bound.** A read URL for a
   `temp-uploads` key is only issued if a matching `storage_upload_intents` row
   exists AND `actor_user_id = auth.uid()`. Same-workspace agents (A2) cannot
   read each other's temp uploads. Platform admin cannot get signed read URLs
   for `temp-uploads` by default.

   For `property-photos` and `generated-documents`, `signedReadUrl` remains
   workspace-member based (those are tenant/final buckets); but Gate 2 has no
   final writes yet, so there are no objects there in Gate 2.

3. **`deleteTempUpload` is actor-bound.** Requires a matching intent AND
   `actor_user_id = auth.uid()`. Same-workspace agents cannot delete each
   other's temp uploads. No generic workspace-agent delete. Platform admin
   delete is not allowed by default.

4. **`cleanupTemp` also reaps stale `validated` temp objects.** Deletes:
   - `initialized` intents past `app_expires_at` (and their objects),
   - `validated` intents older than 24h (and their objects),
   - any orphan `temp-uploads` object older than 24h with no intent.
   Rationale: Gate 2 has no promotion/claim flow, so validated-but-unclaimed
   temp staging would otherwise accumulate.

5. **Schema-qualified UUID generation everywhere.** Use
   `extensions.gen_random_uuid()`, never the unqualified
   `gen_random_uuid()`. Especially for `storage_upload_intents.id`.

6. **Post-apply bucket config verification.** Only `public-assets` has
   `public = true`. All other buckets MUST be private. Verified by test T57.

## File order (apply sequence; not applied in Gate 2)

```
0010_gate2_storage_buckets.sql          buckets + bucket config (private by default)
0011_gate2_storage_helpers.sql          private._internal_storage_* (hardened path parser)
0012_gate2_storage_policies.sql         per-bucket RLS: SELECT-only tenant + admin metadata SELECT
0013_gate2_app_events.sql               app_events + append-only trigger + tightened SELECT RLS
0014_gate2_storage_upload_intents.sql   storage_upload_intents v5 + CHECKs + RLS
0015_gate2_rate_limit.sql               rate_limit_counters + helpers + grants
0016_gate2_grants.sql                   grants/revokes consolidation
```

Server-function contracts live in `docs/gate2-server-functions/`.
Test plan lives in `docs/gate2-tests/`.
Security notes live in `docs/gate2-security/`.

**Do not apply** until Codex signs off on this final review-only bundle.
