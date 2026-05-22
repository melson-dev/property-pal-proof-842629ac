# Gate 4-0 — Shared Vocabulary SQL Plan (Review Only)

Status: **review only**. No SQL applied. No migrations copied to
`supabase/migrations/`. No RLS/RPC/server-function changes. No UI. No
Talep table. No Property table. This is the planning artifact for the
schema-level shared vocabulary that both Gate 4A (Talep) and Gate 4B
(Properties) will reference.

Inputs to this plan:
- `docs/architecture/gate4-planning-pack.md` (r3, all decisions locked)
- `docs/gate4-security/event-metadata-allowlist.md` (Gate 4 PII allow-list)
- Gate 1–3 helper functions (reused, not redefined)

Scope of Gate 4-0:
- §1 Stable enums.
- §2 Mutable lookup tables (`areas`, `feature_tag`).
- §3 RLS sketch for those tables.
- §4 Seed strategy.
- §5 Helper-function reuse.
- §6 Drift-control tests.
- §7 Explicit "not in this gate" list.

What Gate 4-0 deliberately does **not** include:
- Talep table (`customer_requests`) — Gate 4A.
- Property table (`properties`) — Gate 4B.
- Malik fields — Gate 4B.
- `app_events` per-event CHECK constraint — lands with 4A/4B (the
  allow-list **doc** lands now; the CHECK lands when the producing
  RPCs land).
- `resource_shares` — Gate 4D.
- Customer/Property Memory tables — Gate 4C.
- Map / lat-lng / PostGIS — out of Gate 4 entirely.
- FX snapshot table — out of Gate 4 entirely (locked r3).

---

## 1. Stable enums (draft `CREATE TYPE`)

Each enum is namespaced `public.<name>`. Values listed are the **only**
values shipped in Gate 4-0. Any addition is a future migration, never
runtime.

```sql
-- DRAFT — DO NOT APPLY

CREATE TYPE public.op_type AS ENUM ('sale', 'rent');

-- Gate 4 ships only these two visibility values.
-- 'shared' is documented for Gate 4D; do NOT add it here.
CREATE TYPE public.visibility AS ENUM ('private', 'workspace');

CREATE TYPE public.currency_code AS ENUM ('TRY', 'USD', 'EUR', 'GBP');

CREATE TYPE public.room_count AS ENUM (
  'studio', '1+0', '1+1', '2+1', '3+1', '4+1', '5+1', '6+plus',
  'not_applicable'
);

CREATE TYPE public.purpose AS ENUM (
  'self_use', 'investment', 'family', 'relocation', 'business',
  'unspecified'
);

CREATE TYPE public.building_age_bucket AS ENUM (
  'new', '0_5', '5_10', '10_20', '20_plus'
);

CREATE TYPE public.floor_preference AS ENUM (
  'any', 'ground', 'mid', 'top', 'not_ground'
);

CREATE TYPE public.property_type AS ENUM (
  'apartment', 'residence', 'villa', 'detached_house',
  'land', 'office', 'shop', 'building', 'other'
);

-- Area hierarchy level. The 'mahalle' / neighborhood level is
-- intentionally OMITTED from the v1 enum to discourage seeding it.
-- It will be added in a later release if/when seeded.
CREATE TYPE public.area_level AS ENUM (
  'country', 'province', 'district'
);
```

Notes:
- `area_level` is a stable enum even though `areas` itself is mutable —
  the levels themselves are part of the product contract, the level
  *instances* are not.
- `currency_code` is an enum (not a lookup table) because the matching
  contract uses it as a hard equality key (locked r3: same-currency
  comparison only in Gate 4).
- `property_type` is shipped as an enum despite sitting at the
  enum/lookup edge, because matching does hard equality on it; we
  accept schema migrations for additions.

CHECK constraints introduced by Gate 4-0 itself: none. Validation
triggers belong to the tables that consume these enums (4A/4B).

---

## 2. Mutable lookup tables (draft `CREATE TABLE`)

### 2.1 `areas`

Hierarchical, soft-deletable, admin-managed. References itself via
`parent_id`. `level` constrains depth. Both Talep and Property
reference rows in this table.

