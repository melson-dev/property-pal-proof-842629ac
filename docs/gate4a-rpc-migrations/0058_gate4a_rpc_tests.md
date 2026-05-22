# Gate 4A — RPC test matrix (REVIEW ONLY)

All tests below are specified for the SQL/RPC layer only. Server-fn
contract tests live in `0059_gate4a_server_function_contracts.md`.
Runtime tests assume the migration above has been applied to dev.

## SQL parse / static repo-level smoke

| ID | What | How |
|---|---|---|
| RPC-PS1 | The consolidated Gate 4A RPC migration (0052+0053+0054+0055+0056+0057+0060 concatenated, wrapped in a single outer `BEGIN;`/`COMMIT;`) parses and applies cleanly. | CI step using `psql --variable=ON_ERROR_STOP=1` on the consolidated artifact. |
| RPC-PS2 | No file under `docs/gate4a-rpc-migrations/*.sql` contains the bare terminator `end $$;` or `END $$;`. | `rg -n 'end\s*\$\$;' docs/gate4a-rpc-migrations` returns no matches. Every PL/pgSQL body terminates with `end;` (case-insensitive) BEFORE the dollar-quote close. |
| RPC-PS3 | No file under `docs/gate4a-rpc-migrations/*.sql` references `public.iso_currency_code`. | `rg -n 'iso_currency_code' docs/gate4a-rpc-migrations` returns no matches. Only `public.currency_code` is used. |
| RPC-PS4 | No file under `docs/gate4a-rpc-migrations/*.sql` contains `set search_path = public, private` (or any non-empty list). | `rg -n "set\s+search_path\s*=\s*(?!'')" docs/gate4a-rpc-migrations` returns no matches outside comments. |
| RPC-PS5 | No file under `docs/gate4a-rpc-migrations/*.sql` contains `CREATE TEMP TABLE` in any case. | `rg -in 'create\s+temp\s+table' docs/gate4a-rpc-migrations` returns no matches. |
| RPC-PS6 | Every set-pref core RPC parses its input via `jsonb_array_elements` / `jsonb_array_elements_text` / `jsonb_to_recordset` only. | repo grep + manual review. |
| RPC-PS7 | **No inner transaction boundaries in 0052..0057 or 0060.** `rg -n '^\s*(begin|commit)\s*;' docs/gate4a-rpc-migrations/0052_*.sql docs/gate4a-rpc-migrations/0053_*.sql docs/gate4a-rpc-migrations/0054_*.sql docs/gate4a-rpc-migrations/0055_*.sql docs/gate4a-rpc-migrations/0056_*.sql docs/gate4a-rpc-migrations/0057_*.sql docs/gate4a-rpc-migrations/0060_*.sql` returns ZERO matches (case-insensitive). The fragments are pure body sections; the consolidated migration owns the one and only outer transaction. |
| RPC-PS8 | **Consolidated migration has exactly one outer BEGIN and one outer COMMIT.** Build the consolidated artifact per the README "Mandatory apply shape" recipe; assert `grep -ic '^begin;$' artifact.sql == 1` and `grep -ic '^commit;$' artifact.sql == 1`. |

## Static / contract tests (DB introspection)

