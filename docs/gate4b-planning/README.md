# Gate 4B — Properties / Portföyler

**Status:** Baseline applied and verified. RPC pack applied and verified.
DB/RPC foundation is green. No TypeScript server functions yet. No UI yet.
**Next step:** Gate 4B TypeScript server function planning/implementation per
`docs/gate4b-rpc-migrations/0079_gate4b_server_function_contracts.md`.

v4 applies Codex's "approve with changes" verdict on v3:

- vocabulary category wording corrected (only `property_status` is **new**; `property_type` / `room_count` / `building_age_bucket` already exist from Gate 4-0 and must be **asserted/preserved**, not re-added);
- first Gate 4B seed scope narrowed to `property_status` only;
- `property_type_term_id` confirmed nullable for MVP;
- create RPC explicitly takes `_workspace_id` and validates membership / owner-contact ownership inside the SECURITY DEFINER body;
- RPC apply posture consolidated into a single atomic artifact (mirroring Gate 4A RPC posture);
- explicit data-validation list (price ≥ 0, sqm rules, floor rules, floor_label trim/max-64, etc.);
- currency default `TRY` confirmed, other `public.currency_code` values still allowed;
- event metadata allow-list narrowed to non-PII fields only;
- full defensive security posture restated.

---

## 0. Inputs inherited (non-negotiable)

- Gate 1–3 tenancy: `workspace_id` on every row; service-role-only RPC mutation pattern.
- Solo-first MVP (Gate 4A precedent): UI defaults to `private`, no team/visibility UI in v1.
- Gate 4-0 vocabulary already applied: `vocabulary_terms`, `areas`, `feature_tag`. Existing
  Gate 4-0 categories in `vocabulary_terms_category_chk` include
  `property_type`, `room_count`, `purpose`, `building_age_bucket`,
  `floor_preference`. Gate 4A additionally appended `customer_request_status`.
- Gate 4A precedent: RPC names `server_gate4_*` / `_internal_gate4_*`, explicit `_actor_user_id`, no `auth.uid()` inside RPC, **`app_events` emitted by TS server functions only** (RPCs return DTOs), no client DML, no platform-admin escape hatch.
- Free-plan Supabase: leaked-password protection deferred; does not block Gate 4B.

## 1. Hard constraints (must not be relaxed)

- Solo-first MVP. No team / workspace sharing UI in v1.
- `visibility` enum stays in DB for future-proofing; UI always sends `private`.
- No public listing site. No Sahibinden-style public search portal. No public map.
- No property ↔ customer-request matching in Gate 4B.
- No AI features in Gate 4B.
- No photos / Storage writes in Gate 4B v1 (deferred to Gate 4B-photo subgate, §6).
- No property features/amenities table in Gate 4B v1 (deferred, §2).
- No client direct writes on `properties` or any future join table.
- All mutations through `service_role`-only `public.server_gate4b_*` wrappers.
- No UI polish sprint in this gate's first SQL pack.
- No SQL written until Codex re-approves v4.

## 2. Scope (MVP slice — v4 locked)

**In scope for Gate 4B v1:**

1. `properties` table — one row per property. **No separate `portfolios` table** in v1.
2. Property core columns:
   - `id uuid pk`
   - `workspace_id uuid not null`
   - `owner_user_id uuid not null` (system actor / creator user, derived from `_actor_user_id` inside the create RPC — never client-supplied)
   - `owner_contact_id uuid null references public.contacts(id)` — optional FK to support *Mülk Sahibi Bilgileri* without blocking quick create. No multi-owner support in v1. Validation rules in §5.
   - `title text not null`
   - `op_type` — Postgres enum (`sale` | `rent`), small/stable/exhaustive
   - `property_type_term_id uuid null references public.vocabulary_terms(id)` (category-validated `property_type`). **Nullable in v1** so DB does not block create while `property_type` lookup terms / seeds are still being finalized. UI may treat it as practically required once seeds land — DB stays permissive.
   - `currency_code` — `public.currency_code` enum; RPC/UI default `TRY` for Turkey-first MVP, but all valid enum values are accepted.
   - `price numeric` — ≥ 0 (inline UI guard + DB/RPC validation, see §7).
   - `area_id uuid null references public.areas(id)` — nullable; `areas` not yet seeded.
   - `address_text text null` — PII-tagged; private only; never echoed into `app_events` metadata.
   - `room_count_term_id uuid null references public.vocabulary_terms(id)` (`category = 'room_count'`)
   - `building_age_term_id uuid null references public.vocabulary_terms(id)` (`category = 'building_age_bucket'`)
   - `gross_sqm numeric null` — ≥ 0
   - `net_sqm numeric null` — ≥ 0; if both present, `net_sqm <= gross_sqm`
   - `floor integer null` (signed; basements negative; supports numeric matching later)
   - `floor_label text null` (Turkish-aware: *giriş kat*, *bahçe katı*, *yüksek giriş*, etc.); trim whitespace; max 64 chars.
   - `total_floors integer null` — ≥ 0; if both `floor` and `total_floors` present and meaningful, `floor <= total_floors` (basement floors handled by signed `floor` < 0 escape).
   - `status_term_id uuid not null references public.vocabulary_terms(id)` (`category = 'property_status'`)
   - `visibility public.visibility not null default 'private'` (UI always `private` in v1)
   - `created_by uuid`, `updated_by uuid`
   - `deleted_at timestamptz null`, `deleted_by uuid null`, `purge_after timestamptz null`
   - `created_at`, `updated_at`