```sql
-- DRAFT — DO NOT APPLY

CREATE TABLE public.areas (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  parent_id   uuid REFERENCES public.areas(id) ON DELETE RESTRICT,
  level       public.area_level NOT NULL,
  name        text NOT NULL,
  slug        text NOT NULL,
  code        text,                          -- e.g. TR province plate code
  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_at  timestamptz NOT NULL DEFAULT now(),
  deleted_at  timestamptz,
  deleted_reason text
);

-- Slug uniqueness scoped per (parent_id, level). Country rows have parent_id IS NULL.
CREATE UNIQUE INDEX areas_slug_per_parent_uidx
  ON public.areas (COALESCE(parent_id, '00000000-0000-0000-0000-000000000000'::uuid), level, slug)
  WHERE deleted_at IS NULL;

CREATE INDEX areas_parent_idx ON public.areas (parent_id) WHERE deleted_at IS NULL;
CREATE INDEX areas_level_idx  ON public.areas (level)     WHERE deleted_at IS NULL;
```

Level / parent rules (enforced by trigger, not CHECK, per Gate 1 rule
"no time- or row-shape-dependent CHECKs"):

- `level='country'` ⇒ `parent_id IS NULL`.
- `level='province'` ⇒ `parent.level='country'`.
- `level='district'` ⇒ `parent.level='province'`.
- `mahalle` is not a valid level in v1; trigger rejects any row whose
  child would require it.

### 2.2 `feature_tag`

Single shared catalog. Both Talep and Property reference by `id`.
`slug` is unique and indexed for stable URLs/imports but is **not** the
primary reference.

```sql
-- DRAFT — DO NOT APPLY

CREATE TABLE public.feature_tag (
  id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  slug          text NOT NULL,
  label         text NOT NULL,
  category      text NOT NULL,           -- e.g. 'amenity', 'view', 'heating', 'finish'
  sort_order    smallint NOT NULL DEFAULT 0,
  created_at    timestamptz NOT NULL DEFAULT now(),
  updated_at    timestamptz NOT NULL DEFAULT now(),
  deprecated_at timestamptz              -- soft retire
);

CREATE UNIQUE INDEX feature_tag_slug_uidx ON public.feature_tag (slug);
CREATE INDEX feature_tag_category_idx     ON public.feature_tag (category)
  WHERE deprecated_at IS NULL;
```

Notes:
- `deprecated_at` (not `deleted_at`) — a feature tag is never hard
  deleted because historical rows may still reference it. Deprecated
  tags are hidden from pickers but readable for existing data.
- Talep / Property reference by `uuid` (locked r3). Slug is for
  imports, deep-links, and debug only.

### 2.3 `updated_at` trigger

Both tables reuse the existing Gate 1 `tg_set_updated_at()` trigger
function; no new function definition needed in 4-0.

---

## 3. RLS sketch (draft, not applied)

Both `areas` and `feature_tag` are **read-mostly reference data**.
Writes are admin-only and go through service-role RPCs. Reads are open
to any authenticated user.

```sql
-- DRAFT — DO NOT APPLY

ALTER TABLE public.areas        ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.feature_tag  ENABLE ROW LEVEL SECURITY;

-- Read: any authenticated user can read non-deleted/non-deprecated rows.
CREATE POLICY areas_read_authenticated
  ON public.areas FOR SELECT
  TO authenticated
  USING (deleted_at IS NULL);

CREATE POLICY feature_tag_read_authenticated
  ON public.feature_tag FOR SELECT
  TO authenticated
  USING (deprecated_at IS NULL);

-- Writes: denied for end-user roles. Service-role RPCs perform writes
-- and check platform-admin actor inside the RPC body. No INSERT/
-- UPDATE/DELETE policies for the 'authenticated' role.
```

Admin-only write RPCs (drafted later, not in 4-0 code; signatures shown
here for shape only):

- `rpc_area_upsert(_actor_user_id, _payload jsonb) returns uuid`
- `rpc_area_deprecate(_actor_user_id, _area_id, _reason)`
- `rpc_feature_tag_upsert(_actor_user_id, _payload jsonb) returns uuid`
- `rpc_feature_tag_deprecate(_actor_user_id, _feature_tag_id, _reason)`

Each RPC's first step: verify `_actor_user_id` is a platform admin.
Authorization model for platform admin reuses Gate 1's
`is_platform_admin(uid)` helper.

---

## 4. Seed strategy

### 4.1 `areas` seed

- **Country**: seed `Türkiye` (slug `tr`, code `TR`).
- **Province**: seed all 81 TR provinces with plate code as `code` and
  Turkish name as `name`, slug as lowercase ASCII (e.g. `istanbul`,
  `ankara`).
