# Gate 4B — SQL Planning Outline (REVIEW ONLY)

**Status:** REVIEW ONLY. No SQL written. No migrations applied. No DB
changes. No UI. No app code.

This outline enumerates the files that the eventual
`docs/gate4b-migrations/` (baseline) and `docs/gate4b-rpc-migrations/`
(RPC pack) directories will contain, with purpose, dependencies, kind
(SQL vs review-only doc; baseline vs seed vs app_events vs RPC vs
check), and the verification gates that must pass before each file is
applied.

Source of truth for product/architecture decisions: `docs/gate4b-planning/README.md` (v4).
Source of truth for event metadata: `docs/gate4-security/event-metadata-allowlist.md` §4.3.

---

## 0. Hard constraints carried into the SQL plan

- Solo-first MVP. No team/workspace sharing UI in v1.
- No public listing site. No photos in this gate. No features/amenities
  in this gate. No matching. No AI. No UI polish.
- No client direct writes on `properties`.
- `service_role`-only public wrappers; private cores ungranted.
- `SECURITY DEFINER SET search_path = ''` on every RPC.
- Explicit `_actor_user_id`; never `auth.uid()` inside RPC.
- Create RPC takes `_workspace_id` and validates membership inside the
  SECURITY DEFINER body.
- `owner_contact_id` optional; if provided, must be same workspace and
  not trashed (validated inside RPC, RLS does not cover service_role).
- SQL RPCs return DTOs only; TS server functions record `app_events`
  via `recordEventBestEffort` with the §4.3 allow-list.
- Defensive table-write revokes from `anon`, `authenticated`, `PUBLIC`.

---

## 1. Proposed file pack

The pack splits into two directories, mirroring Gate 4A:

- `docs/gate4b-migrations/` — baseline (table, RLS, seed, app_events,
  revokes) + review-only test docs. Apply **file-by-file**.
- `docs/gate4b-rpc-migrations/` — single consolidated RPC artifact + tests.
  Apply **as one atomic transaction**.

### 1.1 Baseline pack — `docs/gate4b-migrations/`

