# Gate 4A — RPC Contracts (review only, NOT implemented)

> **SUPERSEDED.** This document is an early-draft contract sketch and
> uses the stale `public.server_gate4a_customer_request_*` /
> `private._internal_gate4a_customer_request_*` naming. The canonical,
> current Gate 4A RPC surface — names, signatures, grants, invariants,
> and server-function contracts — lives under
> `docs/gate4a-rpc-migrations/` (see especially
> `0056_gate4a_rpc_public_wrappers.sql`,
> `0057_gate4a_rpc_grants_and_invariants.sql`, and
> `0059_gate4a_server_function_contracts.md`). The canonical wrappers
> are `public.server_gate4a_request_*` (14 wrappers) backed by
> `private._internal_gate4a_request_*` (13 mutation cores +
> `default_list` as a public read RPC). Use the rpc-migrations docs for
> implementation; this file is kept only for historical context.



Service-role-only RPCs. All RPCs are `SECURITY DEFINER`, `SET search_path = ''`,
take an **explicit `_actor_user_id uuid`** as the first arg, and follow the
**loaded-row authorization** pattern: for existing-row mutations, load the
row first and derive `workspace_id` / `owner_user_id` / `visibility` from the
DB row — never from caller-supplied values, never from `auth.uid()` inside
the body.

Same wrapper convention as Gate 3: public `server_*` thin wrapper delegates
to `private._internal_*` body. EXECUTE is granted to `service_role` only;
revoked from `PUBLIC`, `anon`, `authenticated`.

## Common authorization rules (apply inside every RPC body)

1. **Caller is active workspace member.**
   `private._internal_is_workspace_member(workspace_id, _actor_user_id)` must
   be true against the loaded row's `workspace_id`. Reject otherwise.
2. **Mutation requires owner.** Only `loaded_row.owner_user_id = _actor_user_id`
   may mutate. Workspace members with `visibility='workspace'` read via RLS
   but are rejected here.
3. **No `auth.uid()` inside RPC bodies.** All identity comparisons use
   `_actor_user_id`.
4. **No caller-supplied `workspace_id` on existing-row mutations.** The
   workspace is always derived from the loaded row.
5. **Vocabulary inputs validated active.** Any referenced
   `vocabulary_terms.id` / `areas.id` / `feature_tag.id` must exist and have
   `deprecated_at IS NULL` / `deleted_at IS NULL` at write time.
6. **Preferred ∩ excluded must be empty** (RPC primary gate; DB triggers
   from 0042 are the backstop).
7. **Trash/restore preserve state.**
   - `trash` sets `deleted_at = now()`, `deleted_by = _actor_user_id`,
     `purge_after = now() + interval '30 days'` (Gate 4A fixed horizon).
     Does NOT touch `status_term_id`.
   - `restore` clears `deleted_at`, `deleted_by`, `purge_after`. Does NOT
     touch `status_term_id` — the previous status is preserved automatically
     because it was never modified. T-RST / T-RPC tests assert the 30-day
     horizon and that all three trash fields are cleared on restore.

## Create

### `public.server_gate4a_customer_request_create(_actor_user_id uuid, _workspace_id uuid, _customer_id uuid, _payload jsonb) returns jsonb`

Inputs (in `_payload`): `op_type`, `currency_code`, `budget_min`,
`budget_max`, `min_gross_sqm`, `max_gross_sqm`, `visibility` (default
`'private'`), optional `status_slug` (default `'open'`).

Body:
- `_workspace_id` validated against caller membership (creation-only
  exception to rule 4: there is no loaded row yet).
- `_customer_id` resolved; reject if customer's `workspace_id` ≠
  `_workspace_id`, or if customer is trashed.
- `owner_user_id := _actor_user_id`. Must be active member of `_workspace_id`.
- `status_term_id` resolved from `vocabulary_terms WHERE
  category='customer_request_status' AND slug=$status_slug AND
  deprecated_at IS NULL`. Default slug `'open'` per 0044.
- Insert row. `created_by = updated_by = _actor_user_id`.
- Emit `customer_request.created` with metadata: `request_id`,
  `customer_id`, `visibility_to`, `status_to_slug`.
- Return `{ id, status_term_id }`.

## Field update

### `public.server_gate4a_customer_request_update(_actor_user_id uuid, _request_id uuid, _payload jsonb) returns jsonb`

Patch-style update of: `op_type`, `currency_code`, `budget_min`,
`budget_max`, `min_gross_sqm`, `max_gross_sqm`. Does NOT change
`visibility`, `status_term_id`, `customer_id`, or `owner_user_id` (those
have dedicated RPCs / are immutable).

Body:
- Load row; common rules 1–4 apply.
- Apply patch; CHECK constraints from 0041 enforce ordering/non-negative.
- `updated_by = _actor_user_id`.
- Emit `customer_request.updated` with metadata: `request_id`,
  `changed_fields` (column names only).

## Visibility

### `public.server_gate4a_customer_request_set_visibility(_actor_user_id uuid, _request_id uuid, _visibility public.visibility) returns jsonb`