- **District**: seed all official districts under each province (TÜİK
  list).
- **Neighborhood / mahalle**: **not seeded.** Added later or manually
  via admin RPC.

Seed format: a single review-only SQL file (drafted alongside the
migration, not in Gate 4-0): `seed_4_0_areas.sql`. Idempotent via
`INSERT ... ON CONFLICT DO NOTHING` keyed on `(parent_id, level, slug)`.

### 4.2 `feature_tag` seed

A small, opinionated initial catalog of ~30 tags covering the obvious
TR real-estate features. Examples by category (final list locked at
seed-file PR time):

- `amenity`: `parking`, `elevator`, `balcony`, `security`, `pool`,
  `garden`, `fitness`, `playground`
- `view`: `sea_view`, `forest_view`, `city_view`
- `heating`: `gas_heating`, `central_heating`, `floor_heating`
- `finish`: `furnished`, `unfurnished`, `renovated`
- `building`: `new_build`, `with_certificate_of_occupancy`,
  `earthquake_retrofitted`
- `location`: `near_metro`, `near_school`, `corner_unit`

Seed file: `seed_4_0_feature_tags.sql`. Idempotent on `slug`.

---

## 5. Helper-function reuse (no new helpers in 4-0)

Gate 4-0 introduces **no** new helper functions. Existing Gate 1
helpers are sufficient:

- `public.current_user_is_workspace_member(workspace_id uuid)` —
  reused by Gate 4A/4B (not by Gate 4-0 tables themselves, since
  reference data is workspace-agnostic).
- `public.is_platform_admin(uid uuid)` — reused by admin-only write
  RPCs for `areas` / `feature_tag`.
- `public.tg_set_updated_at()` — reused for both new tables.

If 4A/4B discover a missing helper (e.g. a `current_user_is_active_member_of`
variant that returns false for soft-deleted memberships), that helper
lands with the gate that needs it, not in 4-0.

---

## 6. Drift-control tests (Gate 4-0 scope)

These tests ship with the 4-0 migration when it lands (not in this
review-only doc). Stated here so 4A/4B can rely on them.

| # | Test | What it asserts |
|---|---|---|
| V-1 | Enum exhaustiveness for `op_type`, `visibility`, `currency_code`, `room_count`, `purpose`, `building_age_bucket`, `floor_preference`, `property_type`, `area_level` | `enum_range(NULL::<enum>)` matches the expected literal array. Catches accidental additions/removals. |
| V-2 | `visibility` does not contain `shared` / `shared_link` / `public` in Gate 4 | hard fail if present. |
| V-3 | `area_level` does not contain `neighborhood` / `mahalle` in Gate 4-0 | hard fail if present. |
| V-4 | `areas` parent/level invariant | level=country ⇒ parent NULL; province ⇒ parent.level=country; district ⇒ parent.level=province. |
| V-5 | `areas` slug uniqueness per `(parent_id, level)` among non-deleted rows | duplicate insert is rejected. |
| V-6 | `feature_tag.slug` is globally unique | duplicate insert is rejected. |
| V-7 | `feature_tag` write from non-admin role | denied. |
| V-8 | `areas` write from non-admin role | denied. |
| V-9 | Seed file is idempotent | re-applying seed yields zero row changes. |
| V-10 | Static scan: any future Talep/Property column that names a feature or area must reference these tables, not column-local text/enums | catches drift before it ships. (Activated when 4A/4B add their static suite.) |

---

## 7. Not in this gate (explicit)

To avoid scope creep, the following are explicitly **out** of Gate 4-0
and will be planned/implemented in their own gates:

- `customer_requests` table — **Gate 4A**.
- `properties` table — **Gate 4B**.
- Malik fields and the malik PII allow-list enforcement — **Gate 4B**.
- `app_events.metadata` CHECK constraint — lands with the gate that
  emits the events (4A/4B). The **allow-list doc**
  (`docs/gate4-security/event-metadata-allowlist.md`) lands now and is
  consulted by 4A/4B implementers.
- `customer_memory`, `property_memory` — **Gate 4C**.
- `resource_shares` and the `shared` visibility value — **Gate 4D**.
- FX snapshot table / cross-currency matching — **out of Gate 4**.
- Map / lat-lng / PostGIS — **out of Gate 4**.
- Neighborhood / mahalle seeding — deferred (post Gate 4).
- Portfolio entity / collections — deferred (post Gate 4).