| ID | What | How |
|---|---|---|
| RPC-S1 | Every `public.server_gate4a_*` mutation has `_actor_user_id uuid` as arg 1. | `pg_get_function_identity_arguments` regex; mirrors INV-6. |
| RPC-S2 | Every `public.server_gate4a_*` returns `jsonb`. | `pg_proc.prorettype` check; mirrors INV-1. |
| RPC-S3 | No Gate 4A RPC body (public OR private) contains `auth.uid(` or `current_user_*`. | `pg_get_functiondef` regex; mirrors INV-4/5/10. |
| RPC-S4 | Every `public.server_gate4a_*` has `EXECUTE` granted only to `service_role`. | `aclexplode(coalesce(p.proacl, acldefault('f', p.proowner)))` with `grantee = 0` for PUBLIC + `pg_roles` lookup for anon/authenticated; mirrors INV-7. |
| RPC-S5 | Every set-pref core RPC locks parent `customer_requests` FOR UPDATE BEFORE any DELETE on its join table. | source-level position check; mirrors INV-9. |
| RPC-S6 | Every mutation DTO contains keys: `ok, request_id, workspace_id, customer_id, event_type, subject_type='customer_request', subject_id=request_id, metadata`. | unit test against captured DTO snapshots. |
| RPC-S7 | `server_gate4a_request_default_list` does NOT appear in mutation-set assertions (read-only RPC). | name allow-list. |
| RPC-S8 | Status slug allow-list in `status_changed.metadata` is exactly `{open, paused, fulfilled, cancelled}`. | grep `_gate4a_safe_status_slug` + unit test. |
| RPC-S9 | DTO `metadata` keys are restricted to the canonical allow-list (see `0059_gate4a_server_function_contracts.md` § Metadata allow-list). Never contains any of: `budget_min, budget_max, min_gross_sqm, max_gross_sqm, area_id, area_slug, feature_tag_id, feature_slug, term_id, slug, name, email, phone, raw, payload, old, new`. | regex over DTO snapshots. |
| RPC-S10 | Array caps in helpers match: areas=64, features=64, vocab=32. | `_gate4a_cap_*()` SELECT check. |
| RPC-S11 | Every SECURITY DEFINER function in Gate 4A RPC pack has `proconfig` containing `search_path=` (empty value). | `SELECT proname FROM pg_proc WHERE (proname LIKE 'server_gate4a\_%' OR proname LIKE '_internal_gate4a\_%' OR proname LIKE '_gate4a\_%') AND prosecdef AND NOT EXISTS (SELECT 1 FROM unnest(proconfig) c WHERE c IN ('search_path=', 'search_path=""', 'search_path=''''')) ` returns zero rows. Mirrors INV-3 / INV-10. |
| RPC-S12 | Exact wrapper count = 14 (13 mutations + 1 default_list). Mirrors INV-8. | `SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON ... WHERE n.nspname='public' AND p.proname LIKE 'server_gate4a\_%'` = 14. |
| RPC-S13 | Every public wrapper is SECURITY DEFINER. Mirrors INV-2. | `pg_proc.prosecdef = true`. |
| RPC-S14 | Vocab category strings used by core RPCs match Gate 4-0 vocabulary_terms allowed categories. For each of the five vocab setters, `pg_get_functiondef` literally contains exactly one of `'purpose'`, `'property_type'`, `'room_count'`, `'floor_preference'`, `'building_age_bucket'` (matching the table suffix). | source-level regex per RPC. |
| RPC-S15 | Every Gate 4A private helper / core RPC has `EXECUTE` revoked from `public, anon, authenticated`. | `aclexplode` audit returns no rows for those grantees. |
| RPC-S16 | Immediate-revoke safety: if 0057 fails to apply (e.g. an invariant raises), wrappers created by 0056 must still NOT be executable by public/anon/authenticated. | runtime: apply only 0052..0056, then assert REST/SQL calls to each wrapper from anon + authenticated return `permission denied for function`. |
| RPC-S17 | **Exact public wrapper name set.** `SELECT array_agg(proname ORDER BY proname) FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='public' AND p.proname LIKE 'server_gate4a\_%' escape '\'` equals exactly the 14-name list in INV-12 (no extra, no missing). Catches typos, stray RPCs, and missing intended RPCs. Mirrors INV-12. |
| RPC-S18 | **Exact private core RPC name set.** Same shape, namespace `private`, prefix `_internal_gate4a_request_`, equals the 13-name list in INV-13. Mirrors INV-13. |
| RPC-S19 | **Gate 1 membership helper signature.** `to_regprocedure('private._internal_is_workspace_member(uuid, uuid)') IS NOT NULL`. Mirrors INV-14. |
| RPC-S20 | **Gate 1 membership helper parameter order smoke.** Runtime: with a fixture workspace `W` and member `U`, `select private._internal_is_workspace_member(W, U)` returns `true`; `select private._internal_is_workspace_member(U, W)` returns `false` (wrong order — values do not resolve to a workspace/member pair). Confirms first arg is workspace_id, second is user_id, matching how `_gate4a_assert_workspace_member` invokes it. |
| RPC-S21 | **Catalog-based SECURITY DEFINER + search_path check.** For every Gate 4A function (public wrappers + private core + private helpers) with `prosecdef=true`, `pg_proc.proconfig` contains exactly one of `search_path=`, `search_path=""`, or `search_path=''''` AND no `search_path=...` entry contains the substring `public` or `private`. Mirrors INV-15. |
| RPC-S22 | **Atomic apply / rollback safety (consolidated migration).** Build the consolidated migration artifact per the README "Mandatory apply shape" (concatenated 0052+0053+0054+0055+0056+0057+0060 with one outer `BEGIN;` / `COMMIT;` and NO inner commits). Append, BEFORE the outer `COMMIT;`, an intentionally failing late invariant: `do $$ begin raise exception 'forced'; end; $$;`. Apply the artifact; the outer transaction must abort and roll back. After rollback, ALL of the following counts must be `0`: (a) `select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and p.proname like 'server_gate4a\_%' escape '\'`; (b) `select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='private' and p.proname like '_internal_gate4a\_%' escape '\'`; (c) `select count(*) from pg_constraint where conname='customer_request_areas_preferred_weight_range_chk'` (when the constraint did not exist pre-apply). Confirms the whole pack is one outer transaction and a late failure rolls back the entire wrapper + core + CHECK surface. |
| RPC-S23 | **No persisted `metadata.no_op`.** After the full app exercises every visibility/status/update no-op path, `select count(*) from public.app_events where event_type like 'customer_request.%' and metadata ? 'no_op'` returns `0`. Server fn must skip `recordEventBestEffort` when DTO carries `metadata.no_op=true`. |
| RPC-S24 | **No persisted `metadata.slug_redacted`.** `select count(*) from public.app_events where event_type='customer_request.status_changed' and (metadata->'from_slug' ? 'slug_redacted' or metadata->'to_slug' ? 'slug_redacted')` returns `0`. Because `set_status` rejects non-approved slugs at the RPC layer, the redaction sentinel must never reach `app_events`. |
| RPC-S25 | **Approved scalar status slugs only.** For every persisted `customer_request.status_changed` row, `metadata->>'from_slug'` and `metadata->>'to_slug'` are jsonb scalars (not objects) and ∈ `{open, paused, fulfilled, cancelled}`. |
| RPC-S26 | **Gate 1 membership helper argument NAME and ORDER.** `select pg_get_function_arguments(to_regprocedure('private._internal_is_workspace_member(uuid, uuid)'))` equals exactly `_workspace_id uuid, _user_id uuid` (after collapsing whitespace, case-insensitive). Mirrors INV-17. Because both args are `uuid`, signature alone cannot prove order; this catches rename / re-order drift. Also confirms `_gate4a_assert_workspace_member` (which calls the helper as `(_workspace_id, _user_id)`) is wired in the correct order. |
| RPC-S27 | **0060 idempotent path requires VALIDATED constraint.** When re-applying 0060 against a database where `customer_request_areas_preferred_weight_range_chk` already exists, the DO block asserts `pg_constraint.convalidated = true`. Test setup: pre-create the constraint with `NOT VALID`, then run 0060; apply must abort with `gate4a.invariant_weight_check_not_validated`. Positive control: pre-create the constraint VALIDATED, then run 0060; apply succeeds as a no-op. |

