# Gate 4A — Test Matrix (V-set, review only; not run yet)

Tests live here for Codex review and become the V-set executed by the Gate 4A
apply PR. Each test names the artefact under test and a deterministic
expectation. No SQL is run from this file.

## Ordering / pre-table assertions

- **T-CAT-1** `pg_get_constraintdef('public.vocabulary_terms_category_chk')`
  includes the literal `'customer_request_status'` BEFORE `public.customer_requests`
  exists in the same migration set. Asserted via migration-file inspection
  (0040 precedes 0041) plus a runtime check after 0040.
- **T-CAT-2** All Gate 4-0 categories still present in the CHECK after 0040:
  `property_type`, `room_count`, `purpose`, `building_age_bucket`,
  `floor_preference`.
- **T-CAT-3** `customer_requests.status_term_id` FK to `vocabulary_terms(id)`
  exists; trigger `tg_customer_requests_validate_status_biu` is attached.

## Seed / status availability (run after Gate 4A seed PR)

- **T-SEED-1** Exactly 4 rows in `vocabulary_terms WHERE category='customer_request_status' AND deprecated_at IS NULL` with slugs `{open, paused, fulfilled, cancelled}`.
- **T-SEED-2** Create RPC default resolves `status_slug='open'` to a non-null `status_term_id`.

## Status validation

- **T-STS-1** Inserting `customer_requests` with `status_term_id` referencing a row whose `category <> 'customer_request_status'` is rejected by `tg_customer_requests_validate_status`.
- **T-STS-2** Inserting with `status_term_id` referencing a deprecated `customer_request_status` term is rejected.
- **T-STS-3** UPDATE that *changes* `status_term_id` to a deprecated term is rejected.
- **T-STS-4** UPDATE that does NOT change `status_term_id` succeeds even when the currently-stored term has become deprecated.
- **T-STS-5** `status_term_id` is `NOT NULL` (DDL assertion).

## Core RLS — customer_requests

- **T-RLS-1** Owner SELECTs own `private` Talep → visible.
- **T-RLS-2** Workspace member (non-owner) SELECTs another owner's `private` Talep → not visible.
- **T-RLS-3** Workspace member SELECTs `workspace`-visible Talep → visible.
- **T-RLS-4** Non-member of workspace SELECTs Talep at any visibility → not visible.
- **T-RLS-5** Platform admin SELECTs Talep in a workspace they are not a member of → not visible (no escape hatch).
- **T-RLS-6** Direct `INSERT`/`UPDATE`/`DELETE` from `authenticated` on `customer_requests` is denied.
- **T-RLS-7** Linked customer trashed → owner SELECT of Talep still returns the row.
- **T-RLS-8** Linked customer trashed → workspace member SELECT of `workspace`-visible Talep still returns the row.
- **T-RLS-9** Linked customer trash does NOT mutate `customer_requests.deleted_at` / `deleted_by` / `purge_after`.

## Default-list helper (NOT core RLS)

- **T-LIST-1** `server_gate4a_customer_request_list_default` EXCLUDES rows whose `customer_id` references a trashed customer.
- **T-LIST-2** Same helper, called by a non-member, returns zero rows.
- **T-LIST-3** Helper never returns Talep that the caller cannot already SELECT under RLS.

## Join-table RLS (mirrored predicate, per table)

Matrix run independently against each of:
`customer_request_areas_preferred`, `customer_request_areas_excluded`,
`customer_request_property_types`, `customer_request_room_counts`,
`customer_request_purposes`, `customer_request_building_age_prefs`,
`customer_request_floor_prefs`, `customer_request_features_required`,
`customer_request_features_excluded`.

- **T-JN-a** Owner of `private` parent → SELECT child rows succeeds.
- **T-JN-b** Workspace member (non-owner) of `private` parent → SELECT child rows returns zero.
- **T-JN-c** Workspace member of `workspace`-visible parent → SELECT child rows succeeds.
- **T-JN-d** Non-member of parent workspace → SELECT child rows returns zero under any visibility.
- **T-JN-e** Soft-deleted parent (`deleted_at IS NOT NULL`) → child rows not visible to anyone via these SELECT policies.
- **T-JN-f** Direct `INSERT`/`UPDATE`/`DELETE` from `authenticated` denied.