---

## 8. File layout proposed for Gate 4-0 implementation (when it opens)

(For reference only; do **not** create these files yet.)

```
docs/gate4-0-migrations/
  0030_gate4_0_enums.sql
  0031_gate4_0_areas.sql
  0032_gate4_0_feature_tag.sql
  0033_gate4_0_rls.sql
  0034_gate4_0_seed_areas.sql
  0035_gate4_0_seed_feature_tags.sql
  README.md
docs/gate4-0-tests/
  README.md              # references V-1..V-10
```

---

## 9. Open items for Gate 4-0 implementation PR

Captured here so they're answered when 4-0 opens, not now:

1. Final `feature_tag` seed list (categories and slugs).
2. Source-of-truth choice for the TR district seed
   (TÜİK CSV vs curated JSON in-repo).
3. Whether `areas.code` should be `NOT NULL` for province rows
   (plate code is universally available) and nullable elsewhere.
4. Whether admin-only write RPCs for `areas` / `feature_tag` belong
   in `lib/admin.functions.ts` (new) or live alongside Gate 4A/4B
   server fns.
5. Whether the V-1 enum-exhaustiveness test lives in
   `src/lib/tests/gate4-0-vocab.test.ts` (Vitest) or as a `psql`
   parseability smoke per Gate 3 precedent. Recommendation: Vitest
   for typed coverage + a `psql` smoke for shape.

---

## 10. Readiness

This plan is review-only and ready for Codex / user review. After
acceptance, the Gate 4-0 implementation PR may open. Gate 4A and Gate
4B do not start until Gate 4-0 is **merged and seeded**.

Stop here. No implementation.

---

# Revision r4 — Codex modeling tightening (review-only patch)

Status: **review only**. r4 supersedes the conflicting parts of §1–§6
and §9 above. Where r4 disagrees with earlier text, r4 wins; earlier
text is preserved for diff context.

Sections touched: §1 (enum vs lookup re-split), §2.1 (areas uniqueness
& hierarchy), §2.2 (lookup-table generalisation), §3 (RLS posture
expanded), §4 (seed manifest), §6 (test matrix expanded), §9 (open
items updated). New r4 §11 (arrays warning), §12 (final
enum-vs-lookup split), §13 (areas index/invariant summary), §14
(readiness restate).

---

## r4 §1. Hard enums vs lookup tables — re-split

**Rule.** Hard Postgres enums are reserved for **control/protocol**
values: small, slow-changing, rename/remove not expected, used as
hard equality keys by RLS, RPC dispatch, or the matcher. Everything
that is **product taxonomy** (user-visible categories likely to evolve
in marketing/UX cycles) moves to **lookup tables**.

Rationale: enum value renames/removals require a migration with
downtime risk; product taxonomy must be editable by admin RPCs without
schema migrations.

### r4 §1.1 Hard enums shipped in Gate 4-0 (final)

```sql
-- DRAFT — DO NOT APPLY
CREATE TYPE public.op_type       AS ENUM ('sale', 'rent');
CREATE TYPE public.visibility    AS ENUM ('private', 'workspace');
CREATE TYPE public.area_level    AS ENUM ('country', 'province', 'district');
CREATE TYPE public.currency_code AS ENUM ('TRY', 'USD', 'EUR', 'GBP');
```

Invariants:
- `visibility` **must not** contain `shared`, `shared_link`, or `public`
  in Gate 4. Those land in Gate 4D as a separate ALTER.
- `area_level` **must not** contain `neighborhood` / `mahalle` in Gate 4.
- Hard enums are **additive-only** after first apply. Removal or rename
  is forbidden without a dedicated migration gate.

### r4 §1.2 Moved OUT of hard enums into lookup tables

The following are demoted from enums (as previously drafted) to lookup
table rows because they are product taxonomy:

- `property_type`
- `room_count`
- `purpose`
- `building_age_bucket`
- `floor_preference`
- `feature_tag` (already a lookup table; unchanged)

These no longer exist as `CREATE TYPE` statements in Gate 4-0. Any
draft `CREATE TYPE public.property_type ...` / `room_count` /
`purpose` / `building_age_bucket` / `floor_preference` from earlier
revisions is **withdrawn**.

---

## r4 §2. Lookup tables

### r4 §2.0 Generic `vocabulary_terms` — chosen approach

