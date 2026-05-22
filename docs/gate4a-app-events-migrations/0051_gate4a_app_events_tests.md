# Gate 4A — `app_events` CHECK migration tests (review-only)

Static + post-apply assertions for `0050_gate4a_app_events_check.sql`.
**No SQL applied yet.** This document is the test matrix Codex should approve
before the migration is copied into `supabase/migrations/`.

> Migration `0050` performs **zero inserts** and **zero savepoints**. All
> accept/reject probes live in this test suite and are executed in a
> controlled **post-apply test transaction / scratch context** (e.g.
> `BEGIN; ... ROLLBACK;` on a disposable DB, or a dedicated test runner)
> so that no event row survives.

## Pre-apply assertions (Phase A of `0050`)

| ID | Assertion | Method | Expected | Typed error if violated |
|---|---|---|---|---|
| AE-1 | Exactly one CHECK named `app_events_event_type_check` on `public.app_events` (`contype='c'`). | `pg_constraint` count | count = 1 | `gate4a_app_events.check_missing_or_ambiguous` |
| AE-2 | **Exact-set** match: parse `pg_get_constraintdef` via `regexp_matches(def, '''([^'']+)''', 'g')`, dedupe + sort, compare with `IS DISTINCT FROM` to the expected sorted 15-element baseline. Missing OR extra slugs both abort. | regex parse + array equality | actual = expected (sorted) | `gate4a_app_events.current_set_drift` |
| AE-3 | Double-apply guard: none of the 9 new `customer_request.*` slugs already appears in the existing CHECK. | array intersection | empty | `gate4a_app_events.new_types_already_present` |

## Post-apply assertions (Phase C of `0050`)

| ID | Assertion | Method | Expected | Typed error if violated |
|---|---|---|---|---|
| AE-4 | Exactly one CHECK named `app_events_event_type_check` on `public.app_events` after replacement. | `pg_constraint` count | count = 1 | `gate4a_app_events.post_check_missing_or_ambiguous` |
| AE-5 | **Exact-set** match: parse the new `pg_get_constraintdef` the same way and compare with `IS DISTINCT FROM` to the expected sorted 24-element target set. Missing OR extra slugs (including any stray `customer_request.*` typo, any new `storage.*`/`contact.*`/`customer.*` not in the baseline, or any unrelated slug) both abort. | regex parse + array equality | actual = expected (sorted) | `gate4a_app_events.post_set_drift` |

## Static / out-of-band tests (run by reviewer against `0050`)

| ID | Check | Tool | Expected |
|---|---|---|---|
| AE-S1 | No bare `END` line before `$aec_pre$` / `$aec_post$`. | `grep -nE '^[[:space:]]*END[[:space:]]*$' 0050_gate4a_app_events_check.sql` | 0 matches |
| AE-S2 | Exactly 9 distinct `customer_request.*` literals appear in the `ADD CONSTRAINT` block. | grep | 9 |
| AE-S3 | **Zero** `INSERT INTO public.app_events` anywhere in `0050`. | `grep -niE 'INSERT[[:space:]]+INTO[[:space:]]+public\.app_events' 0050_gate4a_app_events_check.sql` | 0 matches |
| AE-S3b | **Zero** `SAVEPOINT` and **zero** `ROLLBACK TO SAVEPOINT` in `0050`. | `grep -niE '(^|[^a-z])SAVEPOINT([^a-z]|$)' 0050_gate4a_app_events_check.sql` and `grep -niE 'ROLLBACK[[:space:]]+TO[[:space:]]+SAVEPOINT' 0050_gate4a_app_events_check.sql` | 0 matches each |
| AE-S4 | No `GRANT`, `REVOKE`, `CREATE POLICY`, `ALTER POLICY`, `DROP POLICY`, `CREATE FUNCTION`, `CREATE VIEW`, `CREATE TRIGGER`. | grep | 0 matches |
| AE-S5 | No reference to `customer_requests`, `customer_request_*` join tables, `vocabulary_terms`, or any `server_*` / `_internal_*` function in `0050`. | grep | 0 matches |
| AE-S6 | `BEGIN`/`COMMIT` wraps the entire migration; Phase B is a single drop+add of the same constraint name. | manual | confirmed |
| AE-S7 | Phase A and Phase C each use `regexp_matches(def, '''([^'']+)''', 'g')` + `array_agg(DISTINCT ... ORDER BY ...)` + `IS DISTINCT FROM` against a sorted expected literal array. | manual | confirmed |

## Phase A / Phase C exact-set drift unit tests (run against a scratch DB)

Each test mutates a disposable copy of `public.app_events_event_type_check`
inside a `BEGIN ... ROLLBACK` block, then runs `0050` and asserts the typed
error fires. Nothing persists.