## Authz / row-derived tests (runtime)

| ID | Scenario | Expected |
|---|---|---|
| RPC-A1 | Owner creates request linked to customer in their workspace. | ok. row visible via private-owner RLS. DTO has `event_type='customer_request.created'`. |
| RPC-A2 | `create` with `_customer_id` from another workspace. | `gate4a.not_workspace_member`. Zero rows inserted. |
| RPC-A3 | `create` with linked customer that is soft-trashed. | `gate4a.customer_trashed`. |
| RPC-A4 | Non-owner workspace member calls `set_status` on workspace-visible request. | `gate4a.not_owner`. |
| RPC-A5 | Non-owner workspace member tries to read a `private` request via `default_list`. | row not returned. |
| RPC-A6 | Non-owner workspace member reads a `workspace`-visibility request via `default_list`. | row returned. |
| RPC-A7 | Platform admin (not workspace member) calls any mutation. | `gate4a.not_workspace_member`. |
| RPC-A8 | Owner removed from workspace between SELECT and mutation; retries update. | `gate4a.not_workspace_member`. |
| RPC-A9 | Owner removed from workspace tries `restore`. | `gate4a.not_workspace_member`. |
| RPC-A10 | Owner still in workspace restores a trashed request. | ok. `deleted_at/by/purge_after` cleared. `status_term_id` preserved. |
| RPC-A11 | Anon role calls any `server_gate4a_*` via REST. | `permission denied for function`. |
| RPC-A12 | Authenticated role (no service-role) calls any `server_gate4a_*`. | `permission denied for function`. |
| RPC-A13 | Service-role calls succeed (positive control). | ok. |
| RPC-A14 | `_gate4a_assert_workspace_member` delegates to `private._internal_is_workspace_member` (Gate 1 helper). | source check + unit test. |

