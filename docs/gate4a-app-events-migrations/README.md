# Gate 4A — `app_events` CHECK migration (review-only)

**Status:** REVIEW ONLY. No SQL applied. Nothing copied to `supabase/migrations/`.
No RPC, no UI, no Gate 4B / Memory / Activities work.

## Goal

Extend `public.app_events_event_type_check` to accept the 9 Gate 4A
`customer_request.*` event types so that a later PR can implement RPCs that
emit those events. **This PR does not emit any events** and does not change
RLS, grants, or any other object.

## Scope

- Single hardened named-CHECK replacement on `public.app_events`.
- Preserves every existing event type.
- Adds exactly 9 new event types (no more, no less).
- No row inserts, no RLS/grants change, no view, no function, no trigger.
- No client write path. No UI.

## Current vs. target event type set

### Current (15) — from live DB introspection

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

### Target (24) — strict union of the two sets above

Existing 15 ∪ new 9. No removals. No renames. No reordering of semantics.

## Approach

Hardened named-CHECK replacement (same pattern as previous gates):

1. **Phase A — Pre-flight assertions** (single `DO $aec_pre$ ... END; $aec_pre$;` block).
   - Exactly one CHECK constraint named `app_events_event_type_check` exists on
     `public.app_events`, `contype='c'`. Otherwise abort with
     `gate4a_app_events.check_missing_or_ambiguous`.
   - The current definition contains every one of the 15 expected current
     event types (string-presence check against `pg_get_constraintdef`).
     Otherwise abort with `gate4a_app_events.current_set_drift`
     reporting the missing slugs.
   - None of the 9 new `customer_request.*` slugs already appear in the
     definition (defensive — protects against double-apply on a hand-patched
     DB). Otherwise abort with `gate4a_app_events.new_types_already_present`.

2. **Phase B — Replace the CHECK in place**.
   - `ALTER TABLE public.app_events DROP CONSTRAINT app_events_event_type_check;`
   - `ALTER TABLE public.app_events ADD CONSTRAINT app_events_event_type_check CHECK (event_type = ANY (ARRAY[ <24 slugs> ]));`
   - Constraint **name is preserved** so future migrations can keep relying on
     it.

3. **Phase C — Post-flight assertions** (`DO $aec_post$ ... END; $aec_post$;`).
   - Exactly one CHECK named `app_events_event_type_check` exists.
   - Definition contains all 24 expected slugs (15 existing + 9 new).
   - Definition contains no `customer_request.*` slug outside the approved 9
     (defensive — protects against typos).
   - A probe `INSERT ... RETURNING ... ; ROLLBACK TO SAVEPOINT` confirms one
     of the new slugs is accepted and an obviously-invalid slug
     (`'gate4a_app_events.__probe_invalid__'`) is rejected. The savepoint
     guarantees no row survives the migration.

Whole migration runs inside a single transaction (`BEGIN ... COMMIT`).
`DO` blocks use `END;` before the dollar-quote terminator (Gate 4A seed
parse lesson applied).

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
- `0051_gate4a_app_events_tests.md` — test matrix.

## Typed errors

| Code | Phase | Meaning |
|---|---|---|
| `gate4a_app_events.check_missing_or_ambiguous` | A | `app_events_event_type_check` count ≠ 1 on `public.app_events`. |
| `gate4a_app_events.current_set_drift` | A | One or more of the 15 expected current event types is not present in the existing CHECK definition. |
| `gate4a_app_events.new_types_already_present` | A | One or more of the 9 new `customer_request.*` slugs already appears in the existing CHECK (double-apply guard). |
| `gate4a_app_events.post_check_missing_or_ambiguous` | C | After replacement, expected named CHECK does not appear exactly once. |
| `gate4a_app_events.post_missing_slugs` | C | One or more of the 24 expected target slugs is not present in the new definition. |
| `gate4a_app_events.post_unexpected_customer_request_slug` | C | A `customer_request.*` slug outside the approved 9 leaked into the definition. |
| `gate4a_app_events.post_probe_accept_failed` | C | Insert of a known-good `customer_request.created` probe row was rejected. |
| `gate4a_app_events.post_probe_reject_failed` | C | Insert of an obviously-invalid `event_type` was accepted. |

## Readiness for Codex review

Plan, SQL outline, and tests are review-only. No DB writes, no migration file
copy, no client-side change. Ready for Codex review before any apply.
