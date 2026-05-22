# Gate 4A — Seed / Admin PR Planning (Review Only)

Status: **review only**. No SQL applied. Nothing copied into
`supabase/migrations/`. No RPCs implemented. No UI. No `app_events`
CHECK change. No Gate 4B / Memory / Activities work.

This document is the planning input for the Gate 4A Seed/Admin PR.
It supersedes the seed sketch in
`docs/gate4a-migrations/0044_gate4a_seed_manifest.md` for the seed-PR
specifics, and defers to the schema set already applied in dev
(migrations 0040–0043, consolidated under
`supabase/migrations/20260522033058_...sql`).

---

## 1. Goal

Seed exactly four active `vocabulary_terms` rows under
`category = 'customer_request_status'` so that the future Gate 4A
`customer_request_create` RPC can resolve a default
`status_slug = 'open'` to an active `status_term_id`.

| slug        | label_key                              | sort_order |
|-------------|----------------------------------------|-----------:|
| `open`      | `customer_request_status.open`         | 10 |
| `paused`    | `customer_request_status.paused`       | 20 |
| `fulfilled` | `customer_request_status.fulfilled`    | 30 |
| `cancelled` | `customer_request_status.cancelled`    | 40 |

Post-seed invariants:
- `count(*) WHERE category='customer_request_status' AND deprecated_at IS NULL = 4`
- The four slugs above are present and active.
- No other active slug exists in this category.
- No row is hard-deleted.
- Existing rows are not silently deprecated.

---

## 2. Recommended approach

**One-off idempotent seed migration**, applied under service-role via
the standard Supabase migration pipeline. **Not** an admin RPC.

Rationale:
- Initial status set is a fixed, schema-coupled vocabulary; the create
  RPC's contract depends on `slug='open'` existing. Treating it as
  schema-adjacent data (like an enum bootstrap) is the cleanest fit.
- A separate admin-RPC-backed seed would require shipping (and
  hardening) admin write paths into `vocabulary_terms` purely to deliver
  four rows — larger blast radius, more review surface, more code.
- Future taxonomy edits (adding a new status, deprecating one) are
  intentionally **out of scope** for this PR. When that need lands,
  it gets its own service-role migration or a properly scoped admin
  RPC, reviewed on its own merits.

The seed SQL runs as the migration role (service-role-equivalent),
bypassing RLS. No new public RPC, no new public admin-check wrapper.
Where helpers are needed, follow the **approved Gate 1 private
platform-admin helper pattern** (`private._internal_*` + thin
`SECURITY DEFINER` wrapper) — but for a fixed-vocabulary seed, no
helper beyond plain SQL is required.

---

## 3. Seed strategy & idempotency

Single SQL file, single transaction, three phases:

### Phase A — Pre-flight assertions

Inside a `DO` block, assert:

1. `vocabulary_terms_category_chk` exists and includes
   `'customer_request_status'` (Gate 4A pre-migration 0040 already
   applied).
2. No **extra** active rows exist in `customer_request_status` outside
   the expected four slugs. If found, raise typed error
   `gate4a_seed.unexpected_active_rows` listing the offending slugs.
   Do **not** auto-deprecate.
3. For each expected slug, if a row already exists, its `label_key` and
   `sort_order` either match the target values or the row was
   previously deprecated. On mismatch of an **active** row, raise
   `gate4a_seed.label_or_sort_drift` with the offending slug + current
   vs. expected values. Do **not** silently update.

These errors are deliberate: drift indicates a previous seed/admin
action we did not expect, and resolving it is a review decision, not
an automatic overwrite.

### Phase B — Upsert the four rows

`INSERT ... ON CONFLICT (category, slug) DO UPDATE` keyed on the
existing `vocabulary_terms_category_slug_uidx`:

- On conflict for a row whose existing `label_key` / `sort_order` match
  target (verified in Phase A), the upsert is a no-op-equivalent
  (same values; `updated_at` may bump via trigger — acceptable).
- On conflict for a previously **deprecated** row matching one of the
  four target slugs, the seed **does not auto-restore**. Restoration
  is an explicit admin decision; the seed raises
  `gate4a_seed.deprecated_target_slug` and aborts. (Open question O-1
  below.)
- Missing rows are inserted with `deprecated_at = NULL`.

### Phase C — Post-flight assertions

Re-assert the invariants from §1 inside the same transaction. Any
violation aborts the migration (rollback).

### Re-run behavior

