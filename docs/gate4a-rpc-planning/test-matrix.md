# Gate 4A — test matrix (REVIEW ONLY, v2)

Plan only. Implementation tests are written alongside the RPCs.

## Static / contract tests (no DB)

| ID | What | How |
|---|---|---|
| G4A-S1 | `customer-requests.functions.ts` has no static import of `client.server.ts`. | grep + import-boundary test |
| G4A-S2 | `customer-requests.server.ts` is `.server.ts` (blocked from client bundle). | filename rule + boundary test |
| G4A-S3 | No `supabaseAdmin.from('customer_requests')...` write in any client-importable file. | grep |
| G4A-S4 | No `supabase.from('customer_requests').insert/update/delete/upsert` anywhere in client-importable code. | grep |
| G4A-S5 | No `supabaseAdmin.from('customer_request_*')` write outside `customer-requests.server.ts`. | grep |
| G4A-S6 | Every RPC name in `customer-requests.server.ts` matches `^server_gate4a_request_`. | grep |
| G4A-S7 | `recordEventBestEffort` calls use only allow-listed metadata keys per `customer_request.*` event_type. | unit test against allow-list map |
| G4A-S8 | Server fn handlers never construct error messages from `err.message`; they go through `mapGate4aRpcError`. | grep |
| G4A-S9 | `gate4a-ui-errors.ts` maps every code in `gate4a-errors.server.ts` `KNOWN` set. | unit test (set equality) |
| G4A-S10 | **Each `server_gate4a_*` RPC body contains zero references to `auth.uid()`.** | regex over migration SQL |
| G4A-S11 | **Each `server_gate4a_*` RPC body contains zero references to `public.current_user_*`.** | regex over migration SQL |
| G4A-S12 | **Each `server_gate4a_*` RPC: `REVOKE ALL ... FROM PUBLIC, anon, authenticated` + `GRANT EXECUTE ... TO service_role` only.** | grep migration grants |
| G4A-S13 | **No Zod schema in `customer-requests.schemas.ts` declares `_actor_user_id`, `actor_user_id`, `userId`, `owner_user_id`, or `created_by`.** | regex over schema file |
| G4A-S14 | **Each server fn handler binds `actorUserId` from `context.userId`, not from `data`.** | grep `context.userId` per fn |
| G4A-S15 | **Each server handler in `customer-requests.server.ts` issues exactly one `supabaseAdmin.rpc(...)` and zero direct `supabaseAdmin.from(...)` DML on `customer_requests*`.** | AST or grep count per export |
| G4A-S16 | **Each set-pref RPC body contains a `FOR UPDATE` on `customer_requests` ahead of any DELETE/INSERT on its join table.** | regex over migration SQL |
| G4A-S17 | **`status_changed` event metadata can only carry slugs in the approved set `{open,paused,fulfilled,cancelled}`.** | unit test on sanitize allow-list |
| G4A-S18 | **`default_list` is exposed as `server_gate4a_request_default_list` RPC (preferred path).** | grep `.rpc('server_gate4a_request_default_list'`|

## Sanitize / PII-safe tests

| ID | What |
|---|---|
| G4A-Z1 | `recordEventBestEffort` drops keys not in the per-event allow-list. |
| G4A-Z2 | `customer_request.created` metadata is `{}` (no slug, no budget, no customer name). |
| G4A-Z3 | `customer_request.updated.changed_fields` is field-names only; no values. |
| G4A-Z4 | `customer_request.areas_set` contains only `preferred_count` and `excluded_count` integers. |
| G4A-Z5 | `customer_request.features_set` contains only `required_count` and `excluded_count` integers. |
| G4A-Z6 | `customer_request.vocab_set` contains only `category` enum + `count` integer. |
| G4A-Z7 | `customer_request.trashed.reason` is the enum value only; no free text. |
| G4A-Z8 | Error mapper never emits the raw PostgreSQL message; only the matched `gate4a.*` code. |
| G4A-Z9 | `customer_request.status_changed` rejects any slug outside `{open,paused,fulfilled,cancelled}` → degrades to `{ slug_redacted: true }`. |
| G4A-Z10 | **No event metadata anywhere contains** budget, sqm, area IDs/slugs, feature IDs/slugs, vocab IDs/slugs, customer/contact names, email, phone, or raw payload keys. |

