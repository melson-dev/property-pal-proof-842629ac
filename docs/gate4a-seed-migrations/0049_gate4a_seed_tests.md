# Gate 4A Seed — Test Matrix (Review Only)

Status: **review only**. Pairs with
`docs/gate4a-seed-migrations/0048_gate4a_customer_request_status_seed.sql`.
No SQL applied. Nothing copied into `supabase/migrations/`. No RPC, UI,
`app_events` CHECK, Gate 4B, Memory, or Activities work.

All tests run as `authenticated` (or `anon` where noted) against a dev DB
where 0048 has been applied. Tests are deterministic and side-effect-free
unless explicitly noted.

---

## Static / data-shape assertions

| ID    | Assertion | SQL probe (illustrative) |
|-------|-----------|--------------------------|
| S-1   | Exactly 4 active rows in `customer_request_status`. | `select count(*) from vocabulary_terms where category='customer_request_status' and deprecated_at is null;` → `4` |
| S-2   | All four target slugs are present and active. | `select array_agg(slug order by slug) ... where deprecated_at is null;` → `{cancelled,fulfilled,open,paused}` |
| S-3   | Each target row has the expected `label_key`. | per-slug `label_key` matches `customer_request_status.<slug>` |
| S-4   | Each target row has the expected `sort_order`. | `open=10, paused=20, fulfilled=30, cancelled=40` |
| S-5   | No EXTRA active rows in this category (whitelisted slug set). | filter `slug <> all (...)` returns 0 rows |
| S-6   | `(category, slug)` uniqueness holds (no duplicate active slug). | `select slug, count(*) ... group by slug having count(*) > 1` → 0 rows |
| S-7   | Re-running the seed in a fresh transaction commits with no row count delta and no slug churn. | snapshot `(slug, label_key, sort_order)` before/after re-run, diff = empty |
| S-7b  | **Idempotency / no `updated_at` churn**: re-running the seed leaves `updated_at` unchanged for all four rows. | snapshot `(slug, updated_at)` before re-run, compare after — all four `updated_at` values are byte-identical |
| S-8   | A row deprecated before the seed is NOT restored (Phase A aborts with `gate4a_seed.deprecated_target_slug`). | manual D-3 staging scenario |

## Authorization / grants posture (must remain unchanged from Gate 4-0)

| ID    | Assertion |
|-------|-----------|
| S-9   | `authenticated` cannot INSERT/UPDATE/DELETE on `vocabulary_terms` — `has_table_privilege('authenticated', 'public.vocabulary_terms', 'INSERT|UPDATE|DELETE')` → false for each. |
| S-10  | `anon` cannot SELECT/INSERT/UPDATE/DELETE on `vocabulary_terms` — `has_table_privilege('anon', 'public.vocabulary_terms', 'SELECT|INSERT|UPDATE|DELETE')` → false for each. |

## Audit isolation

| ID    | Assertion |
|-------|-----------|
| S-11  | `app_events_event_type_check` is unchanged by this PR. Snapshot `pg_get_constraintdef` for `app_events_event_type_check` before/after applying 0048 — byte-identical. No `customer_request.*` event types added. |
| S-11b | No `app_events` row is inserted by 0048 (count delta on `app_events` across the seed transaction = 0). |

## API surface isolation

| ID    | Assertion |
|-------|-----------|
| S-12  | No new public function added by this PR. `select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public';` snapshot before/after = unchanged. |
| S-12b | No new view added by this PR (O-3). `select count(*) from pg_views where schemaname='public';` snapshot before/after = unchanged. |

## RPC default-resolution probe

| ID    | Assertion |
|-------|-----------|
| S-13  | The future `customer_request_create` default-status resolution succeeds: `select id from vocabulary_terms where category='customer_request_status' and slug='open' and deprecated_at is null;` returns exactly one row. |

---

## Negative / drift scenarios (manual, staging-only — NOT in CI)

| ID    | Scenario | Expected outcome |
|-------|----------|------------------|
| D-1   | Pre-insert an active row with slug `urgent` under category `customer_request_status`, then run seed. | Seed aborts with `gate4a_seed.unexpected_active_rows: ... {urgent}`. No rows inserted or modified. |
| D-2   | Pre-insert `open` row with `sort_order = 99` (active), then run seed. | Seed aborts with `gate4a_seed.label_or_sort_drift: open(... sort_order=99 expected 10)`. |
| D-3   | Pre-insert `paused` row, then set `deprecated_at = now()`, then run seed. | Seed aborts with `gate4a_seed.deprecated_target_slug: {paused}`. No auto-restore. |
| D-4   | Run seed against a DB where 0040 was NOT applied (CHECK lacks `customer_request_status`). | Seed aborts with `gate4a_seed.category_missing`. |

---

## Parseability / smoke tests

| ID    | Assertion | How to run |
|-------|-----------|------------|
| S-14  | **Static scan — PL/pgSQL terminator correctness**: every `DO $$ ... $$` body in `0048` ends with `END;` (semicolon present) immediately before the closing dollar-quote tag. | Shell: `grep -n 'END$' docs/gate4a-seed-migrations/0048_gate4a_customer_request_status_seed.sql` → must return 0 lines. Confirm the two matches are `END IF;` inside the bodies, not bare `END` terminators. |
| S-15  | **Live parse smoke** (preferred when a disposable DB is available): run 0048 inside a transaction that is always rolled back, with `ON_ERROR_STOP=1`. | `psql "..." -v ON_ERROR_STOP=1 -c "BEGIN; $(cat 0048) ROLLBACK;"` — must exit 0 with no stderr. |

---

## Out-of-scope confirmations (must all remain true after 0048)

- `app_events_event_type_check` unchanged.
- No `customer_request.*` events emittable.
- No new `public.*` function.
- No new `public.*` view.
- No GRANT/REVOKE change on `vocabulary_terms` (Gate 4-0 grants intact:
  `authenticated` SELECT-only; `anon` no privileges).
- No client DML path created.
- No UI change.
- No Gate 4B Properties work.
- No Customer Memory or Activities work.
