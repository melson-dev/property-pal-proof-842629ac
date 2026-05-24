# Gate 4B — Properties / Portföyler (REVIEW ONLY, v3)

**Status:** REVIEW ONLY. No SQL. No migrations. No RPCs. No server functions. No UI. No `app_events` CHECK changes. No grants. No seed.
**Do NOT start implementation** until Codex sign-off on this v3 plan.

v3 locks the product/architecture decisions from the v2 open questions:
final `property_status` slug set, initial Gate 4B vocab categories,
direct-FK vocab modeling, `owner_contact_id` as optional FK,
Turkish-aware floor model (`floor` + `floor_label` + `total_floors`),
nullable `area_id` / `address_text` (areas not seeded), canonical event
names, deferral of photos and features/amenities, and the hard
solo-first constraints.

---

## 0. Inputs inherited (non-negotiable)

- Gate 1–3 tenancy: `workspace_id` on every row; service-role-only RPC mutation pattern.
- Solo-first MVP (Gate 4A precedent): UI defaults to `private`, no team/visibility UI in v1.
- Gate 4-0 vocabulary already applied: `vocabulary_terms`, `areas`, `feature_tags`.
- Gate 4A precedent: RPC names `server_gate4_*` / `_internal_gate4_*`, explicit `_actor_user_id`, no `auth.uid()` inside RPC, **`app_events` emitted by TS server functions only** (RPCs return DTOs), no client DML, no platform-admin escape hatch.
- Free-plan Supabase: leaked-password protection deferred; does not block Gate 4B.

## 1. Hard constraints (must not be relaxed)

- Solo-first MVP. No team / workspace sharing UI in v1.
- `visibility` enum stays in DB for future-proofing; UI always sends `private`.
- No public listing site. No Sahibinden-style public search portal. No public map.
- No property ↔ customer-request matching in Gate 4B.
- No AI features in Gate 4B.
- No photos / Storage writes in Gate 4B v1 (deferred to Gate 4B-photo subgate, §5).
- No property features/amenities table in Gate 4B v1 (deferred, §2).
- No client direct writes on `properties` or any future join table.
- All mutations through `service_role`-only `public.server_gate4b_*` wrappers.
- No UI polish sprint in this gate's first SQL pack.
- No SQL written until Codex re-approves v3.

## 2. Scope (MVP slice — v3 locked)

**In scope for Gate 4B v1:**

1. `properties` table — one row per property. **No separate `portfolios` table** in v1.
2. Property core columns (final v3 list):
   - `id uuid pk`
   - `workspace_id uuid not null`
   - `owner_user_id uuid not null` (system actor / creator user, Gate 1 pattern)
   - `owner_contact_id uuid null references public.contacts(id)` — optional FK to support *Mülk Sahibi Bilgileri* without blocking quick create. No multi-owner support in v1.
   - `title text not null`
   - `op_type` — Postgres enum (`sale` | `rent`), small/stable/exhaustive
   - `property_type_term_id uuid null references public.vocabulary_terms(id)` (category-validated `property_type`). Nullable in v1 (seed-dependent — see §6).
   - `currency_code` (Gate 4 same-currency rule, no FX)
   - `price numeric` (≥ 0 inline guard)
   - `area_id uuid null references public.areas(id)` — nullable; `areas` not yet seeded.
   - `address_text text null` — PII-tagged; private only.
   - `room_count_term_id uuid null references public.vocabulary_terms(id)` (`category = 'room_count'`)
   - `building_age_term_id uuid null references public.vocabulary_terms(id)` (`category = 'building_age_bucket'`)
   - `gross_sqm numeric null`
   - `net_sqm numeric null`
   - `floor integer null` (signed; basements negative; supports numeric matching later)
   - `floor_label text null` (Turkish-aware: *giriş kat*, *bahçe katı*, *yüksek giriş*, etc.)
   - `total_floors integer null`
   - `status_term_id uuid not null references public.vocabulary_terms(id)` (`category = 'property_status'`)
   - `visibility public.visibility not null default 'private'` (UI always `private` in v1)
   - `created_by uuid`, `updated_by uuid`
   - `deleted_at timestamptz null`, `deleted_by uuid null`, `purge_after timestamptz null`
   - `created_at`, `updated_at`
3. **No join tables in Gate 4B v1.**
   - `property_type`, `room_count`, `building_age_bucket` are direct FK columns (decision §3 below). Generic `property_vocab_<category>` joins are NOT created.
   - No `property_features` / amenities table (deferred — §2 deferred list).
4. Soft delete / trash / restore (Gate 3 pattern, `purge_after = now() + 30d`).
5. RPCs (service-role-only, return DTOs only — **no event emission inside SQL**):
   - `server_gate4b_property_create`
   - `server_gate4b_property_update`
   - `server_gate4b_property_set_status`
   - `server_gate4b_property_set_visibility` (future-proofing; UI does not surface)
   - `server_gate4b_property_trash` / `_restore`
   - `server_gate4b_property_default_list` (read RPC)
   - **No `_set_features`** in v1 (features deferred).
