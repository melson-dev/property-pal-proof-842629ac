# Gate 3 — SQL Migrations (REVIEW-ONLY)

Status: **review-only**. No SQL applied. No files placed under `supabase/migrations/` (that path auto-applies). All `.sql` files in this directory are **review artifacts** — they are NOT executed against any database.

This document set is the SQL-level companion to `docs/gate3-contacts-customers/README.md` (Gate 3 v6) and `docs/gate3-server-functions/` (RPC + server-fn contracts).

## Migration ordering (proposed sub-gates)

| # | File | Sub-gate | Purpose |
|---|------|----------|---------|
| 0020 | `0020_gate3_extensions_enums.sql` | 3A | `citext`, `pg_trgm` in `extensions`; `contact_kind`, `customer_status`, `customer_source`, `trash_reason` enums |
| 0021 | `0021_gate3_contacts_table.sql`   | 3A | `public.contacts` table + CHECK constraints |
| 0022 | `0022_gate3_customers_table.sql`  | 3A | `public.customers` table + CHECK + partial UNIQUE |
| 0023 | `0023_gate3_indexes.sql`          | 3A | All non-PK indexes (incl. GIN tsvector + trigram) |
| 0024 | `0024_gate3_helpers.sql`          | 3B | `private._internal_is_service_context`, `private._internal_tr_fold`, `private._internal_contact_in_workspace` |
| 0025 | `0025_gate3_triggers.sql`         | 3B | All triggers (display_name, immutability, timestamps, actor-field validation, trash guards, integrity, restore uniqueness, active-row invariant, search refresh) |
| 0026 | `0026_gate3_rls.sql`              | 3C | RLS enable + SELECT-only policies + read grants; explicit absence of write grants and platform-admin escape |
| 0027 | `0027_gate3_app_events_check.sql` | 3D | Named drop/recreate of `app_events_event_type_check` with drift assertion |
| 0028 | `0028_gate3_rpcs.sql`             | 3D | All 10 `private._internal_gate3_*` + `public.server_gate3_*` RPCs + REVOKE/GRANT |

## Apply discipline (when this leaves review-only)

- Each numbered file becomes **one** `supabase/migrations/<ts>_*.sql` file at apply time.
- Files are concatenated **in order** above; do not re-order. 3A → 3B → 3C → 3D dependency is hard.
- No file in `docs/gate3-migrations/` is executed by tooling. Operator manually transcribes (or scripts) the move to `supabase/migrations/` after Codex approval.
- 3E (test suite) is not a migration — it lives under `docs/gate3-tests/` and later the project test runner.

## Invariants enforced by these migrations (cross-reference)

- **Service-role-only writes**: no INSERT/UPDATE/DELETE policies; no DML grants to `authenticated`/`anon`. See `0026`.
- **Service-context detection**: `private._internal_is_service_context()` checks `auth.role() = 'service_role'` and `current_setting('request.jwt.claim.role', true) = 'service_role'`. **Never** `auth.uid() is null`. See `0024`.
- **Loaded-row authorization inside RPC**: every mutation RPC `SELECT ... FOR UPDATE`s the target, derives `workspace_id` from the row, and authorizes via `private._internal_*` helpers passed `_actor_user_id`. See `0028`.
- **`_actor_user_id` is mandatory** on every Gate 3 RPC signature. RPCs do **not** call `auth.uid()` for end-user authorization. RPCs do **not** call `public.current_user_*` wrappers (those bind to `auth.uid()` which is service-role inside a `SECURITY DEFINER` RPC). See `0028`.
- **Platform admin has no CRM escape hatch**: no `OR private._internal_is_platform_admin(...)` in CRM RLS; RPC role checks use `private._internal_has_min_workspace_role(_workspace_id, _actor_user_id, _min)` only. See `0026`, `0028`.
- **`contacts.notes` absent**: confirmed by schema in `0021`.
- **`display_name` DB-computed**: trigger in `0025` always overwrites caller value.
- **Identity/tenancy immutability**: triggers in `0025` reject mutation of `id`, `workspace_id`, `created_at`, `created_by` (+ `contact_id` on customers).
- **Contact trash blocked by active customers**: trigger in `0025`.
- **Customer create locks referenced contact**: integrity trigger in `0025` performs `SELECT ... FOR UPDATE` with aligned lock order.
- **Restore clears `deleted_at`/`deleted_by`/`purge_after`**: enforced by active-row invariant in `0025` and RPC payloads in `0028`.
- **`app_events` PII-safe metadata**: allow-listed keys only — enforced at the RPC/server-fn layer (see `docs/gate3-server-functions/`), assertion test T78.

## Naming discipline

