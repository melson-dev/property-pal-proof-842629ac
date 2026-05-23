# Gate 4B — Properties / Portföyler (REVIEW ONLY)

**Status:** REVIEW ONLY. No SQL. No migrations. No RPCs. No server functions. No UI. No `app_events` CHECK changes. No grants. No seed.
**Do NOT start implementation** until Codex sign-off on this plan.

This is a minimal review-only plan that narrows the broader `docs/architecture/gate4-planning-pack.md` §3 to a solo-first MVP scope and locks the parts Gate 4B will actually ship.

---

## 0. Inputs inherited (non-negotiable)

- Gate 1–3 tenancy: `workspace_id` on every row; service-role-only RPC mutation pattern.
- Solo-first MVP (Gate 4A precedent): UI defaults to `private`, no team/visibility UI in v1.
- Gate 4-0 vocabulary already applied: `vocabulary_terms`, `areas`, `feature_tags`.
- Gate 4A precedent: RPC names `server_gate4_*` / `_internal_gate4_*`, explicit `_actor_user_id`, no `auth.uid()` inside RPC, app_events best-effort, no client DML, no platform-admin escape hatch.
- Free-plan Supabase: leaked-password protection deferred; does not block Gate 4B.

## 1. Scope (MVP slice of `gate4-planning-pack.md` §3)

**In scope for Gate 4B v1:**

1. `properties` table — one row per property record. **No separate `portfolios` table** in v1 (confirmed locked in planning pack §12).
2. Property core fields (single record, no embedded sub-entities beyond what Gate 4-0 vocab requires):
   - identity/tenancy: `id`, `workspace_id`, `owner_user_id`, `created_*`, `updated_*`, `deleted_*`, `purge_after`
   - operation: `op_type` (`sale` | `rent`)
   - kind: `property_type` enum
   - location: single `area_id` at deepest known level
   - listing essentials: `title`, `address_text` (free text, PII-tagged), `gross_sqm`, `net_sqm`, `room_count`, `building_age_bucket`, `floor`, `floor_preference`-eligible attributes
   - price: `price` numeric + `currency_code`. **Same-currency matching only** — no FX in Gate 4 (locked in planning pack §12).
   - status: `status_term_id` → `vocabulary_terms` category `property_status` (slugs: `draft`, `active`, `reserved`, `sold_or_rented`, `archived` — final list to confirm at SQL gate).
   - visibility: `visibility` enum (`private`, `workspace`) — DB field present; **UI always sends `private` in v1** (Gate 4A pattern).
3. Join tables (mirroring Gate 4A shape):
   - `property_features` → `feature_tags` (multi)
   - `property_vocab_<category>` for any controlled vocab attributes Gate 4-0 exposes
4. Soft delete / trash / restore (Gate 3 pattern, with `purge_after = now() + 30d`).
5. RPCs (service-role-only):
   - `server_gate4b_property_create`
   - `server_gate4b_property_update`
   - `server_gate4b_property_set_status`
   - `server_gate4b_property_set_visibility` (kept for future-proofing; UI does not surface)
   - `server_gate4b_property_trash` / `_restore`
   - `server_gate4b_property_set_features`
   - `server_gate4b_property_set_vocab_<category>`
   - `server_gate4b_property_default_list` (read RPC, same rationale as Gate 4A list RPC)
6. RLS: read-only for authenticated; no client INSERT/UPDATE/DELETE. Read predicate is the AND of:
   - `deleted_at IS NULL`
   - `private._internal_is_workspace_member(workspace_id)`
   - (`owner_user_id = auth.uid()` OR `visibility = 'workspace'`)
7. `app_events` event types (new CHECK additions): `property.created`, `property.updated`, `property.status_changed`, `property.visibility_changed`, `property.trashed`, `property.restored`, `property.features_set`, `property.vocab_set`. PII-safe allow-list per type, owned by `docs/gate4-security/event-metadata-allowlist.md`.

**Out of scope for Gate 4B v1 (deferred, NOT planned here):**

- Photos / `property-photos` bucket writes (still no final-bucket promotion flow; pending Gate 2 extension).
- Sharing / `resource_shares` / share-by-email (Gate 4D).
- Property ↔ Customer-Request matcher / scoring.
- Customer Memory / Property Memory (Gate 4C).
- AI summary / AI any.
- Advanced criteria UI on either side.
- Maps / PostGIS / mahalle-level areas.
- Multi-malik, FX, transfer-of-ownership.
- Platform-admin access RPC.
- Property detail page polish; advanced filters.

