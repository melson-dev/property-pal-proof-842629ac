# Gate 4B — Properties / Portföyler (REVIEW ONLY, v2)

**Status:** REVIEW ONLY. No SQL. No migrations. No RPCs. No server functions. No UI. No `app_events` CHECK changes. No grants. No seed.
**Do NOT start implementation** until Codex sign-off on this plan.

v2 incorporates Codex review corrections (vocab modeling, pre-migration for
`vocabulary_terms_category_chk`, RLS helper wording, event emission boundary,
event naming, property fact modeling, owner relationship, photos defer, open
questions, hard constraints).

---

## 0. Inputs inherited (non-negotiable)

- Gate 1–3 tenancy: `workspace_id` on every row; service-role-only RPC mutation pattern.
- Solo-first MVP (Gate 4A precedent): UI defaults to `private`, no team/visibility UI in v1.
- Gate 4-0 vocabulary already applied: `vocabulary_terms`, `areas`, `feature_tags`.
- Gate 4A precedent: RPC names `server_gate4_*` / `_internal_gate4_*`, explicit `_actor_user_id`, no `auth.uid()` inside RPC, **app_events emitted by TS server functions only** (RPCs return DTOs), no client DML, no platform-admin escape hatch.
- Free-plan Supabase: leaked-password protection deferred; does not block Gate 4B.

## 1. Hard constraints (must not be relaxed)

- Solo-first: no team/sharing UI in v1.
- No public listing site / no anonymous read.
- No client direct writes on `properties` or any join table.
- All mutations through `service_role`-only `public.server_gate4b_*` wrappers.
- No UI implementation in this gate's first SQL pack.
- No SQL written until §6 open questions are answered and Codex re-approves.
- No photos / Storage writes in Gate 4B v1 (deferred to Gate 4B-photo subgate, §5).

## 2. Scope (MVP slice)

**In scope for Gate 4B v1:**

1. `properties` table — one row per property. **No separate `portfolios` table** in v1.
2. Property core fields:
   - identity/tenancy: `id`, `workspace_id`, `owner_user_id`, `created_*`, `updated_*`, `deleted_*`, `purge_after`
   - operation: `op_type` (`sale` | `rent`) — Postgres enum (small, stable, exhaustive)
   - kind: `property_type_term_id uuid REFERENCES public.vocabulary_terms(id)` with CHECK that the referenced term's `category = 'property_type'` (enforced via trigger or `_internal_*` validator, same pattern as Gate 4A vocab FKs). **Not a Postgres enum.**
   - rooms: `room_count_term_id uuid REFERENCES public.vocabulary_terms(id)` (`category = 'room_count'`)
   - age: `building_age_term_id uuid REFERENCES public.vocabulary_terms(id)` (`category = 'building_age_bucket'`)
   - floor: `floor int` (signed; basement = negative) and `total_floors int` (nullable). **No `floor_preference` on properties** — that field belongs to `customer_requests` only.
   - location: single `area_id uuid REFERENCES public.areas(id)` at deepest known level
   - listing essentials: `title text`, `address_text text` (PII-tagged), `gross_sqm numeric`, `net_sqm numeric`
   - price: `price numeric`, `currency_code` (Gate 4 same-currency rule, no FX)
   - status: `property_status_term_id uuid REFERENCES public.vocabulary_terms(id)` (`category = 'property_status'`)
   - visibility: `visibility public.visibility` enum (DB present, UI always `private` in v1)
   - **owner relationship**: `owner_contact_id uuid NULL REFERENCES public.contacts(id)` — see §6 open decision. Modeled as nullable FK in this plan; product docs include *Mülk Sahibi Bilgileri* in Portföy Detay, so deferring entirely is rejected. Final required/optional/deferred call in §6.
3. Join tables (multi-only):
   - `property_features` → `feature_tags` (multi).
   - **No `property_vocab_<category>` join tables** for `property_type` / `room_count` / `building_age` — those are direct FK columns (Codex correction 6). Generic vocab joins are reserved for genuinely multi-valued attributes; none required in v1.
