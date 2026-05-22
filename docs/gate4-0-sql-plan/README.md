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