Running the seed twice on a clean post-seed state is a no-op (all four
rows present and matching; no extras; no deprecated targets) — the
transaction commits without changes beyond a possible `updated_at`
bump on the four rows.

---

## 4. Conflict handling matrix

| Existing state for slug `S` in `customer_request_status` | Seed behavior |
|---|---|
| Row absent | INSERT row with target `label_key`, `sort_order`, `deprecated_at=NULL` |
| Row present, active, matches target | No-op (or harmless `updated_at` bump) |
| Row present, active, label_key differs | ABORT — `gate4a_seed.label_or_sort_drift` |
| Row present, active, sort_order differs | ABORT — `gate4a_seed.label_or_sort_drift` |
| Row present, deprecated | ABORT — `gate4a_seed.deprecated_target_slug` |
| Extra active row with unexpected slug in this category | ABORT — `gate4a_seed.unexpected_active_rows` |

No path silently mutates pre-existing data. All deviations require
human review.

---

## 5. Authorization posture

- Seed runs under the **migration role** (service-role-equivalent) via
  the standard Supabase migration apply path. RLS is bypassed by role,
  not by code.
- No `GRANT INSERT/UPDATE` to `authenticated` or `anon` is added.
  Current Gate 4-0 grants on `vocabulary_terms` (SELECT-only for
  `authenticated`, no DML) remain unchanged.
- No public `is_platform_admin` wrapper is created.
- No client write path exists or is added.
- If a future ad-hoc admin needs to mutate this taxonomy, that is a
  separate PR with its own private-helper + thin wrapper following the
  Gate 1 pattern; out of scope here.

---

## 6. SQL file shape (proposed, not yet written)

Proposed file (review-only path, NOT yet copied into
`supabase/migrations/`):

```
docs/gate4a-seed-migrations/0048_gate4a_customer_request_status_seed.sql
```

Skeleton:

```sql
BEGIN;

-- Phase A: pre-flight assertions
DO $seed_pre$
DECLARE ...
BEGIN
  -- (1) category allow-list contains customer_request_status
  -- (2) no unexpected active rows in this category
  -- (3) target slugs, if present and active, match label_key + sort_order
  -- (4) target slugs are not deprecated
END
$seed_pre$;

-- Phase B: upsert the four rows
INSERT INTO public.vocabulary_terms (category, slug, label_key, sort_order)
VALUES
  ('customer_request_status', 'open',      'customer_request_status.open',      10),
  ('customer_request_status', 'paused',    'customer_request_status.paused',    20),
  ('customer_request_status', 'fulfilled', 'customer_request_status.fulfilled', 30),
  ('customer_request_status', 'cancelled', 'customer_request_status.cancelled', 40)
ON CONFLICT (category, slug) DO UPDATE
  SET label_key  = EXCLUDED.label_key,
      sort_order = EXCLUDED.sort_order
  WHERE public.vocabulary_terms.deprecated_at IS NULL;
  -- Note: Phase A guarantees no drift / no deprecated target, so this
  -- UPDATE is a safe no-op in practice; it exists only to make the
  -- statement idempotent under concurrent re-runs.

-- Phase C: post-flight assertions
DO $seed_post$
DECLARE v_count int;
BEGIN
  SELECT count(*) INTO v_count
    FROM public.vocabulary_terms
   WHERE category = 'customer_request_status'
     AND deprecated_at IS NULL;
  IF v_count <> 4 THEN
    RAISE EXCEPTION 'gate4a_seed.post_count_mismatch: expected 4 active, got %', v_count;
  END IF;
  -- Assert exact slug set = {open, paused, fulfilled, cancelled}
END
$seed_post$;

COMMIT;
```

No `app_events` insert. No CHECK constraint change. No trigger added
or modified.

---

## 7. Test matrix

Static / migration-level tests (run against dev after the seed PR
applies):

