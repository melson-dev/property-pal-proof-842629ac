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
**never** calls `auth.uid()` for end-user authz. (`auth.uid()` is fine for
internal Postgres helpers like `current_user_is_workspace_member` only when
they're being used from RLS at SELECT time, not inside service-role RPCs.)

Per-mutation authz contract:

1. **`create`** — derive `workspace_id` from the linked `customers.workspace_id`
   row (loaded with `FOR UPDATE` on the customer? no — `FOR SHARE` is enough
   to prevent the customer being soft-deleted concurrently). Authz:
   `_actor_user_id` must be a workspace member of that workspace (use
   `private._internal_is_workspace_member(_workspace_id, _actor_user_id)`).
   Customer must not be soft-deleted at `create` time. `owner_user_id` is
   set to `_actor_user_id`. `visibility` defaults to `'private'`.

2. **Existing-row mutations** (`update`, `set_visibility`, `set_status`,
   `trash`, `restore`, all `set_areas` / `set_features` / `set_vocab_*`) —
   load `customer_requests` row by id with `SELECT ... FOR UPDATE`, then:
   - if `deleted_at IS NOT NULL` and the operation is anything other than
     `restore`, raise `gate4a.request_in_trash`.
   - if `owner_user_id <> _actor_user_id`, raise `gate4a.not_owner`.
   - verify `_actor_user_id` is still a workspace member of the loaded
     `workspace_id` (defense in depth — user could have been removed since).
   - **platform admin has NO escape hatch** for CRM data. The RPC does not
     check `current_user_is_platform_admin()` and does not grant override.
   - `visibility='workspace'` grants read-only access only. Editing still
     requires `owner_user_id = _actor_user_id`.

3. **Reads** — handled by existing RLS (`customer_requests_select_owner_private`
   and `customer_requests_select_workspace_visible`). No read RPC needed.

### Transaction model

- Each mutation is one RPC call ⇒ one transaction. No split REST chains.
- Mutations that replace a join-table set (`set_areas`, `set_features`,
  every `set_vocab_*`) execute in one transaction that:
  1. `SELECT ... FOR UPDATE` on the parent `customer_requests` row (locks
     ordering: parent first to avoid deadlocks).
  2. `DELETE` from the affected join table(s) for `request_id`.
  3. `INSERT` the new rows.
  4. Trigger functions enforce category, deprecation, and overlap on each
     inserted row.
  5. Emit `customer_request.<kind>_set` / `vocab_set` event (best-effort, see
     below).
- For `set_areas`, both preferred and excluded subsets are replaced in the
  same transaction. The overlap guard triggers handle ordering safely.
- For `set_features`, both required and excluded subsets are replaced in the
  same transaction.

### Status handling

- `create` accepts no `status_slug` from the client. It resolves
  `vocabulary_terms` with `category='customer_request_status'`,
  `slug='open'`, `deprecated_at IS NULL` and writes that id into
  `status_term_id`. If `open` is missing or deprecated, raise
  `gate4a.status_seed_missing` (treated as a server config error).
- `set_status` accepts `_to_status_slug` (text). It resolves the active term
  the same way and writes it. Trigger
  `tg_customer_requests_validate_status` already rejects deprecated terms
  and wrong category, but the RPC raises a typed `gate4a.status_invalid_slug`
  / `gate4a.status_deprecated` first for a clean error contract.
- `restore` does **not** change `status_term_id`.

### Trash / restore behavior

- `trash`: sets `deleted_at=now()`, `deleted_by=_actor_user_id`,
  `purge_after=now() + interval '30 days'`. Idempotent: if already trashed,
  raise `gate4a.request_already_trashed`.
- `restore`: clears `deleted_at`, `deleted_by`, `purge_after`. Preserves
  `status_term_id`. Idempotent: if not trashed, raise `gate4a.request_not_trashed`.
- **Linked-customer trash:** the request row's RLS still references
  `customer_requests.owner_user_id` and `workspace_id` — the linked customer
  being trashed does **not** revoke owner read access on the request itself.
  This matches the requirement.
- **`default_list`** (server-side query, not an RPC — see below) **does**
  exclude requests whose linked customer is trashed.

### Preference validation

- `set_areas`: every `area_id` must exist and have `deleted_at IS NULL`.
  Preferred and excluded sets must be disjoint (enforced again by trigger).
- `set_features`: every `feature_tag_id` must exist and have
  `deprecated_at IS NULL`. Required and excluded sets must be disjoint.
- Every `set_vocab_*`: every `term_id` must exist with the correct
  `category` and `deprecated_at IS NULL`.
  - `set_vocab_property_types` → category `property_type`
  - `set_vocab_room_counts` → category `room_count`
  - `set_vocab_purposes` → category `purpose`
  - `set_vocab_building_age_prefs` → category `building_age`
  - `set_vocab_floor_prefs` → category `floor_pref`
- RPCs validate **before** inserting so that we can return a typed error
  (`gate4a.area_deleted`, `gate4a.feature_deprecated`, `gate4a.vocab_deprecated`,
  `gate4a.vocab_wrong_category`) instead of relying on a raw
  `check_violation`/`foreign_key_violation` bubble.

### Payload shape

- The DB stores join-table data; the API accepts arrays of UUIDs grouped by
  set (`preferred`, `excluded`, `required`). This is justified: replacing a
  small bounded set in one call is the right unit of work; per-row REST
  insert/delete would create the exact "split transaction REST chains" the
  scope explicitly prohibits.

### `app_events` emission

All 9 event types are allow-listed by CHECK. Per scope, metadata is
**PII-safe** — counts and field names only.

- `customer_request.created` — `{ }` (no slug, no budget, no customer name).
- `customer_request.updated` — `{ "changed_fields": ["budget_min", "op_type", ...] }`
  (field names only; never values).
- `customer_request.visibility_changed` — `{ "from": "private", "to": "workspace" }`
  (only the enum values, which are not PII).
- `customer_request.status_changed` — `{ "from_slug": "open", "to_slug": "fulfilled" }`
  iff the **status slug is approved for metadata** — open question, see
  `open-questions.md`. Default plan: **do** include slug, because
  `customer_request_status` slugs are workspace-agnostic vocabulary; they
  carry no PII. If Codex rules otherwise, drop to `{ }`.
- `customer_request.trashed` — `{ "reason": "<trash_reason>" }` (enum only,
  matches `customer.trashed`).
- `customer_request.restored` — `{ }`.
- `customer_request.areas_set` — `{ "preferred_count": 0, "excluded_count": 0 }`
  (counts only — no area UUIDs, no slugs, no names).
- `customer_request.features_set` — `{ "required_count": 0, "excluded_count": 0 }`.
- `customer_request.vocab_set` — `{ "category": "property_type", "count": 0 }`
  (category enum value + count only).

Metadata allow-list is enforced in the server-side `recordEventBestEffort`
helper (same pattern as Gate 3 in `src/lib/app-events.server.ts`); the RPC
itself returns the new IDs / changed-field list to the server function,
which calls the allow-list filter and emits the event.

Strict vs best-effort:

- All `customer_request.*` events are **best-effort** (analogous to Gate 3
  contact/customer lifecycle events). The RPC must succeed/fail atomically
  on its own; the event insert is a separate `INSERT` from the server
  function. This matches Gate 3 and avoids tying lifecycle correctness to
  the audit insert.

### Read / list strategy

- Single-row reads and list reads use plain `select` over
  `customer_requests` with the existing RLS. No new helper view, no new
  read RPC.
- **Important RLS reminder:** the workspace-visible policy
  `customer_requests_select_workspace_visible` exposes *workspace* visibility
  requests to all workspace members. There is no policy or helper that
  surfaces **counts of private Talep** through a customer-row join visible
  to non-owners. We will **not** add such a helper. The `customers` list /
  detail must not include any private Talep count or derived signal.
- **`default_list` helper:** lives in the server function layer
  (`src/lib/customer-requests.server.ts`) as a typed `select` builder. It
  joins `customers` and filters out `customers.deleted_at IS NOT NULL`. It
  is NOT a SQL RPC — it can remain a plain RLS-scoped select because RLS
  already gates row visibility; the helper only adds the
  trashed-customer exclusion on top.

### Why no `service_role` exposure in client-importable files

The pattern (already enforced by `src/integrations/supabase/client.server.ts`
and the `*.server.ts` import boundary):

- `src/lib/customer-requests.server.ts` holds the `supabaseAdmin.rpc(...)` calls
  and the typed error mapper. It is import-protected from the client bundle.
- `src/lib/customer-requests.functions.ts` defines `createServerFn`,
  dynamically imports `./customer-requests.server` inside `.handler(...)`,
  parses input with Zod, and returns a sanitized DTO.

The client only ever imports `*.functions.ts`, which becomes an RPC stub in
the browser bundle.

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
