# Gate 3 — Test Plan (REVIEW-ONLY)

Status: **review-only**. No tests implemented. Pairs with the Gate 3 v6 plan (`docs/gate3-contacts-customers/README.md` §9) — this file consolidates G3-T1 through G3-T101 in execution-ready form for sub-gate 3E.

All tests run against a **real Postgres** (no mocks for race tests). Persona fixtures:
- `userA` — admin of `wsA` only.
- `userB` — admin of `wsB` only.
- `userAgent` — `agent` role in `wsA`.
- `userViewer` — `viewer` role in `wsA`.
- `platformAdminOnly` — has `platform_admins` row, **no** workspace membership.
- `platformAdminMember` — `platform_admins` row + workspace `admin` in `wsA`.

## §9.1 — Direct client DML denial (T1–T7)

- T1 `authenticated` client `.from('contacts').insert(...)` → `42501` permission denied.
- T2 `authenticated` client `.from('contacts').update(...).eq(...)` → `42501`.
- T3 `authenticated` client `.from('contacts').delete().eq(...)` → `42501`.
- T4 Same three for `public.customers`.
- T5 `anon` client cannot SELECT either table (RLS denies, no `to anon` grant).
- T6 `authenticated` member SELECT on `contacts` returns only active rows of their workspace.
- T7 `authenticated` admin SELECT on `contacts` with trash filter returns trashed rows of their workspace.

## §9.2 — RLS read scope (T8–T13)

- T8–T10 Members of `wsA` cannot SELECT `wsB` rows; cross-workspace SELECT returns 0 rows.
- T11 `viewer` can SELECT active rows; cannot SELECT trash.
- T12 `admin` can SELECT both active and trash.
- T13 No policy grants INSERT/UPDATE/DELETE to any role (assertion via `pg_policies`).

## §9.3 — Platform admin has no CRM RLS escape (T14–T18)

- T14 `platformAdminOnly` SELECT on `contacts` of `wsA` returns 0 rows (no RLS escape).
- T15 Same for `customers`.
- T16 Same for trash.
- T17 Grep test: no CRM policy text contains `current_user_is_platform_admin` or `_internal_is_platform_admin`.
- T18 `platformAdminMember` SELECT on `wsA` rows succeeds only because of normal membership.

## §9.4 — `app_events` PII safety (T19–T22)

- T19 Every Gate 3 `app_events` row written during the suite has `metadata` keys in the allow-list (`kind`, `reason`, `from`, `to`, `assigned_to_present`). No other keys.
- T20 Regex scan over `metadata::text`: no email, no `+\d{8,}` phone, no street-address keywords, no name-like long strings.
- T21 `workspace_id` on the event row equals the loaded row's workspace (asserted by reloading the mutated row).
- T22 `actor_user_id` equals `_actor_user_id` passed to the RPC, which equals the calling session user.

## §9.5 — Trash & restore semantics (T23–T26)

- T23 Trashing a contact with an active customer raises `gate3.contact_has_active_customer`; row unchanged.
- T24 Trashing a contact with NO active customers succeeds; `deleted_at`, `deleted_by`, `purge_after` (=now+30d) all non-NULL.
- T25 Restore clears all three trash fields atomically.
- T26 `purge_after` is exactly `deleted_at + interval '30 days'` ± 1s.

## §9.6 — Immutability (T27–T31)

- T27 UPDATE `contacts.id` → raises `gate3.immutable_field: id`.
- T28 UPDATE `contacts.workspace_id` → raises.
- T29 UPDATE `contacts.created_at` / `created_by` → raises.
- T30 UPDATE `customers.contact_id` → raises.
- T31 UPDATE `customers.workspace_id` → raises.

## §9.7 — `display_name` DB-computed (T32–T34)

- T32 INSERT person with `first_name='Ada'`, `last_name='Lovelace'`, supplied `display_name='HACKED'` → stored value is `'Ada Lovelace'`.
- T33 INSERT company with `company_name='Acme'` and no person fields → `display_name = 'Acme'`.
- T34 INSERT with no name fields → raises `gate3.display_name_unresolvable`.

## §9.8 — Same-workspace integrity (T35–T37)

- T35 INSERT customer where contact belongs to a different workspace → `gate3.contact_workspace_mismatch`.
- T36 INSERT customer where contact does not exist → `gate3.contact_not_found`.
- T37 INSERT customer where contact is trashed → `gate3.contact_is_trashed`.

## §9.9 — Search (T38–T41)

