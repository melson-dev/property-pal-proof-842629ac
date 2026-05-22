# Gate 4A — Customer Request / Talep — Migration Docs (REVIEW ONLY)

Status: **review only.** No SQL applied. Nothing copied into
`supabase/migrations/`. No RPC implemented. No UI. Gate 4B Properties not
started. Customer Memory / Activities not started.

## File index

| File | Kind | Purpose |
|------|------|---------|
| `0040_gate4a_vocab_category_premigration.sql` | schema | Adds `'customer_request_status'` to `public.vocabulary_terms_category_chk`. MUST precede 0041. Preserves all Gate 4-0 categories. |
| `0041_gate4a_customer_requests.sql`           | schema | Creates `public.customer_requests` core table, CHECK constraints, FKs, indexes, `updated_at` trigger using existing `private.tg_set_updated_at()`, status-validation trigger, enables RLS. |
| `0042_gate4a_customer_request_joins.sql`      | schema | Creates 9 join tables (no `uuid[]`), category-locked vocab triggers, area/feature active-only triggers, DB-level preferred/excluded overlap backstops, enables RLS. |
| `0043_gate4a_rls_grants.sql`                  | policy | Mirrored-predicate SELECT policies on parent + every join table (no SECURITY DEFINER bypass). Explicit `GRANT SELECT TO authenticated` and explicit `REVOKE INSERT/UPDATE/DELETE FROM PUBLIC, authenticated` plus explicit `REVOKE SELECT/INSERT/UPDATE/DELETE FROM anon` on all 10 tables. Does not rely on Supabase default grants. |
| `0044_gate4a_seed_manifest.md`                | plan   | Seed plan for `customer_request_status` slugs (`open`, `paused`, `fulfilled`, `cancelled`). Applied by Gate 1 private platform-admin helper in a separate seed PR. Not part of schema migrations. **Gate 4A close blocker before the create RPC is end-to-end functional.** |
| `0045_gate4a_app_events.md`                   | plan   | Event type list and strict PII-safe metadata allow-list. **Decision:** the `app_events.event_type` CHECK migration is explicitly deferred to the Gate 4A RPC implementation PR. Gate 4A schema apply is schema-only. |
| `0046_gate4a_rpc_contracts.md`                | plan   | Service-role-only RPC contracts (no bodies). Explicit `_actor_user_id`, loaded-row authorization, no `auth.uid()` inside, no caller-supplied workspace on existing-row mutations. `purge_after` fixed to `now() + interval '30 days'`; restore clears all three trash fields. |
| `0047_gate4a_tests.md`                        | tests  | V-set test matrix to run during Gate 4A apply. |

## SQL scope (covered by 0040–0043)

- **1 CHECK alter** on `public.vocabulary_terms_category_chk` (add only).
- **1 core table:** `public.customer_requests`.
- **9 join tables:** `customer_request_areas_preferred`, `_areas_excluded`,
  `_property_types`, `_room_counts`, `_purposes`, `_building_age_prefs`,
  `_floor_prefs`, `_features_required`, `_features_excluded`.
- **2 FKs** on `customer_requests` (`customers`, `vocabulary_terms`).
- **18 FKs** across join tables (parent + lookup).
- **6 CHECK constraints** on `customer_requests` (budget/sqm order &
  non-negative).
- **Indexes** on every join-target column for reverse lookup; partial
  `WHERE deleted_at IS NULL` indexes on core for live-row queries.
- **1 `updated_at` trigger** on core using existing `private.tg_set_updated_at()`.
- **1 status-validation trigger** (`public.tg_customer_requests_validate_status`,
  `SECURITY DEFINER`, `SET search_path = ''`, EXECUTE revoked from public).
- **3 join validators** (`tg_cr_join_validate_vocab`,
  `tg_cr_join_validate_area`, `tg_cr_join_validate_feature_tag`) wired per
  table; all `SECURITY DEFINER`, `SET search_path = ''`, EXECUTE revoked.
- **2 overlap-backstop triggers** (areas, features) wired symmetrically on
  preferred/excluded pairs.
- **2 SELECT policies** on `customer_requests` (owner-private,
  workspace-visible). No platform-admin branch.
- **9 SELECT policies** on join tables, each mirroring the parent
  visibility predicate explicitly (Option B from planning §6.2). No
  SECURITY DEFINER existence helper.
- **GRANT SELECT to `authenticated`** explicitly on all 10 tables.
- **REVOKE INSERT/UPDATE/DELETE** on all 10 tables from `PUBLIC` and
  `authenticated`.
- **REVOKE SELECT/INSERT/UPDATE/DELETE** on all 10 tables from `anon`.

Out of scope here: app_events CHECK update SQL (explicitly deferred to the
Gate 4A RPC implementation PR — see 0045 decision), seed inserts, RPC
bodies, properties (Gate 4B), notes/memory/activities.

## RPC docs scope (0046)

Contracts only, no bodies. RPCs documented:

- create, update, set_visibility, set_status, trash, restore
- set_areas, set_features
- set_property_types, set_room_counts, set_purposes,
  set_building_age_prefs, set_floor_prefs
- default-list helper (`_list_default`, separate from core RLS)

Rules baked into every contract: explicit `_actor_user_id`, loaded-row
authorization, no `auth.uid()` in body, no caller-supplied `workspace_id`
on existing-row mutations, full set-replacement transactions for pref
RPCs, preferred/excluded overlap rejected before DML, deprecated vocab
rejected, restore preserves `status_term_id` and clears
`deleted_at`/`deleted_by`/`purge_after`.

## Test matrix scope (0047)

Tests grouped:

- **Ordering / category:** T-CAT-1..3 (CHECK expanded before table)
- **Seed:** T-SEED-1..2 (open/paused/fulfilled/cancelled available)
- **Status validation:** T-STS-1..5 (incl. deprecated not assignable;
  unchanged rows preserved)
- **Core RLS:** T-RLS-1..9 (owner/workspace/non-member/admin; linked
  customer trash does not remove owner access)
- **Default-list helper:** T-LIST-1..3 (excludes trashed-customer Talep)
- **Join-table RLS matrix:** T-JN-a..f per each of 9 join tables
- **Overlap:** T-OVL-1..6 (RPC + DB backstop, symmetric)
- **Vocab/area/feature active:** T-VOC/AREA/FEAT
- **CHECKs:** T-CHK-1..3
- **Restore preserves status + clears trash fields:** T-RST-1..4
- **Leakage / count probes:** T-LEAK-1..3
- **RPC authorization:** T-RPC-1..7
- **app_events:** T-EVT-1..4 (CHECK includes only new 4A types; metadata
  PII-safe; changed_fields = column names only)
- **DML lockdown umbrella:** T-DML-1
- **Linter / health:** T-LINT-1..3

## Confirmations

- No seed INSERTs in 0040–0043. Seed lives in a separate PR per 0044 and
  is a **Gate 4A close blocker** before the create RPC is end-to-end
  functional.
- No public wrapper for `tg_set_updated_at`; uses existing
  `private.tg_set_updated_at()` (per Gate 4-0 final policy).
- All `gen_random_uuid()` references are qualified `extensions.gen_random_uuid()`.
- No `FORCE ROW LEVEL SECURITY`.
- All new `SECURITY DEFINER` functions set `search_path = ''` and revoke
  EXECUTE from `PUBLIC`, `anon`, `authenticated`.
- `app_events` CHECK is **NOT** modified in Gate 4A schema apply.
  Modification is explicitly deferred to the Gate 4A RPC implementation
  PR; emission of any `customer_request.*` event is blocked until that
  CHECK migration lands.
- `purge_after` horizon is **fixed to 30 days** for Gate 4A
  (`now() + interval '30 days'`); not workspace-configurable in 4A.
- `customer_requests_customer_fk` is **explicitly `ON DELETE RESTRICT`**
  (Postgres default; spelled out for reviewability).
- 0043 uses **explicit** `GRANT SELECT TO authenticated` and explicit
  `REVOKE … FROM anon` on all 10 tables; Supabase default grants are not
  relied upon.
- 0040 uses a **hardened** CHECK replacement: asserts single existing
  constraint, asserts Gate 4-0 categories present, asserts
  `customer_request_status` not already present, raises typed
  `gate4a.vocab_category_check_*` errors on drift, then DROP + ADD with
  the same constraint name.
- No FK to `auth.users`.
- No changes to existing Gate 3 RLS/RPC/server functions.
- No `customers`/`contacts` schema changes.

## Open questions (carried forward; trimmed)

1. **`_trash` SELECT policy for workspace admins on `customer_requests`** —
   **deferred** unless later approved. Current SQL set does NOT include one.
2. **Currency mismatch with workspace `currency`** — allow freely (current),
   warn, or reject?
3. **`weight` on `customer_request_areas_preferred`** — kept as
   `smallint default 0`. Confirm before apply.
4. **`vocab_set` event granularity** — currently one consolidated event
   with `field` in metadata. Confirm vs per-category events.
5. **Initial `customer_request_status` slugs** — confirm
   `open/paused/fulfilled/cancelled` or propose alternatives before seed PR.

**Resolved (no longer open):**
- ~~Workspace policy for `purge_after` duration~~ → **fixed at 30 days for
  Gate 4A.** Re-open later only if a workspace-configurable horizon is
  approved.
- ~~`app_events` CHECK timing in Gate 4A schema apply~~ → **deferred to
  Gate 4A RPC implementation PR** (see 0045).

## Readiness

Gate 4A review-only SQL docs are ready for Codex re-review. Apply remains
blocked on Codex sign-off. Known close-blockers tracked:

- Gate 4A seed PR (status slugs) must land before the create RPC is
  end-to-end functional.
- `app_events.event_type` CHECK migration must land (in the Gate 4A RPC
  PR) before any `customer_request.*` event can be emitted.

**Stop here. No implementation.**
