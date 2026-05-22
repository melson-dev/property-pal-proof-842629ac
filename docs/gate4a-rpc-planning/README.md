# Gate 4A — RPC / server-function planning (REVIEW ONLY)

**Status:** REVIEW ONLY. No SQL applied. No RPC implemented. No server function
implemented. Nothing copied to `supabase/migrations/`. No UI change. No Gate 4B
Properties. No Customer Memory. No Activities. No `customer_request.*` events
emitted.

## Prereqs in place (dev)

- `customer_requests` table + 9 join tables applied (Gate 4A schema).
- `customer_request_status` seed: `open`, `paused`, `fulfilled`, `cancelled`.
- `app_events_event_type_check` accepts the 9 `customer_request.*` event types.
- DB triggers already enforce:
  - status term category + non-deprecated (`tg_customer_requests_validate_status`)
  - join-table area / vocab / feature_tag validity + non-deprecated/non-soft-deleted
    (`tg_cr_join_validate_area`, `tg_cr_join_validate_vocab`,
    `tg_cr_join_validate_feature_tag`)
  - preferred ↔ excluded overlap rejection for areas and features
    (`tg_cr_areas_overlap_guard`, `tg_cr_features_overlap_guard`)
  - area hierarchy (`tg_areas_enforce_hierarchy`)
- `customer_requests` and all 9 join tables: **no client DML grants**; SELECT
  via RLS only. Writes will land via `SECURITY DEFINER` `server_*` RPCs called
  from server functions only.

## Documents in this planning pack

- `README.md` — this file. Architecture, authz, transactions, events, list strategy.
- `rpc-contracts.md` — every planned `server_*` RPC signature, error catalog,
  per-RPC pre-conditions / post-conditions / app_events emission.
- `server-functions.md` — TanStack `createServerFn` wrappers, Zod schemas,
  file boundary, error mapping.
- `test-matrix.md` — RLS, authz, atomicity, overlap, deprecated, PII-safety,
  cross-workspace spoof, default-list trash exclusion.
- `open-questions.md` — decisions Codex must approve before implementation.

## Recommended architecture (summary)

### Layering

```
client (.tsx)
  └── server fn (createServerFn, src/lib/customer-requests.functions.ts)
        └── zod parse + map → server handler (src/lib/customer-requests.server.ts)
              └── exactly ONE SQL call:  supabaseAdmin.rpc('server_gate4a_<verb>', { _actor_user_id, ... })
                    └── SECURITY DEFINER RPC in public schema
                          └── inner private._internal_gate4a_<verb>(...)  (per Gate 3 pattern)
                                └── pg_advisory_xact_lock + row lock + INSERT/UPDATE + join-table replace + audit hand-off
```

This mirrors the Gate 3 `server_gate3_*` / `_internal_gate3_*` split. Reasons:

- Public `server_*` is the only API surface granted to `service_role`; it does
  the parameter type checks and forwards to the private function.
- Private `_internal_*` holds the actual business logic with `SET search_path=''`
  and `SECURITY DEFINER`.
- Server functions are the **only** place that holds the service-role client.
  Client-importable code (`.functions.ts`) dynamically imports the `.server.ts`
  handler inside the `.handler(...)` callback so the service-role client
  never reaches the browser bundle.

### Why service-role-only RPCs

- `customer_requests` and all 9 join tables grant **no** INSERT/UPDATE/DELETE
  to `authenticated`/`anon`. Authenticated reads go through the existing
  visibility-aware RLS. All writes flow through `SECURITY DEFINER` RPCs.
- This keeps the visibility / owner-only rules in one place (the RPC), and
  avoids relying on per-table WITH CHECK policies for write authorization
  (which would have to re-derive owner from `auth.uid()` and would conflict
  with the "row-derived authorization" rule below).

### Authorization model

Every mutation RPC accepts an **explicit** `_actor_user_id uuid`. The RPC
**never** calls `auth.uid()` and **never** calls any `public.current_user_*`
helper.