- T38 Turkish fold: query `'sirin'` matches contact with `display_name='Şirin'` via `search_normalized` GIN trgm.
- T39 `tsvector` query matches multi-token names.
- T40 Phone search by digit-only suffix matches `primary_phone_e164` via folded digit copy.
- T41 Indexes `contacts_search_tsv_gin`, `contacts_search_normalized_trgm_gin` exist (via `pg_indexes`).

## §9.10 — Service-context helper (T42–T49 + T50–T53)

- T42 `private._internal_is_service_context()` returns `true` when called with the service-role key.
- T43 Returns `false` for `authenticated` client.
- T44 Returns `false` for `anon`.
- T45 Returns `false` when no JWT (raw psql with no claim).
- T46 Trash-state guard rejects an `authenticated` UPDATE attempt that toggles `deleted_at` (even if a future grant slipped through).
- T47 Trash-state guard accepts a service-role UPDATE.
- T48 Schema absence: `public.contacts` has no `notes` column (`information_schema.columns`).
- T49 Schema absence: `public.customers` has no `pipeline_stage` or `last_activity_at`.
- T50 Helper exists and is `SECURITY DEFINER`, `STABLE`, owned by appropriate role.
- T51 Helper is not callable by `authenticated` / `anon` (`has_function_privilege`).
- T52 Guard trigger calls helper, not `auth.uid() is null` (function-body regex scan).
- T53 Anonymous session cannot mutate `deleted_at` even when an INSERT/UPDATE policy is hypothetically added — guard still rejects.

## §9.11 — Actor fields (T54–T63)

- T54 INSERT with `created_by IS NULL` → `gate3.actor_field_required: created_by`.
- T55 INSERT with `updated_by IS NULL` → `gate3.actor_field_required: updated_by`.
- T56 UPDATE with `updated_by IS NULL` → raises.
- T57 Trash with `deleted_by IS NULL` → raises.
- T58 Restore-path payload that fails to clear `deleted_by` → AFTER invariant `gate3.active_row_invariant_violation`.
- T59 Created row's `created_by` equals the `_actor_user_id` passed to the RPC.
- T60 Updated row's `updated_by` equals the latest caller; previous `created_by` unchanged.
- T61 Trashed row's `deleted_by` equals the trashing caller.
- T62 Restored row's `deleted_by` is NULL.
- T63 Trigger never derives actor from `auth.uid()` (function-body regex scan over actor-validation triggers).

## §9.12 — Contact-trash / customer-create race (T64–T68)

- T64 Sequential: trash contact then create customer → `gate3.contact_is_trashed`.
- T65 `customer.create` against trashed contact → rejected.
- T66 `customer.update` that moves an active customer onto a trashed contact → rejected.
- T67 `customer.restore` succeeds when no other active customer for `(workspace_id, contact_id)` exists.
- T68 `customer.restore` fails with `gate3.active_customer_already_exists` when one exists.

## §9.13 — Platform-admin server-function isolation (T69–T72)

- T69 `platformAdminOnly` calls `contact.create` in `wsA` → rejected at RPC (`gate3.forbidden`).
- T70 Same for `contact.update` / `trash` / `restore`.
- T71 Same for all 6 customer mutations.
- T72 `platformAdminMember` succeeds (or fails) **only** based on workspace role; platform-admin status alone never raises the threshold.

## §9.14 — `app_events` CHECK migration (T73–T78)

- T73 Pre-migration: `pg_constraint` shows exactly one CHECK on `event_type` named `app_events_event_type_check` with Gate 2 values only.
- T74 Post-migration: same name, value set is Gate 2 ∪ Gate 3, no duplicates.
- T75 Inserting each Gate 3 `event_type` via service-role succeeds.
- T76 Inserting an unknown `event_type` rejected.
- T77 Renaming the CHECK before re-running migration → raises `gate3.app_events_check_name_drift`. No second CHECK created.
- T78 Suite-wide PII scan over all Gate 3 `app_events.metadata` — zero matches for name/email/phone/address/notes regex.

## §9.15 — Loaded-row authorization & cross-workspace spoof (T79–T95)