## Overlap prevention

- **T-OVL-1** RPC `_set_areas` rejects `_preferred ∩ _excluded ≠ ∅` before DML.
- **T-OVL-2** Direct service-role INSERT into `customer_request_areas_preferred` that overlaps the excluded set fires `tg_crap_overlap` and rolls back.
- **T-OVL-3** Symmetric for `customer_request_areas_excluded` vs preferred.
- **T-OVL-4** RPC `_set_features` rejects overlap.
- **T-OVL-5** Direct service-role INSERT into `customer_request_features_required` overlapping excluded fires `tg_crfr_overlap`.
- **T-OVL-6** Symmetric for `customer_request_features_excluded`.

## Vocab/area/feature active-only

- **T-VOC-1** Inserting a vocab-backed child row referencing a `deprecated_at IS NOT NULL` term is rejected by `tg_cr_join_validate_vocab`.
- **T-VOC-2** Wrong-category term rejected (e.g. property_type term inserted into `customer_request_room_counts`).
- **T-AREA-1** Inserting an areas-child row referencing a soft-deleted area rejected by `tg_cr_join_validate_area`.
- **T-FEAT-1** Inserting a feature-child row referencing a deprecated feature_tag rejected by `tg_cr_join_validate_feature_tag`.

## Range / CHECK

- **T-CHK-1** INSERT with `budget_min > budget_max` rejected by `customer_requests_budget_order_chk`.
- **T-CHK-2** INSERT with `min_gross_sqm > max_gross_sqm` rejected.
- **T-CHK-3** Negative budget or sqm rejected.

## Restore preserves state

- **T-RST-1** Trash then Restore: `deleted_at`, `deleted_by`, `purge_after` are NULL after restore.
- **T-RST-2** Restore does NOT change `status_term_id` (previous status preserved).
- **T-RST-3** Restore emits `customer_request.restored`; no `status_changed` event emitted as a side effect.
- **T-RST-4** Restore on a row with status that has since been deprecated still succeeds (status not re-assigned).

## Leakage / count probes

- **T-LEAK-1** No view, helper, or RPC returns Talep ID or any Talep column to a non-owner of a `private` Talep.
- **T-LEAK-2** No public/exposed function returns per-customer Talep counts for `private` Talep (count-leakage check). The default-list helper's row count seen by a non-member must be zero.
- **T-LEAK-3** Joining `customers` (workspace-readable) to a `private` Talep in a user-visible SELECT does not surface Talep fields to non-owners.

## RPC authorization

- **T-RPC-1** RPC called with `_actor_user_id` that is not a workspace member raises.
- **T-RPC-2** RPC mutator called by a workspace member who is NOT the owner of the loaded row raises.
- **T-RPC-3** RPC body does not reference `auth.uid()` (static grep over RPC source).
- **T-RPC-4** Existing-row mutators do not accept a caller-supplied `workspace_id` (signature check).
- **T-RPC-5** `_set_status` rejects deprecated status slug.
- **T-RPC-6** `_create` rejects linking a customer from a different workspace.
- **T-RPC-7** `_create` rejects linking a trashed customer.

## app_events

- **T-EVT-1** `app_events.event_type` CHECK allow-list after the 0045 update contains ONLY the previous values plus the 9 `customer_request.*` types from 0045; no other additions, no removals.
- **T-EVT-2** Every emitted `customer_request.*` row's `metadata` JSON contains ONLY keys from the §7.2 / 0045 allow-list for that event type.
- **T-EVT-3** No `customer_request.*` event row contains any of: numeric budget, numeric sqm, area id/name/slug, feature_tag id/label/slug, vocabulary term id/label/slug for property_type/room_count/purpose/building_age_bucket/floor_preference, `currency_code`, `op_type`, customer/contact name, phone, email, or any free-text field.
- **T-EVT-4** `customer_request.updated.metadata.changed_fields` contains column names only; no values.