## 2. Authorization model

Same as Gate 4A:

- All writes via `SECURITY DEFINER` RPCs, `SET search_path = ''`.
- `_actor_user_id` always bound from `requireSupabaseAuth` `context.userId`; never client-supplied; no actor key in any Zod schema.
- Mutation RPC contract: `SELECT ... FOR UPDATE` → workspace-member check → `owner_user_id = _actor_user_id` check → `deleted_at IS NULL` check → mutate → emit app_event best-effort.
- No platform-admin escape hatch.
- `visibility = 'workspace'` grants read-only access only (no UI in v1).

## 3. Migration order (proposed, not applied)

```
0070_gate4b_property_status_seed.sql          (vocabulary_terms inserts for property_status)
0071_gate4b_app_events_check.sql              (extend app_events CHECK)
0072_gate4b_properties.sql                    (table + indexes + triggers)
0073_gate4b_property_joins.sql                (features + vocab join tables)
0074_gate4b_rls_grants.sql                    (read-only RLS, no DML grants)
0075_gate4b_rpc_helpers.sql
0076_gate4b_rpc_core.sql
0077_gate4b_rpc_set_prefs.sql
0078_gate4b_rpc_public_wrappers.sql
0079_gate4b_rpc_grants_and_invariants.sql
0080_gate4b_revoke_client_table_write_privileges.sql
```

Each file follows the existing Gate 4A pattern in `docs/gate4a-rpc-migrations/`.

## 4. Server functions / UI (planned, not built)

- `src/lib/properties.functions.ts` + `src/lib/properties.server.ts` + `src/lib/properties.schemas.ts`.
- `src/lib/gate4b-errors.server.ts` + `src/lib/gate4b-ui-errors.ts` (mirror Gate 4A).
- i18n keys under `src/lib/i18n/crm.ts` → new `prop.*` namespace; Turkish labels (`Portföy`, `İlan`, `Satılık`, `Kiralık`, …) finalized with user before UI build.
- Routes (planned): `/_authenticated/properties/index`, create dialog, list. **Visibility UI hidden by default** — solo-first MVP, identical posture to Gate 4A.
- Inline validation guards (Gate 4A precedent): price ≥ 0, gross_sqm ≥ net_sqm, all min/max sanity checks before serverFn call; ZodError surfaced inline, never blank-screen.

## 5. Test matrix (planned)

Reuse Gate 4A test categories under `docs/gate4b-rpc-migrations/`:

- RLS: cross-workspace deny, owner-private deny to non-owner, workspace-visibility allow.
- Authz: no `auth.uid()` in RPC body; service-role-only DML grants.
- Atomicity: set_features replaces atomically.
- Vocab integrity: deprecated terms rejected; wrong category rejected.
- Trash/restore: idempotency guards; `purge_after` set.
- App events: PII-free metadata; allow-list enforced.
- Import boundary: `client.server.ts` only imported from `*.server.ts` / `*.functions.ts`.
- UI static (later): no `Visibility` UI references; ZodError handled.

## 6. Open questions (must be answered before SQL gate)

1. Final `property_status` slug set and seed.
2. Whether `floor` is integer + bucket, integer-only, or term-backed.
3. Address PII handling: `address_text` rendering rules vs. derived `area_id`-only public surface.
4. Required vs. optional fields for `create` (MVP minimum: `op_type`, `property_type`, `area_id`, `price`, `currency_code`, `title`).
5. `currency_code` default — `TRY` proposed; confirm.
6. Solo-first UI confirmation: no visibility, no owner, no assignment UI in v1 — confirm parity with Gate 4A.
7. Photos: confirm explicit defer to a later sub-gate (no Storage writes in Gate 4B v1).

## 7. What MUST NOT happen as a result of this document

- No SQL written.
- No migration files copied to `supabase/migrations/`.
- No RPC implemented.
- No server function file created.
- No route or component created.
- No `app_events` CHECK altered.
- No grants/RLS edits.
- No Gate 4C / 4D work begun.
- No Gate 4A backend or UI altered.

## 8. Readiness

Ready for Codex review. Stop here. Await explicit go to:
- (a) lock the open questions in §6, then
- (b) produce the SQL plan pack (`docs/gate4b-migrations/`) — still review-only.
