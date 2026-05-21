# Gate 3 — RPC Contracts (REVIEW-ONLY)

Status: **review-only**. Pairs with `docs/gate3-migrations/0028_gate3_rpcs.sql`.

Common contract for every RPC below — see `README.md` for full rules.

**Return type:** every `public.server_gate3_*` wrapper returns `jsonb` with the
shape `{row_id, workspace_id, event_type, metadata}`. We do **not** return a
`private.*` composite type from a public wrapper — PostgREST cannot reliably
serialize private composite types, and exposing a `private.*` type over RPC
leaks an internal contract. The private `_internal_gate3_*` cores also return
`jsonb` for simplicity; no internal caller depends on the composite shape.

**Global lock order (must be observed by every RPC and trigger):**
`contact row FIRST → customer row(s) SECOND, ordered by id ASC if multiple.`



Stable error codes raised via `RAISE EXCEPTION USING ERRCODE='P0001', MESSAGE='gate3.<name>'`:

| code | meaning |
|------|---------|
| `gate3.row_not_found` | Target row id not found |
| `gate3.row_is_trashed` | Mutation requires active row; target is trashed |
| `gate3.row_already_trashed` | Trash called on already-trashed row |
| `gate3.row_not_trashed` | Restore called on active row |
| `gate3.forbidden` | Actor lacks required workspace role |
| `gate3.workspace_id_mismatch` | Caller-supplied workspace_id ≠ loaded-row workspace |
| `gate3.workspace_id_required` | Required (create only) |
| `gate3.actor_field_required` | `_actor_user_id` NULL or actor-field invariant |
| `gate3.reason_required` | Trash RPC called with NULL `_reason` |
| `gate3.contact_not_found` | Referenced contact missing |
| `gate3.contact_is_trashed` | Referenced contact is trashed |
| `gate3.contact_workspace_mismatch` | Customer.workspace ≠ contact.workspace |
| `gate3.contact_has_active_customer` | Cannot trash contact while active customer references it |
| `gate3.active_customer_already_exists` | Restore/insert would create duplicate active `(workspace_id, contact_id)` |
| `gate3.active_row_invariant_violation` | AFTER trigger: active row had non-null `deleted_by`/`purge_after` |
| `gate3.trashed_row_invariant_violation` | AFTER trigger: trashed row missing `deleted_by`/`purge_after` |
| `gate3.assigned_to_not_member` / `gate3.account_owner_not_member` | Assignment target not a workspace member |
| `gate3.invalid_argument: <name>` | Required argument missing/invalid |
| `gate3.app_events_check_name_drift` | (migration only) |

---

## 1. `server_gate3_contact_create`

**Signature**
```sql
public.server_gate3_contact_create(
  _actor_user_id uuid,
  _workspace_id  uuid,
  _payload       jsonb
) returns jsonb
```

**Authorization:** `private._internal_has_min_workspace_role(_workspace_id, _actor_user_id, 'agent')`.

**Locks:** none beyond row insert (no pre-existing row to lock).

**Payload keys (validated upstream by Zod):**
- `kind`: `'person'` | `'company'` (default `'person'`)
- `first_name`, `last_name`, `company_name`, `primary_email`, `primary_phone_e164`, `primary_phone_raw` — server-fn phone normalizer runs before RPC
- `display_name` — **ignored**; DB trigger computes it

**Mutates:** INSERT into `public.contacts` with `created_by = updated_by = _actor_user_id`.

**Errors:** `actor_field_required`, `workspace_id_required`, `forbidden`, plus trigger-raised `display_name_unresolvable`.

**DTO:** `{row_id, workspace_id, 'contact.created', {"kind":<kind>}}`.

---

## 2. `server_gate3_contact_update`

**Signature**
```sql
public.server_gate3_contact_update(
  _actor_user_id uuid,
  _contact_id    uuid,
  _payload       jsonb
) returns jsonb
```

**Locks:** `SELECT ... FROM public.contacts WHERE id = _contact_id FOR UPDATE`.

**Authorization:** derive `v_loaded.workspace_id`; require `≥ agent`. Any `_payload.workspace_id` is rejected on mismatch (never used for authz).

**Payload keys:** `kind`, `first_name`, `last_name`, `company_name`, `primary_email`, `primary_phone_e164`, `primary_phone_raw` (each only applied when key is present).

**Excluded from update payload (defense-in-depth on top of immutability trigger):** `id`, `workspace_id`, `created_at`, `created_by`. The RPC never sets these in its UPDATE clause.

**Errors:** `row_not_found`, `row_is_trashed`, `workspace_id_mismatch`, `forbidden`.

**DTO:** `{row_id, workspace_id, 'contact.updated', {}}`.

---

## 3. `server_gate3_contact_trash`