4. Soft delete / trash / restore (Gate 3 pattern, `purge_after = now() + 30d`).
5. RPCs (service-role-only, return DTOs only — **no event emission inside SQL**):
   - `server_gate4b_property_create`
   - `server_gate4b_property_update`
   - `server_gate4b_property_set_status`
   - `server_gate4b_property_set_visibility` (future-proofing; UI does not surface)
   - `server_gate4b_property_trash` / `_restore`
   - `server_gate4b_property_set_features`
   - `server_gate4b_property_default_list` (read RPC)
6. RLS: read-only for `authenticated`; no client INSERT/UPDATE/DELETE. Read predicate is the AND of:
   - `deleted_at IS NULL`
   - `public.current_user_is_workspace_member(workspace_id)`
   - (`owner_user_id = auth.uid()` OR `visibility = 'workspace'`)

   **Wording rule (Codex correction 3):** RLS policies reference the public helpers `public.current_user_is_workspace_member(...)` and `auth.uid()`. `private._internal_*` helpers are NOT named as direct RLS predicates; they are internal SECURITY DEFINER helpers used by RPC bodies.
7. `app_events` (Codex corrections 4 & 5):
   - **Canonical past-tense names** (aligned with Gate 4A): `property.created`, `property.updated`, `property.status_changed`, `property.visibility_changed`, `property.trashed`, `property.restored`, `property.features_set`.
   - **Emission boundary**: SQL RPCs MUST NOT emit `app_events`. TypeScript server functions call `recordEventBestEffort(...)` after the RPC returns a DTO, sanitizing metadata against the per-event allow-list. Same pattern as Gate 3 / Gate 4A.
   - The `app_events.event_type` CHECK extension is a **separate later migration** in the implementation pack, not part of this review-only plan.

**Out of scope for Gate 4B v1 (deferred):**

- Photos / `property-photos` bucket writes → **Gate 4B-photo subgate** (Codex correction 8). Final-bucket promotion flow still pending Gate 2 extension.
- Sharing / `resource_shares` / share-by-email (Gate 4D).
- Property ↔ Customer-Request matcher / scoring.
- Customer Memory / Property Memory (Gate 4C).
- AI summary / AI any.
- Advanced criteria UI on either side.
- Maps / PostGIS / mahalle-level areas.
- Multi-malik, FX, transfer-of-ownership.
- Platform-admin write escape hatch.
- Property detail page polish; advanced filters.

## 3. Vocabulary pre-migration (Codex correction 2)

**Before** any `property_status` (or other Gate 4B category) seed can land,
`public.vocabulary_terms_category_chk` must be extended, using the same hardened
pattern as Gate 4A `0040_gate4a_vocab_category_premigration.sql`.

Planned file (review only, name fixed): `gate4b_vocab_category_premigration.sql`.

Requirements for that pre-migration:
- Assert exactly one CHECK constraint named `vocabulary_terms_category_chk` exists on `public.vocabulary_terms`.
- Assert ALL currently-present categories are preserved (Gate 4-0 set + Gate 4A `customer_request_status`).
- Assert new Gate 4B categories are NOT already present (drift guard).
- Raise typed errors on failure (`gate4b.vocab_category_check_missing` / `_ambiguous` / `_drift`).
- DROP + ADD constraint with the same name, appending the Gate 4B categories.

Gate 4B categories to add (final list locked in §6):
- `property_status` (required for v1)
- additional categories only if §6 confirms direct-FK modeling needs them

This pre-migration is `0070` in the order below.

## 4. Authorization model

Same as Gate 4A:

- All writes via `SECURITY DEFINER` RPCs, `SET search_path = ''`.
- `_actor_user_id` always bound from `requireSupabaseAuth` `context.userId`; never client-supplied; no actor key in any Zod schema.
- Mutation RPC contract: `SELECT ... FOR UPDATE` → workspace-member check → `owner_user_id = _actor_user_id` check → `deleted_at IS NULL` check → mutate → **return DTO** (no event INSERT inside RPC).
- No platform-admin escape hatch.
- `visibility = 'workspace'` grants read-only only (no UI in v1).

## 5. Migration order (proposed, not applied)