**Hard server-function rule:** `_actor_user_id` is ALWAYS bound from
`requireSupabaseAuth` `context.userId`. Server functions never accept or
forward a client-supplied actor field; Zod schemas never declare an actor
key. See `server-functions.md` ("Hard rule: actor source") + tests
G4A-S13 / S14 / X4.

Per-mutation authz contract:

1. **`create`** — `SELECT workspace_id, deleted_at FROM customers
   WHERE id=_customer_id FOR SHARE`. Authz:
   `_actor_user_id` must be a workspace member of `workspace_id`
   (`private._internal_is_workspace_member`). Customer must not be
   soft-deleted. `owner_user_id := _actor_user_id`. `visibility` defaults
   to `'private'`.

2. **Existing-row mutations** (`update`, `set_visibility`, `set_status`,
   `trash`, all `set_areas` / `set_features` / `set_vocab_*`) — load
   `customer_requests` row by id with `SELECT ... FOR UPDATE`, then:
   - `deleted_at IS NOT NULL` → `gate4a.request_in_trash`.
   - `owner_user_id <> _actor_user_id` → `gate4a.not_owner`.
   - re-verify workspace membership of loaded `workspace_id` (defense in
     depth).
   - **No platform-admin escape hatch.**
   - `visibility='workspace'` grants read-only access only.

3. **`restore`** — owner-only, provided owner is still an active
   workspace member. Loaded with `SECURITY DEFINER` `FOR UPDATE` because
   RLS does not expose trashed rows to the client. Clears `deleted_at`,
   `deleted_by`, `purge_after`; preserves `status_term_id`.

4. **Reads** — single-row reads handled by existing RLS
   (`customer_requests_select_owner_private` /
   `customer_requests_select_workspace_visible`). List read is the
   `default_list` RPC (see below) — preferred over a client-side select.

### Transaction model

- Each mutation is one RPC call ⇒ one transaction. **No split Supabase
  REST chains** (no client-side `.delete()` followed by `.insert()`).
- Every set-pref RPC (`set_areas`, `set_features`, all five
  `set_vocab_*`) MUST:
  1. `SELECT ... FOR UPDATE` on the parent `customer_requests` row first
     (deadlock-safe ordering).
  2. Authorize from the loaded row (owner + still workspace member +
     not trashed).
  3. Validate inputs (existence, deprecation, category, overlap,
     `weight ∈ [0,100]`) **before** any write — reject overlap in the
     RPC ahead of the DB trigger backstop.
  4. `DELETE` from the affected join table(s) for `request_id`.
  5. `INSERT` the new rows.
  6. Triggers re-verify category / deprecation / overlap as a backstop.
  7. Return the standard DTO; server fn emits the event best-effort.

### Status handling

- `create` resolves `status_term_id` from `vocabulary_terms` where
  `category='customer_request_status' AND slug='open' AND deprecated_at IS NULL`.
  Missing → `gate4a.status_seed_missing`.
- `set_status` accepts `_to_status_slug text` constrained at the Zod
  layer to the approved set `{open, paused, fulfilled, cancelled}`. RPC
  re-resolves and raises `gate4a.status_invalid_slug` or
  `gate4a.status_deprecated` before any write.
- `restore` does **not** change `status_term_id`.

### Trash / restore behavior

- `trash`: sets `deleted_at=now()`, `deleted_by=_actor_user_id`,
  `purge_after=now() + interval '30 days'`. Idempotent guard:
  `gate4a.request_already_trashed` on re-trash.
- `restore`: owner-only; owner must still be an active workspace member;
  clears `deleted_at` / `deleted_by` / `purge_after`; preserves
  `status_term_id`. Idempotent guard:
  `gate4a.request_not_trashed`.
- **Linked-customer trash** does not revoke owner read on the request
  itself. `default_list` excludes such rows.

### Preference validation & weight bounds

- `set_areas`: every `area_id` exists with `deleted_at IS NULL`;
  preferred/excluded disjoint; **each `weight` is an integer in
  `[0, 100]`** (no negative weights — meaning undefined in v1).
  A separate schema-invariant migration (not in this planning pack) will
  add `CHECK (weight BETWEEN 0 AND 100)` on
  `customer_request_areas_preferred.weight`. The RPC validates the same
  bound before writing.