3. **No join tables in Gate 4B v1.**
   - `property_type`, `room_count`, `building_age_bucket` are direct FK columns with category-validation triggers (§3). Generic `property_vocab_<category>` joins are NOT created.
   - No property↔`feature_tag` join / amenities table (deferred — §2 deferred list).
4. Soft delete / trash / restore (Gate 3 pattern, `purge_after = now() + 30d`).
5. RPCs (service-role-only, return DTOs only — **no event emission inside SQL**):
   - `server_gate4b_property_create` — see §5 for explicit signature.
   - `server_gate4b_property_update`
   - `server_gate4b_property_set_status`
   - `server_gate4b_property_set_visibility` (future-proofing; UI does not surface)
   - `server_gate4b_property_trash` / `_restore`
   - `server_gate4b_property_default_list` (read RPC; MUST NOT leak private rows nor hidden-row counts — see §10).
   - **No `_set_features`** in v1 (features deferred).
6. RLS: read-only for `authenticated`; no client INSERT/UPDATE/DELETE. Read predicate is the AND of:
   - `deleted_at IS NULL`
   - `public.current_user_is_workspace_member(workspace_id)`
   - (`owner_user_id = auth.uid()` OR `visibility = 'workspace'`)

   `private._internal_*` helpers are SECURITY DEFINER, used by RPC bodies, never named as RLS predicates.
7. `app_events` — canonical past-tense names (v3/v4 locked):
   - `property.created`
   - `property.updated`
   - `property.status_changed`
   - `property.trashed`
   - `property.restored`
   - `property.visibility_changed` (future-proof; emitted only when `set_visibility` is called, even though UI never calls it in v1)
   - **Emission boundary:** SQL RPCs MUST NOT emit `app_events`. TS server functions call `recordEventBestEffort(...)` with metadata filtered against the per-event allow-list (Gate 3 / Gate 4A pattern).
   - `app_events.event_type` CHECK extension is a **separate later migration** in the implementation pack.
   - **Metadata posture (v4 locked):** conservative, PII-free. Allowed values per event listed in §9.

**Out of scope for Gate 4B v1 (deferred, v4 locked):**

- Photos / `property-photos` bucket writes → **Gate 4B-photo subgate**.
- Property features / amenities → deferred; no `property_feature_tag` join (to the singular `feature_tag` table) in first SQL pack unless explicitly re-scoped with seed + UI handling approval.
- Seeds for `property_type` / `room_count` / `building_age_bucket` term sets → separate reviewed seed pack after exact Turkish slugs/labels are approved (§4).
- Sharing / `resource_shares` / share-by-email (Gate 4D).
- Property ↔ Customer-Request matcher / scoring.
- Customer Memory / Property Memory (Gate 4C).
- AI summary / AI any.
- Advanced criteria UI on either side.
- Maps / PostGIS / mahalle-level areas.
- Multi-owner / multi-malik, FX, transfer-of-ownership.
- Platform-admin write escape hatch.
- Property detail page polish; advanced filters; UI polish sprint.

## 3. Vocab modeling decision (v3/v4 locked)

`property_type`, `room_count`, `building_age_bucket` are modeled as **direct
nullable FK columns** on `properties`, each with category-validation
(CHECK trigger or `_internal_*` validator on insert/update, matching Gate 4A
vocab FK pattern). Rationale:

- Single-valued in product semantics; no multi-select.
- Avoids needless join tables and N+1 reads for the list view.
- Keeps the first SQL pack small and reviewable.

`floor_preference` is **NOT** added to `properties`. It belongs to
`customer_requests` only.

## 4. Vocabulary pre-migration (v4 corrected)

`property_type`, `room_count`, and `building_age_bucket` **already exist**
in `public.vocabulary_terms_category_chk` from Gate 4-0 and MUST be
**asserted/preserved**, not re-added. The Gate 4B pre-migration adds **only**
`property_status` as a new category.

Hardened pattern (same shape as Gate 4A `0040`):

- Assert exactly one CHECK constraint named `vocabulary_terms_category_chk` exists.
- Assert ALL currently-present categories are still present (Gate 4-0:
  `property_type`, `room_count`, `purpose`, `building_age_bucket`,
  `floor_preference`; Gate 4A: `customer_request_status`). Do NOT assert
  these are absent — they must continue to exist.
- Assert `property_status` is NOT already present (drift guard for re-run).
- Raise typed errors: `gate4b.vocab_category_check_missing` /
  `gate4b.vocab_category_check_ambiguous` /
  `gate4b.vocab_category_check_drift`.
- DROP + ADD constraint with the same name, preserving every existing
  category and appending `property_status`.

**Gate 4B categories added by this pre-migration (v4 locked):**
- `property_status` — new.

**Gate 4B categories asserted/preserved (already exist from Gate 4-0):**
- `property_type`, `room_count`, `building_age_bucket`.

**`property_status` seed values (v4 locked, slug → Turkish label):**
- `active` → Aktif
- `passive` → Pasif
- `sold` → Satıldı
- `rented` → Kiralandı
- `archived` → Arşiv

**Seed scope for `0071` (v4 locked):** `property_status` ONLY. Term sets for
`property_type` / `room_count` / `building_age_bucket` will be a **separate
reviewed seed pack** after exact Turkish slugs/labels are approved.

## 5. Authorization model & create-RPC signature (v4 explicit)

General rules (same as Gate 4A):

- All writes via `SECURITY DEFINER` RPCs, `SET search_path = ''`.
- `_actor_user_id` always bound from `requireSupabaseAuth` `context.userId` in
  the TS server function; never client-supplied; no actor key in any Zod schema.
- No `auth.uid()` inside RPC bodies.
- Mutation RPC contract: `SELECT ... FOR UPDATE` → workspace-member check →
  `owner_user_id = _actor_user_id` check → `deleted_at IS NULL` check →
  mutate → **return DTO** (no event INSERT inside RPC).
- No platform-admin escape hatch.
- `visibility = 'workspace'` grants read-only only (no UI in v1).

**Create RPC — explicit `_workspace_id` (v4 correction):**

Unlike Gate 4A customer requests (which can derive `workspace_id` from the
required parent customer/contact row), a property is not necessarily linked
to a required contact, so `workspace_id` cannot always be derived from
another row. `server_gate4b_property_create` must therefore take
`_workspace_id uuid` as an explicit argument and itself enforce:

1. `_actor_user_id` is a current member of `_workspace_id`
   (`public.current_user_is_workspace_member(_workspace_id)` or the
   equivalent `_internal_*` helper inside the SECURITY DEFINER body).
2. `owner_user_id` is derived from `_actor_user_id` (never client-supplied).
3. If `_owner_contact_id` is non-null:
   - the contact exists,
   - its `workspace_id = _workspace_id`,
   - `deleted_at IS NULL` (not trashed).
4. `workspace_id` is never trusted from the browser/client directly — it
   reaches the RPC only through the authenticated TS server function context
   (`requireSupabaseAuth`) and the `service_role` wrapper path.

RLS alone does NOT protect SECURITY DEFINER / service_role logic — every
cross-table ownership check above MUST be performed explicitly inside the
RPC body.

## 6. Migration order (proposed, not applied — v4)