```
0070_gate4b_vocab_category_premigration.sql   (extend vocabulary_terms_category_chk)
0071_gate4b_property_status_seed.sql          (vocabulary_terms inserts; status + any other Gate 4B categories)
0072_gate4b_app_events_check.sql              (extend app_events CHECK with canonical past-tense names)
0073_gate4b_properties.sql                    (table + indexes + triggers + vocab-category CHECK triggers)
0074_gate4b_property_joins.sql                (property_features only; no generic vocab joins)
0075_gate4b_rls_grants.sql                    (read-only RLS via public.current_user_is_workspace_member; no DML grants)
0076_gate4b_rpc_helpers.sql
0077_gate4b_rpc_core.sql                      (create/update/status/visibility/trash/restore — return DTOs only)
0078_gate4b_rpc_set_prefs.sql                 (set_features — returns DTO only)
0079_gate4b_rpc_public_wrappers.sql
0080_gate4b_rpc_grants_and_invariants.sql
0081_gate4b_revoke_client_table_write_privileges.sql

[Later, separate subgate]
Gate 4B-photo: storage bucket policies + commitUpload integration for property photos.
```

Atomic-consolidation decision (single-transaction apply vs file-per-step) deferred to §6.

## 6. Server functions / UI (planned, not built)

- `src/lib/properties.functions.ts` + `src/lib/properties.server.ts` + `src/lib/properties.schemas.ts`.
- `src/lib/gate4b-errors.server.ts` + `src/lib/gate4b-ui-errors.ts` (mirror Gate 4A).
- Each server function: call RPC → receive DTO → build allow-listed metadata → `recordEventBestEffort('property.<verb>', metadata)`.
- i18n keys under `src/lib/i18n/crm.ts` → new `prop.*` namespace (Turkish).
- Routes (planned): `/_authenticated/properties/index`, create dialog, list. Visibility UI hidden (solo-first).
- Inline validation guards (Gate 4A precedent): price ≥ 0, gross_sqm ≥ net_sqm where both present, `0 ≤ floor ≤ total_floors` when both present, all min/max sanity checks before serverFn call; ZodError surfaced inline, never blank-screen.

## 7. Test matrix (planned)

Reuse Gate 4A categories:

- RLS: cross-workspace deny, owner-private deny to non-owner, workspace-visibility allow.
- Authz: no `auth.uid()` in RPC body; service-role-only DML grants.
- Vocab FK integrity: `property_type_term_id` rejects wrong category; deprecated terms rejected.
- Atomicity: `set_features` replaces atomically.
- Trash/restore: idempotency guards; `purge_after` set.
- App events: emitted from TS only; PII-free metadata; allow-list enforced; event names are canonical past-tense.
- Import boundary: `client.server.ts` only imported from `*.server.ts` / `*.functions.ts`.
- UI static (later): no `Visibility` UI references; ZodError handled inline.

## 8. Open questions (must be answered before SQL gate)

1. Final `property_status` slug set and seed values.
2. Which vocab categories must be added by `0070` pre-migration (just `property_status`, or more)?
3. `owner_contact_id`: required, optional, or deferred to a later sub-gate? Default proposal: **optional FK in v1** to support *Mülk Sahibi Bilgileri* without blocking solo flow.
4. Which lookup seeds must land before a functional UI can be built (status only, or also property_type / room_count / building_age refreshes)?
5. Required vs. optional fields for `create` (MVP minimum proposal: `op_type`, `property_type_term_id`, `area_id`, `price`, `currency_code`, `title`).
6. Direct FK vs. join-table confirmation for `property_type`, `room_count`, `building_age` (this plan assumes direct FK per Codex correction 6).
7. `floor` + `total_floors` model: signed int for floor (allowing basements)? `total_floors` nullable?
8. Address / privacy rules: how `address_text` is rendered vs. `area_id`-only public surface.
9. Final canonical event names and per-event metadata allow-list (entry in `docs/gate4-security/event-metadata-allowlist.md`).
10. Whether Gate 4B RPC migration files (`0077`–`0080`) will be consolidated into a single atomic transaction or applied file-by-file.
11. Confirm photos remain a **separate Gate 4B-photo subgate** (no Storage in first SQL pack).
12. `currency_code` default — `TRY` proposed; confirm.
13. Solo-first UI parity with Gate 4A (no visibility / owner / assignment UI in v1) — confirm.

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
- No Gate 4C / 4D / Gate 4B-photo work begun.

## 10. Readiness

Ready for Codex re-review with v2 corrections applied. Stop here. Await
explicit go to:

- (a) lock the §8 open questions, then
- (b) produce the SQL plan pack (`docs/gate4b-migrations/`) — still review-only.