| #  | File | Kind | Purpose | Depends on | Must verify before apply |
|----|------|------|---------|------------|--------------------------|
| 1  | `0070_gate4b_vocab_category_premigration.sql` | SQL (baseline) | Extend `public.vocabulary_terms_category_chk` to append **only** `property_status`. Assert all currently-present categories (Gate 4-0: `property_type`, `room_count`, `purpose`, `building_age_bucket`, `floor_preference`; Gate 4A: `customer_request_status`) are preserved. Raise typed errors `gate4b.vocab_category_check_missing` / `_ambiguous` / `_drift`. DROP + ADD with same constraint name. | Gate 4-0 + Gate 4A vocab pre-migrations applied. | (a) Constraint exists with expected definition. (b) All listed categories present in the live CHECK. (c) `property_status` is NOT already present. (d) Single matching constraint, not multiple. |
| 2  | `0071_gate4b_property_status_seed.sql` | SQL (seed) | Insert the five `property_status` `vocabulary_terms` rows: `active`→Aktif, `passive`→Pasif, `sold`→Satıldı, `rented`→Kiralandı, `archived`→Arşiv. `ON CONFLICT DO NOTHING` keyed on `(category, slug)`. Seed ONLY `property_status`. Other categories (`property_type`/`room_count`/`building_age_bucket`) deferred to a separate reviewed seed pack. | `0070`. | (a) Five slugs not already present. (b) Slug+label values match v4 §4. (c) No other categories touched. |
| 3  | `0072_gate4b_app_events_check.sql` | SQL (app_events) | Extend `app_events.event_type` CHECK with canonical past-tense Gate 4B names: `property.created`, `property.updated`, `property.status_changed`, `property.trashed`, `property.restored`, `property.visibility_changed`. Same hardened DROP+ADD pattern used by Gate 4A `0050`. | Gate 4A `0050` already applied. | (a) Existing Gate 3 + Gate 4A event types preserved. (b) New Gate 4B names not already present. (c) Stale verbs `property.create`/`.update`/`.change_visibility`/`.trash`/`.restore` are NOT added. |
| 4  | `0073_gate4b_properties.sql` | SQL (baseline) | Create `public.properties` table per v4 §2 column list, including data CHECKs from v4 §7: `price >= 0`, `gross_sqm >= 0`, `net_sqm >= 0`, `net_sqm <= gross_sqm` when both present, `total_floors >= 0`, `floor <= total_floors` when both present and `floor >= 0`, `length(floor_label) <= 64`. Add indexes (workspace_id, owner_user_id, status_term_id, area_id, `deleted_at IS NULL` partial). Add `updated_at` trigger. Add per-FK category-validation triggers ensuring `property_type_term_id`/`room_count_term_id`/`building_age_term_id`/`status_term_id` reference rows of the correct `vocabulary_terms.category`. Trim `floor_label` in trigger before write. | `0070`, `0071` (status terms must exist for any later seed/test rows), `contacts` table present (for `owner_contact_id` FK), `areas` present. | (a) No name collision with existing table. (b) Enum `public.visibility` exists. (c) `public.currency_code` enum exists. (d) FK targets exist. (e) CHECK constraints compile. |
| 5  | `0074_gate4b_rls_grants.sql` | SQL (baseline) | Enable RLS on `public.properties`. Read-only `SELECT` policy: AND of (`deleted_at IS NULL`, `public.current_user_is_workspace_member(workspace_id)`, (`owner_user_id = auth.uid()` OR `visibility = 'workspace'`)). No INSERT/UPDATE/DELETE policy. `GRANT SELECT ON public.properties TO authenticated`. **No DML grants.** | `0073`. | (a) `current_user_is_workspace_member` exists with expected signature. (b) No accidental `GRANT ALL`. |
| 6  | `0075_gate4b_revoke_client_table_write_privileges.sql` | SQL (baseline) | Defensive revoke: `REVOKE INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN ON public.properties FROM anon, authenticated, PUBLIC;`. Mirrors Gate 4A `0051`. | `0073`, `0074`. | (a) No client role left with any write privilege on `properties`. (b) `service_role` still effective (it bypasses table grants). |
| 7  | `0076_gate4b_baseline_tests.md` | Review-only doc (test plan) | Static + smoke test matrix for `0070`–`0075`: parseability, constraint shape, trigger shape, RLS read predicate equivalence, defensive revoke completeness, category-validation triggers reject wrong category, data CHECK rejection cases. | All baseline files. | n/a (doc). |

### 1.2 RPC pack — `docs/gate4b-rpc-migrations/`

Applied as **one consolidated artifact, one outer transaction** (Gate 4A
RPC posture). The split below is logical for review; the final file is a
single SQL artifact.