```
0070_gate4b_vocab_category_premigration.sql   (extend vocabulary_terms_category_chk: add property_status; assert/preserve all existing categories)
0071_gate4b_vocab_seed.sql                    (vocabulary_terms inserts — property_status ONLY; other categories in a later reviewed seed pack)
0072_gate4b_app_events_check.sql              (extend app_events CHECK with canonical past-tense Gate 4B names)
0073_gate4b_properties.sql                    (table + indexes + triggers + vocab-category CHECK triggers + data CHECKs from §7)
0074_gate4b_rls_grants.sql                    (read-only RLS via public.current_user_is_workspace_member; no DML grants; defensive revokes per §10)

[CONSOLIDATED ATOMIC RPC PACK — single artifact, single outer transaction]
0075_gate4b_rpc_pack.sql
  - helpers (private._internal_gate4b_*)
  - core RPCs (create / update / set_status / set_visibility / trash / restore / default_list) — DTOs only
  - service_role-only public wrappers
  - grants + invariant assertions

0076_gate4b_revoke_client_table_write_privileges.sql

[Later, separate subgates]
Gate 4B-photo:    storage bucket policies + commitUpload integration for property photos.
Gate 4B-features: property_feature_tag join (against the singular `feature_tag` table) + seed + UI (only if separately approved).
Gate 4B-vocab-seed-2: property_type / room_count / building_age_bucket term seeds (separate review).
```

**RPC apply posture (v4 correction):** baseline schema migrations
(`0070`–`0074`, `0076`) apply file-by-file, but the **RPC surface
(`0075`) is consolidated into a single artifact with one outer
transaction**, matching the Gate 4A RPC apply posture. Any stale wording
implying Gate 4B RPC should be applied file-by-file is removed.

## 7. Planned DB / RPC data validation (v4 explicit)

The following are enforced via CHECK constraints on `properties` and/or
explicit assertions inside `_internal_gate4b_*` helpers (raising typed
errors mapped to UI by `gate4b-ui-errors.ts`):

- `price IS NULL OR price >= 0`
- `gross_sqm IS NULL OR gross_sqm >= 0`
- `net_sqm IS NULL OR net_sqm >= 0`
- If `net_sqm IS NOT NULL AND gross_sqm IS NOT NULL` then `net_sqm <= gross_sqm`
- `total_floors IS NULL OR total_floors >= 0`
- If `floor IS NOT NULL AND total_floors IS NOT NULL AND floor >= 0` then `floor <= total_floors`
  (basement levels keep `floor < 0` as an escape and skip the upper-bound check)
- `floor_label` is trimmed before storage; `length(floor_label) <= 64`
- `currency_code` ∈ `public.currency_code` enum (DB enum already enforces this); RPC default `TRY`.
- Category-validation triggers ensure `property_type_term_id`,
  `room_count_term_id`, `building_age_term_id`, `status_term_id` all
  reference `vocabulary_terms` rows of the correct `category`.

UI mirrors these as inline guards before the serverFn call (Gate 4A
precedent: ZodError surfaces inline, never blank-screen).

## 8. Server functions / UI (planned, not built)

- `src/lib/properties.functions.ts` + `src/lib/properties.server.ts` + `src/lib/properties.schemas.ts`.
- `src/lib/gate4b-errors.server.ts` + `src/lib/gate4b-ui-errors.ts` (mirror Gate 4A).
- Each server function: call RPC → receive DTO → build allow-listed metadata → `recordEventBestEffort('property.<verb>', metadata)`.
- i18n keys under `src/lib/i18n/crm.ts` → new `prop.*` namespace (Turkish).
- Routes (planned): `/_authenticated/properties/index`, create dialog, list. Visibility UI hidden (solo-first); `visibility` always sent as `private`.
- Inline validation guards mirror §7 (`price ≥ 0`, `gross_sqm ≥ net_sqm` when both present, `floor ≤ total_floors` when both present and non-negative, `floor_label` trim + 64 cap); ZodError surfaced inline.
- `floor_label` is free-form Turkish text; no enum.
- Currency default `TRY` in UI; selector still allows other valid `public.currency_code` values.

## 9. Event metadata allow-list (v4 PII-safe)

Conservative by default. Allowed keys per event:

- `property.created` — `[]` (no metadata; subject_id carries the row).
- `property.updated` — `{ changed_fields: string[] }` (field **names only**, never values).
- `property.status_changed` — `{ from_slug: string, to_slug: string }`.
- `property.visibility_changed` — `{ from: visibility, to: visibility }`.
- `property.trashed` — `{ reason: trash_reason_enum }`.
- `property.restored` — `[]`.

**Explicitly forbidden in metadata** (must never reach `app_events`):