**Signature**
```sql
public.server_gate3_contact_trash(
  _actor_user_id uuid,
  _contact_id    uuid,
  _reason        public.trash_reason
) returns jsonb
```

**Locks:** `FOR UPDATE` on the target contact (lock order: contact first). The `contacts_block_trash_with_active_customer_bu` trigger then acquires `FOR UPDATE` row locks on all referenced `public.customers` rows in `id ASC` order — matching the global Gate 3 lock order (contact → customer).

**Authorization:** `≥ admin` against derived `workspace_id`.

**Mutates:** `deleted_at = now()`, `deleted_by = _actor_user_id`, `purge_after = now() + interval '30 days'`, `updated_by = _actor_user_id`.

**Errors:** `actor_field_required`, `reason_required`, `row_not_found`, `row_already_trashed`, `forbidden`, `contact_has_active_customer`.

**DTO:** `{row_id, workspace_id, 'contact.trashed', {"reason": _reason}}`.

---

## 4. `server_gate3_contact_restore`

**Signature**
```sql
public.server_gate3_contact_restore(
  _actor_user_id uuid,
  _contact_id    uuid
) returns jsonb
```

**Locks:** `FOR UPDATE` on contact.

**Authorization:** `≥ admin` against derived `workspace_id`.

**Mutates:** `deleted_at = null`, `deleted_by = null`, `purge_after = null`, `updated_by = _actor_user_id`. The AFTER active-row invariant trigger confirms all three trash fields are cleared.

**Errors:** `row_not_found`, `row_not_trashed`, `forbidden`.

**DTO:** `{row_id, workspace_id, 'contact.restored', {}}`.

---

## 5. `server_gate3_customer_create`

**Signature**
```sql
public.server_gate3_customer_create(
  _actor_user_id uuid,
  _contact_id    uuid,
  _payload       jsonb
) returns jsonb
```

**Locks:** `SELECT ... FROM public.contacts WHERE id = _contact_id FOR UPDATE` — serializes against concurrent `contact.trash`.

**Authorization:** derive `v_contact.workspace_id`; require `≥ agent`. `_payload.workspace_id`, if present, must equal `v_contact.workspace_id`.

**Payload keys:** `status` (default `lead_new`), `source` (default `unknown`), `channel`, `assigned_to`, `account_owner_user_id`, optional `workspace_id` (advisory).

**Mutates:** INSERT into `public.customers` with `workspace_id = v_contact.workspace_id`, `contact_id`, actor fields. The `customers_validate_contact_workspace_biud` trigger re-asserts workspace match and active state under the same lock; `customers_validate_assignment_biud` validates membership.

**Errors:** `actor_field_required`, `contact_not_found`, `contact_is_trashed`, `workspace_id_mismatch`, `forbidden`, `active_customer_already_exists` (mapped from `23505`), `assigned_to_not_member`, `account_owner_not_member`.

**DTO:** `{row_id, workspace_id, 'customer.created', {}}`.

---

## 6. `server_gate3_customer_update`

**Signature**
```sql
public.server_gate3_customer_update(
  _actor_user_id uuid,
  _customer_id   uuid,
  _payload       jsonb
) returns jsonb
```

**Locks:** `FOR UPDATE` on the customer row **only**. Contact-workspace validation does NOT run on this path — its trigger is bound BI / BU-restore only (see `0025`), and `contact_id` / `workspace_id` are immutable, so no contact lock is taken.

**Authorization:** `≥ agent` against derived `workspace_id`.

**Payload keys (only these — status/assignment have dedicated RPCs):** `source`, `channel`, `account_owner_user_id`.

**Excluded:** `id`, `workspace_id`, `contact_id`, `status`, `assigned_to`, `created_at`, `created_by`, and all trash fields.

**Errors:** `row_not_found`, `row_is_trashed`, `workspace_id_mismatch`, `forbidden`, `account_owner_not_member`.

**DTO:** `{row_id, workspace_id, 'customer.updated', {}}`.

---

## 7. `server_gate3_customer_change_status`

**Signature**
```sql
public.server_gate3_customer_change_status(
  _actor_user_id uuid,
  _customer_id   uuid,
  _to_status     public.customer_status
) returns jsonb
```

**Locks:** `FOR UPDATE` on the customer row **only**. No contact lock.

**Authorization:** `≥ agent` against derived workspace.

**Mutates:** `status = _to_status`, `updated_by = _actor_user_id`. Enum values from §2.3 of the Gate 3 plan; no transitions are restricted in Gate 3 (kanban workflow rules deferred).

**Errors:** `row_not_found`, `row_is_trashed`, `forbidden`, `invalid_argument: to_status`.

**DTO:** `{row_id, workspace_id, 'customer.status_changed', {"from": <old>, "to": <new>}}`.