| #  | Logical section in `0077_gate4b_rpc_pack.sql` | Kind | Purpose | Must verify before apply |
|----|-----------------------------------------------|------|---------|--------------------------|
| 7a | Helpers — `private._internal_gate4b_*` | SQL (RPC) | Membership check, owner-contact same-workspace+not-trashed check, vocab-category validators, status-term resolver by slug, trash/restore guards. All `SECURITY DEFINER SET search_path = ''`. | Helpers ungranted to any client role; rely on `service_role` execution. |
| 7b | Core RPCs — `public.server_gate4b_property_*` | SQL (RPC) | `create` (explicit `_workspace_id`, derives `owner_user_id` from `_actor_user_id`, validates owner_contact_id if non-null), `update`, `set_status`, `set_visibility`, `trash`, `restore`, `default_list`. All return DTOs only; **no `app_events` INSERTs inside RPC bodies**. `default_list` predicate matches the §1.1.5 RLS read predicate and computes `count(*)` after the filter (no leakage of hidden-row counts). | (a) No `auth.uid()` reference anywhere in RPC bodies. (b) Every mutation does `SELECT ... FOR UPDATE` → membership → ownership → `deleted_at IS NULL` → mutate → return DTO. (c) No call to `recordEventBestEffort` / `app_events` from SQL. |
| 7c | Grants | SQL (RPC) | `REVOKE EXECUTE ... FROM PUBLIC, anon, authenticated` on every `public.server_gate4b_*` function. `GRANT EXECUTE ... TO service_role` only. No grants on `private._internal_gate4b_*`. | EXECUTE matrix shows `service_role` only for public wrappers; cores ungranted everywhere. |
| 7d | Invariant assertions | SQL (RPC) | End-of-transaction DO-block asserting: every `public.server_gate4b_*` is `SECURITY DEFINER`, has `search_path = ''`, executable only by `service_role`; no `private._internal_gate4b_*` granted to client roles; every mutation RPC has an `_actor_user_id` parameter; `create` RPC has `_workspace_id` parameter. Raise typed `gate4b.invariant_*` on failure. | Whole pack rolls back if any invariant fails (single transaction). |
| 8  | `0078_gate4b_rpc_tests.md` | Review-only doc (test plan) | RPC-level test matrix: membership-violation rejection, owner-contact wrong-workspace rejection, owner-contact-trashed rejection, status slug not found, set_visibility roundtrip, trash/restore lifecycle, default_list non-leakage (count never reveals hidden rows), DTO shape contract. | n/a (doc). |
| 9  | `0079_gate4b_server_function_contracts.md` | Review-only doc | TS server-function contracts: arg shapes, DTO shapes, per-event metadata builder mapped 1:1 to `docs/gate4-security/event-metadata-allowlist.md` §4.3 (no PII), sanitizer rules, error mapping table for `gate4b-ui-errors.ts`. | n/a (doc). |

### 1.3 Tooling — `scripts/`

| #  | File | Kind | Purpose |
|----|------|------|---------|
| 10 | `scripts/check-gate4b-baseline.ps1` | Tooling (review-only until SQL lands) | Static parseability + constraint/trigger/index/revoke presence checks against `0070`–`0076`. Optional `-ExpectNoRpc` switch enforces no RPC wrappers/cores/helpers for baseline-only stage; without the switch, RPC presence is reported as informational only. |
| 11 | `scripts/check-gate4b-rpc-artifact.ps1` | Tooling | Static check on `0077`: forbidden tokens (`auth.uid()`, `app_events`, `recordEvent`, `jsonb_build_object` inside RPC bodies) absent; `SECURITY DEFINER` and `SET search_path = ''` present on every function; `_actor_user_id` parameter present; `create` has `_workspace_id`. |
| 12 | `scripts/check-gate4b-rpc.ps1` | Tooling | Runtime smoke vs a staging DB: membership rejection, owner-contact validation, default_list non-leakage, EXECUTE grant matrix. |
| 13 | `scripts/replay-gate4b-baseline.ps1` | Tooling | Idempotent replay of `0070`–`0076` against a scratch DB. |
| 14 | `scripts/replay-gate4b-rpc.ps1` | Tooling | Single-transaction replay of `0077`; verifies invariants block (§7d). |

---

## 2. Dependency graph (high-level)

```
Gate 4-0 (vocab/areas/feature_tag) ─┐
Gate 4A (0040 + 0050)               ├─► 0070 ─► 0071 ─► 0072 ─► 0073 ─► 0074 ─► 0075 ─► 0076 (doc)
contacts (Gate 3)                   ┘                                                   │
                                                                                        ▼
                                                                              0077 (single-tx RPC pack)
                                                                                        │
                                                                                        ▼
                                                                              0078 / 0079 (docs)
```

---

## 3. Apply posture (locked)

- **Baseline (`0070`–`0075`)** — apply file-by-file, each in its own
  transaction. `0076` is review-only.
- **RPC pack (`0077`)** — apply as a **single atomic transaction**. If
  any invariant in §7d fails, the entire pack rolls back. `0078` /
  `0079` are review-only.

---

## 4. What this outline does NOT do

- No SQL written. No migration files created under `docs/gate4b-migrations/`
  or `docs/gate4b-rpc-migrations/` yet.