## Create / update tests

| ID | What | Expected |
|---|---|---|
| RPC-C1 | `create` with no `_status_slug`. | Resolves `'open'`; DTO `event_type='customer_request.created'`. |
| RPC-C2 | `create` with `_status_slug='does_not_exist'`. | `gate4a.status_invalid_slug`. |
| RPC-C3 | `create` with `_budget_min > _budget_max`. | `gate4a.budget_range_invalid`. |
| RPC-C4 | `create` with `_min_gross_sqm > _max_gross_sqm`. | `gate4a.sqm_range_invalid`. |
| RPC-U1 | `update` no-op. | DTO `metadata.no_op=true`, `updated_at` unchanged. |
| RPC-U2 | `update` with `_clear_fields=['budget_min']`. | `changed_fields=['budget_min']`. |
| RPC-U3 | `update` with `_clear_fields=['op_type']`. | `gate4a.update_field_invalid`. |
| RPC-U4 | `update` on trashed request. | `gate4a.request_in_trash`. |
| RPC-U5 | `update` by non-owner. | `gate4a.not_owner`. |
| RPC-U6 | `update` `changed_fields` array contains only column names, no values. | snapshot test. |

## Status / visibility / trash / restore tests

| ID | What | Expected |
|---|---|---|
| RPC-ST1 | `set_status('fulfilled')` from `open`. | DTO metadata `{from_slug:'open', to_slug:'fulfilled'}`. |
| RPC-ST2 | `set_status` no-op (same slug). | DTO `metadata.no_op=true`. `updated_at` unchanged. |
| RPC-ST3 | `set_status('paused')` while `'paused'` deprecated. | `gate4a.status_deprecated`. |
| RPC-ST4 | `set_status('foo')`. | `gate4a.status_invalid_slug`. |
| RPC-V1 | `set_visibility` no-op. | DTO `metadata.no_op=true`, `updated_at` unchanged. |
| RPC-V2 | `set_visibility('workspace')` from `private`. | DTO metadata `{from:'private', to:'workspace'}`. |
| RPC-T1 | `trash` happy path. | `deleted_at = now()`, `purge_after = now()+30d`. |
| RPC-T2 | `trash` idempotency. | `gate4a.request_already_trashed`. |
| RPC-T3 | `restore` non-trashed. | `gate4a.request_not_trashed`. |
| RPC-T4 | `restore` preserves `status_term_id`. | snapshot test. |

## set-pref tests