**Decision: a single generic `vocabulary_terms` table with a `category`
column, backed by per-category enforcement helpers.** Rationale: five
tiny near-identical tables create migration sprawl, repeated RLS, and
repeated admin RPCs. A single table with `category` keeps schema narrow;
category-specific usage is enforced by:

1. A `category` CHECK against a fixed allow-list of category names
   shipped in 4-0.
2. Per-consumer FK columns are typed as `uuid` and the **consumer**
   (Talep / Property in 4A/4B) validates `category` via a trigger on
   that consumer table — e.g. `properties.property_type_term_id`
   trigger ensures the referenced term has `category='property_type'`.
3. `feature_tag` stays as its own table (separate from
   `vocabulary_terms`) because it has a distinct lifecycle (deprecation
   not deletion, frequently extended, used in array/join relations of
   different shape than single-term FKs). This split is intentional.

```sql
-- DRAFT — DO NOT APPLY
CREATE TABLE public.vocabulary_terms (
  id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  category      text NOT NULL,        -- 'property_type' | 'room_count' | 'purpose' | 'building_age_bucket' | 'floor_preference'
  slug          text NOT NULL,
  label_key     text NOT NULL,        -- i18n key, never a hardcoded display string
  sort_order    int  NOT NULL DEFAULT 0,
  deprecated_at timestamptz,
  created_at    timestamptz NOT NULL DEFAULT now(),
  updated_at    timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT vocabulary_terms_category_chk
    CHECK (category IN (
      'property_type','room_count','purpose',
      'building_age_bucket','floor_preference'
    ))
);

CREATE UNIQUE INDEX vocabulary_terms_category_slug_uidx
  ON public.vocabulary_terms (category, slug);

CREATE INDEX vocabulary_terms_category_active_idx
  ON public.vocabulary_terms (category, sort_order)
  WHERE deprecated_at IS NULL;
```

- **No hard delete.** Removal = `deprecated_at = now()`.
- `label_key` is an i18n key, not a display string.
- Category allow-list is **closed** for Gate 4-0. Adding a new category
  is a Gate 4-0.x migration, not a runtime admin action.

### r4 §2.1 `areas` — uniqueness around NULL parent

Earlier draft used a single partial unique index that coalesced
`parent_id` to a sentinel UUID. r4 replaces it with two explicit
partial unique indexes so the semantics are obvious in `\d` output:

```sql
-- DRAFT — DO NOT APPLY

-- Root rows: parent_id IS NULL. Uniqueness on (level, slug).
CREATE UNIQUE INDEX areas_root_level_slug_uidx
  ON public.areas (level, slug)
  WHERE parent_id IS NULL AND deleted_at IS NULL;

-- Child rows: parent_id IS NOT NULL. Uniqueness on (parent_id, level, slug).
CREATE UNIQUE INDEX areas_child_parent_level_slug_uidx
  ON public.areas (parent_id, level, slug)
  WHERE parent_id IS NOT NULL AND deleted_at IS NULL;
```

The earlier `areas_slug_per_parent_uidx` index is **withdrawn**.

### r4 §2.1.1 `areas` hierarchy invariants (trigger, not CHECK)

A `BEFORE INSERT OR UPDATE` trigger on `public.areas` enforces all of
the following (parent lookup is not immutable, so CHECK is illegal):

1. `level='country'`  ⇒ `parent_id IS NULL`.
2. `level='province'` ⇒ parent exists, `parent.level='country'`,
   `parent.deleted_at IS NULL`.
3. `level='district'` ⇒ parent exists, `parent.level='province'`,
   `parent.deleted_at IS NULL`.
4. `neighborhood` / `mahalle` are not legal levels (enum-level guard +
   trigger defense-in-depth).
5. **No cycles.** Walk `parent_id` upward; if `NEW.id` appears, reject.
   Bounded at depth 3 by the level hierarchy.
6. **No deleted parent for active child.** `NEW.deleted_at IS NULL` ⇒
   `parent.deleted_at IS NULL`.
7. Soft-deleting a parent that has active children is rejected by the
   same trigger on UPDATE of the parent row (mirror check).

### r4 §2.2 `feature_tag` — unchanged shape, restated rules

- Still its own table (not folded into `vocabulary_terms`).
- Referenced by `uuid`. `slug` is unique and indexed for import/UX only.
- `deprecated_at` instead of `deleted_at` — never hard-deleted.