- T79 `contact.update({contact_id: contactB.id, workspace_id: wsA.id})` as `userA` → rejected; `contactB` unchanged.
- T80 `contact.trash` cross-workspace → rejected; `deleted_at` unchanged.
- T81 `contact.restore` cross-workspace → rejected.
- T82 `customer.update` cross-workspace → rejected.
- T83 `customer.changeStatus` cross-workspace → rejected; status unchanged.
- T84 `customer.assign` cross-workspace → rejected.
- T85 `customer.trash` cross-workspace → rejected.
- T86 `customer.restore` cross-workspace → rejected.
- T87 `customer.create({contact_id: contactB.id, workspace_id: wsA.id})` as `userA` → rejected (`gate3.workspace_id_mismatch` or `gate3.forbidden`).
- T88 `customer.create({contact_id: contactA.id})` (no workspace_id) → succeeds; persisted `workspace_id = contactA.workspace_id`.
- T89 `contact.restore` succeeds → reloaded row has all three trash fields NULL; `updated_by` set.
- T90 `customer.restore` succeeds → reloaded row has all three trash fields NULL; `updated_by` set.
- T91 `customer.restore` where linked contact is trashed → `gate3.contact_is_trashed`.
- T92 Concurrent restore race (N=20): loser surfaces `gate3.active_customer_already_exists` (mapped from `23505`), never raw Postgres.
- T93 Active-row invariant — INSERT active contact with non-NULL `deleted_by` → `gate3.active_row_invariant_violation`.
- T94 Active-row invariant — UPDATE that clears `deleted_at` but leaves `purge_after` → raises.
- T95 Trashed-row invariant — service-role UPDATE that sets `deleted_at` with NULL `purge_after` → raises.

## §9.16 — Transactional RPC implementation (T96–T101)

- T96 Per-mutation single-RPC-call assertion: spy on `supabaseAdmin` in test harness; for each Gate 3 mutation server fn, exactly one `supabaseAdmin.rpc('server_gate3_*', ...)` call and zero `from(contacts|customers).<verb>(...)` calls. **One test per mutation × 10.**
- T97 RPC grants: each `public.server_gate3_*` has `EXECUTE` to `service_role` only. `has_function_privilege('authenticated', sig, 'EXECUTE')` returns false; same for `anon` and `public`. Asserted via `information_schema.role_routine_grants`.
- T98 Real-DB concurrency (N=20): in two parallel transactions, T_A calls `server_gate3_contact_trash` and T_B calls `server_gate3_customer_create` for the same contact. The loser surfaces `gate3.contact_has_active_customer` or `gate3.contact_is_trashed`. No interleaving leaves an active customer referencing a trashed contact.
- T99 Static AST scan (`ts-morph`): for each Gate 3 mutation server fn, exactly one `rpc('server_gate3_*', ...)` call; zero `from('contacts'|'customers').(select|insert|update|delete|upsert)(...)` calls. Catches future split-transaction regressions.
- T100 Browser/client `client.rpc('server_gate3_contact_trash', {...})` from `authenticated` returns `42501`. Same for one representative customer RPC.
- T101 Platform admin without membership cannot mutate via either path:
  - (a) TanStack server fn call as `platformAdminOnly` → rejected before RPC by the membership check (or by the RPC itself).
  - (b) `supabaseAdmin.rpc('server_gate3_customer_update', { _actor_user_id: platformAdminOnly.id, ... })` → RPC internal role check raises `gate3.forbidden`.

## Static checks (additional)

- **S1** Every `public.server_gate3_*` function's first parameter is `_actor_user_id uuid`. Query `pg_proc.proargnames[1]` and `pg_proc.proargtypes[0]`. (Also asserted at apply time by `0028_gate3_rpcs.sql`.)
- **S2** No `public.server_gate3_*` or `private._internal_gate3_*` body matches `/auth\.uid\s*\(/i` or `/public\.current_user_/i`. (Also asserted at apply time.)
- **S3** RLS grep — no CRM policy text matches `current_user_is_platform_admin` or `_internal_is_platform_admin`.
- **S4** Schema absence — `public.contacts.notes`, `public.customers.pipeline_stage`, `public.customers.last_activity_at` all absent.
- **S5** Every `public.server_gate3_*` function returns `jsonb` (`pg_proc.prorettype = 'jsonb'::regtype`). No public wrapper exposes a `private.*` composite over the wire. Also asserted at apply time.

## Patch v7 — Codex post-SQL/RPC review additions

The following test cases extend the suite (G3-T102 … G3-T108) and the static-check
list. They cover the v7 fixes (DO-block syntax, Gate 2 event-name correction,
GET DIAGNOSTICS removal, lock-order overhaul, jsonb return type, extension-schema
assertions).

- **G3-T102 — SQL parseability smoke test (DO blocks).**
  Scan every `docs/gate3-migrations/*.sql` file:
  - assert NO occurrence of `^end \$\$;` (legacy form),
  - assert every `do $$` block terminates with a line matching `^END;\s*$` followed
    by a line matching `^\$\$;\s*$`,
  - run each migration file through `EXPLAIN` / `prepare` via a throwaway role
    (or simply `psql -f` against a scratch DB) and assert no parse error.

