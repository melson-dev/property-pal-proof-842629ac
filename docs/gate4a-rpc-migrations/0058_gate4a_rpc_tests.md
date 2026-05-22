# Gate 4A — RPC test matrix (REVIEW ONLY)

All tests below are specified for the SQL/RPC layer only. Server-fn
contract tests live in `0059_gate4a_server_function_contracts.md`.
Runtime tests assume the migration above has been applied to dev.

## Static / contract tests (no DB)

| ID | What | How |
|---|---|---|
| RPC-S1 | Every `public.server_gate4a_*` mutation has `_actor_user_id uuid` as arg 1. | `pg_get_function_identity_arguments` regex; mirrors INV-4. |
| RPC-S2 | Every `public.server_gate4a_*` returns `jsonb`. | `pg_proc.prorettype` check; mirrors INV-1. |
| RPC-S3 | No Gate 4A RPC body (public OR private) contains `auth.uid(` or `current_user_*`. | `pg_get_functiondef` regex; mirrors INV-2/3/8. |
| RPC-S4 | Every `public.server_gate4a_*` has `EXECUTE` granted only to `service_role`. | `aclexplode(proacl)` check; mirrors INV-5. |
| RPC-S5 | Every set-pref core RPC locks parent `customer_requests` FOR UPDATE BEFORE any DELETE on its join table. | source-level position check; mirrors INV-7. |
| RPC-S6 | Every mutation DTO contains keys: `ok, request_id, workspace_id, customer_id, event_type, subject_type='customer_request', subject_id=request_id, metadata`. | unit test against captured DTO snapshots. |
| RPC-S7 | `server_gate4a_request_default_list` does NOT appear in mutation-set assertions. | name allow-list. |
| RPC-S8 | Status slug allow-list in `status_changed.metadata` is exactly `{open, paused, fulfilled, cancelled}`. | grep `_gate4a_safe_status_slug` + unit test. |
| RPC-S9 | DTO `metadata` never contains any of: `budget_min, budget_max, min_gross_sqm, max_gross_sqm, area_id, area_slug, feature_tag_id, feature_slug, term_id, slug, name, email, phone, raw, payload, old, new`. | regex over DTO snapshots. |
| RPC-S10 | Array caps in helpers match: areas=64, features=64, vocab=32. | `_gate4a_cap_*()` SELECT check. |

## Authz / row-derived tests (runtime)

| ID | Scenario | Expected |
|---|---|---|
| RPC-A1 | Owner creates request linked to customer in their workspace. | ok. row visible via private-owner RLS. DTO has `event_type='customer_request.created'`. |
| RPC-A2 | `create` with `_customer_id` from another workspace (actor not in that workspace). | `gate4a.not_workspace_member`. Zero rows inserted. |
| RPC-A3 | `create` with linked customer that is soft-trashed. | `gate4a.customer_trashed`. |
| RPC-A4 | Non-owner workspace member calls `set_status` on workspace-visible request. | `gate4a.not_owner`. |
| RPC-A5 | Non-owner workspace member tries to read a `private` request via `default_list`. | row not returned. |
| RPC-A6 | Non-owner workspace member reads a `workspace`-visibility request via `default_list`. | row returned. |
| RPC-A7 | Platform admin (not workspace member) calls any mutation. | `gate4a.not_workspace_member`. No CRM escape hatch. |
| RPC-A8 | Owner removed from workspace between SELECT and mutation; retries update. | `gate4a.not_workspace_member` (re-check inside RPC). |
| RPC-A9 | Owner removed from workspace tries `restore`. | `gate4a.not_workspace_member`. |
| RPC-A10 | Owner still in workspace restores a trashed request. | ok. `deleted_at/by/purge_after` cleared. `status_term_id` preserved. |
| RPC-A11 | Anon role calls any `server_gate4a_*` via REST. | `permission denied for function`. |
| RPC-A12 | Authenticated role (no service-role) calls any `server_gate4a_*`. | `permission denied for function`. |
| RPC-A13 | Service-role calls succeed (positive control). | ok. |

## Create / update tests

| ID | What | Expected |
|---|---|---|
| RPC-C1 | `create` with no `_status_slug`. | Resolves `'open'` to the active term; DTO `event_type='customer_request.created'`. |
| RPC-C2 | `create` with `_status_slug='does_not_exist'`. | `gate4a.status_invalid_slug`. |
| RPC-C3 | `create` with `_budget_min > _budget_max`. | `gate4a.budget_range_invalid`. |
| RPC-C4 | `create` with `_min_gross_sqm > _max_gross_sqm`. | `gate4a.sqm_range_invalid`. |
| RPC-U1 | `update` no-op (all args NULL, no `_clear_fields`). | DTO `metadata.no_op=true`, `updated_at` unchanged, server-fn skips event. |
| RPC-U2 | `update` with `_clear_fields=['budget_min']` when previously non-null. | `changed_fields=['budget_min']`. `budget_min IS NULL` after. |
| RPC-U3 | `update` with `_clear_fields=['op_type']`. | `gate4a.update_field_invalid` (not in clear allow-list). |
| RPC-U4 | `update` on trashed request. | `gate4a.request_in_trash`. |
| RPC-U5 | `update` by non-owner. | `gate4a.not_owner`. |
| RPC-U6 | `update` `changed_fields` array contains only column names, no values. | snapshot test. |