- All schema-qualified: `public.*`, `private.*`, `extensions.*`. **Never** unqualified `citext`/`gen_random_uuid()`/etc.
- Trigger names use `*_<event>_<timing>` suffix convention: `_biud` (BEFORE INSERT/UPDATE/DELETE), `_bu` (BEFORE UPDATE), `_aiud` (AFTER INSERT/UPDATE).
- Error codes raised via `RAISE EXCEPTION USING ERRCODE = 'P0001', MESSAGE = 'gate3.<name>'` — stable strings for server-fn mapping.

## What is intentionally NOT in this migration set

- ❌ `supabase/migrations/` files (would auto-apply).
- ❌ Properties / listings / deals / tasks / activities / notes tables.
- ❌ Hard-delete workflow / purge job.
- ❌ Platform-admin CRM read or write path.
- ❌ Storage policy changes.
- ❌ Any UI / client code.
- ❌ Billing / AI / PDF / admin.
- ❌ Gate 4 work.

## Review checklist for Codex

- [ ] Every CREATE statement uses schema-qualified names.
- [ ] No CHECK constraints reference `now()` or other non-immutable functions.
- [ ] Every trigger that mutates `deleted_at` / `deleted_by` / `purge_after` is gated by `private._internal_is_service_context()`.
- [ ] Every RPC signature includes `_actor_user_id uuid` as its first parameter.
- [ ] No RPC body references `auth.uid()` for end-user authorization.
- [ ] No RPC body calls `public.current_user_*` wrappers.
- [ ] Every `public.server_gate3_*` RPC has `REVOKE ALL ... FROM public, anon, authenticated; GRANT EXECUTE ... TO service_role`.
- [ ] Every `private._internal_gate3_*` RPC has no grants beyond what `private` schema usage already restricts.
- [ ] `app_events` CHECK migration drops the named constraint explicitly and aborts on name drift.
- [ ] No CRM policy contains `OR private._internal_is_platform_admin(...)` or `OR public.current_user_is_platform_admin()`.

When all boxes are checked, this review-only set is cleared to be copied into `supabase/migrations/` for apply.

---

## v7 patch (post-Codex SQL/RPC review)

The following corrections were applied to the review-only set after Codex's
review of the actual SQL/RPC files. No code has been promoted to
`supabase/migrations/` yet.

- **DO-block syntax (0020, 0027, 0028).** Every `do $$ ... $$;` block now
  ends with an explicit `END;` line followed by `$$;`. The legacy `end $$;`
  one-liner is forbidden and scanned for by smoke test G3-T102.
- **Extension schema assertions (0020).** After `create extension if not exists`,
  the migration now hard-fails with `gate3.extension_schema_mismatch` if `citext`
  or `pg_trgm` is installed outside the `extensions` schema (covers the case
  where a prior install placed them in `public`).
- **Gate 2 event names (0027).** The CHECK now lists the *actual* Gate 2
  event names (`storage.upload_init`, `storage.signed_url_issued`,
  `storage.upload_validated`, `storage.delete`, `storage.cleanup_temp`) — the
  previous dotted forms (`storage.upload.init`, etc.) were wrong.
- **CHECK lookup hardening (0027).** Instead of a single `SELECT INTO` that
  silently picks one matching constraint, the migration now counts matches
  and aborts with `gate3.app_events_check_missing` (zero) or
  `gate3.app_events_check_ambiguous` (more than one) before the existing
  name-drift check.
- **`GET DIAGNOSTICS` boolean bug (0025).** Removed `v_exists boolean` and
  the `GET DIAGNOSTICS v_exists = ROW_COUNT` line in
  `_internal_gate3_customers_validate_contact_workspace`. The function now
  uses `IF NOT FOUND THEN ... gate3.contact_not_found` after `SELECT ... INTO`.
- **Trigger binding split (0025).** `customers_validate_contact_workspace_biud`
  is replaced by two narrower triggers:
  - `..._bi` on INSERT, and
  - `..._bu_restore` on UPDATE `WHEN (OLD.deleted_at IS NOT NULL AND NEW.deleted_at IS NULL)`.
  Routine customer UPDATE / change_status / assign / trash no longer take a
  contact lock, eliminating the lock-order inversion against `contact.trash`.
- **Lock order — `customer.restore` (0028).** The RPC now peeks the customer
  without a lock, locks the **contact first**, locks the **customer second**,
  and rechecks state under both locks before authorizing. This matches the
  global Gate 3 lock order (contact → customer (id asc)) and aligns with
  `contact.trash` to prevent deadlock.
- **`returns jsonb` (0028).** All `public.server_gate3_*` wrappers (and their
  `private._internal_gate3_*` cores) return `jsonb` instead of the composite
  `private.gate3_mutation_dto`. The composite type is removed entirely; the
  RPC body builds the DTO via `jsonb_build_object(...)`. This avoids a
  PostgREST serialization risk and stops exposing a `private.*` type over the
  RPC surface. A new apply-time invariant (`gate3.rpc_return_type_invariant`)
  enforces it.
