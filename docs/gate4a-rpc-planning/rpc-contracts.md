# Gate 4A — RPC contracts (REVIEW ONLY, v2 after Codex tightening)

Service-role-only `SECURITY DEFINER` RPCs in the `public` schema. Each
forwards to a `private._internal_gate4a_*` function (Gate 3 pattern). All
mutation RPCs take an explicit `_actor_user_id uuid` (sourced from the
server function's `requireSupabaseAuth` context — **never** from a
client-supplied field, see `server-functions.md`). RPCs never call
`auth.uid()` and never call any `public.current_user_*` helper.

> Status: planned. Not implemented. No SQL written. Do not copy into
> `supabase/migrations/`.

## Conventions

### Typed arguments (no broad `jsonb` for core fields)

Per Codex tightening: **prefer narrow typed arguments** for every core
mutation field. `jsonb` is used only for:

- arrays of UUIDs / `{ uuid, weight }` pairs in set-pref RPCs;
- the DTO returned by every RPC (see "Standard DTO" below).

There is no `_payload jsonb` for `create` / `update`. Each field is its
own typed argument bound to the existing DB enum / column type.

### Standard DTO

Every mutation RPC returns `jsonb` with this exact shape:

```json
{
  "ok": true,
  "request_id":   "<uuid>",
  "workspace_id": "<uuid>",
  "customer_id":  "<uuid>",
  "event_type":   "customer_request.<verb>",
  "subject_type": "customer_request",
  "subject_id":   "<uuid = request_id>",
  "metadata":     { /* PII-safe, per-event allow-listed */ }
}
```

- `event_type` is the canonical `customer_request.*` slug for the mutation.
- `subject_type` is always the literal string `customer_request`.
- `subject_id` always equals `request_id`.
- `metadata` is already PII-safe (built inside the RPC against the
  per-event allow-list); the server function passes it through to
  `recordEventBestEffort` without re-filtering values.
- `customer_id` is included on every DTO (even on `restore` / `trash` /
  set-pref) so the server function can correlate events without a second
  query.
- The DTO never includes raw budgets, sqm, area UUIDs, feature UUIDs,
  vocab UUIDs, customer names, emails, phones, or free text.

### No-op contract (set_visibility)

If the requested visibility equals the current value:

- return `{ ok: true, ... }` with `event_type` still set but `metadata`
  set to `{ "no_op": true }`;
- emit **no** `app_events` row in the server function (it inspects
  `metadata.no_op` and skips);
- do **not** update `updated_at` / `updated_by` (no SQL `UPDATE` is
  executed);
- raise **no** typed error.

### Typed errors

All errors are raised via
`RAISE EXCEPTION USING ERRCODE='P0001', MESSAGE='gate4a.<code>: ...'`.
The server-function mapper extracts the `gate4a.<code>` prefix and falls
back to `gate4a.internal_error` for any unknown raise or non-`gate4a.*`
Postgres error. Raw Postgres messages are never reflected to the client.

## 1. `server_gate4a_request_create`

```
server_gate4a_request_create(
  _actor_user_id  uuid,
  _customer_id    uuid,
  _op_type        public.op_type,
  _currency_code  public.currency_code,
  _visibility     public.visibility       DEFAULT 'private',
  _budget_min     numeric                 DEFAULT NULL,
  _budget_max     numeric                 DEFAULT NULL,
  _min_gross_sqm  integer                 DEFAULT NULL,
  _max_gross_sqm  integer                 DEFAULT NULL
) RETURNS jsonb
```

Flow:
1. `SELECT workspace_id, deleted_at FROM customers WHERE id=_customer_id FOR SHARE`.
   - missing → `gate4a.customer_not_found`.
   - `deleted_at IS NOT NULL` → `gate4a.customer_in_trash`.
2. Authz: `private._internal_is_workspace_member(workspace_id, _actor_user_id)`
   → else `gate4a.not_workspace_member`.
3. Range checks: `budget_min ≤ budget_max`, `min_gross_sqm ≤ max_gross_sqm`
   → else `gate4a.budget_range_invalid` / `gate4a.sqm_range_invalid`.
4. Resolve `status_term_id` from `vocabulary_terms` where
   `category='customer_request_status' AND slug='open' AND deprecated_at IS NULL`
   → missing → `gate4a.status_seed_missing`.
