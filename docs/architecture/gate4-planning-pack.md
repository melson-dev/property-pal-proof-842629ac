# Gate 4 Planning Pack — Review Only

Status: **review only**. No SQL, no migrations, no RLS/RPC/server-function
changes, no UI changes, no implementation. This document is the planning
artifact that precedes Gate 4A (Customer Request / Talep) and Gate 4B
(Properties / Portfolios). Gate 4C (Customer Memory / Property Memory) and
Gate 4D (Sharing v1) are explicitly out of scope here except where they
constrain decisions made now.

All names below are proposals. Final names are locked at SQL gate, not here.

---

## 0. Inherited rules (recap, non-negotiable)

These come from Gate 1–3 and the solo-first decision. They constrain every
choice below:

- Tenant boundary: `workspace_id` exists on every row.
- Service-role-only RPC mutation pattern (Gate 3). UI never DMLs business
  tables; UI calls TanStack server functions that call security-definer
  service-role RPCs.
- RPCs take explicit `_actor_user_id`. RPCs do not call `auth.uid()` for
  authorization. Authorization is done in the RPC body against the explicit
  actor.
- RLS for read is the source of truth for "what can the client see". RLS for
  write is closed; writes go through RPCs.
- `deleted_at IS NULL` is part of every active-row predicate.
- `app_events` is the only audit sink. PII never lands in `metadata`.
- Platform admin has **no escape hatch** into CRM/property business data.
- Soft delete with `reason` (Gate 3 trash pattern) is reused.
- Solo workspace = `workspaces.is_personal = true AND member_count = 1`.
  Solo is a UI concept; the database always enforces ownership/visibility
  regardless of solo state.

---

## 1. Shared vocabulary / enums (used by both Customer Request and Property)

These enums must be defined **once** and referenced by both sides so the
matching engine in Gate 7 can compare without coercion. Drift between
Talep and Property enums is the single largest matching risk.

Proposed enum surface (names indicative):

| Concept                | Proposed enum / type            | Values (proposed)                                                              | Notes |
|------------------------|---------------------------------|--------------------------------------------------------------------------------|-------|
| Operation type         | `op_type`                       | `sale`, `rent`                                                                 | Drives almost all downstream behavior. Required on both sides. |
| Property type          | `property_type`                 | `apartment`, `residence`, `villa`, `detached_house`, `land`, `office`, `shop`, `building`, `other` | Must match real TR real-estate categories. `other` is allowed but excluded from rule-based matching. |
| Room count             | `room_count`                    | `studio`, `1+0`, `1+1`, `2+1`, `3+1`, `4+1`, `5+1`, `6+plus`, `not_applicable` | `not_applicable` for land/shop/office. Stored as enum, not parsed text. |
| Currency               | `currency_code`                 | `TRY`, `USD`, `EUR`, `GBP`                                                     | ISO-4217 subset. Workspace default currency is a separate concern. |
| Location granularity   | `area_ref` (FK to `areas` table)| `country / city / district / neighborhood`                                     | Use a hierarchical `areas` table, not free text. Talep stores **multiple** preferred/unwanted areas; property stores **one** area_id at the deepest known level. |
| Purpose / intent       | `purpose`                       | `self_use`, `investment`, `family`, `relocation`, `business`, `unspecified`    | Talep-side classifier. Property may carry a `seller_intent` (e.g. `urgent_sale`) but that is a different enum. |
| Must-have features     | `feature_tag`                   | controlled vocabulary, e.g. `parking`, `elevator`, `balcony`, `sea_view`, `furnished`, `gas_heating`, `security`, `pool`, `garden`, ... | Stored as `feature_tag[]`. Both sides use the **same** vocabulary table. Free-text is not allowed in this slot. |
| Unwanted features      | `feature_tag` (same set)        | same vocabulary                                                                | Talep-only. Used as a hard exclude in matching. |
| Building age bucket    | `building_age_bucket`           | `new`, `0_5`, `5_10`, `10_20`, `20_plus`                                       | Optional both sides. |
| Floor preference       | `floor_preference`              | `any`, `ground`, `mid`, `top`, `not_ground`                                    | Talep-only. Property carries actual `floor` integer. |