- `set_features`: feature tags exist and non-deprecated;
  required/excluded disjoint.
- `set_vocab_*`: each `term_id` exists with the matching `category` and
  `deprecated_at IS NULL`.

All RPCs validate before insert so they can raise the typed error
catalog instead of bubbling raw `check_violation` /
`foreign_key_violation`.

### Payload shape

DB stores join-table data; API accepts arrays of UUIDs (or
`{ uuid, weight }` pairs) grouped by set. Bounded:
≤64 areas/features per subset, ≤32 vocab terms per category.

### `app_events` emission

All 9 event types are CHECK-allow-listed. Per scope, metadata is
**PII-safe** and built inside the RPC against the per-event allow-list:

- `customer_request.created` — `{}`.
- `customer_request.updated` — `{ "changed_fields": [...field names...] }`.
- `customer_request.visibility_changed` — `{ "from": "<enum>", "to": "<enum>" }`
  (visibility enum values, not PII). No event on no-op.
- `customer_request.status_changed` — `{ "from_slug": "...", "to_slug": "..." }`
  where each slug is in the approved set
  `{open, paused, fulfilled, cancelled}`. Anything else collapses to
  `{ "slug_redacted": true }`.
- `customer_request.trashed` — `{ "reason": "<trash_reason enum>" }`.
- `customer_request.restored` — `{}`.
- `customer_request.areas_set` — `{ "preferred_count", "excluded_count" }`.
- `customer_request.features_set` — `{ "required_count", "excluded_count" }`.
- `customer_request.vocab_set` — `{ "category": "<enum>", "count": N }`.

**Disallowed in any event metadata:** budget, sqm, area IDs/slugs,
feature IDs/slugs, vocab IDs/slugs, customer/contact names, email,
phone, free text, raw payloads.

Strict vs best-effort:

- All `customer_request.*` events are **best-effort post-RPC** (Gate 3
  parity). RPC succeeds/fails atomically; audit `INSERT` is a separate
  call from the server fn. `set_visibility` no-op carries
  `metadata.no_op = true` in the DTO and the server fn skips the audit
  insert.

### Read / list strategy

- Single-row reads: existing RLS.
- **List reads = `server_gate4a_request_default_list` RPC (preferred).**
  See `rpc-contracts.md` §10. Rationale:
  - one auditable surface for the leakage rules;
  - explicit `_actor_user_id`; never calls `auth.uid()` /
    `public.current_user_*`;
  - guaranteed exclusion of rows linked to trashed customers;
  - guarantees no aggregate / count over hidden private rows owned by
    other users;
  - prevents leaking private request IDs through workspace-readable
    customers.
- **Secondary option (not preferred):** server-side authenticated
  (RLS-bound) select. Allowed only with strict constraints documented
  in `rpc-contracts.md` §10. Preferred shipping path = the RPC.
- **Important:** there is still no helper that surfaces *counts of
  private Talep* through a customer-row join visible to non-owners. The
  `customers` list / detail MUST NOT include any private Talep count or
  derived signal.

### Why no `service_role` exposure in client-importable files

Same pattern as Gate 3:

- `src/lib/customer-requests.server.ts` holds the
  `supabaseAdmin.rpc(...)` calls; import-protected from the client
  bundle.
- `src/lib/customer-requests.functions.ts` defines `createServerFn`,
  dynamically imports `./customer-requests.server` inside
  `.handler(...)`, parses input with Zod, and returns a sanitized DTO.

The client only ever imports `*.functions.ts`, which becomes an RPC
stub in the browser bundle. `_actor_user_id` is always sourced from
`context.userId`.

## Out of scope (must remain true after this plan is approved)

- No RPC implemented in this PR.
- No `supabase/migrations/` change in this PR.
- No UI change.
- No `customer_request.*` event emitted in this PR.
- No Gate 4B Properties, Customer Memory, or Activities work.
- No new helper view, no new RLS, no new grant, no new policy in this PR.
- No client DML on `customer_requests` or any join table.

## Readiness

Ready for Codex review. Stop here.