- `price`, `currency_code` paired with price, raw monetary values.
- `address_text`, `area_id`, area names, geographic identifiers.
- `owner_contact_id`, owner contact names / phones / emails.
- `title` or any free-form user text.
- Raw row payloads, JSON diffs, before/after value pairs.
- Anything not in the per-event allow-list above.

The TS sanitizer drops unknown keys and sentinels before
`recordEventBestEffort`, and the `METADATA_ALLOWLIST` in
`src/lib/app-events.server.ts` provides a second-layer filter at insert time.

## 10. Security posture (v4 — full defensive restatement)

Must be preserved verbatim in the implementation pack:

- **Defensive revokes on `public.properties`** (and any future Gate 4B join
  tables): `REVOKE INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER,
  MAINTAIN ON public.properties FROM anon, authenticated, PUBLIC;`
- **`service_role`-only public wrappers** — only `service_role` may EXECUTE
  `public.server_gate4b_*`. `anon` and `authenticated` are revoked.
- **Private cores ungranted** — `private._internal_gate4b_*` have no
  EXECUTE grant to any client role.
- **`SECURITY DEFINER` + `SET search_path = ''`** on every RPC.
- **Explicit `_actor_user_id`** parameter; never `auth.uid()` inside RPC.
- **No `auth.uid()` inside RPC bodies.**
- **No platform-admin CRM mutation escape hatch** (read-only platform admin
  is fine; mutation paths must go through the same workspace-member checks).
- **`default_list` must not leak private rows or hidden-row counts** —
  predicate matches the RLS read predicate (workspace-member AND
  (`owner_user_id = _actor_user_id` OR `visibility = 'workspace'`)), and
  `count(*)` / pagination MUST be computed AFTER that filter so a non-owner
  cannot infer hidden row totals.

## 11. Remaining open questions (must be answered before SQL gate)

The v4 plan locks the major product / authorization / posture decisions.
These are the only items still open before SQL can be written:

1. **Per-event metadata allow-list final write-up** in
   `docs/gate4-security/event-metadata-allowlist.md` — §9 is the source of
   truth; the security doc still needs the corresponding entries committed.
2. **Vocab seed-2 pack** (`property_type` / `room_count` /
   `building_age_bucket`) — exact Turkish slug+label lists still need
   product approval. Not blocking for Gate 4B v1 because all three columns
   are nullable.
3. **`area_id` seeding timeline** — `areas` table exists but is not yet
   seeded. v1 keeps the column nullable; no decision required to start SQL.
4. **`trash_reason_enum` reuse vs new enum** — confirm whether Gate 4B
   reuses the existing trash-reason enum from Gate 3/4A or needs a
   property-specific superset. Default proposal: reuse.

The following v3 questions are now CLOSED by v4:

- ~~Seed scope of `0071`~~ → `property_status` only; other categories deferred (§4).
- ~~`property_type_term_id` required vs nullable at create~~ → nullable, MVP-permissive (§2).
- ~~RPC atomic-consolidation~~ → consolidated single artifact, single outer transaction (§6).
- ~~`currency_code` default~~ → `TRY`, other enum values still allowed (§2, §8).
- ~~`floor_label` max length~~ → 64 chars, trimmed (§7).
- ~~create RPC workspace source~~ → explicit `_workspace_id` with membership + contact-workspace validation inside RPC (§5).
- ~~`owner_contact_id` validation~~ → optional; if provided, same-workspace + not-trashed enforced inside SECURITY DEFINER body (§5).
- ~~event metadata allow-list shape~~ → §9, conservative + PII-free.

## 12. What MUST NOT happen as a result of this document

- No SQL written.
- No migration files copied to `supabase/migrations/`.
- No RPC implemented.
- No server function file created.
- No route or component created.
- No `app_events` CHECK altered.
- No `vocabulary_terms_category_chk` altered.
- No grants/RLS edits.
- No Gate 4A backend or UI altered.
- No Gate 4C / 4D / Gate 4B-photo / Gate 4B-features / Gate 4B-vocab-seed-2 work begun.

## 13. Readiness

**Gate 4B v4 is ready for SQL planning review.** All Codex v3 "approve with
changes" items are addressed in §4, §5, §6, §7, §8, §9, §10. The four
remaining open questions in §11 are documentation / scope items that do
not block writing the SQL plan pack.

Stop here. Await explicit go to produce `docs/gate4b-migrations/` —
still review-only.