## Status / visibility / trash / restore tests

| ID | What | Expected |
|---|---|---|
| RPC-ST1 | `set_status('fulfilled')` from `open`. | DTO metadata `{from_slug:'open', to_slug:'fulfilled'}`. |
| RPC-ST2 | `set_status` no-op (same slug). | DTO `metadata.no_op=true`. `updated_at` unchanged. |
| RPC-ST3 | `set_status('paused')` while `'paused'` is deprecated. | `gate4a.status_deprecated`. |
| RPC-ST4 | `set_status('foo')`. | `gate4a.status_invalid_slug`. |
| RPC-V1 | `set_visibility` no-op (current == requested). | DTO `metadata.no_op=true`. `updated_at` unchanged. **No app_events row emitted by server fn (asserted at server-fn layer).** |
| RPC-V2 | `set_visibility('workspace')` from `private`. | DTO metadata `{from:'private', to:'workspace'}`. |
| RPC-T1 | `trash` happy path. | `deleted_at = now()`, `deleted_by = actor`, `purge_after = now()+30d`. |
| RPC-T2 | `trash` idempotency (already trashed). | `gate4a.request_already_trashed`. |
| RPC-T3 | `restore` non-trashed. | `gate4a.request_not_trashed`. |
| RPC-T4 | `restore` preserves `status_term_id`. | snapshot test. |

## set-pref tests

| ID | What | Expected |
|---|---|---|
| RPC-P1 | `set_areas` with 1 preferred + 1 excluded, no overlap. | ok. DTO `{preferred_count:1, excluded_count:1}`. |
| RPC-P2 | `set_areas` with overlap (same area_id in both). | `gate4a.areas_overlap`. No row change. |
| RPC-P3 | `set_areas` with 65 preferred. | `gate4a.areas_cap_exceeded` (at wrapper). |
| RPC-P4 | `set_areas` weight=101. | `gate4a.area_weight_out_of_range`. |
| RPC-P5 | `set_areas` weight=-1. | `gate4a.area_weight_out_of_range`. |
| RPC-P6 | `set_areas` references soft-deleted area. | `gate4a.area_deleted`. |
| RPC-P7 | `set_features` overlap. | `gate4a.features_overlap`. |
| RPC-P8 | `set_features` 65 required. | `gate4a.features_cap_exceeded`. |
| RPC-P9 | `set_vocab_purposes` with a term from another category. | `gate4a.vocab_wrong_category`. |
| RPC-P10 | All 5 vocab setters reject 33 ids. | `gate4a.vocab_cap_exceeded`. |
| RPC-P11 | Concurrent `set_areas` on the same `request_id`. | Second waits on parent lock; final state matches second payload. |
| RPC-P12 | Every set-pref RPC is exactly one transaction (one connection, no autocommit between delete and insert). | runtime: kill connection mid-RPC → row counts unchanged. |
| RPC-P13 | `set_areas` metadata contains only `preferred_count` + `excluded_count`. | snapshot test. |

## `default_list` tests

| ID | What | Expected |
|---|---|---|
| RPC-DL1 | Returns owner-private + workspace-visibility rows; never others. | runtime. |
| RPC-DL2 | Excludes requests whose linked customer is soft-trashed. | runtime. |
| RPC-DL3 | No total count over hidden rows is returned (DTO only contains `rows`). | DTO shape check. |
| RPC-DL4 | Two members of the same workspace: private rows of member A NOT visible to member B and not derivable via row counts or distinct customer IDs. | runtime: A creates 1 private + 1 workspace; B's `default_list` returns only the workspace row. |
| RPC-DL5 | `_limit` clamped to `[1,200]`; `_offset >= 0`. | runtime. |
| RPC-DL6 | Non-member actor → `gate4a.not_workspace_member`. | runtime. |
| RPC-DL7 | Body contains no `auth.uid(` and no `current_user_*`. | source check (covered by INV-2/3). |

## DML-from-client tests

| ID | What | Expected |
|---|---|---|
| RPC-DML1 | Direct `supabase.from('customer_requests').insert(...)` from authenticated client. | RLS denial. |
| RPC-DML2 | Same for every `customer_request_*` join table. | RLS denial. |
| RPC-DML3 | Direct `update`/`delete` denied. | RLS denial. |
| RPC-DML4 | Static scan: no `.functions.ts` or `.tsx` writes to these tables directly. | repo grep. |

## Linter expectations

No new findings beyond the 7 pre-existing items. `server_gate4a_*` and
`_internal_gate4a_*` follow the same `SECURITY DEFINER` + `search_path`
attestation pattern as `server_gate3_*`.
