# Gate 4A — RPC contracts (REVIEW ONLY)

Service-role-only `SECURITY DEFINER` RPCs in the `public` schema. Each
forwards to a `private._internal_gate4a_*` function (Gate 3 pattern). All
signatures take an explicit `_actor_user_id uuid` — no `auth.uid()` for
end-user authz.

All RPCs return `jsonb` with the shape:

```
{ "ok": true, "request_id": "<uuid>", "changed_fields": [...], "counts": {...} }
```

or raise a typed PostgreSQL exception (see "Typed error catalog" at the end).

> Status: planned. Not implemented. No SQL written. Do not copy into
> `supabase/migrations/`.

## 1. `server_gate4a_request_create`

```
server_gate4a_request_create(
  _actor_user_id uuid,
  _customer_id   uuid,
  _payload       jsonb
) RETURNS jsonb
```

`_payload` keys (validated server-side by Zod first):

| key | type | required | notes |
|---|---|---|---|
| `op_type` | text → `op_type` enum | yes | |
| `currency_code` | text → `currency_code` enum | yes | |
| `visibility` | `'private' \| 'workspace'` | no (default `'private'`) | |
| `budget_min` | numeric | no | |
| `budget_max` | numeric | no | budget_min ≤ budget_max if both set |
| `min_gross_sqm` | int | no | |
| `max_gross_sqm` | int | no | min ≤ max if both set |

Flow:
1. `SELECT * FROM customers WHERE id=_customer_id FOR UPDATE`.
   - not found → `gate4a.customer_not_found`.
   - `deleted_at IS NOT NULL` → `gate4a.customer_in_trash`.
2. Authz: `private._internal_is_workspace_member(customer.workspace_id, _actor_user_id)`
   must be true → else `gate4a.not_workspace_member`.
3. Resolve `status_term_id` from `vocabulary_terms` where
   `category='customer_request_status' AND slug='open' AND deprecated_at IS NULL`.
   - not found → `gate4a.status_seed_missing`.
4. `INSERT INTO customer_requests (workspace_id, customer_id, owner_user_id,
   visibility, status_term_id, op_type, currency_code, budget_min,
   budget_max, min_gross_sqm, max_gross_sqm, created_by, updated_by)
   VALUES (...)`. `owner_user_id := _actor_user_id`.
5. Return `{ ok: true, request_id }`.

Event (server-fn, best-effort): `customer_request.created` with `{}`.

## 2. `server_gate4a_request_update`

```
server_gate4a_request_update(
  _actor_user_id uuid,
  _request_id    uuid,
  _payload       jsonb
) RETURNS jsonb
```

Allowed `_payload` keys: `op_type`, `currency_code`, `budget_min`,
`budget_max`, `min_gross_sqm`, `max_gross_sqm`. **Not** `visibility`,
**not** `status_term_id`, **not** `owner_user_id`, **not** `customer_id`.

Flow:
1. `SELECT ... FROM customer_requests WHERE id=_request_id FOR UPDATE`.
   - not found → `gate4a.request_not_found`.
   - `deleted_at IS NOT NULL` → `gate4a.request_in_trash`.
2. Authz: `owner_user_id = _actor_user_id` → else `gate4a.not_owner`.
   `private._internal_is_workspace_member(row.workspace_id, _actor_user_id)` → else
   `gate4a.not_workspace_member`.
3. Compute `changed_fields` (field names only, no values).
4. `UPDATE customer_requests SET ..., updated_by=_actor_user_id, updated_at=now()`.
5. Return `{ ok: true, request_id, changed_fields }`.

Event: `customer_request.updated` with `{ "changed_fields": [...] }`.

## 3. `server_gate4a_request_set_visibility`

```
server_gate4a_request_set_visibility(
  _actor_user_id uuid,
  _request_id    uuid,
  _to_visibility visibility
) RETURNS jsonb
```

Flow: lock + authz (owner, not trashed). No-op if same value
(`gate4a.visibility_unchanged` — soft error or just return ok? See open-q).
Otherwise `UPDATE ... SET visibility=_to_visibility`. Event:
`customer_request.visibility_changed` with `{ from, to }`.

## 4. `server_gate4a_request_set_status`

```
server_gate4a_request_set_status(
  _actor_user_id uuid,
  _request_id    uuid,
  _to_status_slug text
) RETURNS jsonb
```

Flow: lock + authz. Resolve active term:
`SELECT id FROM vocabulary_terms WHERE category='customer_request_status'
   AND slug=_to_status_slug AND deprecated_at IS NULL`.
- not found and exists deprecated → `gate4a.status_deprecated`.
- not found at all → `gate4a.status_invalid_slug`.

`UPDATE customer_requests SET status_term_id=<resolved>, updated_*`.
Event: `customer_request.status_changed` with `{ from_slug, to_slug }`
(subject to open-question approval).

## 5. `server_gate4a_request_trash`

```
server_gate4a_request_trash(
  _actor_user_id uuid,
  _request_id    uuid,
  _reason        trash_reason
) RETURNS jsonb
```

Flow: lock + authz (owner, not already trashed). `UPDATE` sets
`deleted_at=now(), deleted_by=_actor_user_id, purge_after=now() + interval '30 days'`.
Event: `customer_request.trashed` with `{ "reason": "<enum>" }`.

## 6. `server_gate4a_request_restore`

```
server_gate4a_request_restore(
  _actor_user_id uuid,
  _request_id    uuid
) RETURNS jsonb
```

