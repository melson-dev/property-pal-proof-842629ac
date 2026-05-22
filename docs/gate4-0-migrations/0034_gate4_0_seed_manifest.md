# Gate 4-0 — Seed Manifest Contract (Review Only)

Status: **review only**. No seed data lives here. This file specifies
the shape of the manifest that the seed PR (post Gate 4-0 merge) must
ship alongside each seed file. The seed PR itself is out of scope for
Gate 4-0.

Applies to seeds of:
- `public.areas` (TR country → 81 provinces → official districts)
- `public.vocabulary_terms` (per category: `property_type`,
  `room_count`, `purpose`, `building_age_bucket`, `floor_preference`)
- `public.feature_tag` (initial ~30-row catalog)

---

## 1. Manifest fields (required)

Every seed file MUST ship with a sibling manifest (`*.manifest.yaml`)
containing:

```yaml
seed_source: "TÜİK İdari Birim Listesi"        # or "in-repo curated JSON: vocab_property_type.json"
source_version: "2025-09"                      # publisher revision / date / file hash
source_url: "https://..."                      # canonical reference, or repo path
checksum_sha256: "<hex of normalized payload>" # hash over the normalized seed input
slug_strategy: "ascii-fold(lower(name))"       # deterministic, reproducible
province_code_field: "plate_code"              # 2-digit TR plate code (areas only; null elsewhere)
generated_at: "YYYY-MM-DD"
generator_script: "scripts/seed/areas.ts"      # path in repo, must be reproducible
removals: []                                   # explicit list of (level, slug) pairs to deprecate; empty by default
```

For `vocabulary_terms` and `feature_tag` seeds, `province_code_field`
is omitted and `slug_strategy` describes the slug derivation from the
curated input.

---

## 2. Re-run behavior (mandatory for the seed RPC)

The seed admin RPC (introduced in the seed PR, not in Gate 4-0) MUST:

1. **Insert** missing rows keyed by:
   - `areas`: `(parent_id, level, slug)` among non-deleted rows.
   - `vocabulary_terms`: `(category, slug)`.
   - `feature_tag`: `(slug)`.
2. **Update** safe metadata only:
   - `areas`: `name`, `code`. Never `slug` / `level` / `parent_id`.
   - `vocabulary_terms`: `label_key`, `sort_order`.
   - `feature_tag`: `label_key`, `category`, `sort_order`.
3. **Deprecate** removed rows only when the manifest's `removals:`
   list names them explicitly:
   - `areas`: set `deleted_at = now()`,
     `deleted_reason = 'seed:<source_version>:removed'`.
   - `vocabulary_terms` / `feature_tag`: set `deprecated_at = now()`.
4. **Never hard delete.** No `DELETE FROM` is allowed in the seed path.
5. **Idempotent**: a second run with the same manifest yields zero row
   changes (asserted by test V-S2).
6. **Atomic per manifest**: a single transaction per seed file.
7. **Admin-only**: the seed RPC checks the approved Gate 1 private
   platform-admin helper —
   `private._internal_is_platform_admin(_actor_user_id)` — before any
   DML. Do **not** introduce a new public admin-check wrapper for the
   seed path; reuse the existing private helper directly inside the
   SECURITY DEFINER RPC. (The public-facing
   `public.current_user_is_platform_admin()` is for end-user-context
   checks only and is not appropriate for an RPC that takes
   `_actor_user_id` explicitly.)

---

## 3. Manifest change-control

- A new `source_version` requires a new `checksum_sha256` and a new
  `generated_at`.
- Any `removals:` entry requires a one-line rationale in the seed
  PR description and a paired manifest changelog entry.
- A change to `slug_strategy` is a **breaking** change for downstream
  references and requires a dedicated migration gate (it is not a
  routine seed update).

---

## 4. Out of scope for Gate 4-0

- Final TR province/district seed content (locked in the seed PR).
- Final `vocabulary_terms` per-category seed lists.
- Final `feature_tag` initial catalog.
- The seed admin RPC implementation itself.

Stop here. No implementation.
