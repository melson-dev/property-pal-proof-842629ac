# Gate 4-0 — Test Matrix (Review Only)

Status: **review only**. Tests below are the acceptance set for Gate
4-0. They land alongside the migration PR (not in this review-only
directory). Implementation split per r4 §9.5: Vitest for typed
coverage + `psql` parseability smoke for shape.

Fixture convention: tests reuse the Gate 3 connection helpers
(`anon` client, `authenticated` client per role, service-role admin
client). No production data is touched.

---

## Schema-shape tests

| # | Test | Asserts |
|---|---|---|
| V-1  | No Talep table | `to_regclass('public.customer_requests') IS NULL` after Gate 4-0 migrations. |
| V-2  | No Property table | `to_regclass('public.properties') IS NULL` after Gate 4-0. |
| V-3  | `visibility` enum = `{private, workspace}` | `enum_range(NULL::public.visibility)` exactly `{private, workspace}`; hard fail on `shared`, `shared_link`, `public`. |
| V-4  | `area_level` enum = `{country, province, district}` | `enum_range(NULL::public.area_level)` exactly that set; hard fail on `neighborhood`. |
| V-5  | `op_type` enum = `{sale, rent}` | exhaustiveness. |
| V-6  | `currency_code` enum = `{TRY, USD, EUR, GBP}` | exhaustiveness. |
| V-7  | No demoted enums | `pg_type` has no `property_type` / `room_count` / `purpose` / `building_age_bucket` / `floor_preference` of `typtype = 'e'`. |
| V-8  | `vocabulary_terms.category` CHECK matches allow-list | inserting `category='foo'` rejected. |

## areas uniqueness & hierarchy tests

| # | Test | Asserts |
|---|---|---|
| V-9  | Duplicate root country slug rejected | second insert `(parent_id=NULL, level='country', slug='tr')` errors via `areas_root_level_slug_uidx`. |
| V-10 | Duplicate child slug under same parent rejected | second insert `(parent_id=<istanbul>, level='district', slug='kadikoy')` errors via `areas_child_parent_level_slug_uidx`. |
| V-11 | Same child slug allowed under different parents | `kadikoy` district under two distinct provinces both succeed. |
| V-12 | Province must have country parent | NULL parent and non-country parent both rejected. |
| V-13 | District must have province parent | NULL parent and non-province parent both rejected. |
| V-14 | Country must have NULL parent | any `parent_id` rejected. |
| V-15 | No cycles | self-parent rejected; A→B→A rejected. |
| V-16 | No deleted parent for active child | (a) activating child whose parent is deleted rejected; (b) soft-deleting a parent that still has active children rejected. |

## Lookup tables

| # | Test | Asserts |
|---|---|---|
| V-17 | `feature_tag.slug` globally unique | duplicate insert rejected. |
| V-18 | `vocabulary_terms (category, slug)` unique | duplicate insert in same category rejected; same slug in different category accepted. |

## RLS / grants tests

| # | Test | Asserts |
|---|---|---|
| V-A1 | `anon` cannot SELECT vocabulary tables | `SELECT` on `areas`, `vocabulary_terms`, `feature_tag` returns zero rows and/or denied. |
| V-A2 | `anon` cannot INSERT/UPDATE/DELETE | each verb against each table denied. |
| V-W1 | `authenticated` SELECT returns active only | inserting one active and one deprecated/deleted row each; `authenticated` sees only the active one. |
| V-W2 | `authenticated` cannot INSERT/UPDATE/DELETE | each verb against each table denied. |

## Seed / admin RPC tests (run against the seed PR, listed here for traceability)

| # | Test | Asserts |
|---|---|---|
| V-S1 | Service-role admin seed RPC succeeds | inserts missing, applies safe updates, deprecates rows listed in manifest `removals:`. |
| V-S2 | Seed RPC idempotent | second run on the same manifest = zero row changes (count diff = 0; mtime unchanged on rows). |

## Event-bus invariants (Gate 4-0 emits no business events)

| # | Test | Asserts |
|---|---|---|
| V-E1 | `app_events` CHECK unchanged | the per-event-type metadata CHECK from Gate 3 is byte-identical pre- and post-4-0. |
| V-E2 | No new `event_type` values from 4-0 | no INSERT into `app_events` with an event_type unknown to Gate 3 originates from 4-0 code paths. |

---

## Implementation split

- **Vitest** (`src/lib/tests/gate4-0-vocab.test.ts`, new):
  V-3..V-8, V-9..V-18, V-A1..V-W2, V-E1, V-E2 (typed clients).
- **`psql` parseability smoke** (`supabase/tests/gate4-0-shape.sql`,
  new): V-1, V-2, V-3..V-7 (shape only), V-A1/V-W2 (presence of
  policies and grants).
- **Seed PR tests** (separate PR after 4-0 merges): V-S1, V-S2.

---

## Out of scope (explicit)

- No `customer_requests` test.
- No `properties` test.
- No malik field tests.
- No `app_events` per-event-type CHECK additions (lands with 4A/4B).
- No `resource_shares` tests.
- No FX / matcher / PostGIS tests.

Stop here. No implementation.