| ID | What | Expected |
|---|---|---|
| RPC-P1 | `set_areas` with 1 preferred + 1 excluded, no overlap. | ok. DTO `{preferred_count:1, excluded_count:1}`. |
| RPC-P2 | `set_areas` with overlap. | `gate4a.areas_overlap`. |
| RPC-P3 | `set_areas` with 65 preferred. | `gate4a.areas_cap_exceeded` (at wrapper). |
| RPC-P4 | `set_areas` weight=101. | `gate4a.area_weight_out_of_range`. |
| RPC-P5 | `set_areas` weight=-1. | `gate4a.area_weight_out_of_range`. |
| RPC-P6 | `set_areas` references soft-deleted area. | `gate4a.area_deleted`. |
| RPC-P7 | `set_features` overlap. | `gate4a.features_overlap`. |
| RPC-P8 | `set_features` 65 required. | `gate4a.features_cap_exceeded`. |
| RPC-P9-purposes | `set_vocab_purposes` with term whose category ≠ `'purpose'`. | `gate4a.vocab_wrong_category`. |
| RPC-P9-property_types | `set_vocab_property_types` with term whose category ≠ `'property_type'`. | `gate4a.vocab_wrong_category`. |
| RPC-P9-room_counts | `set_vocab_room_counts` with term whose category ≠ `'room_count'`. | `gate4a.vocab_wrong_category`. |
| RPC-P9-floor_prefs | `set_vocab_floor_prefs` with term whose category ≠ `'floor_preference'`. | `gate4a.vocab_wrong_category`. |
| RPC-P9-building_age_prefs | `set_vocab_building_age_prefs` with term whose category ≠ `'building_age_bucket'`. | `gate4a.vocab_wrong_category`. |
| RPC-P10 | All 5 vocab setters reject 33 ids. | `gate4a.vocab_cap_exceeded`. |
| RPC-P11 | Concurrent `set_areas` on the same `request_id`. | Second waits on parent lock; final state matches second payload. |
| RPC-P12 | Every set-pref RPC is exactly one transaction. | runtime: kill connection mid-RPC → row counts unchanged. |
| RPC-P13 | `set_areas` metadata contains only `preferred_count` + `excluded_count`. | snapshot test. |
| RPC-P14 | Repeated invocation of any set-pref RPC in the SAME session/transaction succeeds (no temp-table relation-already-exists errors). | runtime: call `set_areas` twice back-to-back in one tx → both succeed. |
| RPC-P15 | **Malformed JSON payload.** `set_areas` called with `_preferred='[{not json'::text::jsonb` (or any non-array jsonb) → typed error `gate4a.payload_invalid` (or PG `invalid_text_representation` at parse boundary). Assert no row in `public.customer_request_areas_preferred` was deleted OR inserted (count snapshot before == count after). |
| RPC-P16 | **Invalid UUID inside JSON array.** `set_areas` called with `_preferred='[{"area_id":"not-a-uuid","weight":50}]'::jsonb` → typed error. Assert pre/post row count unchanged. Same for `set_features`, `set_vocab_*`. |
| RPC-P17 | **Validation happens before delete.** Static check: every set-pref core RPC source has its `delete from public.customer_request_*` AFTER the parsing CTE that resolves `area_id`/`term_id`/`feature_tag_id` and AFTER the cap/overlap/weight validation block. Source-position regex; mirrors the parent-lock check (INV-9) but for parse/validate ordering. |
| RPC-P18 | **DB weight CHECK backstop.** Direct `insert into public.customer_request_areas_preferred(request_id, area_id, weight) values (...,101)` from `service_role` (bypassing the RPC) fails with constraint `customer_request_areas_preferred_weight_range_chk`. Same for `weight=-1`. Confirms 0060 is in effect even for paths that bypass the wrapper. |
| RPC-P19 | **DB weight CHECK does not regress valid writes.** Same direct insert with `weight=0` and `weight=100` succeeds. |

## `default_list` tests

| ID | What | Expected |
|---|---|---|
| RPC-DL1 | Returns owner-private + workspace-visibility rows; never others. | runtime. |
| RPC-DL2 | Excludes requests whose linked customer is soft-trashed. | runtime. |
| RPC-DL3 | DTO only contains `{ok, rows}` — no total count over hidden rows. | DTO shape check. |
| RPC-DL4 | Cross-member privacy: A's private rows not derivable by B via row counts / distinct customer IDs. | runtime. |
| RPC-DL5 | `_limit` clamped to `[1,200]`; `_offset >= 0`. | runtime. |
| RPC-DL6 | Non-member actor → `gate4a.not_workspace_member`. | runtime. |
| RPC-DL7 | Body contains no `auth.uid(` and no `current_user_*`. | source check (covered by INV-4/5). |

## DML-from-client tests

| ID | What | Expected |
|---|---|---|
| RPC-DML1 | Direct `supabase.from('customer_requests').insert(...)` from authenticated client. | RLS denial. |
| RPC-DML2 | Same for every `customer_request_*` join table. | RLS denial. |
| RPC-DML3 | Direct `update`/`delete` denied. | RLS denial. |
| RPC-DML4 | Static scan: no `.functions.ts` / `.tsx` writes to these tables directly. | repo grep. |

## Linter expectations

No new findings beyond the 7 pre-existing items. `server_gate4a_*` and
`_internal_gate4a_*` follow the same `SECURITY DEFINER` + empty
`search_path` attestation pattern as `server_gate3_*`.