---

## r4 §3. RLS posture (expanded)

`areas`, `feature_tag`, and `vocabulary_terms` are read-mostly
reference data.

- **`authenticated`** can `SELECT` active rows (`deleted_at IS NULL`
  / `deprecated_at IS NULL`). No INSERT/UPDATE/DELETE policy for
  `authenticated`, so all writes are denied by default once RLS is on.
- **`anon`** has no policy on any of the three tables → denied for
  every operation. Chosen posture: vocabulary is not public. Tests
  V-A1 / V-A2 below assert this explicitly.
- Writes happen via service-role admin RPCs that verify
  `is_platform_admin(_actor_user_id)` in the RPC body.

---

## r4 §4. Seed manifest (areas)

Seed files are review-only artifacts; not in 4-0 code yet. The seed
manifest is co-located with the seed file and tracked in the migration
PR.

Manifest fields (per seed file):

```yaml
seed_source: "TÜİK İdari Birim Listesi"      # or curated JSON name
source_version: "2025-09"                    # publisher's revision / date
source_url: "https://..."                    # canonical reference
checksum_sha256: "<hex of normalized CSV/JSON>"
slug_strategy: "ascii-fold(lower(name))"     # deterministic, reproducible
province_code_field: "plate_code"            # 2-digit TR plate code
generated_at: "2026-MM-DD"
generator_script: "scripts/seed/areas.ts"
```

Re-run behavior of the seed RPC:

1. **Insert** missing rows keyed by `(parent_id, level, slug)`.
2. **Update** safe metadata only: `name`, `code`. Never silently change
   `slug`, `level`, or `parent_id` — those are identity.
3. **Deprecate** removed rows by setting `deleted_at = now()` with
   `deleted_reason = 'seed:<source_version>:removed'`, only when the
   migration PR's manifest declares an explicit `removals:` list.
   Otherwise, missing-from-source rows are left untouched.
4. **Never hard delete** from `areas` via the seed path.
5. Seed RPC is idempotent: a second run with the same manifest yields
   zero row changes.

Equivalent manifest applies to `feature_tag` and `vocabulary_terms`
(source = curated in-repo JSON; `source_version` = file hash).

---

## r4 §6. Test matrix (expanded — supersedes earlier §6)

| #     | Test | Asserts |
|-------|------|---------|
| V-1   | No Talep table | `to_regclass('public.customer_requests')` IS NULL after 4-0. |
| V-2   | No Property table | `to_regclass('public.properties')` IS NULL after 4-0. |
| V-3   | `visibility` enum = `{private, workspace}` | hard fail on `shared`, `shared_link`, `public`. |
| V-4   | `area_level` enum = `{country, province, district}` | hard fail on `neighborhood`. |
| V-5   | `op_type` enum = `{sale, rent}` | exhaustiveness. |
| V-6   | `currency_code` enum = `{TRY, USD, EUR, GBP}` | exhaustiveness. |
| V-7   | No demoted enums exist | `pg_type` has no `property_type` / `room_count` / `purpose` / `building_age_bucket` / `floor_preference` ENUM. |
| V-8   | `vocabulary_terms.category` CHECK matches allow-list | unknown category rejected. |
| V-9   | Duplicate root country slug rejected | second insert of `(NULL,'country','tr')` errors via `areas_root_level_slug_uidx`. |
| V-10  | Duplicate child slug under same parent rejected | second insert errors via `areas_child_parent_level_slug_uidx`. |
| V-11  | Same child slug allowed under different parents | `kadikoy` district under two distinct provinces both succeed. |
| V-12  | Province must have country parent | NULL or non-country parent rejected. |
| V-13  | District must have province parent | NULL or non-province parent rejected. |
| V-14  | Country must have NULL parent | any `parent_id` rejected. |
| V-15  | No cycles | self-parent and deeper cycles rejected. |
| V-16  | No deleted parent for active child | activation under deleted parent rejected; soft-delete of parent with active children rejected. |
| V-17  | `feature_tag.slug` globally unique | duplicate rejected. |
| V-18  | `vocabulary_terms (category, slug)` unique | duplicate rejected. |
| V-A1  | `anon` cannot SELECT vocabulary tables | RLS denies. |
| V-A2  | `anon` cannot INSERT/UPDATE/DELETE vocabulary tables | RLS denies. |
| V-W1  | `authenticated` can SELECT active rows only | deprecated/deleted excluded. |
| V-W2  | `authenticated` cannot INSERT/UPDATE/DELETE vocabulary tables | RLS denies. |
| V-S1  | Service-role admin seed RPC succeeds | inserts + safe updates + explicit deprecations apply. |
| V-S2  | Seed RPC idempotent | second run on same manifest = zero row changes. |
| V-E1  | `app_events` CHECK unchanged in 4-0 | per-event-type metadata CHECK not modified. |
| V-E2  | No new `event_type` values from 4-0 | `app_events` writer code paths unchanged. |

