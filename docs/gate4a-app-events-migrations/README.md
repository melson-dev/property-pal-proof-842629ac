# Gate 4A — `app_events` CHECK migration (review-only)

**Status:** REVIEW ONLY. No SQL applied. Nothing copied to `supabase/migrations/`.
No RPC, no UI, no Gate 4B / Memory / Activities work.

## Goal

Extend `public.app_events_event_type_check` to accept the 9 Gate 4A
`customer_request.*` event types so that a later PR can implement RPCs that
emit those events. **This PR does not emit any events**, performs **zero
inserts**, advances **no sequences**, and does not change RLS, grants, or any
other object.

## Scope

- Single hardened named-CHECK replacement on `public.app_events`.
- Preserves every existing event type.
- Adds exactly 9 new event types (no more, no less).
- **No row inserts**, no RLS/grants change, no view, no function, no trigger.
- **No `SAVEPOINT` / `ROLLBACK TO SAVEPOINT`** in the migration.
- No client write path. No UI.
- Accept/reject behavior is validated by the **post-apply test suite**
  (`0051_gate4a_app_events_tests.md`, section AE-B), not by migration logic.

## Current vs. target event type set

### Current (15) — exact baseline (must match exactly)

```
storage.upload_init
storage.signed_url_issued
storage.upload_validated
storage.delete
storage.cleanup_temp
contact.created
contact.updated
contact.trashed
contact.restored
customer.created
customer.updated
customer.status_changed
customer.assigned
customer.trashed
customer.restored
```

### Added by this migration (9)

```
customer_request.created
customer_request.updated
customer_request.visibility_changed
customer_request.status_changed
customer_request.trashed
customer_request.restored
customer_request.areas_set
customer_request.features_set
customer_request.vocab_set
```

### Target (24) — exact union (must match exactly)

Existing 15 ∪ new 9. No removals. No renames. No extras.

## Approach

Hardened named-CHECK replacement (same pattern as previous gates), with
**exact-set** validation in Phase A and Phase C and **no inserts**:

1. **Phase A — Pre-flight exact-set validation** (`DO $aec_pre$ ... END; $aec_pre$;`).
   - Exactly one CHECK named `app_events_event_type_check` exists on
     `public.app_events` (`contype='c'`). Otherwise abort with
     `gate4a_app_events.check_missing_or_ambiguous`.
   - Parse `pg_get_constraintdef(...)` by extracting every single-quoted
     literal via `regexp_matches(def, '''([^'']+)''', 'g')`, dedupe and sort
     (`array_agg(DISTINCT ... ORDER BY ...)`), and compare with
     `IS DISTINCT FROM` to the expected sorted 15-element baseline. Any
     missing **or extra** slug aborts with
     `gate4a_app_events.current_set_drift`.
   - Double-apply guard: none of the 9 new `customer_request.*` slugs may
     already appear in the parsed set. Otherwise abort with
     `gate4a_app_events.new_types_already_present`.

2. **Phase B — Replace the CHECK in place**.
   - `ALTER TABLE public.app_events DROP CONSTRAINT app_events_event_type_check;`
   - `ALTER TABLE public.app_events ADD CONSTRAINT app_events_event_type_check CHECK (event_type = ANY (ARRAY[ <24 slugs> ]));`
   - Constraint **name is preserved**.

3. **Phase C — Post-flight exact-set validation** (`DO $aec_post$ ... END; $aec_post$;`).
   - Exactly one CHECK named `app_events_event_type_check` exists.
   - Parse the new definition the same way and compare with
     `IS DISTINCT FROM` to the expected sorted 24-element target set. Any
     missing **or extra** slug (including any stray `customer_request.*`
     typo) aborts with `gate4a_app_events.post_set_drift`.
   - **No probe inserts. No savepoints.** Accept/reject behavior is covered
     by post-apply tests AE-B1..AE-B5 in `0051`.

Whole migration runs inside a single transaction (`BEGIN ... COMMIT`).
`DO` blocks use `END;` before the dollar-quote terminator (Gate 4A seed
parse lesson applied).

## Side-effect guarantees

- `0050` contains **zero** `INSERT INTO public.app_events`.
- `0050` contains **zero** `SAVEPOINT` and **zero** `ROLLBACK TO SAVEPOINT`.
- `public.app_events` row count is unchanged by the migration.
- No `app_events` sequence is advanced by the migration.
- No event row is emitted.
- No change to RLS, grants, functions, views, or triggers.
- No RPC, UI, Gate 4B, Memory, or Activities work.

## Out of scope

- No event row inserted.
- No change to `app_events` RLS or grants.
- No new public function, view, trigger.
- No `customer_request.*` RPC.
- No UI change.
- No Gate 4B Properties work.
- No Customer Memory.
- No Activities.
- Metadata allow-list per event type is **documentation only** in this PR
  (`0045_gate4a_app_events.md` already covers shape); actual metadata
  enforcement belongs in the future RPC + server-function tests.

## Files

- `0050_gate4a_app_events_check.sql` — the review-only SQL.
- `0051_gate4a_app_events_tests.md` — test matrix (incl. post-apply
  accept/reject tests).

## Typed errors

| Code | Phase | Meaning |
|---|---|---|
| `gate4a_app_events.check_missing_or_ambiguous` | A | `app_events_event_type_check` count ≠ 1 on `public.app_events`. |
| `gate4a_app_events.current_set_drift` | A | Existing CHECK event type set does not exactly match the expected 15-element baseline (missing or extra slugs). |
| `gate4a_app_events.new_types_already_present` | A | One or more of the 9 new `customer_request.*` slugs already appears in the existing CHECK (double-apply guard). |
| `gate4a_app_events.post_check_missing_or_ambiguous` | C | After replacement, expected named CHECK does not appear exactly once. |
| `gate4a_app_events.post_set_drift` | C | Resulting CHECK event type set does not exactly match the target 24-element set (missing or extra slugs, including stray `customer_request.*` typos). |

## Readiness for Codex re-review

Plan, SQL, and tests are review-only and updated per Codex feedback:
inserts/savepoints removed from the migration, exact-set parsing/assertion
in both Phase A and Phase C, accept/reject behavior moved to post-apply
tests. No DB writes, no migration file copy, no client-side change.