Open vocabulary decisions are tracked in §10.

---

## 2. Gate 4A — Customer Request / Talep (design only)

### 2.1 Identity & tenancy
- Table proposed: `customer_requests` (a.k.a. "talep").
- `id uuid pk`.
- `workspace_id uuid not null` — tenant boundary.
- `customer_id uuid not null` — FK to `customers` (the existing Gate 3 row).
  One customer may have multiple open requests over time.
- `owner_user_id uuid not null` — the user this request belongs to.
  Defaults to the creating user.
- `visibility` (enum, default `private`): `private | workspace | shared`.
  In Gate 4A we ship only `private` and `workspace`. `shared` is reserved
  for Gate 4D; the column exists so we don't migrate later.
- `status` (enum): `open | matching | offer | won | lost | archived`.
- `created_at`, `updated_at`, `deleted_at`, `deleted_reason`.

### 2.2 Privacy model
- A request is **owner-private by default**, even inside a workspace with
  multiple members. This is the explicit shift from Gate 3.
- Workspace membership alone does **not** grant read on a `private`
  request. Read requires owner OR `visibility='workspace'` OR an accepted
  share (Gate 4D).
- Trash is per-owner. A workspace admin does **not** see another owner's
  private trashed requests.

### 2.3 Structured, matching-ready fields (no free text where avoidable)
- `op_type op_type not null`.
- `property_type property_type not null`.
- `room_count room_count[]` — multiple acceptable layouts.
- `budget_min numeric(14,2)`, `budget_max numeric(14,2)`, `currency currency_code`.
  Validation trigger (not CHECK): `budget_min <= budget_max` when both set.