- **G3-T103 — app_events CHECK uses real Gate 2 event names.**
  After applying `0027`, the recreated CHECK constraint definition must contain
  exactly the union of:
  - Gate 2: `storage.upload_init`, `storage.signed_url_issued`,
    `storage.upload_validated`, `storage.delete`, `storage.cleanup_temp`
  - Gate 3: `contact.{created,updated,trashed,restored}`,
    `customer.{created,updated,status_changed,assigned,trashed,restored}`
  and MUST NOT contain any of the previously-wrong dotted names
  (`storage.upload.init`, `storage.upload.commit`, `storage.signed_url.read`,
  `storage.signed_url.write`, `storage.cleanup.temp`).

- **G3-T104 — app_events CHECK migration fails on zero or multiple event_type CHECKs.**
  In a scratch DB:
  - (a) drop the Gate 2 CHECK then run `0027` → expect `gate3.app_events_check_missing`.
  - (b) add a second CHECK referencing `event_type` (different name), then run
    `0027` → expect `gate3.app_events_check_ambiguous`.
  - (c) rename the Gate 2 CHECK then run `0027` → expect
    `gate3.app_events_check_name_drift`.

- **G3-T105 — Extension schema assertions.**
  - (a) Drop and recreate `citext` in `public` schema; run `0020` → expect
    `gate3.extension_schema_mismatch: citext must live in schema 'extensions'`.
  - (b) Same for `pg_trgm`.

- **G3-T106 — Lock-order concurrency suite (real DB).**
  Run each scenario twice with the participating txns started in both orders
  and assert no `deadlock_detected` (SQLSTATE 40P01) is ever raised. Allowed
  outcomes are commit, typed gate3 error, or serialization retry.
  - **T106a** `contact.trash` vs `customer.create` on the same contact.
  - **T106b** `contact.trash` vs `customer.trash` on a customer of the same contact.
  - **T106c** `contact.trash` vs `customer.restore` on a customer of the same contact.
  - **T106d** Two concurrent `customer.restore` on different customers of the
    same contact → exactly one succeeds; the other gets typed
    `gate3.active_customer_already_exists`.

- **G3-T107 — `customer.restore` locks contact BEFORE customer and rechecks.**
  Static + dynamic:
  - (a) Static: parse `_internal_gate3_customer_restore` body and assert the
    `FOR UPDATE` on `public.contacts` appears textually before the `FOR UPDATE`
    on `public.customers`.
  - (b) Dynamic: simulate a concurrent `contact.trash` that commits in the
    window between the peek and the contact lock; the restore must observe the
    new `contact.deleted_at` and raise `gate3.contact_is_trashed` (not silently
    restore against a trashed contact).

- **G3-T108 — Routine customer mutations take NO contact lock.**
  Using `pg_locks` snapshots inside the same backend (or `pg_locks` queried
  from a sibling session by `pid`), assert that during
  `customer.update` / `customer.change_status` / `customer.assign` / `customer.trash`:
  - exactly one `RowExclusiveLock` on `public.customers` for the target row,
  - **zero** `RowShareLock` / `RowExclusiveLock` / `ShareLock` entries on
    `public.contacts` attributable to the transaction.
  Also asserts the `customers_validate_contact_workspace_*` triggers did not
  fire (e.g. by counting `pg_stat_user_functions` calls before/after).

- **G3-T109 — Trash RPCs reject NULL `_reason` with typed error.**
  - **T109a** `server_gate3_contact_trash(actor, contact_id, NULL)` raises
    `gate3.reason_required` (SQLSTATE `P0001`, message text `gate3.reason_required`).
    The contact row is unchanged (`deleted_at` still NULL, no `app_events`
    `contact.trashed` row written).
  - **T109b** `server_gate3_customer_trash(actor, customer_id, NULL)` raises
    `gate3.reason_required` likewise. Customer row unchanged; no
    `customer.trashed` event recorded.
  - **T109c** The guard fires BEFORE the `FOR UPDATE` row load — assert no
    `RowExclusiveLock` was acquired on the target row (snapshot `pg_locks`
    in a sibling session). Confirms the typed-error path is stable and does
    NOT rely on a downstream `23502` NOT NULL violation.



## Fixtures bootstrap

Fixtures use **service-role** to seed contacts/customers (bypasses RLS but still goes through triggers). All test-only inserts:
- supply explicit `created_by` / `updated_by`,
- use the same actor-field-validation triggers,
- never bypass the active-row invariant.

Cleanup uses service-role `DELETE` (the only path that can hard-delete in tests).