## DML lockdown + grants (umbrella)

- **T-DML-1** For each Gate 4A table (1 core + 9 join), `authenticated` cannot INSERT/UPDATE/DELETE. Enforced by 0043 REVOKE; verified per-table via `has_table_privilege('authenticated', '<table>', 'INSERT'|'UPDATE'|'DELETE')` returning false.
- **T-GRT-1** `authenticated` HAS `SELECT` privilege on `public.customer_requests` and on all 9 join tables (`has_table_privilege('authenticated', '<table>', 'SELECT') = true`). Row visibility still gated by RLS; this asserts the explicit GRANT exists and does not rely on Supabase defaults.
- **T-GRT-2** `anon` has NO `SELECT`/`INSERT`/`UPDATE`/`DELETE` privilege on any of the 10 Gate 4A tables (`has_table_privilege('anon', '<table>', '<priv>') = false` for every combination).

## Pre-migration hardening (0040)

- **T-PRE-1** With `vocabulary_terms_category_chk` absent, 0040 raises `gate4a.vocab_category_check_missing`.
- **T-PRE-2** With two CHECKs both named `vocabulary_terms_category_chk` on `public.vocabulary_terms`, 0040 raises `gate4a.vocab_category_check_ambiguous`.
- **T-PRE-3** With the CHECK present but missing any Gate 4-0 category (e.g. `floor_preference` dropped), 0040 raises `gate4a.vocab_category_check_drift`.
- **T-PRE-4** With the CHECK already containing `customer_request_status`, 0040 raises `gate4a.vocab_category_check_drift` (no silent re-create).

## customer_requests FK posture

- **T-FK-1** `customer_requests_customer_fk` exists and `confdeltype = 'r'` in `pg_constraint` (ON DELETE RESTRICT, made explicit in 0041).

## Trash / purge horizon

- **T-PRG-1** RPC `_trash` sets `purge_after` to within ±5 seconds of `now() + interval '30 days'` (Gate 4A fixed horizon).
- **T-PRG-2** RPC `_restore` sets `deleted_at`, `deleted_by`, AND `purge_after` all to NULL (all three trash fields cleared atomically).

## app_events readiness (Gate 4A schema apply = schema-only)

- **T-EVT-DEF-1** In the Gate 4A schema apply (0040–0043), `app_events.event_type` CHECK constraint is **unchanged**: it does NOT contain any `customer_request.*` value after apply.
- **T-EVT-DEF-2** No row exists in `app_events` with `event_type LIKE 'customer_request.%'` after Gate 4A schema apply (no emitter exists yet; emission is blocked until the CHECK migration + RPC implementation land).
- **T-EVT-DEF-3** Attempting to insert any `customer_request.*` event row into `app_events` is rejected by the existing CHECK until the dedicated CHECK migration lands in Gate 4A RPC PR.

## app_events post-CHECK-migration (run only in the future Gate 4A RPC PR)

- **T-EVT-1** After the dedicated `app_events` CHECK migration, the constraint allow-list contains exactly the previous values plus the 9 `customer_request.*` types from 0045; no other additions, no removals.
- **T-EVT-2** Every emitted `customer_request.*` row's `metadata` JSON contains ONLY keys from the §7.2 / 0045 allow-list for that event type.
- **T-EVT-3** No `customer_request.*` event row contains any of: numeric budget, numeric sqm, area id/name/slug, feature_tag id/label/slug, vocabulary term id/label/slug for property_type/room_count/purpose/building_age_bucket/floor_preference, `currency_code`, `op_type`, customer/contact name, phone, email, or any free-text field.
- **T-EVT-4** `customer_request.updated.metadata.changed_fields` contains column names only; no values.

## Linter / health

- **T-LINT-1** `supabase--linter` reports no new findings introduced by 0040–0043 (pre-existing warnings excluded).
- **T-LINT-2** No new `SECURITY DEFINER` function on a Gate 4A table is missing `SET search_path = ''`.
- **T-LINT-3** All trigger functions added in 0041–0042 have `EXECUTE` revoked from `PUBLIC`, `anon`, `authenticated`.