Flow: lock; authz uses `owner_user_id` even on trashed row (we allow
restore by row owner). If `deleted_at IS NULL` → `gate4a.request_not_trashed`.
`UPDATE` clears `deleted_at, deleted_by, purge_after`. Preserves
`status_term_id`. Event: `customer_request.restored` with `{}`.

> Note: by RLS, only platform admins and the owner via the trash-policy can
> currently SELECT trashed requests. Per the "no admin escape hatch" rule,
> the RPC does NOT trust the SELECT visibility; it loads with
> `SECURITY DEFINER` and checks `owner_user_id = _actor_user_id` itself.

## 7. `server_gate4a_request_set_areas`

```
server_gate4a_request_set_areas(
  _actor_user_id uuid,
  _request_id    uuid,
  _preferred     jsonb,  -- [{ area_id: uuid, weight: smallint? }]
  _excluded      jsonb   -- [uuid]
) RETURNS jsonb
```

Flow:
1. Lock parent request + authz (owner, not trashed).
2. Validate `_preferred` and `_excluded`:
   - All `area_id`s exist, `deleted_at IS NULL` → else `gate4a.area_not_found`
     or `gate4a.area_deleted`.
   - `preferred ∩ excluded = ∅` → else `gate4a.areas_overlap`.
   - `weight` defaults to 0 if absent; clamp to `smallint` range.
3. `DELETE FROM customer_request_areas_preferred WHERE request_id=_request_id`.
   `DELETE FROM customer_request_areas_excluded WHERE request_id=_request_id`.
4. Bulk `INSERT` into both join tables. Trigger guards re-verify.
5. Return `{ ok, request_id, counts: { preferred, excluded } }`.

Event: `customer_request.areas_set` with `{ preferred_count, excluded_count }`.

## 8. `server_gate4a_request_set_features`

```
server_gate4a_request_set_features(
  _actor_user_id uuid,
  _request_id    uuid,
  _required      jsonb,  -- [uuid]
  _excluded      jsonb   -- [uuid]
) RETURNS jsonb
```

Same pattern as `set_areas` against `customer_request_features_required`
and `customer_request_features_excluded`. Typed errors:
`gate4a.feature_not_found`, `gate4a.feature_deprecated`,
`gate4a.features_overlap`.

Event: `customer_request.features_set` with `{ required_count, excluded_count }`.

## 9. `server_gate4a_request_set_vocab_<category>`

Five concrete RPCs, all identical in shape — split per category to keep the
contract typed (category baked into the function name and into trigger
validation):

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

Flow: lock + authz; validate every `term_id` exists with matching
`category` + `deprecated_at IS NULL` (else `gate4a.vocab_not_found`,
`gate4a.vocab_wrong_category`, `gate4a.vocab_deprecated`); delete + bulk
insert; return `{ ok, request_id, counts: { selected } }`.

Event: `customer_request.vocab_set` with `{ category, count }`.

## 10. `list` helper

**Not** a SQL RPC. A typed server-side select builder in
`src/lib/customer-requests.server.ts`:

```ts
listRequestsForCurrentWorkspace({
  actor_user_id, workspace_id,
  include_trashed_customer?: false,    // default false
  visibility_filter?: 'all' | 'private_mine' | 'workspace',
  limit, offset
})
```

- Uses the **anon/authenticated** Supabase client passed in via the
  request-auth middleware (NOT service role), so RLS still applies.
- Joins `customers c ON c.id = cr.customer_id` and filters
  `c.deleted_at IS NULL` by default.
- Selects only non-PII columns + computed counts via separate subselects
  (counts can be exposed because each row is already RLS-readable to the
  caller).

## Typed error catalog (proposed)

| Code | When |
|---|---|
| `gate4a.customer_not_found` | `create`: target customer row missing. |
| `gate4a.customer_in_trash` | `create`: customer soft-deleted. |
| `gate4a.not_workspace_member` | actor is not a member of the row's workspace. |
| `gate4a.not_owner` | mutation attempted by a non-owner. |
| `gate4a.request_not_found` | request id missing. |
| `gate4a.request_in_trash` | non-restore mutation on trashed request. |
| `gate4a.request_already_trashed` | `trash` on already-trashed request. |
| `gate4a.request_not_trashed` | `restore` on non-trashed request. |
| `gate4a.visibility_unchanged` | (optional) `set_visibility` no-op. |
| `gate4a.status_seed_missing` | `create`: `open` status term missing/deprecated. |
| `gate4a.status_invalid_slug` | `set_status`: slug not in vocabulary. |
| `gate4a.status_deprecated` | `set_status`: slug exists but deprecated. |
| `gate4a.area_not_found` | unknown area id in `set_areas`. |
| `gate4a.area_deleted` | area is soft-deleted. |
| `gate4a.areas_overlap` | preferred ∩ excluded ≠ ∅. |
| `gate4a.feature_not_found` | unknown feature id. |
| `gate4a.feature_deprecated` | deprecated feature. |
| `gate4a.features_overlap` | required ∩ excluded ≠ ∅. |
| `gate4a.vocab_not_found` | unknown term id. |
| `gate4a.vocab_wrong_category` | term has wrong category. |
| `gate4a.vocab_deprecated` | term is deprecated. |
| `gate4a.payload_invalid` | catch-all for Zod-pre-flight failures (raised from server fn, not from RPC). |
| `gate4a.budget_range_invalid` | `budget_min > budget_max`. |
| `gate4a.sqm_range_invalid` | `min_gross_sqm > max_gross_sqm`. |

All raised via `RAISE EXCEPTION USING ERRCODE='P0001', MESSAGE='gate4a.<code>: ...'`
so the server-function error mapper can match on prefix.
