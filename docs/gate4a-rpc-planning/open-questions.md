# Gate 4A — RPC planning open questions (RESOLVED)

All open questions are now resolved per Codex tightening. Recorded here
for the audit trail.

| # | Question | Resolution |
|---|---|---|
| Q1.a | Broad `_payload jsonb` vs explicit typed args for core fields. | **Explicit narrow typed args for all core mutation fields.** `jsonb` only for UUID arrays / `{uuid,weight}` pairs and the returned DTO. |
| Q1.b | `set_areas` payload shape. | Two args: `_preferred jsonb` (`[{area_id, weight 0..100}]`) and `_excluded jsonb` (`[uuid]`). |
| Q1.c | Five `set_vocab_*` RPCs vs one parametric. | **Five separate RPCs.** Typed at SQL level; trigger-friendly. |
| Q2  | `default_list` strategy. | **RPC preferred** (`server_gate4a_request_default_list`). Server-side authenticated select kept as a secondary option with strict constraints; preferred shipping path = RPC. |
| Q3  | Status slug in event metadata. | **Allowed only for approved slugs** `{open, paused, fulfilled, cancelled}`. Anything else → `{ "slug_redacted": true }`. |
| Q4  | Event insertion model. | **Best-effort post-RPC**, Gate 3 parity. Server fn passes DTO `metadata` straight through (already PII-safe). |
| Q5  | Typed error catalog. | `gate4a.<snake_case>` via `RAISE EXCEPTION USING ERRCODE='P0001'`. Server-fn mapper extracts prefix; unknown → `gate4a.internal_error`. |
| Q6  | `set_visibility` no-op. | **Return ok, emit no event, do not update `updated_at`.** No typed error. DTO carries `metadata.no_op = true` so server fn skips `recordEventBestEffort`. |
| Q7  | Restore role. | **Owner can restore** as long as they are still an active workspace member. No admin escape hatch. Restore clears `deleted_at` / `deleted_by` / `purge_after` and preserves `status_term_id`. |
| Q8  | `set_areas` weight bounds. | **`0..100` only**, no negatives. Schema invariant migration (separate PR) will add `CHECK (weight BETWEEN 0 AND 100)`. RPC validates before write; out-of-range → `gate4a.area_weight_out_of_range`. |
| Q9  | Max array sizes. | Confirmed: 64 areas (preferred/excluded), 64 features (required/excluded), 32 vocab term ids per category. |
| Q10 | Linked-customer trash behavior. | Soft-trash of customer does not revoke owner read; `default_list` excludes such rows. No admin "include trashed customer" helper in v1. |
| Q11 | `app_events.workspace_id` for `customer_request.*`. | Always populated from `customer_requests.workspace_id`; returned by RPC DTO. |
| Q12 | Subject typing. | `subject_type = 'customer_request'`, `subject_id = request_id`. |
| Q13 | DTO shape uniformity. | Every mutation DTO returns `request_id`, `workspace_id`, `customer_id`, `event_type`, `subject_type`, `subject_id`, `metadata`. `metadata` already PII-safe. |
| Q14 | Parent lock requirement for set-pref RPCs. | **Every** `set_*` RPC (`set_areas`, `set_features`, all five `set_vocab_*`) MUST `SELECT ... FOR UPDATE` the parent `customer_requests` row first, authorize from the loaded row, validate inputs, then delete+insert the full set in the same transaction. RPC checks overlap before the trigger backstop. **No split Supabase REST calls** anywhere in client-importable code. |
| Q15 | Actor source. | **Hard rule: server fns never accept or forward a client-supplied `_actor_user_id`.** Always sourced from `requireSupabaseAuth` `context.userId`. Static test asserts no actor-like field exists in any Zod schema. |
| Q16 | Approved metadata fields. | Allow-list only: visibility enum, trash reason enum, approved status slugs, counts (integers), `category` enum, `changed_fields` array of column names. **Disallowed:** budget, sqm, area IDs/slugs, feature IDs/slugs, vocab selections, customer/contact names, email, phone, free text, raw payloads. |

## Readiness

All decisions locked. Implementation order (next PR, separate scope —
not in this planning pack):

1. SQL migration: `private._internal_gate4a_*` + `public.server_gate4a_*`
   (one file). Includes the `customer_request_areas_preferred.weight`
   `CHECK (weight BETWEEN 0 AND 100)` schema invariant.
2. `app-events.server.ts` allow-list extension for the 9 event types,
   restricted per Q3 / Q16.
3. `customer-requests.{schemas,functions,server}.ts` + error mapper + UI
   error map.
4. Static + sanitize tests, then runtime DB integration tests.
5. UI work — out of scope for Gate 4A SQL/RPC.

Stop here. Ready for Codex re-review of the planning pack, then for Gate
4A review-only SQL/RPC docs.
