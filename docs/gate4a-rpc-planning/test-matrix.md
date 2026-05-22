# Gate 4A — test matrix (REVIEW ONLY)

Plan only. Implementation tests are written alongside the RPCs.

## Static / contract tests (no DB)

| ID | What | How |
|---|---|---|
| G4A-S1 | `customer-requests.functions.ts` has no static import of `client.server.ts`. | grep + import-boundary test |
| G4A-S2 | `customer-requests.server.ts` is `.server.ts` (blocked from client bundle). | filename rule + boundary test |
| G4A-S3 | No `supabaseAdmin.from('customer_requests')...` write in any client-importable file. | grep |
| G4A-S4 | No `supabase.from('customer_requests').insert/update/delete/upsert` in any client-importable file. | grep |
| G4A-S5 | No `supabaseAdmin.from('customer_request_*')` write outside `customer-requests.server.ts`. | grep |
| G4A-S6 | Every RPC name in `customer-requests.server.ts` matches `^server_gate4a_request_`. | grep |
| G4A-S7 | Every `recordEventBestEffort` call uses only allow-listed metadata keys for the matching event_type (extend `app-events.server.ts` allow-list). | unit test against the allow-list map |
| G4A-S8 | Server fn handlers never construct error messages from `err.message`; they go through `mapGate4aRpcError`. | grep |
| G4A-S9 | `gate4a-ui-errors.ts` maps every code in `gate4a-errors.server.ts` `KNOWN` set. | unit test (set equality) |

## Sanitize / PII-safe tests

| ID | What |
|---|---|
| G4A-Z1 | `recordEventBestEffort` drops keys not in the per-event allow-list (`customer_request.*`). |
| G4A-Z2 | `customer_request.created` metadata is `{}` (no slug, no budget, no customer name). |
| G4A-Z3 | `customer_request.updated.changed_fields` is field-names only; no values. |
| G4A-Z4 | `customer_request.areas_set` contains only `preferred_count` and `excluded_count` numbers. No UUIDs, names, slugs. |
| G4A-Z5 | `customer_request.features_set` analog. |
| G4A-Z6 | `customer_request.vocab_set` contains only `category` (enum) + `count` (int). |
| G4A-Z7 | `customer_request.trashed.reason` is the enum value only. No free text. |
| G4A-Z8 | Error mapper never emits the raw PostgreSQL message; only the matched `gate4a.*` code. |

## Authz / row-derived authorization tests (runtime, after impl)

| ID | Scenario | Expected |
|---|---|---|
| G4A-A1 | Owner creates request in their workspace. | ok. row visible via private-owner RLS. |
| G4A-A2 | Owner updates own private request. | ok. `updated` event with `changed_fields`. |
| G4A-A3 | Non-owner workspace member tries to update a workspace-visible request. | `gate4a.not_owner`. |
| G4A-A4 | Non-owner workspace member tries to read a `private` request. | RLS denies SELECT; list returns 0. |
| G4A-A5 | Non-owner workspace member reads a `workspace`-visibility request. | ok via workspace-visible RLS. Cannot edit (A3). |
| G4A-A6 | Platform admin (not a member of workspace) tries `update`, `set_status`, `trash`, `restore`. | `gate4a.not_workspace_member` (no CRM escape hatch). |
| G4A-A7 | Actor X spoofs `_actor_user_id = Y` (cross-workspace) by passing a forged uuid. | Server fn binds `_actor_user_id` from auth middleware context, NOT from request body. Static test asserts no `_actor_user_id` key in any Zod schema. |
| G4A-A8 | User removed from workspace between SELECT and mutation. | Mutation lock + `_internal_is_workspace_member` re-check raises `gate4a.not_workspace_member`. |
| G4A-A9 | `set_areas` on someone else's request id (different workspace). | `gate4a.not_owner` (owner check fails before workspace check would). |

## Transaction / atomicity tests

