# Gate 4-0 — Shared Vocabulary Migrations (Review Only)

Status: **review only**. No SQL applied. No file in this directory has
been copied into `supabase/migrations/`. No UI, no RLS/RPC/server-fn
changes. No Talep table. No Property table. No `app_events` CHECK
changes. This directory is the SQL-level draft that follows
`docs/gate4-0-sql-plan/README.md` (r4) and the planning pack
(r4 §A–§H).

## Files

| File | Purpose |
|---|---|
| `0030_gate4_0_enums.sql` | The four hard control/protocol enums. |
| `0031_gate4_0_vocabulary_terms.sql` | Generic taxonomy lookup table + indexes. |
| `0032_gate4_0_areas.sql` | Hierarchical areas table, partial unique indexes, hierarchy trigger. |
| `0033_gate4_0_feature_tags.sql` | `feature_tag` lookup table + indexes. |
| `0034_gate4_0_seed_manifest.md` | Seed manifest schema + re-run behavior (areas, vocabulary_terms, feature_tag). No seed data here. |
| `0035_gate4_0_rls_grants.sql` | RLS enable + read policies + grants. No write policies for end-user roles. |
| `0036_gate4_0_tests.md` | V-1..V-18, V-A1/A2, V-W1/W2, V-S1/S2, V-E1/E2 — acceptance set. |

## Apply order (when this gate opens)

1. `0030` enums
2. `0031` vocabulary_terms
3. `0032` areas (table → indexes → trigger function → trigger)
4. `0033` feature_tag
5. `0035` rls_grants
6. (Out of this gate) seed file PR following `0034` manifest schema

## In scope

- Hard enums: `op_type`, `visibility`, `area_level`, `currency_code`.
- Lookup tables: `vocabulary_terms`, `areas`, `feature_tag`.
- Partial unique indexes on `areas`.
- Hierarchy trigger on `areas`.
- RLS read posture and admin-only write posture.
- Seed manifest contract.
- Acceptance test list.

## Explicitly NOT in scope

- `customer_requests` / Talep table (Gate 4A).
- `properties` table (Gate 4B).
- Any malik fields (Gate 4B).
- `app_events` CHECK constraint updates (lands with 4A/4B).
- `customer_memory`, `property_memory` (Gate 4C).
- `resource_shares` and the `shared` visibility value (Gate 4D).
- FX snapshot / cross-currency matching.
- Map / lat-lng / PostGIS.
- Neighborhood / mahalle seeding.
- Portfolio entity / collections.

## Cross-references

- `docs/gate4-0-sql-plan/README.md` r4 §1–§14 — design rationale.
- `docs/architecture/gate4-planning-pack.md` r4 §A–§H — product-level
  framing.
- `docs/gate4-security/event-metadata-allowlist.md` — forbidden-key
  contract (CHECK enforcement lands with 4A/4B, not here).

Stop here. No implementation.
