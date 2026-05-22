# Gate 4A — `app_events` CHECK migration tests (review-only)

Static + post-apply assertions for `0050_gate4a_app_events_check.sql`.
**No SQL applied yet.** This document is the test matrix Codex should approve
before the migration is copied into `supabase/migrations/`.

## Pre-apply baseline (assertions in Phase A of `0050`)

| ID | Assertion | Expected | Typed error if violated |
|---|---|---|---|
| AE-1 | Exactly one CHECK named `app_events_event_type_check` on `public.app_events` (`contype='c'`). | count = 1 | `gate4a_app_events.check_missing_or_ambiguous` |
| AE-2 | Existing CHECK definition contains all 15 current event types (`storage.*` 5, `contact.*` 4, `customer.*` 6). | all present | `gate4a_app_events.current_set_drift` (lists missing) |
| AE-3 | None of the 9 new `customer_request.*` slugs already appears in the existing CHECK (double-apply guard). | none present | `gate4a_app_events.new_types_already_present` |

## Post-apply assertions (Phase C of `0050`)

| ID | Assertion | Expected | Typed error if violated |
|---|---|---|---|
| AE-4 | Exactly one CHECK named `app_events_event_type_check` on `public.app_events` after replacement. | count = 1 | `gate4a_app_events.post_check_missing_or_ambiguous` |
| AE-5 | New CHECK definition contains all 24 expected slugs (15 existing + 9 new). | all present | `gate4a_app_events.post_missing_slugs` (lists missing) |
| AE-6 | No `customer_request.*` slug outside the approved 9 leaked into the new CHECK (typo guard). | none stray | `gate4a_app_events.post_unexpected_customer_request_slug` |
| AE-7 | Probe insert of `customer_request.created` succeeds (rolled back via SAVEPOINT — no row survives). | accepted | `gate4a_app_events.post_probe_accept_failed` |
| AE-8 | Probe insert of `gate4a_app_events.__probe_invalid__` raises `check_violation` (rolled back). | rejected | `gate4a_app_events.post_probe_reject_failed` |

## Static / out-of-band tests (run by reviewer)

| ID | Check | Tool | Expected |
|---|---|---|---|
| AE-S1 | No bare `END` line before `$aec_pre$` / `$aec_post$` in `0050`. | `grep -nE '^[[:space:]]*END[[:space:]]*$' 0050_gate4a_app_events_check.sql` | 0 matches |
| AE-S2 | Exactly 9 distinct `customer_request.*` literals appear in the `ADD CONSTRAINT` block. | grep | 9 |
| AE-S3 | No `INSERT INTO public.app_events` outside Phase C savepoint-wrapped probes. | grep | only 2 INSERTs, both inside `SAVEPOINT aec_probe*` / `ROLLBACK TO SAVEPOINT` |
| AE-S4 | No `GRANT`, `REVOKE`, `CREATE POLICY`, `ALTER POLICY`, `DROP POLICY`, `CREATE FUNCTION`, `CREATE VIEW`, `CREATE TRIGGER` in `0050`. | grep | 0 matches |
| AE-S5 | No reference to `customer_requests`, `customer_request_*` join tables, `vocabulary_terms`, or any `server_*` / `_internal_*` function in `0050`. | grep | 0 matches |
| AE-S6 | `BEGIN`/`COMMIT` wraps the entire migration; Phase B is a single drop+add of the same constraint name. | manual | confirmed |

## Side-effect invariants (assert after apply, before any RPC PR)

| ID | Invariant | Query/Check |
|---|---|---|
| AE-I1 | `public.app_events` row count unchanged by the migration. | snapshot count before / after = equal |
| AE-I2 | No `customer_request.*` rows in `app_events`. | `SELECT count(*) FROM public.app_events WHERE event_type LIKE 'customer_request.%'` = 0 |
| AE-I3 | RLS on `public.app_events` unchanged. | `pg_class.relrowsecurity` and `pg_policies` for `app_events` unchanged. |
| AE-I4 | Grants on `public.app_events` unchanged for `anon`, `authenticated`, `service_role`. | `information_schema.role_table_grants` snapshot equal. |
| AE-I5 | No new public function/view/trigger created. | `pg_proc` / `pg_views` / `pg_trigger` snapshots equal in `public` for objects whose name contains `app_events` or `customer_request`. |
| AE-I6 | Constraint name preserved: `app_events_event_type_check` still the only event_type CHECK. | same as AE-4. |

## Acceptance / rejection behavior (live, after apply)

| ID | Scenario | Expected |
|---|---|---|
| AE-B1 | Insert with `event_type` = any of the 9 new `customer_request.*` slugs. | Accepted (subject to existing app_events RLS — no RLS change in this PR). |
| AE-B2 | Insert with `event_type` = `customer_request.unknown_action`. | `check_violation`. |
| AE-B3 | Insert with `event_type` = `customer_request.Created` (case-sensitivity guard). | `check_violation`. |
| AE-B4 | Insert with each of the 15 pre-existing event types. | Accepted, same as before. |
| AE-B5 | Insert with `event_type` = `''` or `NULL`. | Rejected (CHECK + existing `NOT NULL` if applicable). |

## Out-of-scope confirmations (must remain true)

- No event rows inserted by `0050` (probes are SAVEPOINT-rolled back).
- No change to `app_events` RLS or grants.
- No new public function, view, trigger, or RPC.
- No client write path.
- No UI change.
- No Gate 4B Properties work.
- No Customer Memory.
- No Activities.
- Metadata allow-list per event type is documentation only (see
  `docs/gate4a-migrations/0045_gate4a_app_events.md`); enforcement belongs to
  the future RPC + server-function tests.

## Readiness

Ready for Codex review of the CHECK migration plan and tests. Stop here — do
not copy into `supabase/migrations/` and do not apply.