## Authz / row-derived authorization tests (runtime, after impl)

| ID | Scenario | Expected |
|---|---|---|
| G4A-A1 | Owner creates request in their workspace. | ok. row visible via private-owner RLS. |
| G4A-A2 | Owner updates own private request. | ok. `updated` event with `changed_fields`. |
| G4A-A3 | **Non-owner workspace member tries to update a workspace-visible request.** | `gate4a.not_owner`. |
| G4A-A4 | Non-owner workspace member tries to read a `private` request. | RLS denies SELECT; list returns 0. |
| G4A-A5 | Non-owner workspace member reads a `workspace`-visibility request. | ok via workspace-visible RLS. Cannot edit (A3). |
| G4A-A6 | Platform admin (not a workspace member) tries `update` / `set_status` / `trash` / `restore`. | `gate4a.not_workspace_member`. No CRM escape hatch. |
| G4A-A7 | Forged actor: client tries to pass `actor_user_id` field in request body. | Schema parse OK (extra key stripped) but server fn ignores it; `actorUserId` is `context.userId`. Static test G4A-S13/14 covers. |
| G4A-A8 | User removed from workspace between SELECT and mutation. | Workspace-member re-check inside RPC raises `gate4a.not_workspace_member`. |
| G4A-A9 | `set_areas` on someone else's request id. | `gate4a.not_owner`. |
| G4A-A10 | **`create` with `customer_id` from another workspace** (actor not in customer's workspace). | `gate4a.not_workspace_member`. No row inserted. |
| G4A-A11 | **Restore allowed only if owner is still an active workspace member.** Owner removed from workspace, then tries restore. | `gate4a.not_workspace_member`. |
| G4A-A12 | Owner restore while still a workspace member. | ok. `status_term_id` preserved; `deleted_at`/`deleted_by`/`purge_after` cleared; `restored` event emitted. |
| G4A-A13 | **Every `server_gate4a_*` RPC: anon role + authenticated role both denied EXECUTE.** | runtime: call as anon/authenticated → permission denied. service_role succeeds. |

## Transaction / atomicity tests

| ID | What | Expected |
|---|---|---|
| G4A-T1 | `set_areas` with mixed valid + 1 deprecated area. | Whole RPC fails with `gate4a.area_deleted`; join-table row counts for that request_id unchanged. |
| G4A-T2 | `set_features` with overlap. | `gate4a.features_overlap` (RPC-level, before trigger backstop); no row change. |
| G4A-T3 | `set_vocab_purposes` with one wrong-category term. | `gate4a.vocab_wrong_category`; no row change. |
| G4A-T4 | **Concurrent `set_areas` on the same request id.** | Parent `FOR UPDATE` serializes; second waits; final state matches second payload. |
| G4A-T5 | RPC succeeds but `recordEventBestEffort` insert fails. | DB row state correct; server fn returns ok; warning logged; row NOT rolled back. |
| G4A-T6 | **Every set-pref RPC (`set_areas` / `set_features` / 5× `set_vocab_*`) locks the parent `customer_requests` row before any DELETE/INSERT.** | Static test G4A-S16 + runtime: revoke FOR UPDATE artificially → concurrent writes still consistent because deletes/inserts run in same tx after lock. |
| G4A-T7 | **Every set-pref operation is exactly one server-fn call = one RPC = one transaction.** | Static G4A-S15 + grep no split `from('customer_request_*').delete()` followed by `.insert()` calls in `customer-requests.server.ts`. |
| G4A-T8 | **`set_areas` rejects weight=101 with `gate4a.area_weight_out_of_range` before any write.** | runtime. |
| G4A-T9 | **`set_areas` rejects weight=-1 with `gate4a.area_weight_out_of_range`.** | runtime. |

## Status / trash / visibility tests

| ID | What |
|---|---|
| G4A-ST1 | `create` resolves `'open'` when no status arg. |
| G4A-ST2 | `set_status('fulfilled')` ok; event `{from_slug:'open', to_slug:'fulfilled'}`. |
| G4A-ST3 | `set_status('does_not_exist')` → `gate4a.status_invalid_slug` (Zod blocks first; if bypassed, RPC raises). |
| G4A-ST4 | Staged deprecated `'paused'`; `set_status('paused')` → `gate4a.status_deprecated`. |
| G4A-ST5 | Trash → `deleted_at` set, `purge_after = now()+30d`, `deleted_by=actor`. Event `customer_request.trashed`. |
| G4A-ST6 | Trash idempotency: second `trash` → `gate4a.request_already_trashed`. |
| G4A-ST7 | Update on trashed → `gate4a.request_in_trash`. |
| G4A-ST8 | Restore preserves `status_term_id`; event `customer_request.restored`. |
| G4A-ST9 | Restore on non-trashed → `gate4a.request_not_trashed`. |
| G4A-ST10 | **`set_visibility` no-op (current==requested):** returns ok; `updated_at` unchanged; **no `app_events` row emitted**; no typed error. |
| G4A-ST11 | `set_visibility` real change: event `{from, to}` emitted; `updated_at` updated. |

## `default_list` leakage tests

| ID | What |
|---|---|
| G4A-DL1 | **`default_list` returns only rows visible to actor: own private + workspace visibility, no others.** |
| G4A-DL2 | **`default_list` excludes requests whose linked customer is soft-trashed.** |
| G4A-DL3 | **`default_list` never returns aggregates / counts over private rows owned by other workspace members.** RPC SQL is reviewed to contain no `count(*) FILTER` over private-foreign rows. |
| G4A-DL4 | **`default_list` does not return any private request IDs through the workspace-readable customer join.** Validate by inserting a private foreign request + querying `default_list` as a different member → row not returned, no derived signal. |
| G4A-DL5 | `default_list` `_limit` clamped to `[1, 200]`; `_offset ≥ 0`. |
| G4A-DL6 | **`default_list` RPC body does not reference `auth.uid()` nor `public.current_user_*`.** Static G4A-S10/S11. |
| G4A-DL7 | `default_list` rejects non-member actor with `gate4a.not_workspace_member`. |

## Linked-customer trash tests

| ID | What |
|---|---|
| G4A-LC1 | Trash linked customer; owner can still `SELECT` the request via `customer_requests_select_owner_private`. |
| G4A-LC2 | `default_list` excludes that request (G4A-DL2 specific case). |
| G4A-LC3 | No admin-variant helper exists that includes trashed-customer rows. |

## Cross-workspace / spoof tests

| ID | What |
|---|---|
| G4A-X1 | Member of workspace A cannot read or mutate a request whose `workspace_id` = B. |
| G4A-X2 | `create({ customer_id })` with customer in workspace B and actor only in A → `gate4a.not_workspace_member`. |
| G4A-X3 | `set_areas` with global area id is allowed if area active. |
| G4A-X4 | **Client request body with `actor_user_id` / `owner_user_id` keys is stripped by Zod and never reaches the RPC.** |

## No client DML tests

| ID | What |
|---|---|
| G4A-DML1 | Direct `supabase.from('customer_requests').insert(...)` from browser → RLS denial. |
| G4A-DML2 | Same for every `customer_request_*` join table. |
| G4A-DML3 | Direct `update`/`delete` on `customer_requests` denied. |
| G4A-DML4 | Static scan: no `.functions.ts` or `.tsx` writes to these tables directly. |

## Runtime DB integration tests (post-impl)

Mirror Gate 3 `gate3-runtime.test.ts`:
- fixture users: owner-A, member-A, member-B, platform-admin, removed-member.
- one fixture customer per workspace.
- full sequence per RPC; assert DTO shape (all required fields present),
  DB state, and emitted `app_events` rows (allow-listed keys only).

## Linter expectations

No new findings; existing 7 pre-existing items remain. `server_gate4a_*`
follows the same `SECURITY DEFINER` attestation pattern as
`server_gate3_*`.