| ID    | Assertion |
|-------|-----------|
| S-1   | `count(*) WHERE category='customer_request_status' AND deprecated_at IS NULL` = 4 |
| S-2   | All four target slugs (`open`, `paused`, `fulfilled`, `cancelled`) exist and are active |
| S-3   | Each target row has the expected `label_key` |
| S-4   | Each target row has the expected `sort_order` |
| S-5   | Every active row in `customer_request_status` belongs to the target slug set (no extras) |
| S-6   | `(category, slug)` uniqueness holds — no duplicate active slug in this category |
| S-7   | Re-running the seed in a fresh transaction commits cleanly with no row count delta and no slug churn |
| S-8   | A row deprecated before the seed is **not** restored by the seed (covered by Phase A abort) |
| S-9   | Authenticated client cannot INSERT/UPDATE/DELETE on `vocabulary_terms` (Gate 4-0 grants unchanged) |
| S-10  | `anon` cannot SELECT `vocabulary_terms` (Gate 4-0 grants unchanged) |
| S-11  | `app_events_event_type_check` is unchanged by this PR; no `customer_request.*` event type added |
| S-12  | No new public RPC introduced; `pg_proc` diff shows zero new `public.*` functions |
| S-13  | Optional probe: `SELECT id FROM vocabulary_terms WHERE category='customer_request_status' AND slug='open' AND deprecated_at IS NULL` returns exactly one row (the create-RPC default resolution path) |

Negative drift scenarios (manual / staging-only, not part of CI):

- D-1: Pre-insert an active row with slug `urgent` in
  `customer_request_status` → seed must abort with
  `gate4a_seed.unexpected_active_rows`.
- D-2: Pre-insert `open` with `sort_order = 99` → seed must abort with
  `gate4a_seed.label_or_sort_drift`.
- D-3: Pre-insert `paused` then set `deprecated_at = now()` → seed must
  abort with `gate4a_seed.deprecated_target_slug`.

---

## 8. Risks

- **R-1 — Drift in a long-lived dev DB.** If anyone hand-seeded
  `customer_request_status` rows before this PR lands, Phase A will
  abort. Mitigation: review/clean those rows manually before applying;
  surfacing them is the intended behavior.
- **R-2 — `updated_at` churn.** The ON CONFLICT DO UPDATE may bump
  `updated_at` on re-run even when values are identical. Low-impact;
  call it out so reviewers don't flag it as silent mutation.
- **R-3 — Lock contention.** `vocabulary_terms` is small and read-only
  for clients; row-level locks during the seed transaction are
  negligible.
- **R-4 — Coupling between RPC contract and seed.** The future
  `customer_request_create` RPC must run **after** this seed lands.
  Documented in §10 ordering.
- **R-5 — Future taxonomy edits.** This PR does **not** establish a
  general-purpose admin path for vocabulary mutation. When that need
  arrives, it must be designed as its own PR; do not retrofit it onto
  this seed.

---

## 9. Open questions (need answers before SQL doc PR)

- **O-1 — Deprecated target slug policy.** If one of the four target
  slugs already exists as **deprecated** at seed time, current plan is
  to **abort**. Alternatives:
  - (a) abort (current recommendation),
  - (b) auto-restore (clear `deprecated_at`) — rejected as "silent
    deprecation reversal",
  - (c) skip + warn, leaving the slug deprecated and the active count
    < 4 (would break the create RPC).
  Confirm (a).
- **O-2 — Label key namespace.** Confirm
  `customer_request_status.<slug>` is the final i18n key shape (vs.
  e.g. `vocab.customer_request_status.<slug>`). Affects translation
  files later; cheap to lock in now.
- **O-3 — Should this PR also publish a read-only convenience view**
  (e.g. `v_customer_request_status`) for the future RPC and UI to
  resolve the default `open` term? Recommendation: **no** — the create
  RPC can do a direct `SELECT` and join, and a view adds surface area
  to maintain. Confirm.
- **O-4 — Trigger on `vocabulary_terms` updated_at.** The Gate 4-0
  migration installs `tg_vocabulary_terms_set_updated_at`. Confirm
  this is acceptable side-effect on idempotent re-runs (see R-2).

---

## 10. Ordering & readiness

Apply order, once this plan is approved and the SQL doc PR follows:

1. (already applied) Gate 4-0 migrations 0030–0035.
2. (already applied) Gate 4A schema migrations 0040–0043.
3. **This seed PR** (SQL doc → review → apply).
4. (later, separate PR) Gate 4A `app_events` CHECK extension for
   `customer_request.*` event types.
5. (later, separate PR) Gate 4A RPC implementation (create / update /
   trash / restore / set-prefs), which depends on (3) for default
   status resolution and on (4) for audit emission.

This document is **review-only**. No files have been created under
`docs/gate4a-seed-migrations/`. No SQL has been applied. No code under
`src/` was touched. No `app_events` CHECK change.

**Ready for Codex review** of the seed strategy, conflict matrix, test
matrix, and open questions O-1 through O-4.

Stop here. No implementation.