6. RLS: read-only for `authenticated`; no client INSERT/UPDATE/DELETE. Read predicate is the AND of:
   - `deleted_at IS NULL`
   - `public.current_user_is_workspace_member(workspace_id)`
   - (`owner_user_id = auth.uid()` OR `visibility = 'workspace'`)

   `private._internal_*` helpers are SECURITY DEFINER, used by RPC bodies, never named as RLS predicates.
7. `app_events` — canonical past-tense names (v3 locked):
   - `property.created`
   - `property.updated`
   - `property.status_changed`
   - `property.trashed`
   - `property.restored`
   - `property.visibility_changed` (future-proof; emitted only when `set_visibility` is called, even though UI never calls it in v1)
   - **Emission boundary:** SQL RPCs MUST NOT emit `app_events`. TS server functions call `recordEventBestEffort(...)` with metadata filtered against the per-event allow-list (Gate 3 / Gate 4A pattern).
   - `app_events.event_type` CHECK extension is a **separate later migration** in the implementation pack.

**Out of scope for Gate 4B v1 (deferred, v3 locked):**

- Photos / `property-photos` bucket writes → **Gate 4B-photo subgate**.
- Property features / amenities → deferred; no `property_feature_tags` join in first SQL pack unless explicitly re-scoped with seed + UI handling approval.
- Sharing / `resource_shares` / share-by-email (Gate 4D).
- Property ↔ Customer-Request matcher / scoring.
- Customer Memory / Property Memory (Gate 4C).
- AI summary / AI any.
- Advanced criteria UI on either side.
- Maps / PostGIS / mahalle-level areas.
- Multi-owner / multi-malik, FX, transfer-of-ownership.
- Platform-admin write escape hatch.
- Property detail page polish; advanced filters; UI polish sprint.

## 3. Vocab modeling decision (v3 locked)

`property_type`, `room_count`, `building_age_bucket` are modeled as **direct
nullable FK columns** on `properties`, each with category-validation
(CHECK trigger or `_internal_*` validator on insert/update, matching Gate 4A
vocab FK pattern). Rationale:

- Single-valued in product semantics; no multi-select.
- Avoids needless join tables and N+1 reads for the list view.
- Keeps the first SQL pack small and reviewable.

`floor_preference` is **NOT** added to `properties`. It belongs to
`customer_requests` only.

## 4. Vocabulary pre-migration

Before any Gate 4B vocab seed, `public.vocabulary_terms_category_chk` must
be extended using the same hardened pattern as Gate 4A
`0040_gate4a_vocab_category_premigration.sql`:

- Assert exactly one CHECK constraint named `vocabulary_terms_category_chk` exists.
- Assert ALL currently-present categories are preserved (Gate 4-0 + Gate 4A `customer_request_status`).
- Assert new Gate 4B categories are NOT already present (drift guard).
- Raise typed errors (`gate4b.vocab_category_check_missing` / `_ambiguous` / `_drift`).
- DROP + ADD constraint with the same name, appending the Gate 4B categories.

**Gate 4B categories to add (v3 locked):**
- `property_status`
- `property_type`
- `room_count`
- `building_age_bucket`

**`property_status` seed values (v3 locked, slug → Turkish label):**
- `active` → Aktif
- `passive` → Pasif
- `sold` → Satıldı
- `rented` → Kiralandı
- `archived` → Arşiv

Whether `property_type` / `room_count` / `building_age_bucket` term sets are
seeded in the same pack or in a follow-up seed migration is the only
remaining seed question — see §8.

## 5. Authorization model

Same as Gate 4A:

- All writes via `SECURITY DEFINER` RPCs, `SET search_path = ''`.
- `_actor_user_id` always bound from `requireSupabaseAuth` `context.userId`; never client-supplied; no actor key in any Zod schema.
- Mutation RPC contract: `SELECT ... FOR UPDATE` → workspace-member check → `owner_user_id = _actor_user_id` check → `deleted_at IS NULL` check → mutate → **return DTO** (no event INSERT inside RPC).
- No platform-admin escape hatch.
- `visibility = 'workspace'` grants read-only only (no UI in v1).
- Baseline schema migrations apply file-by-file; the RPC pack MAY be consolidated into a single atomic transaction (final call in §8).

## 6. Migration order (proposed, not applied — v3)