5. `INSERT INTO customer_requests (...)` with `owner_user_id=_actor_user_id`,
   `created_by=_actor_user_id`, `updated_by=_actor_user_id`.
6. Return standard DTO with `event_type='customer_request.created'`,
   `metadata={}`.

## 2. `server_gate4a_request_update`

```
server_gate4a_request_update(
  _actor_user_id  uuid,
  _request_id     uuid,
  _op_type        public.op_type           DEFAULT NULL,
  _currency_code  public.currency_code     DEFAULT NULL,
  _budget_min     numeric                  DEFAULT NULL,
  _budget_max     numeric                  DEFAULT NULL,
  _min_gross_sqm  integer                  DEFAULT NULL,
  _max_gross_sqm  integer                  DEFAULT NULL,
  _clear_fields   text[]                   DEFAULT '{}'  -- explicit "set to NULL" markers
) RETURNS jsonb
```

`NULL` argument = "do not change". To explicitly clear a nullable field,
include its name in `_clear_fields` (`'budget_min' | 'budget_max' |
'min_gross_sqm' | 'max_gross_sqm'`). `op_type` and `currency_code` are
non-nullable; clearing is not allowed.

Flow: lock parent (`FOR UPDATE`); authz (owner + still workspace member);
not-trashed; range checks; compute `changed_fields text[]`; `UPDATE` only
the changed columns; return DTO with `event_type='customer_request.updated'`,
`metadata={ "changed_fields": [...] }` (field names only).

Errors: `gate4a.request_not_found`, `gate4a.request_in_trash`,
`gate4a.not_owner`, `gate4a.not_workspace_member`,
`gate4a.budget_range_invalid`, `gate4a.sqm_range_invalid`.

## 3. `server_gate4a_request_set_visibility`

```
server_gate4a_request_set_visibility(
  _actor_user_id uuid,
  _request_id    uuid,
  _to_visibility public.visibility
) RETURNS jsonb
```

Flow: lock; authz (owner, workspace member, not trashed). If
`current = _to_visibility`: return no-op DTO (see "No-op contract"). Else
`UPDATE customer_requests SET visibility=_to_visibility, updated_*`.
DTO `event_type='customer_request.visibility_changed'`, metadata
`{ "from": "<enum>", "to": "<enum>" }` (visibility enum values are not PII).

## 4. `server_gate4a_request_set_status`

```
server_gate4a_request_set_status(
  _actor_user_id  uuid,
  _request_id     uuid,
  _to_status_slug text
) RETURNS jsonb
```

Allowed slugs (status seed): `open`, `paused`, `fulfilled`, `cancelled`.
RPC resolves active term (`deprecated_at IS NULL`); raises
`gate4a.status_invalid_slug` or `gate4a.status_deprecated` as appropriate.

DTO `event_type='customer_request.status_changed'`, metadata
`{ "from_slug": "<approved>", "to_slug": "<approved>" }` where each slug
is one of the four approved values above. The RPC asserts both slugs are
in the approved set before populating metadata; otherwise it omits them
and emits `{ "slug_redacted": true }`. No other status text is ever
included.

## 5. `server_gate4a_request_trash`

```
server_gate4a_request_trash(
  _actor_user_id uuid,
  _request_id    uuid,
  _reason        public.trash_reason
) RETURNS jsonb
```

Flow: lock; authz (owner, workspace member, not already trashed). `UPDATE`
sets `deleted_at=now(), deleted_by=_actor_user_id, purge_after=now() + interval '30 days'`.
DTO `event_type='customer_request.trashed'`, metadata `{ "reason": "<enum>" }`.

Errors: `gate4a.request_not_found`, `gate4a.request_already_trashed`,
`gate4a.not_owner`, `gate4a.not_workspace_member`.

## 6. `server_gate4a_request_restore`

```
server_gate4a_request_restore(
  _actor_user_id uuid,
  _request_id    uuid
) RETURNS jsonb
```

Flow:
1. Lock the row via `SECURITY DEFINER` SELECT (`FOR UPDATE`) — the
   client-side RLS does not need to expose trashed rows because the RPC
   loads with definer rights.
2. If `deleted_at IS NULL` → `gate4a.request_not_trashed`.
3. Authz: `owner_user_id = _actor_user_id` (else `gate4a.not_owner`) AND
   `private._internal_is_workspace_member(workspace_id, _actor_user_id)` is
   still true (else `gate4a.not_workspace_member`). **Restore role = the
   original owner, provided they are still an active member of the
   workspace.** No admin escape hatch.