Earlier `V-1..V-10` numbering from the pre-r4 draft is **withdrawn**;
the table above is the canonical Gate 4-0 test set.

---

## r4 §9. Open items (updated)

1. Final `vocabulary_terms` seed list per category (locked at seed-PR
   time).
2. TR district seed source-of-truth (TÜİK CSV vs curated JSON in-repo).
3. `areas.code NOT NULL` for `level='province'`? Recommendation: yes;
   null elsewhere.
4. Admin write RPCs location: new `lib/admin.functions.ts` vs gated
   alongside 4A/4B. Recommendation: new file in 4-0 PR.
5. V-1..V-18 implementation split between Vitest (typed coverage) and
   `psql` parseability smoke (shape).

---

## r4 §11. Arrays warning (forward-looking)

Talep and Property in 4A/4B will need to reference **sets** of
`area_id`, `feature_tag_id`, and possibly `vocabulary_terms.id`
(e.g. preferred property types). Two options, neither chosen in 4-0:

- **Join tables** (preferred): e.g.
  `customer_request_preferred_areas (request_id, area_id)`,
  `property_features (property_id, feature_tag_id)`. FK integrity,
  indexable, easy RLS, easy deprecate-aware queries.
- **Postgres arrays** (`uuid[]`): smaller surface, but require
  validation triggers / RPC checks for existence + non-deprecated
  state, and lose FK cascade behavior.

**Decision deferred to 4A/4B.** Default recommendation: join tables.
4A/4B PRs must state the choice explicitly per relation; silent
adoption of array columns is not allowed.

---

## r4 §12. Final enum-vs-lookup split (canonical)

| Concept                  | Kind          | Where               |
|--------------------------|---------------|---------------------|
| `op_type`                | hard enum     | r4 §1.1             |
| `visibility`             | hard enum     | r4 §1.1             |
| `area_level`             | hard enum     | r4 §1.1             |
| `currency_code`          | hard enum     | r4 §1.1             |
| `property_type`          | lookup row    | `vocabulary_terms`  |
| `room_count`             | lookup row    | `vocabulary_terms`  |
| `purpose`                | lookup row    | `vocabulary_terms`  |
| `building_age_bucket`    | lookup row    | `vocabulary_terms`  |
| `floor_preference`       | lookup row    | `vocabulary_terms`  |
| `feature_tag`            | lookup row    | `feature_tag` table |
| `areas` (country/...)    | lookup row    | `areas` table       |

Hard-enum addition policy: additive-only after first apply; removal or
rename requires a dedicated migration gate.

---

## r4 §13. `areas` indexes and invariants (summary)

Indexes (Gate 4-0):

- `areas_root_level_slug_uidx`         — UNIQUE `(level, slug)` WHERE
  `parent_id IS NULL AND deleted_at IS NULL`.
- `areas_child_parent_level_slug_uidx` — UNIQUE
  `(parent_id, level, slug)` WHERE
  `parent_id IS NOT NULL AND deleted_at IS NULL`.
- `areas_parent_idx`  — `(parent_id)` WHERE `deleted_at IS NULL`.
- `areas_level_idx`   — `(level)`     WHERE `deleted_at IS NULL`.

Hierarchy invariants (trigger): see r4 §2.1.1, rules 1–7.

---

## r4 §14. Readiness (restated)

With the r4 patch applied, the Gate 4-0 **review-only migration docs
are ready to be drafted**. The drafting PR will:

- emit only the four hard enums in r4 §1.1,
- create `areas`, `feature_tag`, and `vocabulary_terms`,
- install the partial unique indexes in r4 §13,
- install the hierarchy trigger in r4 §2.1.1,
- ship the test matrix in r4 §6,
- ship seed files with the manifest schema in r4 §4,
- introduce no Talep or Property tables,
- modify no `app_events` CHECK constraints.

Stop here. No implementation.