- No `supabase/migrations/` files touched.
- No DB / RLS / grants / RPC changes.
- No `app_events` CHECK altered.
- No server functions or UI created.
- No Gate 4B-photo, Gate 4B-features, or Gate 4B-vocab-seed-2 work.
- No edits to Gate 4A backend or UI.

---

## 5. Resolved decisions (locked for SQL authoring)

The questions previously listed here are resolved. The SQL pack MUST be
authored against these decisions; deviations require a new review cycle.

1. **`trash_reason` enum — REUSE.** Gate 4B reuses the existing
   `trash_reason` enum already used by Gate 3 / Gate 4A trash flows. No
   Gate-4B-specific enum is created. `0073` declares
   `trash_reason public.trash_reason` (nullable) on `properties`;
   `0077` `trash` RPC validates the value against the existing enum.
   Revisit only if a real product-level difference appears later
   (separate gate, separate enum migration).

2. **`current_user_is_workspace_member(uuid)` — STABLE, but verify.**
   Treat the signature `public.current_user_is_workspace_member(uuid)
   RETURNS boolean` as stable. Both `0074` (RLS policy) and `0077`
   (RPC membership check) MUST include a pre-apply existence check
   (e.g. `pg_proc` lookup by `proname` + argtypes) and raise a typed
   `gate4b.helper_missing` error if absent. Do not silently fall back
   to `auth.uid()` comparisons.

3. **Create-RPC default status — `active`.** `server_gate4b_property_create`:
   - If caller omits `_status_slug` (or passes NULL), the RPC resolves
     the `vocabulary_terms` row with
     `category = 'property_status' AND slug = 'active' AND deprecated_at IS NULL`
     and sets `status_term_id` to that id. If the lookup returns no row
     (seed `0071` missing/regressed), raise `gate4b.status_default_missing`.
   - If caller provides `_status_slug`, the RPC validates it against
     active (`deprecated_at IS NULL`) `property_status` terms and uses
     the resolved id. Unknown/deprecated slug → `gate4b.status_unknown`.
   - The RPC never accepts a raw `status_term_id` from the caller in
     v1; only slug-based.

4. **`default_list` pagination — `limit + offset` (Gate 4A parity).**
   `server_gate4b_property_default_list` mirrors Gate 4A:
   - Params: `_limit integer DEFAULT 50`, `_offset integer DEFAULT 0`,
     with `_limit` clamped server-side (proposed clamp: `1..100`,
     matching Gate 4A).
   - Returns: `jsonb` shaped `{ ok, items: [...], next_offset }`.
   - Predicate matches the §1.1.5 RLS read predicate; `count(*)` is
     applied AFTER the filter so hidden rows are never counted.
   - Cursor pagination is explicitly out of scope for Gate 4B v1. If
     Gate 4A migrates to cursors later, Gate 4B follows in a joint
     gate; do not diverge unilaterally.

5. **Soft-delete `purge_after` — 30 days.** `properties` reuses the
   Gate 3 / Gate 4A convention: on trash, `purge_after = now() +
   interval '30 days'`. No Gate-4B-specific override. The actual purge
   worker is out of scope for this gate (existing trash-purge
   infrastructure applies once it is wired to `properties`).