---

## 8. `server_gate3_customer_assign`

**Signature**
```sql
public.server_gate3_customer_assign(
  _actor_user_id uuid,
  _customer_id   uuid,
  _assigned_to   uuid    -- NULL clears assignment
) returns jsonb
```

**Locks:** `FOR UPDATE` on the customer row **only**. No contact lock.

**Authorization:** `≥ agent` against derived workspace.

**Mutates:** `assigned_to = _assigned_to`, `updated_by = _actor_user_id`. The `customers_validate_assignment_biud` trigger enforces `_assigned_to` is a workspace member (when non-null).

**Errors:** `row_not_found`, `row_is_trashed`, `forbidden`, `assigned_to_not_member`.

**DTO:** `{row_id, workspace_id, 'customer.assigned', {"assigned_to_present": <bool>}}`. **No assignee user id in metadata** (privacy-safe; client can re-read the row via RLS-scoped SELECT).

---

## 9. `server_gate3_customer_trash`

**Signature**
```sql
public.server_gate3_customer_trash(
  _actor_user_id uuid,
  _customer_id   uuid,
  _reason        public.trash_reason
) returns jsonb
```

**Locks:** `FOR UPDATE` on the customer row **only**. No contact lock — the contact-workspace trigger is not bound to non-restore UPDATEs, so concurrent `contact.trash` (which locks contact → customers in id ASC) cannot deadlock with `customer.trash`.

**Authorization:** `≥ admin` against derived workspace.

**Mutates:** trash fields set per §7.2 of the Gate 3 plan (`deleted_at = now()`, `deleted_by = _actor_user_id`, `purge_after = now() + interval '30 days'`, `updated_by = _actor_user_id`).

**Errors:** `actor_field_required`, `reason_required`, `row_not_found`, `row_already_trashed`, `forbidden`.

**DTO:** `{row_id, workspace_id, 'customer.trashed', {"reason": _reason}}`.

---

## 10. `server_gate3_customer_restore`

**Signature**
```sql
public.server_gate3_customer_restore(
  _actor_user_id uuid,
  _customer_id   uuid
) returns jsonb
```

**Locks (lock order: contact FIRST → customer SECOND):**

1. Peek the customer row WITHOUT a lock to discover `contact_id`. Nothing is authorized against this snapshot.
2. `SELECT ... FROM public.contacts WHERE id = v_peek.contact_id FOR UPDATE` — **contact first**, matching the global Gate 3 lock order (contact → customer). Reject if contact is missing or trashed.
3. `SELECT ... FROM public.customers WHERE id = _customer_id FOR UPDATE` — **customer second**.
4. **Recheck under both locks:** `contact_id` unchanged (defense in depth; the field is immutable), `workspace_id = v_contact.workspace_id`, and `deleted_at IS NOT NULL` (still trashed). Reject otherwise.
5. Authorize against the derived `workspace_id` only after locks + rechecks succeed.
6. Restore the customer.

This order is the inverse of what Gate 3 v6 documented (which had customer → contact) and matches every other Gate 3 mutation. The `customers_validate_contact_workspace_bu_restore` trigger re-acquires the contact lock during the UPDATE — a no-op because the RPC already holds it.

**Authorization:** `≥ admin` against derived workspace.

**Mutates:** clears `deleted_at` / `deleted_by` / `purge_after`, sets `updated_by`. The `customers_validate_restore_uniqueness_bu` trigger raises typed `gate3.active_customer_already_exists` before any UNIQUE-index violation. If a concurrent commit slips through, the RPC catches `unique_violation` and remaps to the same typed error.

**Errors:** `row_not_found`, `row_not_trashed`, `forbidden`, `contact_not_found`, `contact_is_trashed`, `active_customer_already_exists`.

**DTO:** `{row_id, workspace_id, 'customer.restored', {}}`.

---

## Grants (applied in `0028_gate3_rpcs.sql`)

For each of the 10 `public.server_gate3_*` functions:
```sql
REVOKE ALL ON FUNCTION public.server_gate3_<name>(...) FROM public, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.server_gate3_<name>(...) TO service_role;
```

For each of the 10 `private._internal_gate3_*` functions: `REVOKE ALL` from public/anon/authenticated. No `GRANT EXECUTE` — only the `SECURITY DEFINER` wrapper (running as the function owner) reaches them through `private` schema usage.

## Static invariants asserted at apply time (in `0028_gate3_rpcs.sql`)

- Every `public.server_gate3_*` function's first parameter is `_actor_user_id uuid` — else raises `gate3.rpc_signature_invariant`.
- No `public.server_gate3_*` or `private._internal_gate3_*` body references `auth.uid()` or `public.current_user_*` — else raises `gate3.rpc_authz_invariant`.