```
0070_gate4b_vocab_category_premigration.sql   (extend vocabulary_terms_category_chk with the 4 Gate 4B categories)
0071_gate4b_vocab_seed.sql                    (vocabulary_terms inserts; at minimum property_status; property_type/room_count/building_age per §8)
0072_gate4b_app_events_check.sql              (extend app_events CHECK with canonical past-tense Gate 4B names)
0073_gate4b_properties.sql                    (table + indexes + triggers + vocab-category CHECK triggers)
0074_gate4b_rls_grants.sql                    (read-only RLS via public.current_user_is_workspace_member; no DML grants)
0075_gate4b_rpc_helpers.sql
0076_gate4b_rpc_core.sql                      (create/update/status/visibility/trash/restore — DTOs only)
0077_gate4b_rpc_public_wrappers.sql
0078_gate4b_rpc_grants_and_invariants.sql
0079_gate4b_revoke_client_table_write_privileges.sql

[Later, separate subgates]
Gate 4B-photo:    storage bucket policies + commitUpload integration for property photos.
Gate 4B-features: property_feature_tags join + seed + UI (only if separately approved).
```

There is **no** `0078_gate4b_rpc_set_prefs.sql` in v3 (features deferred).

## 7. Server functions / UI (planned, not built)

- `src/lib/properties.functions.ts` + `src/lib/properties.server.ts` + `src/lib/properties.schemas.ts`.
- `src/lib/gate4b-errors.server.ts` + `src/lib/gate4b-ui-errors.ts` (mirror Gate 4A).
- Each server function: call RPC → receive DTO → build allow-listed metadata → `recordEventBestEffort('property.<verb>', metadata)`.
- i18n keys under `src/lib/i18n/crm.ts` → new `prop.*` namespace (Turkish).
- Routes (planned): `/_authenticated/properties/index`, create dialog, list. Visibility UI hidden (solo-first); `visibility` always sent as `private`.
- Inline validation guards (Gate 4A precedent): `price ≥ 0`, `gross_sqm ≥ net_sqm` when both present, `floor ≤ total_floors` when both present, all min/max sanity checks before serverFn call; ZodError surfaced inline, never blank-screen.
- `floor_label` is free-form Turkish text; no enum, no length wall beyond a generous max (proposed 64 chars).

## 8. Remaining open questions (must be answered before SQL gate)

The v3 plan locks the major product decisions. These are the only items
still open before SQL can be written:

1. **Seed scope of `0071`:** seed only `property_status` (5 slugs above), or also initial `property_type` / `room_count` / `building_age_bucket` term sets in the same migration? If the latter, Codex must approve the slug+label lists.
2. **`property_type_term_id` required vs nullable at create:** v3 lists it nullable to unblock quick create before vocab is fully seeded. Confirm acceptable, or require it once seed lands.
3. **RPC atomic-consolidation:** apply `0075`–`0078` as four files (Gate 4A style) or consolidate into a single atomic transaction? Default proposal: file-by-file, mirroring Gate 4A.
4. **Per-event metadata allow-list:** finalize entries in `docs/gate4-security/event-metadata-allowlist.md` for each Gate 4B event name (`property.created`, `property.updated` → `changed_fields` only, `property.status_changed` → `from_slug`/`to_slug`, `property.visibility_changed` → `from`/`to`, `property.trashed` → `reason`, `property.restored` → []).
5. **`currency_code` default:** `TRY` proposed — confirm.
6. **`floor_label` max length:** 64 chars proposed — confirm.

The following v2 questions are now CLOSED by v3:
- ~~final `property_status` slug set~~ → locked (§4).
- ~~Gate 4B vocab categories~~ → locked (`property_status`, `property_type`, `room_count`, `building_age_bucket`).
- ~~`owner_contact_id` required/optional/deferred~~ → optional FK in v1 (§2).
- ~~direct FK vs join-table~~ → direct FK (§3).
- ~~floor model~~ → `floor` + `floor_label` + `total_floors` (§2).
- ~~address/privacy~~ → `address_text` nullable, private only, no public surface (§2, §1).
- ~~photos~~ → deferred to Gate 4B-photo subgate (§2, §6).
- ~~features/amenities~~ → deferred; not in first SQL pack (§2).
- ~~solo-first UI parity~~ → confirmed; visibility hidden, always `private` (§1, §7).
- ~~canonical event names~~ → locked (§2.7).

## 9. What MUST NOT happen as a result of this document

- No SQL written.
- No migration files copied to `supabase/migrations/`.
- No RPC implemented.
- No server function file created.
- No route or component created.
- No `app_events` CHECK altered.
- No `vocabulary_terms_category_chk` altered.
- No grants/RLS edits.
- No Gate 4A backend or UI altered.
- No Gate 4C / 4D / Gate 4B-photo / Gate 4B-features work begun.

## 10. Readiness

v3 is ready to send back to Codex for review. Stop here. Await explicit go to:

- (a) resolve the six §8 open questions, then
- (b) produce the SQL plan pack (`docs/gate4b-migrations/`) — still review-only.