6. **Index set on `public.properties` (proposed; final list lives in
   `0073`).** All indexes are created with `CREATE INDEX IF NOT EXISTS`
   to keep `0073` idempotent.

   | # | Index | Definition (proposed) | Query it supports |
   |---|-------|-----------------------|-------------------|
   | a | `properties_workspace_active_created_idx` | `(workspace_id, created_at DESC, id DESC) WHERE deleted_at IS NULL` | `default_list` workspace-scoped active listing, default sort newest-first, stable tiebreak on `id`. Primary hot path. |
   | b | `properties_workspace_status_active_idx`   | `(workspace_id, status_term_id) WHERE deleted_at IS NULL` | Composite required by user decision. Supports status-filtered list (e.g. only `active`/`passive` in a workspace) without scanning trashed rows. |
   | c | `properties_workspace_owner_active_idx`    | `(workspace_id, owner_user_id) WHERE deleted_at IS NULL` | Supports the RLS read predicate's `owner_user_id = auth.uid()` branch for `visibility = 'private'` rows; also supports "my properties" filters. |
   | d | `properties_workspace_area_active_idx`     | `(workspace_id, area_id) WHERE deleted_at IS NULL AND area_id IS NOT NULL` | Area-scoped lookups (future area filters); partial because `area_id` is nullable. |
   | e | `properties_owner_contact_active_idx`      | `(owner_contact_id) WHERE deleted_at IS NULL AND owner_contact_id IS NOT NULL` | Reverse lookup "properties owned by contact X" used by future contact detail views; partial because FK is nullable. |
   | f | `properties_workspace_trash_idx`           | `(workspace_id, deleted_at)` | Trash views and purge worker; mirrors Gate 3 contacts pattern. |
   | g | `properties_purge_after_trashed_idx`       | `(purge_after) WHERE deleted_at IS NOT NULL` | Purge worker: cheaply find trashed rows whose `purge_after <= now()`. |

   Explicitly NOT created in `0073`:
   - GIN / trigram text-search indexes (no property search in Gate 4B v1).
   - Indexes on `price`, `gross_sqm`, `net_sqm`, `floor` (no range
     filters in Gate 4B v1; matching engine is a later gate).
   - Indexes on `visibility` alone (low-cardinality; covered by the
     RLS-aligned composites above).

   The final index list MUST be reflected verbatim in `0073` and
   asserted by `0076` (presence + partial-predicate shape).

---

## 6. Readiness

This outline is review-only and all §5 decisions are locked. Next step
is to author the actual SQL files under `docs/gate4b-migrations/` and
`docs/gate4b-rpc-migrations/` against §1 and §5 — still review-only,
not applied. Stop here.

---

## 7. Apply blockers (post-authoring)

Gate 4B SQL files (`0070`–`0077`) are authored review-only. The Gate 4B
tooling scripts are authored (not yet run):

- `scripts/check-gate4b-baseline.ps1` — static file/order checks always;
  live post-apply shape checks when `$env:DB_URL` is set (CHECK contents,
  status seed slugs, RLS policies, grants, indexes, triggers, app_events
  CHECK, stale-verb absence). Optional `-ExpectNoRpc` switch enforces no
  RPC wrappers/cores/helpers when run before the RPC pack is applied.
- `scripts/check-gate4b-rpc-artifact.ps1` — SHA-256, size/line count,
  single outer BEGIN/COMMIT, no SAVEPOINT/START TRANSACTION,
  function-inventory (7 wrappers / 7 cores / 10 helpers), SECURITY
  DEFINER + empty `search_path`, no `auth.uid()` / no app_events INSERT
  in bodies, REVOKE/GRANT EXECUTE posture (service_role only),
  invariants section present.
- `scripts/check-gate4b-rpc.ps1` — live catalog: wrapper count = 7,
  core count = 7, helper count = 10, SECURITY DEFINER + empty
  search_path, wrapper EXECUTE service_role only, no PUBLIC/anon/auth
  EXECUTE on wrappers, private cores/helpers ungranted, no forbidden
  tokens in `pg_proc.prosrc`, `default_list` present, create signature
  declares `_workspace_id`, active status seed, properties table, no
  unsafe direct table grants, app_events CHECK has all 6 canonical
  `property.*` names.
- `scripts/replay-gate4b-baseline.ps1` — file-by-file replay of
  `0070`–`0075` with `psql -v ON_ERROR_STOP=1 --single-transaction`.
  Refuses without `$env:DB_URL`. Does NOT apply the RPC pack.
- `scripts/replay-gate4b-rpc.ps1` — runs the artifact checker first;
  refuses to apply on failure. Applies `0077` as one atomic transaction
  via `psql -f` (artifact owns its outer BEGIN/COMMIT).
- `scripts/check-grants-global.ps1` (existing) — global grant audit
  covers the new `public.server_gate4b_*` surface after apply.

Apply remains blocked until the scripts are exercised against a proof DB
(preferably scratch) and pass. No `supabase/migrations/` copy and no
`psql` apply may run before all checks are green.
