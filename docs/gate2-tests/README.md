# Gate 2 — Test Plan (review-only)

Real authenticated Supabase sessions. Personas: workspace-A agent (user A),
workspace-A second agent (user A2), workspace-B viewer (user B), platform
admin (non-member of either workspace).

All tests T1–T58 from `.lovable/plan.md` §11 are carried forward verbatim.

The Codex final clarifications add tests **T59–T63**.

| # | Test | Expected |
|---|---|---|
| T59 | `signedReadUrl` for a `temp-uploads` key, called by user A2 (same workspace as A, role ≥ agent), targeting A's intent | `403`; no URL; no `storage.signed_url_issued` event |
| T60 | `deleteTempUpload` called by user A2 for A's temp upload | `403`; object intact; A's intent untouched |
| T61 | `signedReadUrl` for `temp-uploads` called by platform admin | `403`; no URL; no event |
| T62 | `cleanupTemp` reaps `storage_upload_intents` rows with `status='validated' AND validated_at < now() - interval '24h'` and their objects | older `validated` rows + objects gone, newer remain; `failure_reason='validated_unclaimed_ttl'` |
| T63 | `storage_upload_intents.id` default uses `extensions.gen_random_uuid()` (not unqualified) | `pg_get_expr(adbin, adrelid)` for the `id` column matches `extensions.gen_random_uuid()` |
| T64 | path parser fuzz: `workspace/{uuid}/uploads/` (trailing slash) | parser returns `NULL`; storage RLS denies; signedReadUrl `403` |
| T65 | `signedReadUrl` for `temp-uploads` with an intent whose `workspace_id` differs from the workspace UUID encoded in `temp_object_key` | `403`; no URL; no event |
| T66 | `commitUpload` with an intent whose `workspace_id` differs from the workspace encoded in `temp_object_key` | `403`; intent stays `initialized`; no `storage.upload_validated` event |
| T67 | `deleteTempUpload` with an intent whose `workspace_id` differs from the workspace encoded in `temp_object_key` | `403`; object intact |
| T68 | Full `pg_policies` inventory for `storage.objects` (ALL policies, not just Gate 2 names). | NO `INSERT`/`UPDATE`/`DELETE` policy may apply to `property-photos`, `generated-documents`, `temp-uploads`, or `public-assets`. SELECT-only posture for these buckets. |
| T69 | anon role privileges on `public.app_events` | `information_schema.role_table_grants` returns ZERO rows for anon; `select * from public.app_events` as anon returns 0 rows / denied |
| T70 | Real anon and authenticated Storage clients attempt direct `upload`, `update`/`upsert`, and `remove` against each Gate 2 bucket (`property-photos`, `generated-documents`, `temp-uploads`, `public-assets`). | All write/delete attempts denied. (`public-assets` SELECT remains allowed; only its writes must fail.) |
| T71 | `select relrowsecurity from pg_class where oid = 'storage.objects'::regclass;` | returns `true`. Confirms Supabase's default RLS-on posture is intact without us running ownership-bound `ALTER TABLE`. |

Plus reaffirmed:
- T57 — post-apply bucket-config audit: only `public-assets` has
  `public=true`; tenant MIME / size caps match §1.
- T8 / T32 — platform-admin metadata-only posture preserved.

## Test files (planned, not yet created)

```
supabase/tests/gate2/01_rls_storage_objects.sql
supabase/tests/gate2/02_app_events_append_only.sql
supabase/tests/gate2/03_app_events_select_policy.sql
supabase/tests/gate2/04_storage_upload_intents_schema.sql
supabase/tests/gate2/05_storage_upload_intents_grants.sql
supabase/tests/gate2/06_path_parser_fuzz.sql
supabase/tests/gate2/07_rate_limit_validation.sql
supabase/tests/gate2/08_bucket_config_audit.sql      -- T57, T63

src/lib/__tests__/storage.uploadInit.test.ts
src/lib/__tests__/storage.signedReadUrl.test.ts      -- T4,T5,T7,T8,T32,T55,T56,T59,T61
src/lib/__tests__/storage.commitUpload.test.ts       -- T20..T29,T52,T54,T58
src/lib/__tests__/storage.deleteTempUpload.test.ts   -- T50,T51,T53,T60
src/routes/api/public/cron/__tests__/cleanup-temp-uploads.test.ts -- T10,T45,T62
```

A failing test in any of the above blocks Gate 2 close. No partial close.