4. `UPDATE` clears `deleted_at`, `deleted_by`, `purge_after`. Preserves
   `status_term_id` exactly.
5. DTO `event_type='customer_request.restored'`, metadata `{}`.

## 7. `server_gate4a_request_set_areas`

```
server_gate4a_request_set_areas(
  _actor_user_id uuid,
  _request_id    uuid,
  _preferred     jsonb,  -- [{ "area_id": "<uuid>", "weight": 0..100 }]
  _excluded      jsonb   -- [ "<uuid>", ... ]
) RETURNS jsonb
```

Flow (single transaction, no split REST calls):

1. **Parent lock:** `SELECT workspace_id, owner_user_id, deleted_at FROM
   customer_requests WHERE id=_request_id FOR UPDATE`.
2. Authz from the loaded row: owner check + workspace-member re-check;
   `deleted_at IS NULL`.
3. Validate inputs **before** touching join tables:
   - All `area_id`s exist with `deleted_at IS NULL`
     (`gate4a.area_not_found`, `gate4a.area_deleted`).
   - `preferred ∩ excluded = ∅` → `gate4a.areas_overlap` (RPC check;
     trigger backstop still runs).
   - Each `weight` is an integer in `[0, 100]`. Negative weights are
     rejected as `gate4a.area_weight_out_of_range`. `weight` defaults to 0
     when absent. **Schema invariant (separate migration, not in this
     plan):** `customer_request_areas_preferred.weight` will gain
     `CHECK (weight BETWEEN 0 AND 100)`.
4. `DELETE FROM customer_request_areas_preferred WHERE request_id=_request_id`;
   `DELETE FROM customer_request_areas_excluded WHERE request_id=_request_id`.
5. Bulk `INSERT` into both join tables. Triggers re-verify category /
   deprecation / overlap.
6. Return DTO `event_type='customer_request.areas_set'`, metadata
   `{ "preferred_count": N, "excluded_count": M }`.

## 8. `server_gate4a_request_set_features`

```
server_gate4a_request_set_features(
  _actor_user_id uuid,
  _request_id    uuid,
  _required      jsonb,  -- [uuid]
  _excluded      jsonb   -- [uuid]
) RETURNS jsonb
```

Same shape as `set_areas` against `customer_request_features_required` /
`customer_request_features_excluded`. Parent `FOR UPDATE`, validate,
delete+insert, single transaction. Errors:
`gate4a.feature_not_found`, `gate4a.feature_deprecated`,
`gate4a.features_overlap`. DTO
`event_type='customer_request.features_set'`, metadata
`{ "required_count": N, "excluded_count": M }`.

## 9. `server_gate4a_request_set_vocab_<category>`

Five concrete RPCs (one per category) — same shape, parent lock + validate
+ delete + bulk insert, single transaction:

| RPC | Target join table | Vocabulary category |
|---|---|---|
| `server_gate4a_request_set_vocab_property_types` | `customer_request_property_types` | `property_type` |
| `server_gate4a_request_set_vocab_room_counts` | `customer_request_room_counts` | `room_count` |
| `server_gate4a_request_set_vocab_purposes` | `customer_request_purposes` | `purpose` |
| `server_gate4a_request_set_vocab_building_age_prefs` | `customer_request_building_age_prefs` | `building_age` |
| `server_gate4a_request_set_vocab_floor_prefs` | `customer_request_floor_prefs` | `floor_pref` |

```
server_gate4a_request_set_vocab_<cat>(
  _actor_user_id uuid,
  _request_id    uuid,
  _term_ids      jsonb   -- [uuid]
) RETURNS jsonb
```

Validate every `term_id` exists with matching `category` and
`deprecated_at IS NULL` (`gate4a.vocab_not_found`,
`gate4a.vocab_wrong_category`, `gate4a.vocab_deprecated`). DTO
`event_type='customer_request.vocab_set'`, metadata
`{ "category": "<enum>", "count": N }`.

## 10. `server_gate4a_request_default_list` (RPC, preferred)

Per Codex tightening: **default_list is now an RPC**, not a server-side
authenticated select. This gives:

- one auditable surface for leakage rules;
- explicit `_actor_user_id` (no `auth.uid()` inside the RPC body);
- guaranteed exclusion of rows linked to trashed customers;
- guarantee that no aggregate / count is computed over hidden private
  rows owned by other users;
- no leakage of private request IDs via workspace-visible customers.

```
server_gate4a_request_default_list(
  _actor_user_id uuid,
  _workspace_id  uuid,
  _limit         integer DEFAULT 50,
  _offset        integer DEFAULT 0
) RETURNS jsonb     -- { ok, items: [...], next_offset }
```

Internal behavior (`private._internal_gate4a_default_list`):

1. Verify `private._internal_is_workspace_member(_workspace_id, _actor_user_id)`
   → else `gate4a.not_workspace_member`.
2. Select from `customer_requests cr JOIN customers c ON c.id = cr.customer_id`
   where:
   - `cr.workspace_id = _workspace_id`
   - `cr.deleted_at IS NULL`
   - `c.deleted_at IS NULL` (exclude requests linked to trashed customers)
   - (`cr.owner_user_id = _actor_user_id` OR `cr.visibility = 'workspace'`)
     — replicates the SELECT RLS contract inside the RPC body, without
     calling `auth.uid()`.
3. Returns ONLY each row's own scalar columns (id, workspace_id,
   customer_id, owner_user_id, visibility, status_term_id, op_type,
   currency_code, budget_min, budget_max, min_gross_sqm, max_gross_sqm,
   created_at, updated_at). **No aggregates** over the full visible set;
   **no `count(*)`** over private-foreign rows.
4. `RETURNS jsonb` with `items: jsonb[]` + `next_offset`. Limit clamped to
   `[1, 200]`. Offset ≥ 0.

**Secondary option (not preferred):** a server-side `select` using the
authenticated (RLS-bound) Supabase client. If ever introduced, it must:
- never join with aggregates over the customers table;
- always filter `customers.deleted_at IS NULL`;
- never expose any count/aggregate over rows the caller cannot SELECT
  directly via RLS;
- be clearly labeled "secondary" in code.

The preferred shipping path is the RPC.

## Typed error catalog

| Code | When |
|---|---|
| `gate4a.customer_not_found` | `create`: target customer row missing. |
| `gate4a.customer_in_trash` | `create`: customer soft-deleted. |
| `gate4a.not_workspace_member` | actor is not (or no longer) a member of the row's workspace. |
| `gate4a.not_owner` | mutation attempted by a non-owner. |
| `gate4a.request_not_found` | request id missing. |
| `gate4a.request_in_trash` | non-restore mutation on trashed request. |
| `gate4a.request_already_trashed` | `trash` on already-trashed request. |
| `gate4a.request_not_trashed` | `restore` on non-trashed request. |
| `gate4a.status_seed_missing` | `create`: `open` status term missing/deprecated. |
| `gate4a.status_invalid_slug` | `set_status`: slug not in vocabulary or not in approved set. |
| `gate4a.status_deprecated` | `set_status`: slug exists but deprecated. |
| `gate4a.area_not_found` | unknown area id. |
| `gate4a.area_deleted` | area is soft-deleted. |
| `gate4a.area_weight_out_of_range` | weight outside `[0, 100]`. |
| `gate4a.areas_overlap` | preferred ∩ excluded ≠ ∅. |
| `gate4a.feature_not_found` | unknown feature id. |
| `gate4a.feature_deprecated` | deprecated feature. |
| `gate4a.features_overlap` | required ∩ excluded ≠ ∅. |
| `gate4a.vocab_not_found` | unknown term id. |
| `gate4a.vocab_wrong_category` | term has wrong category. |
| `gate4a.vocab_deprecated` | term is deprecated. |
| `gate4a.payload_invalid` | server-fn Zod failure (never raised from RPC). |
| `gate4a.budget_range_invalid` | `budget_min > budget_max`. |
| `gate4a.sqm_range_invalid` | `min_gross_sqm > max_gross_sqm`. |
| `gate4a.internal_error` | fall-through for unknown Postgres errors. |

Unknown raises collapse to `gate4a.internal_error`. Server functions never
leak the raw `err.message`.

## Grants

All `public.server_gate4a_*` RPCs:

- `REVOKE ALL ... FROM PUBLIC, anon, authenticated`
- `GRANT EXECUTE ... TO service_role`

`private._internal_gate4a_*` functions: never granted to any client role.