| ID | What | Expected |
|---|---|---|
| G4A-T1 | `set_areas` with mixed valid + 1 deprecated area. | Whole RPC fails with `gate4a.area_deleted`; row count for that request_id in both join tables unchanged. |
| G4A-T2 | `set_features` with overlap (one id in both required + excluded). | `gate4a.features_overlap`; no row change. |
| G4A-T3 | `set_vocab_purposes` with one wrong-category term. | `gate4a.vocab_wrong_category`; no row change. |
| G4A-T4 | Concurrent `set_areas` on the same request id. | Parent `FOR UPDATE` serializes; second waits for first; final state matches second payload. |
| G4A-T5 | RPC succeeds, but `recordEventBestEffort` insert fails (simulate by revoking grant in test scratch). | DB row state is correct; server fn still returns ok; warning logged. No row rolled back. |

## Status / trash tests

| ID | What |
|---|---|
| G4A-ST1 | `create` with no payload status resolves `'open'`. |
| G4A-ST2 | `set_status('fulfilled')` succeeds when slug active. Event `{from:'open',to:'fulfilled'}`. |
| G4A-ST3 | `set_status('does_not_exist')` → `gate4a.status_invalid_slug`. |
| G4A-ST4 | Stage a deprecated `'paused'` term; `set_status('paused')` → `gate4a.status_deprecated`. |
| G4A-ST5 | Trash → row.deleted_at set, purge_after = now+30d, deleted_by=actor. Event `customer_request.trashed`. |
| G4A-ST6 | Trash idempotency: second `trash` → `gate4a.request_already_trashed`. |
| G4A-ST7 | Update on trashed → `gate4a.request_in_trash`. |
| G4A-ST8 | Restore preserves status_term_id; event `customer_request.restored`. |
| G4A-ST9 | Restore on non-trashed → `gate4a.request_not_trashed`. |

## Linked-customer trash tests

| ID | What |
|---|---|
| G4A-LC1 | Trash the linked customer; owner can still `SELECT` the request via `customer_requests_select_owner_private`. |
| G4A-LC2 | `default_list` (server-fn helper) excludes that request because of the `customers.deleted_at IS NOT NULL` join filter. |
| G4A-LC3 | A custom `listAll` (admin-view) would include it; ensure no such helper exists. |

## Cross-workspace / spoof tests

| ID | What |
|---|---|
| G4A-X1 | Member of workspace A cannot read or mutate a request whose `workspace_id` = B. Both private and workspace policies require workspace membership. |
| G4A-X2 | `create({ customer_id })` where customer belongs to workspace B but actor only in A → `gate4a.not_workspace_member`. |
| G4A-X3 | `set_areas` with `area_id` from a workspace-foreign area is allowed (areas are global), provided the area is active. Trigger validation already ensures non-deleted. |

## No client DML tests

| ID | What |
|---|---|
| G4A-DML1 | Direct `supabase.from('customer_requests').insert(...)` from the browser returns RLS denial (no INSERT policy). |
| G4A-DML2 | Same for every `customer_request_*` join table. |
| G4A-DML3 | Direct `update`/`delete` on `customer_requests` denied. |
| G4A-DML4 | Static scan: no `.functions.ts` or `.tsx` file writes to these tables directly. |

## Runtime DB integration tests (post-impl)

Mirror Gate 3 `gate3-runtime.test.ts` structure:
- one fixture user per role (owner-A, workspace-member-A, member-B, platform-admin)
- one fixture customer per workspace
- create, update, set_visibility, set_status, trash, restore, set_areas,
  set_features, set_vocab_* sequences
- assert returned shape, DB state, and emitted `app_events` rows (counts + allow-listed keys only).

## Linter expectations

No new findings; reuse existing pre-existing 7 (RLS-enabled-no-policy x2,
public bucket warn, SECURITY DEFINER warns x4). No new SECURITY DEFINER
function should add a new warn — the `current_user_*` pattern is already
covered by the existing helpers; `server_gate4a_*` follows the same
attestation pattern as the `server_gate3_*` set.