| ID | Setup | Run | Expected |
|---|---|---|---|
| AE-D1 | Drop one of the 15 baseline slugs from the existing CHECK. | Run `0050`. | Phase A aborts with `gate4a_app_events.current_set_drift`. |
| AE-D2 | Add an extra slug (e.g. `'contact.archived'`) to the existing CHECK. | Run `0050`. | Phase A aborts with `gate4a_app_events.current_set_drift` (extras detected — exact-set, not subset). |
| AE-D3 | Pre-insert one of the 9 new `customer_request.*` slugs into the existing CHECK. | Run `0050`. | Phase A aborts with `gate4a_app_events.new_types_already_present`. |
| AE-D4 | Patch `0050` Phase B to also add `'customer_request.bogus'`. | Run patched `0050`. | Phase C aborts with `gate4a_app_events.post_set_drift` (extras detected). |
| AE-D5 | Patch `0050` Phase B to omit one of the 9 new slugs. | Run patched `0050`. | Phase C aborts with `gate4a_app_events.post_set_drift` (missing detected). |
| AE-D6 | Patch `0050` Phase B to omit one of the 15 baseline slugs. | Run patched `0050`. | Phase C aborts with `gate4a_app_events.post_set_drift`. |

## Side-effect invariants (assert after apply, before any RPC PR)

| ID | Invariant | Query/Check |
|---|---|---|
| AE-I1 | `public.app_events` row count unchanged by the migration. | snapshot count before / after = equal. |
| AE-I2 | No `customer_request.*` rows in `app_events`. | `SELECT count(*) FROM public.app_events WHERE event_type LIKE 'customer_request.%'` = 0. |
| AE-I3 | RLS on `public.app_events` unchanged. | `pg_class.relrowsecurity` and `pg_policies` for `app_events` unchanged. |
| AE-I4 | Grants on `public.app_events` unchanged for `anon`, `authenticated`, `service_role`. | `information_schema.role_table_grants` snapshot equal. |
| AE-I5 | No new public function/view/trigger created. | `pg_proc` / `pg_views` / `pg_trigger` snapshots equal in `public` for objects whose name contains `app_events` or `customer_request`. |
| AE-I6 | Constraint name preserved: `app_events_event_type_check` is still the only event_type CHECK. | same as AE-4. |
| AE-I7 | **No sequence advancement** on any `app_events` identity/serial. | `SELECT last_value, is_called FROM pg_sequences WHERE schemaname='public' AND sequencename LIKE 'app_events%'` snapshot equal before/after. |

## Acceptance / rejection behavior (POST-APPLY tests, scratch transaction)

These tests run **after** `0050` has been applied, inside a dedicated test
transaction (`BEGIN; ... ROLLBACK;`) or a disposable DB. They are **not**
part of migration logic. Each insert sets the minimum columns required by
the existing `app_events` schema; the transaction is rolled back so no row
or sequence value persists.

| ID | Scenario | Expected |
|---|---|---|
| AE-B1 | Insert with `event_type` = each of the 9 new `customer_request.*` slugs. | Accepted (subject to existing RLS — unchanged by this PR). |
| AE-B2 | Insert with `event_type` = `'customer_request.unknown_action'`. | `check_violation`. |
| AE-B3 | Insert with `event_type` = `'customer_request.Created'` (case-sensitivity guard). | `check_violation`. |
| AE-B4 | Insert with each of the 15 pre-existing event types. | Accepted, same as before. |
| AE-B5 | Insert with `event_type` = `''` or `NULL`. | Rejected (CHECK + existing `NOT NULL` if applicable). |

> Runner contract: AE-B* MUST wrap each scenario in `BEGIN; ... ROLLBACK;`
> so that no row is committed and no sequence is advanced. If the runner
> uses `SAVEPOINT`, that savepoint lives in the **test harness**, not in
> `0050`.

## Out-of-scope confirmations (must remain true)

- `0050` contains **zero** `INSERT INTO public.app_events`.
- `0050` contains **zero** `SAVEPOINT` and **zero** `ROLLBACK TO SAVEPOINT`.
- No event rows emitted by the migration.
- No `app_events` sequence advancement caused by the migration.
- No change to `app_events` RLS or grants.
- No new public function, view, trigger, or RPC.
- No client write path. No UI change.
- No Gate 4B Properties work. No Customer Memory. No Activities.
- Metadata allow-list per event type is documentation only (see
  `docs/gate4a-migrations/0045_gate4a_app_events.md`); enforcement belongs
  to the future RPC + server-function tests.

## Readiness

Ready for Codex re-review of the patched CHECK migration plan and tests.
Stop here — do not copy into `supabase/migrations/` and do not apply.