- Load row; owner only.
- Update; emit `customer_request.visibility_changed` with
  `visibility_from`, `visibility_to`.

## Status

### `public.server_gate4a_customer_request_set_status(_actor_user_id uuid, _request_id uuid, _status_slug text) returns jsonb`

- Load row; owner only.
- Resolve target term by `(category='customer_request_status', slug=$1,
  deprecated_at IS NULL)`. Reject if not found (covers deprecated terms).
- `tg_customer_requests_validate_status` (0041) is the DB-level backstop.
- Update `status_term_id`, `updated_by`.
- Emit `customer_request.status_changed` with `status_from_slug`,
  `status_to_slug`.

## Trash / Restore

### `public.server_gate4a_customer_request_trash(_actor_user_id uuid, _request_id uuid, _reason public.trash_reason) returns jsonb`

- Load row; owner only.
- Already trashed → no-op (idempotent), return current state.
- Set `deleted_at = now()`, `deleted_by = _actor_user_id`,
  `purge_after = now() + interval '30 days'` (Gate 4A fixed horizon). Do
  NOT change `status_term_id`.
- Emit `customer_request.trashed` with `request_id`, `customer_id`,
  `trash_reason`.

### `public.server_gate4a_customer_request_restore(_actor_user_id uuid, _request_id uuid) returns jsonb`

- Load row (including trashed rows; bypass core SELECT RLS via SECURITY
  DEFINER; authorize from loaded row — owner only).
- Clear all three trash fields: `deleted_at := NULL`, `deleted_by := NULL`,
  `purge_after := NULL`.
- Do NOT touch `status_term_id` — previous status preserved.
- Emit `customer_request.restored` with `request_id`, `customer_id`.

## Set-pref RPCs (idempotent set replacement)

All set-pref RPCs run inside a single transaction and perform full
**set replacement** for the named slice. They validate every input id is
active vocab/area/feature, and they reject preferred/excluded overlap before
DML.

### `public.server_gate4a_customer_request_set_areas(_actor_user_id uuid, _request_id uuid, _preferred uuid[], _excluded uuid[], _weights jsonb DEFAULT NULL) returns jsonb`

- Load parent row; owner only.
- Validate every area in `_preferred ∪ _excluded` exists and is not
  soft-deleted.
- Reject if `_preferred ∩ _excluded` is non-empty.
- DELETE existing rows from both `customer_request_areas_preferred` and
  `customer_request_areas_excluded` for `request_id`.
- INSERT new rows. `_weights` (optional) maps area_id → smallint weight
  for the preferred set; defaults to 0.
- Emit `customer_request.areas_set` with `request_id`, `count_added`,
  `count_removed`, `count_total`.

### `public.server_gate4a_customer_request_set_features(_actor_user_id uuid, _request_id uuid, _required uuid[], _excluded uuid[]) returns jsonb`

- Same shape as set_areas, against
  `customer_request_features_required` / `customer_request_features_excluded`.
- Validate every feature_tag is non-deprecated.
- Reject overlap.
- Emit `customer_request.features_set`.

### Vocabulary-set RPCs (one per category)

Single signature shape, one RPC per category to keep validation explicit:

- `public.server_gate4a_customer_request_set_property_types(_actor_user_id, _request_id, _term_ids uuid[]) returns jsonb`
- `public.server_gate4a_customer_request_set_room_counts(_actor_user_id, _request_id, _term_ids uuid[]) returns jsonb`
- `public.server_gate4a_customer_request_set_purposes(_actor_user_id, _request_id, _term_ids uuid[]) returns jsonb`
- `public.server_gate4a_customer_request_set_building_age_prefs(_actor_user_id, _request_id, _term_ids uuid[]) returns jsonb`
- `public.server_gate4a_customer_request_set_floor_prefs(_actor_user_id, _request_id, _term_ids uuid[]) returns jsonb`

Each:
- Load parent row; owner only.
- Validate every `term_id` exists, is non-deprecated, and has the matching
  category for that slice. (DB trigger from 0042 backstops the category
  match.)
- Full-replace strategy: DELETE then INSERT in one transaction.
- Emit `customer_request.vocab_set` with metadata: `request_id`, `field`
  (category name), `count_added`, `count_removed`, `count_total`.

## Default-list helper (separate from core RLS)

`public.server_gate4a_customer_request_list_default(_actor_user_id uuid, _workspace_id uuid, _limit int, _cursor jsonb) returns jsonb`

- Authenticated workspace member only.
- Returns rows visible to the caller under core RLS (no escalation), AND
  filters out rows whose `customer_id` references a trashed customer.
- This list filter is NOT part of core RLS; trash/archive views may opt to
  include those rows by calling a separate `_list_including_trashed_customer`
  helper (not in 4A scope).
- Returns no Talep field that the caller couldn't already SELECT; cursor is
  opaque server state.

## Grants

```sql
REVOKE EXECUTE ON FUNCTION public.server_gate4a_customer_request_* FROM PUBLIC, anon, authenticated;
GRANT  EXECUTE ON FUNCTION public.server_gate4a_customer_request_* TO service_role;
-- private._internal_* bodies: EXECUTE not granted to anyone.
```