- `preferred_area_ids uuid[]` — FK references validated at write time
  inside the RPC (Postgres can't FK an array; the RPC validates).
- `unwanted_area_ids uuid[]` — same shape, used as a hard exclude.
- `must_have_features feature_tag[]`.
- `unwanted_features feature_tag[]`.
- `purpose purpose`.
- `floor_preference floor_preference`.
- `building_age_buckets building_age_bucket[]`.
- `min_area_sqm int`, `max_area_sqm int`.
- `move_in_by date` (optional; rent context).
- `priority` (enum): `low | normal | high | hot`.

### 2.4 Follow-up dependency
- `next_followup_at timestamptz` and `last_contacted_at timestamptz`
  live on the request, not on the customer. A customer can have multiple
  parallel requests, each with its own cadence.
- A request blocks `customers.status = won` from being forced until at
  least one request reaches `won` (rule lives in the RPC, not in SQL
  constraints).

### 2.5 Notes / free text — **explicitly forbidden in 4A**
- No `notes text` column on `customer_requests`.
- No `description text` column.
- Free-form narrative belongs in Gate 4C Customer Memory. The 4A surface
  is structured-only so the matching engine has clean inputs.
- Justification gate: the only way a free-text column lands on this table
  is a separate plan documenting why structured fields can't represent it.

### 2.6 Write surface (no SQL, but contract is fixed)
- `rpc_customer_request_create(_actor_user_id, _workspace_id, _payload jsonb)`
- `rpc_customer_request_update(_actor_user_id, _request_id, _patch jsonb)`
- `rpc_customer_request_change_status(_actor_user_id, _request_id, _to_status, _reason)`
- `rpc_customer_request_trash(_actor_user_id, _request_id, _reason)`
- `rpc_customer_request_restore(_actor_user_id, _request_id)`
- All RPCs verify actor is owner OR (visibility='workspace' AND workspace
  admin) OR accepted-share editor. No `auth.uid()` inside.

---

## 3. Gate 4B — Properties / Portfolios (design only)

### 3.1 Identity & tenancy
- Table proposed: `properties`.
- `id uuid pk`.
- `workspace_id uuid not null` — tenant boundary (billing/isolation).
- `owner_user_id uuid not null` — **NOT NULL**, no default-to-null escape.
- `visibility` (enum, **default `private`**): `private | workspace | shared_link | public`.
  Gate 4B ships `private` and `workspace` only. `shared_link` and `public`
  are reserved for Gate 4D and a future public-listing gate; columns exist
  so we don't migrate.
- `portfolio_id uuid null` — optional grouping (a property may belong to
  a portfolio collection owned by the same `owner_user_id`).
- `created_at`, `updated_at`, `deleted_at`, `deleted_reason`.

### 3.2 Privacy model (the hard rule)
- Workspace membership alone **cannot** read a `private` property.
  This is the most important new invariant in Gate 4.
- Read predicate (intent, not SQL): `deleted_at IS NULL`
  AND `current_user_is_workspace_member(workspace_id)`
  AND (`owner_user_id = auth.uid()` OR `visibility = 'workspace'` OR
  accepted_share_exists).
- Trash is per-owner. Workspace admins see workspace-visible trashed rows
  only; never another owner's private trash.
- Platform admin: **no escape hatch**. Platform admin role does not
  appear in the read predicate.

### 3.3 Property basic fields
- `op_type op_type not null`.
- `property_type property_type not null`.
- `room_count room_count`.
- `area_id uuid not null` — deepest known node in the `areas` hierarchy.
- `address_text text null` — opaque string for owner-only display;
  excluded from non-owner share previews.
- `gross_sqm int`, `net_sqm int`.
- `floor int`, `total_floors int`.
- `building_age_bucket building_age_bucket`.
- `price numeric(14,2)`, `currency currency_code`.
- `features feature_tag[]` — same vocabulary as §1.

### 3.4 Property owner / malik info
- Embedded on `properties` for v1 (no separate `property_owners` table):
  - `malik_name text`
  - `malik_phone_e164 text`
  - `malik_email citext null`
  - `malik_relationship` (enum): `self | family | friend | client | other`
- These fields are PII and **never** included in `app_events.metadata`,
  share previews, or matching payloads sent to non-owners.
- If multi-malik becomes a real need, promote to `property_owners` in a
  later gate; the v1 single-malik shape does not block that migration.

### 3.5 Missing-information contract
- `completeness_score smallint generated` (computed in the RPC at write
  time, not via a generated column — keeps logic versionable).
- Fields contributing to completeness are an explicit allow-list, not
  "every column". Initial list: `op_type, property_type, room_count,
  area_id, price, currency, gross_sqm, features (non-empty), malik_phone_e164`.
- Matching engine downweights low-completeness properties; it does not
  exclude them.

### 3.6 Matching-ready fields — explicit alignment with Talep
| Talep field                  | Property field            | Match style       |
|------------------------------|---------------------------|-------------------|
| `op_type`                    | `op_type`                 | hard equal        |
| `property_type`              | `property_type`           | hard equal        |
| `room_count[]`               | `room_count`              | membership        |
| `budget_min..max + currency` | `price + currency`        | range, FX-aware   |
| `preferred_area_ids[]`       | `area_id` (and ancestors) | hierarchy match   |
| `unwanted_area_ids[]`        | `area_id` (and ancestors) | hard exclude      |
| `must_have_features[]`       | `features[]`              | subset            |
| `unwanted_features[]`        | `features[]`              | disjoint          |
| `min/max_area_sqm`           | `gross_sqm` / `net_sqm`   | range             |
| `building_age_buckets[]`     | `building_age_bucket`     | membership        |
| `floor_preference`           | `floor`                   | rule mapping      |

### 3.7 No map UI
- No lat/lng columns in Gate 4B. `areas` hierarchy is the only spatial
  surface. PostGIS is **not** introduced in 4B.
- Reason: lat/lng + map UI invites scope creep (drawing polygons, radius
  search, geocoding pipelines, signed map tiles). Defer to a dedicated
  gate after matching ships.

### 3.8 Write surface
- `rpc_property_create(_actor_user_id, _workspace_id, _payload jsonb)`
- `rpc_property_update(_actor_user_id, _property_id, _patch jsonb)`
- `rpc_property_change_visibility(_actor_user_id, _property_id, _to)`
- `rpc_property_trash(_actor_user_id, _property_id, _reason)`
- `rpc_property_restore(_actor_user_id, _property_id)`
- Same `_actor_user_id` discipline as Gate 3. Service-role only. No
  `auth.uid()` inside.

---

## 4. Access model (single source of truth)

For both `customer_requests` and `properties`:

**Read (RLS)**
```
deleted_at IS NULL
AND current_user_is_workspace_member(workspace_id)
AND (
     owner_user_id = auth.uid()
  OR visibility = 'workspace'
  OR EXISTS (accepted resource_share for current user)
)
```

**Trash read (RLS)**
- Owner: own trashed rows.
- Workspace admin: trashed rows where `visibility='workspace'` only.
- Nobody else.

**Write**
- RLS denies all direct writes.
- All mutations go through service-role RPCs, which check:
  1. actor is a member of the row's `workspace_id`,
  2. actor is owner OR (visibility='workspace' AND workspace admin) OR
     accepted-share with `permission='edit'`.

**Platform admin**
- No row in the predicate. Platform admin gets exactly the same access as
  any other user. CRM/property data is not a support surface.

---

## 5. Matching readiness (Gate 7 preview)

- Rule-based matcher (no AI) can handle every row in §3.6 today, given
  the shared enums in §1. This is the reason §1 must be locked before
  4A/4B SQL.
- AI-assisted matching (Gate 9) is layered on top to reason about:
  - free-text narrative (from Customer Memory / Property Memory, Gate 4C),
  - intent inference (e.g. "wants a quiet street" → feature heuristics),
  - tie-breaking when rule-based returns many candidates.
- **Access invariant**: the matcher must only return a (request, property)
  pair if the caller can read **both** sides under §4. This is enforced
  by running the matcher under the caller's RLS context, not as service
  role. A service-role matcher would leak private properties.

---

## 6. Notes / Memory boundary

- **Forbidden in Gate 4A/4B**: no `notes text`, no `description text`,
  no `internal_comment text` on `contacts`, `customers`, `customer_requests`,
  `properties`, or `portfolios`.
- **Gate 4C (later, separate plan)** introduces:
  - `customer_memory` — append-only structured slots
    (e.g. `motivation`, `objections`, `decision_makers`, `timeline_notes`)
    plus an `ai_summary text` field.
  - `property_memory` — same shape (e.g. `seller_motivation`,
    `negotiation_history`, `viewing_notes`, `ai_summary`).
- Memory tables inherit the **same** owner-private RLS as their parent
  row. Workspace membership alone does not read another owner's memory.
- `ai_summary` is generated server-side, never accepts client-supplied
  text directly. This is the prompt-injection boundary.

---

## 7. Future sharing readiness (Gate 4D, not now)

- Schema-compatible decisions taken now so 4D is additive:
  - `visibility` enum already includes `shared` / `shared_link`.
  - `resource_shares` table will key on `(resource_type, resource_id,
    shared_with_email)`. Both `customer_requests` and `properties` are
    valid `resource_type` values from day one of 4D.
  - `permission`: `view | edit`. `status`: `pending | accepted | revoked`.
- Deferred until 4D scope opens:
  - share-by-email UX,
  - pending-invite discovery,
  - revocation UI,
  - email notification on share.
- **Never** in Gate 4: public share links, unauthenticated read URLs.

---

## 8. Test matrix (must be green before each gate closes)

| # | Scenario | Expected |
|---|---|---|
| T1  | Owner reads own private property | allowed |
| T2  | Workspace member (non-owner) reads private property | **denied** |
| T3  | Workspace member reads `visibility='workspace'` property | allowed |
| T4  | Platform admin reads any other user's private property | **denied** |
| T5  | Non-member reads any property in another workspace | **denied** |
| T6  | Accepted share (view) reads shared property | allowed (4D) |
| T7  | Revoked share reads shared property | **denied** |
| T8  | Owner trashes own private property; owner sees in trash | allowed |
| T9  | Workspace admin sees other owner's private trash | **denied** |
| T10 | Workspace admin sees `visibility='workspace'` trash | allowed |
| T11 | Restore by non-owner of private row | **denied** |
| R1  | Owner reads own private request | allowed |
| R2  | Workspace member reads other owner's private request | **denied** |
| R3  | Request privacy survives status change | allowed/denied unchanged |
| M1  | Matcher returns pair where caller can read both sides | allowed |
| M2  | Matcher hides property the caller can't read, even if request matches | **filtered out** |
| M3  | Matcher hides request the caller can't read | **filtered out** |
| A1  | `app_events.metadata` for property create contains no malik PII | pass |
| A2  | `app_events.metadata` for request create contains no budget if request is private | pass (only owner-safe metadata) |
| A3  | `app_events.metadata` for trash contains `reason`, no row body | pass |
| W1  | Direct client DML on `properties` / `customer_requests` | **denied by RLS** |
| W2  | RPC called with mismatched `_actor_user_id` vs caller JWT | **rejected** (server fn validates before RPC call) |
| W3  | RPC called by non-member of workspace | **denied inside RPC** |

---

## 9. Recommended file / doc layout (when implementation starts)

Planning / reference (now):
- `docs/architecture/gate4-planning-pack.md` ← this file
- `docs/architecture/solo-first-and-gate4-properties-plan.md` (existing)

Future SQL gates (do not create yet):
- `docs/gate4a-migrations/` — `customer_requests` table, enums, RLS, RPCs, app_events check
- `docs/gate4b-migrations/` — `properties`, `portfolios`, enums, RLS, RPCs, app_events check
- `docs/gate4c-migrations/` — `customer_memory`, `property_memory`
- `docs/gate4d-migrations/` — `resource_shares`, share RPCs
- `docs/gate4a-server-functions/`, `docs/gate4b-server-functions/`, etc.
- `docs/gate4a-tests/`, `docs/gate4b-tests/`, ...

Future code (do not create yet):
- `src/lib/customer-requests.functions.ts` / `.server.ts`
- `src/lib/properties.functions.ts` / `.server.ts`
- `src/lib/portfolios.functions.ts` / `.server.ts`
- `src/components/crm/requests/...`
- `src/components/properties/...`
- `src/routes/_authenticated.requests.*.tsx`
- `src/routes/_authenticated.properties.*.tsx`

---

## 10. Recommended gate split

**Recommendation: split 4A and 4B into separate SQL gates, but lock §1
(shared vocabulary) as its own pre-gate (4-0).**

Rationale:
- Enum drift is the #1 matching risk. A pre-gate (4-0) that lands enums
  + `areas` + `feature_tag` vocabulary alone is small, low-risk, and
  unblocks both 4A and 4B in parallel.
- 4A (`customer_requests`) and 4B (`properties`) each carry their own
  RLS surface, their own RPCs, their own test matrix. Combining them
  into one SQL gate creates a single large migration that is harder to
  review and harder to roll back.
- 4A is smaller and reuses more of the Gate 3 contact/customer surface.
  Shipping 4A first validates the owner-private RLS pattern on a smaller
  table before applying it to properties.

Proposed order:
1. **Gate 4-0** — shared enums + `areas` + `feature_tag` vocabulary (SQL).
2. **Gate 4A** — `customer_requests` (SQL, RPCs, server fns, UI).
3. **Gate 4B** — `properties` + `portfolios` (SQL, RPCs, server fns, UI).
4. **Gate 4C** — memory tables.
5. **Gate 4D** — `resource_shares` + sharing UX.
6. **Gate 5+** — activities, photos, matching, AI.

If timeline pressure forces a merge, merge **4-0 + 4A**, never 4A + 4B.

---

## 11. Risks

- **R1 Enum drift** if 4A and 4B are designed independently. Mitigation:
  Gate 4-0 above.
- **R2 PII leakage via `app_events.metadata`** — easy to regress.
  Mitigation: explicit allow-list per event type, enforced by a CHECK on
  the event-type → metadata schema, with a static test that scans the
  RPCs for forbidden keys.
- **R3 Trash visibility asymmetry** — owners can lose visibility into
  rows a workspace admin trashed for them. Mitigation: workspace admin
  cannot trash a `private` row owned by someone else; restrict in RPC.
- **R4 Matcher bypassing RLS** — if the matcher runs as service role, it
  leaks private rows. Mitigation: matcher runs under caller RLS; the
  service-role version is internal-only and never returns rows to the UI.
- **R5 Map / lat-lng creep** — strong product pull to add a map. Holding
  the line in 4B until matching ships is a deliberate choice; revisit
  in a dedicated gate.
- **R6 Multi-malik demand** — single embedded malik is a v1 simplification.
  If we discover real multi-malik needs mid-gate, we pause and promote
  to `property_owners` rather than bolt on more `malik2_*` columns.
- **R7 Free-text re-introduction** — every gate review must reject any
  `notes`/`description`/`comment text` field added to 4A/4B tables.
  Memory tables (4C) are the only sanctioned place for narrative.
- **R8 Currency / FX** — budget vs price comparisons across currencies
  need a server-side FX snapshot or matching is wrong. Decide before 4-0
  closes whether FX is "convert at match time" or "store normalized
  amount". Recommendation: store original `(amount, currency)` and let
  the matcher compute FX from a daily snapshot table.

---

## 12. Open questions (need user decision before SQL begins)

1. **Visibility enum values for 4A/4B**: lock `private | workspace`
   for now, and reserve `shared` / `shared_link` / `public` as defined
   but unused? Or only define `private | workspace` and add the rest in
   4D?
2. **`portfolios` in 4B or 4D?** A portfolio is a personal collection.
   It's small and natural to ship with 4B, but it adds one more table
   to the gate. Default recommendation: ship in 4B.
3. **`areas` data source**: do we seed an opinionated TR
   province/district/neighborhood set, or start empty and let users add
   areas? Empty is dangerous for matching. Recommendation: seed
   province + district at 4-0 close.
4. **Multi-malik in v1**: confirm single embedded malik is acceptable.
5. **FX policy**: snapshot table vs convert-at-match. (See R8.)
6. **Completeness scoring**: lock the v1 allow-list (§3.5) or let it
   evolve per release?
7. **Customer Memory shape (4C)**: structured slots vs single `ai_summary`
   + raw text journal? Affects whether 4A's "no notes" rule is sustainable.
8. **`resource_shares` naming**: generic `resource_shares` (one table,
   `resource_type` column) vs per-type (`property_shares`,
   `request_shares`). Generic is cheaper; per-type is easier to RLS.
   Recommendation: generic, with RLS expressed via helper functions.
9. **Rate limits**: do property create / request create need rate limits
   in the RPC (Gate 2 pattern) from day one?
10. **App-events PII allow-list**: who owns the canonical list — this
    doc, or a dedicated `docs/gate4-security/event-metadata-allowlist.md`?

---

## 13. What to do next

- User reviews this pack and answers §12.
- After answers land, produce **Gate 4-0 SQL plan** (review-only, still
  no migrations): enums, `areas`, `feature_tag` vocabulary, app_events
  metadata allow-list draft.
- Only after 4-0 SQL plan is accepted do we open Gate 4A migration work.

Stop here. No implementation.
