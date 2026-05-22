# Gate 4 Planning Pack — Review Only

Status: **review only**. No SQL, no migrations, no RLS/RPC/server-function
changes, no UI changes, no implementation. This document is the planning
artifact that precedes Gate 4A (Customer Request / Talep) and Gate 4B
(Properties / Portfolios). Gate 4C (Customer Memory / Property Memory) and
Gate 4D (Sharing v1) are explicitly out of scope here except where they
constrain decisions made now.

All names below are proposals. Final names are locked at SQL gate, not here.

> **Revision r3 — open decisions locked.** All §12 open questions now
> resolved (see §12 for the locked state). Highlights: no separate
> `portfolios` entity in Gate 4B (one record); `areas` seed at
> country/province/district only (no mahalle, no PostGIS); `feature_tag`
> references by uuid with indexed slug for UX/import; single embedded
> malik in v1; no FX in Gate 4 (same-currency matching only, no FX
> snapshot); locked v1 completeness allow-list; Customer Memory =
> structured slots + `ai_summary`, no free-text journal (free-form notes
> deferred to Gate 5 Activities); generic `resource_shares` table,
> `resource_type='property'` only in v1; rate-limit posture documented
> but not enforced for CRUD in Gate 4; dedicated
> `docs/gate4-security/event-metadata-allowlist.md` owns the
> `app_events.metadata` allow-list. Sections changed by r3: §3.1, §3.5,
> §6, §7, §11, §12. Earlier r2 changes (visibility scope, read-only
> workspace grant, Talep privacy, matcher no-leak, vocabulary split,
> ownership/re-derive rules, access matrix, UI honesty, expanded test
> matrix) remain in effect.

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

## 1. Shared vocabulary — stable enums vs. mutable lookup tables

Codex clarification: vocabulary must be split by stability. Postgres enums
are painful to mutate (rename/remove requires migrations and locks). Use
enums **only** for values that are part of the product contract and almost
never change. Use lookup tables for anything users or ops may add over
time.

### 1.A Stable Postgres enums (Gate 4-0)

These are part of the product contract; changes require a migration on
purpose.

| Concept                | Proposed enum         | Values (proposed)                                                              |
|------------------------|-----------------------|--------------------------------------------------------------------------------|
| Operation type         | `op_type`             | `sale`, `rent`                                                                 |
| Visibility (Gate 4)    | `visibility`          | `private`, `workspace` &nbsp;— **only these two are enabled in Gate 4.** `shared` is a documented future value and is **not** added to the enum until `resource_shares` exists (Gate 4D). |
| Currency               | `currency_code`       | `TRY`, `USD`, `EUR`, `GBP` (ISO-4217 subset)                                   |
| Room count             | `room_count`          | `studio`, `1+0`, `1+1`, `2+1`, `3+1`, `4+1`, `5+1`, `6+plus`, `not_applicable` |
| Purpose / intent       | `purpose`             | `self_use`, `investment`, `family`, `relocation`, `business`, `unspecified`    |
| Building age bucket    | `building_age_bucket` | `new`, `0_5`, `5_10`, `10_20`, `20_plus`                                       |
| Floor preference       | `floor_preference`    | `any`, `ground`, `mid`, `top`, `not_ground`                                    |
| Property kind          | `property_type`       | `apartment`, `residence`, `villa`, `detached_house`, `land`, `office`, `shop`, `building`, `other` |

`property_type` sits at the edge of "stable vs mutable". It is shipped as
an enum because matching relies on hard equality and the set is small,
but we treat schema changes to it as a deliberate release event.

### 1.B Mutable lookup tables (Gate 4-0)

These are first-class tables with `id`, `created_at`, `deleted_at`,
RLS, and admin-controlled writes (no client DML). Values can be added
over time without a schema migration.

| Concept                | Proposed table        | Shape (proposed)                                                                                                                           |
|------------------------|-----------------------|---------------------------------------------------------------------------------------------------------------------------------------------|
| Location hierarchy     | `areas`               | `id uuid pk, parent_id uuid null, level enum('country','city','district','neighborhood'), name text, slug text, code text null, deleted_at` — hierarchical. Talep stores `preferred_area_ids[]` / `unwanted_area_ids[]`. Property stores a single `area_id` at the deepest known level. |
| Feature catalog        | `feature_tag`         | `id uuid pk, slug text unique, label text, category text, deprecated_at timestamptz null` — single shared catalog. Both Talep and Property reference these by `id` (or `slug` — decide at 4-0). Free text is **not** allowed in feature slots. |

Rationale: `areas` must grow as users discover gaps, and TR
neighborhood data is large/noisy; an enum is the wrong shape. The
feature catalog must allow ops to retire obsolete tags
(`deprecated_at`) without breaking historical rows.

### 1.C Drift control

Both sides (Talep and Property) reference the same enums and the same
lookup tables. Drift is the #1 matching risk. Mitigations:

- Pre-gate **4-0** locks §1.A enums + §1.B lookup tables (and seeds
  `areas` at province/district level) before either 4A or 4B opens.
- Static test in CI: every Talep/Property column that names a feature or
  area must reference the shared catalog/table, not a column-local enum
  or text field.

---

## 2. Gate 4A — Customer Request / Talep (design only)

### 2.1 Identity & tenancy
- Table proposed: `customer_requests` (a.k.a. "talep").
- `id uuid pk`.
- `workspace_id uuid not null` — tenant boundary.
- `customer_id uuid not null` — FK to `customers` (the existing Gate 3 row).
  One customer may have multiple open requests over time.
- `owner_user_id uuid not null` — the user this request belongs to.
  Defaults to the creating user. **Must be an active member of
  `workspace_id` at create time** (validated inside the create RPC).
- `visibility visibility not null default 'private'` — Gate 4 allowed
  values: `private`, `workspace`. See §1.A.
- `status` (enum): `open | matching | offer | won | lost | archived`.
- `created_at`, `updated_at`, `deleted_at`, `deleted_reason`.

### 2.2 Privacy model — Talep is owner-private from day one
- A Talep is **owner-private by default**, even inside a workspace with
  multiple members. This is the explicit shift from Gate 3.
- A Talep may link (`customer_id`) to a `customers` row that is
  workspace-readable under Gate 3 RLS. The Talep itself **remains
  private** regardless of the customer's visibility. Linkage is not
  leakage.
- Do **not** denormalize Talep budget, intent, summary, must-have/unwanted
  features, areas, or any other sensitive request field onto `customers`,
  `contacts`, `app_events.metadata`, or any other workspace-readable
  surface. The only fields that may surface workspace-side are: the
  existence of *some* request count is **not** allowed either (it leaks
  ownership patterns).
- Workspace membership alone does **not** grant read on a `private`
  Talep. Read requires owner OR `visibility='workspace'` OR an accepted
  share (Gate 4D, not enabled in Gate 4).
- `visibility='workspace'` grants **read only**. It does not grant
  edit/mutation. Edit remains owner-only unless a later explicit
  edit-permission rule is added (Gate 4D `permission='edit'` share).
- Trash is per-owner. A workspace admin does **not** see another owner's
  private trashed Talep.

### 2.3 Structured, matching-ready fields (no free text where avoidable)
- `op_type op_type not null`.
- `property_type property_type not null`.
- `room_count room_count[]` — multiple acceptable layouts.
- `budget_min numeric(14,2)`, `budget_max numeric(14,2)`, `currency currency_code`.
  Validation trigger (not CHECK): `budget_min <= budget_max` when both set.
- `preferred_area_ids uuid[]` — FK references validated at write time
  inside the RPC (Postgres can't FK an array; the RPC validates against
  the `areas` lookup table).
- `unwanted_area_ids uuid[]` — same shape, used as a hard exclude.
- `must_have_feature_ids uuid[]` — references `feature_tag`.
- `unwanted_feature_ids uuid[]` — references `feature_tag`.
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

### 2.6 Write surface — re-derive workspace and owner from the row
- `rpc_customer_request_create(_actor_user_id, _workspace_id, _payload jsonb)`
  - validates `_actor_user_id` is an active member of `_workspace_id`,
  - sets `owner_user_id = _actor_user_id` (creator-is-owner in v1),
  - validates the chosen `owner_user_id` is an active member of
    `_workspace_id` (redundant in v1 but enforced for future where
    create-on-behalf-of is enabled).
- `rpc_customer_request_update(_actor_user_id, _request_id, _patch jsonb)`
- `rpc_customer_request_change_status(_actor_user_id, _request_id, _to_status, _reason)`
- `rpc_customer_request_trash(_actor_user_id, _request_id, _reason)`
- `rpc_customer_request_restore(_actor_user_id, _request_id)`
- **Existing-row mutation rule (Codex clarification):** every
  mutating RPC except `_create` loads the target row first and derives
  `workspace_id` and `owner_user_id` from the stored row. It then
  authorizes against the derived values. **Caller-supplied
  `workspace_id` is never trusted for existing-row authorization.**
- Authorization predicate inside RPCs:
  - `_actor_user_id` is an active member of the row's `workspace_id`,
  - AND (`_actor_user_id = owner_user_id` OR an accepted share with
    `permission='edit'` exists (4D — not present in Gate 4)).
  - `visibility='workspace'` does **not** grant edit; it grants read.
- No `auth.uid()` inside the RPC body.

---

## 3. Gate 4B — Properties / Portfolios (design only)

### 3.1 Identity & tenancy
- Table proposed: `properties`.
- `id uuid pk`.
- `workspace_id uuid not null` — tenant boundary (billing/isolation).
- `owner_user_id uuid not null` — **NOT NULL**, no default-to-null escape.
  **Must be an active member of `workspace_id` at create time** (validated
  inside the create RPC).
- `visibility visibility not null default 'private'` — Gate 4 allowed
  values: `private`, `workspace`. `shared_link` / `public` are
  future-state only and are **not** added to the enum until a dedicated
  gate justifies them. See §1.A.
- **No `portfolio_id` column in Gate 4B v1.** Decision locked r3: a
  property *is* its own portfolio for now. Grouping/collections are
  deferred to a later gate. This drops one column, one FK, and
  removes any "portfolio owner vs property owner" ambiguity from v1.
- `created_at`, `updated_at`, `deleted_at`, `deleted_reason`.

### 3.2 Privacy model (the hard rule)
- Workspace membership alone **cannot** read a `private` property.
  This is the most important new invariant in Gate 4.
- Read predicate (intent, not SQL): `deleted_at IS NULL`
  AND `current_user_is_workspace_member(workspace_id)`
  AND (`owner_user_id = auth.uid()` OR `visibility = 'workspace'` OR
  accepted_share_exists [4D, not enabled in Gate 4]).
- `visibility='workspace'` grants **read only**. Edit remains owner-only.
  Workspace members cannot mutate another owner's property, even when
  it is workspace-readable. The only way to grant edit to another user
  is an accepted `resource_share` with `permission='edit'` in 4D.
- Trash is per-owner. Workspace admins see workspace-visible trashed rows
  only; never another owner's private trash.
- Platform admin: **no escape hatch**. Platform admin role does not
  appear in the read predicate or the mutation predicate.

### 3.3 Property basic fields
- `op_type op_type not null`.
- `property_type property_type not null`.
- `room_count room_count`.
- `area_id uuid not null` — deepest known node in the `areas` table.
- `address_text text null` — opaque string for owner-only display;
  excluded from non-owner share previews and from `app_events.metadata`.
- `gross_sqm int`, `net_sqm int`.
- `floor int`, `total_floors int`.
- `building_age_bucket building_age_bucket`.
- `price numeric(14,2)`, `currency currency_code`.
- `feature_ids uuid[]` — references `feature_tag`.

### 3.4 Property owner / malik info — inherits property privacy
- Embedded on `properties` for v1 (no separate `property_owners` table):
  - `malik_name text`
  - `malik_phone_e164 text`
  - `malik_email citext null`
  - `malik_relationship` (enum): `self | family | friend | client | other`
  - `malik_negotiation_note text null` — owner-only narrative.
- Malik PII inherits the property's privacy. If the property is private,
  malik fields are private. If the property is `visibility='workspace'`,
  malik fields are workspace-readable **only** to the extent the property
  row is readable — they are not promoted to a more public surface.
- The following must **never** appear in `app_events.metadata`:
  - `malik_name`, `malik_phone_e164`, `malik_email`,
    `malik_negotiation_note`, `address_text`,
  - `price`, `expected_price`, any negotiation note or free text,
  - any Talep field that classifies as sensitive (budget, must-haves,
    unwanted features, area preferences, purpose, follow-up timing).
- Share previews (Gate 4D, future) must omit all of the above. The
  preview surface is an explicit allow-list per resource type, defined
  alongside the share schema in 4D.
- If multi-malik becomes a real need, promote to `property_owners` in a
  later gate; the v1 single-malik shape does not block that migration.

### 3.5 Missing-information contract — locked v1 completeness allow-list
- `completeness_score smallint` (computed in the RPC at write time, not
  via a generated column — keeps logic versionable).
- **Locked v1 allow-list (r3).** Exactly these fields contribute to the
  v1 score. Adding or removing a field is a new release, not a runtime
  toggle:
  1. `op_type` (required) — 1 pt
  2. `property_type` (required) — 1 pt
  3. `room_count` (required unless `property_type` ∈ {`land`,`shop`,`office`}) — 1 pt
  4. `area_id` (required) — 1 pt
  5. `price` + `currency` together — 1 pt
  6. `gross_sqm` — 1 pt
  7. `feature_ids` non-empty — 1 pt
  8. `malik_phone_e164` — 1 pt
  Score is the count of satisfied items (0–8), stored as smallint.
- The matching engine downweights low-completeness properties; it does
  not exclude them. Threshold tuning is engine-side, not schema-side.
- Future gates may extend the allow-list, but Gate 4 ships the list
  above and only that list.

### 3.6 Matching-ready fields — explicit alignment with Talep
| Talep field                  | Property field            | Match style       |
|------------------------------|---------------------------|-------------------|
| `op_type`                    | `op_type`                 | hard equal        |
| `property_type`              | `property_type`           | hard equal        |
| `room_count[]`               | `room_count`              | membership        |
| `budget_min..max + currency` | `price + currency`        | range, **same-currency only in Gate 4 (locked r3 — no FX)**; cross-currency pairs surfaced as "not directly comparable" |
| `preferred_area_ids[]`       | `area_id` (and ancestors) | hierarchy match   |
| `unwanted_area_ids[]`        | `area_id` (and ancestors) | hard exclude      |
| `must_have_feature_ids[]`    | `feature_ids[]`           | subset            |
| `unwanted_feature_ids[]`     | `feature_ids[]`           | disjoint          |
| `min/max_area_sqm`           | `gross_sqm` / `net_sqm`   | range             |
| `building_age_buckets[]`     | `building_age_bucket`     | membership        |
| `floor_preference`           | `floor`                   | rule mapping      |

### 3.7 No map UI
- No lat/lng columns in Gate 4B. `areas` hierarchy is the only spatial
  surface. PostGIS is **not** introduced in 4B.
- Reason: lat/lng + map UI invites scope creep (drawing polygons, radius
  search, geocoding pipelines, signed map tiles). Defer to a dedicated
  gate after matching ships.

### 3.8 Write surface — re-derive workspace and owner from the row
- `rpc_property_create(_actor_user_id, _workspace_id, _payload jsonb)`
  - validates `_actor_user_id` is an active member of `_workspace_id`,
  - sets `owner_user_id = _actor_user_id` (creator-is-owner in v1),
  - validates `owner_user_id` is an active member of `_workspace_id`.
- `rpc_property_update(_actor_user_id, _property_id, _patch jsonb)`
- `rpc_property_change_visibility(_actor_user_id, _property_id, _to)`
  — `_to` may only be a Gate 4 enabled value (`private` or `workspace`).
- `rpc_property_trash(_actor_user_id, _property_id, _reason)`
- `rpc_property_restore(_actor_user_id, _property_id)`
- **Existing-row mutation rule:** every mutating RPC except `_create`
  loads the target row first and derives `workspace_id` and
  `owner_user_id` from the stored row, then authorizes against those
  derived values. Caller-supplied `workspace_id` is never trusted for
  existing-row authorization.
- Service-role only. No `auth.uid()` inside.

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
  -- OR EXISTS (accepted resource_share for current user)   -- 4D, NOT in Gate 4
)
```

**Trash read (RLS)**
- Owner: own trashed rows.
- Workspace admin: trashed rows where `visibility='workspace'` only.
- Nobody else.

**Write (RPC, never client DML)**
- RLS denies all direct writes from end-user roles.
- All mutations go through service-role RPCs, which check, against the
  row-derived `workspace_id` / `owner_user_id`:
  1. actor is an active member of the row's `workspace_id`,
  2. actor is `owner_user_id`
     (OR an accepted `resource_share` with `permission='edit'` — 4D only).
- `visibility='workspace'` is a **read** grant only; it does not satisfy
  the write predicate.

**Platform admin**
- No row in the predicate. Platform admin gets exactly the same access as
  any other user. CRM/property data is not a support surface.

### 4.1 Access matrix (Gate 4 enabled state)

R = read, W = write/mutate, "—" = denied.

| Caller                                     | private own row | private other-owner row | visibility='workspace' row | future accepted share (view) | future accepted share (edit) |
|--------------------------------------------|:---:|:---:|:---:|:---:|:---:|
| Owner of row                               | R+W | n/a | R+W | R+W | R+W |
| Non-owner active workspace member          |  —  |  —  | R   | n/a | n/a |
| Workspace admin (non-owner)                |  —  |  —  | R (+W only via share-edit, never via admin role) | n/a | n/a |
| Future accepted share — `permission=view`  | R (only for the shared row) | — (other rows) | n/a | R | — |
| Future accepted share — `permission=edit`  | R+W (only for the shared row) | — (other rows) | n/a | n/a | R+W |
| Platform admin                             |  —  |  —  |  —  |  —  |  —  |
| Authenticated non-member of workspace      |  —  |  —  |  —  |  —  |  —  |
| Anonymous                                  |  —  |  —  |  —  |  —  |  —  |

Notes:
- "Workspace admin (non-owner)" is **not** elevated. Admin role only
  affects workspace-management surfaces (members, billing, settings),
  not CRM/property row access. The only way an admin reads another
  owner's private row is via an accepted share, same as any user.
- "Future accepted share" rows are documented for design continuity;
  they are **not** enabled in Gate 4 because `resource_shares` does not
  exist yet.

### 4.2 UI honesty (cross-reference, no UI changes here)

- Solo workspace (`workspaces.is_personal = true AND member_count = 1`)
  may surface "My contacts" / "My customers". This is honest because
  the owner is the only possible reader.
- Multi-member workspaces must **not** imply that contacts/customers are
  private. Gate 3 `contacts` and `customers` remain workspace-readable
  (any active workspace member can read every active contact/customer
  in the workspace). UI copy must reflect that.
- Note for product/UX docs: Gate 3 `contacts`/`customers` stay
  workspace-readable until a future migration adds
  `owner_user_id` + `visibility` to those tables (deferred; not in
  Gate 4). New Gate 4 entities (`customer_requests`, `properties`,
  `portfolios`) are owner-private from day one.

---

## 5. Matching readiness (Gate 7 preview)

- Rule-based matcher (no AI) can handle every row in §3.6 today, given
  the shared enums in §1.A and shared lookup tables in §1.B. This is the
  reason §1 must be locked before 4A/4B SQL.
- AI-assisted matching (Gate 9) is layered on top to reason about:
  - free-text narrative (from Customer Memory / Property Memory, Gate 4C),
  - intent inference (e.g. "wants a quiet street" → feature heuristics),
  - tie-breaking when rule-based returns many candidates.
- **Access invariant (Codex clarification):** the matcher must only return
  a `(request, property)` pair when the caller can read **both** sides
  under §4. This is enforced by running the matcher under the caller's
  RLS context, not as service role. A service-role matcher would leak
  private properties.
- **No-leak invariant:** the matcher must not expose the *existence* of
  inaccessible rows. Specifically forbidden in any matcher response,
  count, badge, or hint surface:
  - "N more results hidden" counters that include inaccessible rows,
  - aggregate score distributions computed over inaccessible rows,
  - per-property snippets, addresses, prices, or malik info for
    inaccessible properties,
  - per-Talep budget, must-have, or area summaries for inaccessible
    requests,
  - explanation strings that reference field values of an inaccessible
    row,
  - any "matched X but you don't have access" toast.
- Counts, scores, and explanations are computed **only over rows the
  caller can read on both sides**. Inaccessible pairs are not counted,
  not scored, not summarized, not hinted.

---

## 6. Notes / Memory boundary

- **Forbidden in Gate 4A/4B**: no `notes text`, no `description text`,
  no `internal_comment text` on `contacts`, `customers`,
  `customer_requests`, or `properties`. (No `portfolios` table exists in
  Gate 4B per §3.1 r3 lock.)
- **Gate 4C (later, separate plan)** introduces:
  - `customer_memory` — structured slots only
    (e.g. `motivation`, `objections`, `decision_makers`, `timeline_notes`)
    plus a single `ai_summary text` field.
  - `property_memory` — same shape (e.g. `seller_motivation`,
    `negotiation_history`, `viewing_notes`, `ai_summary`).
- **No free-text journal / raw notes column in 4C (locked r3).** A
  free-form running journal is explicitly not a Gate 4C feature.
- Free-form activity notes (call logs, meeting notes, owner-written
  narrative bound to a single interaction) belong in **Gate 5
  Activities**, which will define its own safety/visibility model and
  its own PII allow-list. They do not get a back-door into 4A/4B/4C.
- Memory tables inherit the **same** owner-private RLS as their parent
  row. Workspace membership alone does not read another owner's memory.
- `ai_summary` is generated server-side, never accepts client-supplied
  text directly. This is the prompt-injection boundary.

---

## 7. Future sharing readiness (Gate 4D, not now)

- Schema-compatible decisions taken now so 4D is additive:
  - `visibility` enum is currently `private | workspace` only. A future
    `shared` value will be added in 4D when `resource_shares` exists.
    No "reserved but unused" values are added now, to avoid the
    appearance that a code path treats `shared` as live.
  - **Generic `resource_shares` table (locked r3).** Single table keyed
    on `(resource_type, resource_id, shared_with_email)`. RLS is
    expressed via helper functions per `resource_type`.
  - **v1 scope of `resource_shares`: `resource_type='property'` only.**
    Talep sharing is deferred. A per-type `property_shares` table is
    **not** created; if Codex later objects to the generic shape, we
    revisit.
  - `permission`: `view | edit`. `status`: `pending | accepted | revoked`.
- Deferred until 4D scope opens:
  - share-by-email UX,
  - pending-invite discovery,
  - revocation UI,
  - email notification on share,
  - share preview field allow-lists (must explicitly exclude all PII
    listed in §3.4).
- **Rate limits (locked r3):** Gate 4 CRUD on requests/properties does
  not need heavy rate limits yet; document the posture in the RPC docs
  but enforce only basic abuse guards. **`share.create` and any AI call
  must be rate-limited** when 4D and the AI gates ship.
- **Never** in Gate 4 or 4D: public share links, unauthenticated read
  URLs. A future public-listing gate is a separate decision.

---

## 8. Test matrix (must be green before each gate closes)

| # | Scenario | Expected |
|---|---|---|
| T1  | Owner reads own private property | allowed |
| T2  | Workspace member (non-owner) reads private property | **denied** |
| T2a | Workspace member (non-owner) tries to **mutate** private property | **denied** |
| T2b | Workspace member (non-owner) tries to **mutate** workspace-visible property they don't own | **denied** (workspace grants read only) |
| T3  | Workspace member reads `visibility='workspace'` property | allowed |
| T4  | Platform admin reads any other user's private property | **denied** |
| T4a | Platform admin mutates any other user's property | **denied** |
| T5  | Non-member of workspace reads any property in that workspace | **denied** |
| T5a | Anonymous reads any property | **denied** |
| T6  | Accepted share (view) reads shared property | allowed (4D — not in Gate 4) |
| T7  | Revoked share reads shared property | **denied** |
| T8  | Owner trashes own private property; owner sees in trash | allowed |
| T9  | Workspace admin sees other owner's private trash | **denied** |
| T10 | Workspace admin sees `visibility='workspace'` trash | allowed |
| T11 | Restore by non-owner of private row | **denied** |
| T12 | Create property with `owner_user_id` not a member of `workspace_id` | **denied by RPC** |
| T13 | Update property where caller passes a different `workspace_id` than the row's stored value | **ignored**; RPC re-derives from the row and authorizes accordingly |
| R1  | Owner reads own private Talep | allowed |
| R1a | Owner mutates own private Talep | allowed |
| R2  | Workspace member (non-owner) reads other owner's private Talep | **denied** |
| R2a | Workspace member (non-owner) reads a Talep linked to a customer they can read | **denied** (linkage is not leakage) |
| R2b | Workspace member (non-owner) tries to mutate workspace-visible Talep | **denied** (read-only grant) |
| R3  | Talep privacy survives status change | allowed/denied unchanged from §4 |
| R4  | Workspace member listing customers sees customer row but does **not** see private Talep count, budget, or summary | pass |
| M1  | Matcher returns pair where caller can read both sides | allowed |
| M2  | Matcher hides property the caller can't read, even if request matches | **filtered out** |
| M3  | Matcher hides request the caller can't read | **filtered out** |
| M4  | Matcher response includes a "N more hidden" counter computed over inaccessible rows | **forbidden** (fail) |
| M5  | Matcher returns a per-property snippet/explanation for an inaccessible property | **forbidden** (fail) |
| M6  | Matcher returns aggregate scores computed over inaccessible rows | **forbidden** (fail) |
| A1  | `app_events.metadata` for property create contains `malik_name`/`malik_phone_e164`/`malik_email`/`malik_negotiation_note`/`address_text` | **forbidden** (fail) |
| A2  | `app_events.metadata` for property create contains `price` or any negotiation note / free text | **forbidden** (fail) |
| A3  | `app_events.metadata` for Talep create contains `budget_min`/`budget_max`/feature/area/purpose payload | **forbidden** (fail) |
| A4  | `app_events.metadata` for trash contains `reason`, no row body | pass |
| W1  | Direct client DML on `properties` / `customer_requests` | **denied by RLS** |
| W2  | RPC called with mismatched `_actor_user_id` vs caller JWT | **rejected** (server fn validates before RPC call) |
| W3  | RPC called by non-member of workspace | **denied inside RPC** |
| W4  | `rpc_property_change_visibility` called with `_to='shared'` in Gate 4 | **denied** (value not enabled) |

---

## 9. Recommended file / doc layout (when implementation starts)

Planning / reference (now):
- `docs/architecture/gate4-planning-pack.md` ← this file
- `docs/architecture/solo-first-and-gate4-properties-plan.md` (existing)

Future SQL gates (do not create yet):
- `docs/gate4-0-migrations/` — shared enums (§1.A), `areas` + `feature_tag` lookup tables (§1.B), `app_events` metadata allow-list
- `docs/gate4a-migrations/` — `customer_requests` table, RLS, RPCs, app_events check
- `docs/gate4b-migrations/` — `properties`, `portfolios`, RLS, RPCs, app_events check
- `docs/gate4c-migrations/` — `customer_memory`, `property_memory`
- `docs/gate4d-migrations/` — `resource_shares`, share RPCs, `visibility='shared'` enablement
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

**Recommendation: split 4A and 4B into separate SQL gates, with §1
(shared vocabulary) as its own pre-gate (4-0).**

Rationale:
- Enum/lookup drift is the #1 matching risk. A pre-gate (4-0) that lands
  enums + `areas` + `feature_tag` alone is small, low-risk, and unblocks
  both 4A and 4B in parallel.
- 4A (`customer_requests`) and 4B (`properties`) each carry their own
  RLS surface, their own RPCs, their own test matrix. Combining them
  into one SQL gate creates a single large migration that is harder to
  review and harder to roll back.
- 4A is smaller and reuses more of the Gate 3 contact/customer surface.
  Shipping 4A first validates the owner-private RLS pattern on a smaller
  table before applying it to properties.

Proposed order:
1. **Gate 4-0** — shared enums (§1.A) + `areas` + `feature_tag` lookups
   (§1.B) + `app_events` metadata allow-list.
2. **Gate 4A** — `customer_requests` (SQL, RPCs, server fns, UI).
3. **Gate 4B** — `properties` + `portfolios` (SQL, RPCs, server fns, UI).
4. **Gate 4C** — memory tables.
5. **Gate 4D** — `resource_shares` + sharing UX + enable `visibility='shared'`.
6. **Gate 5+** — activities, photos, matching, AI.

If timeline pressure forces a merge, merge **4-0 + 4A**, never 4A + 4B.

---

## 11. Risks

- **R1 Enum/lookup drift** if 4A and 4B are designed independently.
  Mitigation: Gate 4-0 above.
- **R2 PII leakage via `app_events.metadata`** — easy to regress.
  Mitigation: explicit allow-list per event type, enforced by a CHECK on
  the event-type → metadata schema, with a static test that scans the
  RPCs for forbidden keys (malik PII, address, price, Talep budget /
  feature / area payload).
- **R3 Trash visibility asymmetry** — owners can lose visibility into
  rows a workspace admin trashed for them. Mitigation: workspace admin
  cannot trash a `private` row owned by someone else; restrict in RPC.
- **R4 Matcher bypassing RLS / leaking existence** — if the matcher runs
  as service role, or surfaces counts/scores over inaccessible rows, it
  leaks private data. Mitigation: matcher runs under caller RLS;
  counters, scores, snippets, and "hidden result exists" hints are
  computed strictly over caller-readable rows on both sides (§5).
- **R5 Map / lat-lng creep** — strong product pull to add a map. Holding
  the line in 4B until matching ships is a deliberate choice; revisit
  in a dedicated gate.
- **R6 Multi-malik demand** — single embedded malik is a v1 simplification.
  If we discover real multi-malik needs mid-gate, we pause and promote
  to `property_owners` rather than bolt on more `malik2_*` columns.
- **R7 Free-text re-introduction** — every gate review must reject any
  `notes`/`description`/`comment text` field added to 4A/4B tables.
  Memory tables (4C) are the only sanctioned place for narrative.
- **R8 Currency / FX (resolved r3)** — Gate 4 does **not** do live FX.
  Currency is stored as entered. Rule-based matching compares same
  currency only; cross-currency pairs are surfaced as "not directly
  comparable" rather than scored against a snapshot. No FX snapshot
  table is created in Gate 4. Re-opens when a future gate justifies it.
- **R9 Workspace-id spoofing on update** — caller-supplied `workspace_id`
  on mutating RPCs is an authorization bypass risk if used for the auth
  check. Mitigation: §2.6 / §3.8 re-derive rule, plus tests T13.
- **R10 Visibility enum creep** — adding `shared` / `shared_link` /
  `public` "for future use" creates code paths that may behave as if the
  value is live. Mitigation: enum stays at `private | workspace` until
  the gate that actually implements the new value (Codex clarification).
- **R11 Linked-customer leakage** — workspace-readable customers must
  not expose private Talep rows linked to them (count, budget, summary,
  feature/area set). Mitigation: tests R2a and R4.

---

## 12. Open questions — all resolved (r3)

All previously-open items are now locked. Recorded here for traceability;
the body of the doc has been updated to reflect each lock.

| # | Question | Locked decision |
|---|---|---|
| 1 | `portfolios` in 4B or 4D? | **Neither in Gate 4.** No separate portfolio entity; a property is its own portfolio for now (§3.1). Collections deferred. |
| 2 | `areas` seed strategy | **Mutable hierarchical table.** Seed at country / province / district. Mahalle/neighborhood added later or manually. **No map, no PostGIS.** (§1.B) |
| 3 | `feature_tag` reference style | **UUID FK internally, indexed `slug` kept for stable UI/import use.** Slug is **not** the only primary reference. (§1.B) |
| 4 | Multi-malik in v1 | **Single embedded malik only.** Multi-owner deferred. (§3.4) |
| 5 | FX policy | **No live FX in Gate 4.** Currency stored as entered. Rule-based matching is same-currency only; cross-currency pairs are "not directly comparable". No FX snapshot table. (R8, §3.6 note) |
| 6 | Completeness scoring | **Locked v1 allow-list (8 items, §3.5).** May evolve in later releases, never dynamically during Gate 4. |
| 7 | Customer Memory shape (4C) | **Structured slots + single `ai_summary`.** No raw free-text journal. Free-form activity notes belong in Gate 5 Activities with its own safety model. (§6) |
| 8 | `resource_shares` naming | **Generic `resource_shares` table.** v1 supports `resource_type='property'` only. No `property_shares` per-type table unless Codex later objects. (§7) |
| 9 | Rate limits on CRUD | **Documented posture, not enforced for Gate 4 CRUD.** `share.create` (4D) and AI calls (Gate 8/9) **must** be rate-limited when they ship. (§7) |
| 10 | `app_events` PII allow-list ownership | **Dedicated doc:** `docs/gate4-security/event-metadata-allowlist.md`. Created alongside this revision; populated during Gate 4-0 SQL plan. |

---

## 13. Readiness for Gate 4-0 review-only SQL planning

With r3, every blocking decision is locked. The Gate 4-0 review-only
SQL plan (`docs/gate4-0-sql-plan/README.md`) covers:

- `CREATE TYPE` drafts for §1.A enums.
- `CREATE TABLE` drafts for `areas` and `feature_tag` (§1.B), including
  RLS sketch and admin-only-write rule.
- Helper-function reuse from Gate 1–3
  (`current_user_is_workspace_member`, etc.).
- Drift-control test scaffolding.
- Seed strategy for `areas` (country/province/district) and an initial
  `feature_tag` catalog.
- An explicit "not in this gate" section: no Talep table, no Property
  table, no malik fields, no `app_events.metadata` CHECK (the
  allow-list doc lands here but the CHECK lands with Gate 4A/4B).

After Gate 4-0 SQL plan is accepted, Gate 4A migration work opens.

Stop here. No implementation.

---

# Revision r4 — Codex modeling tightening (review-only patch)

Status: **review only**. r4 is a forward patch over r3. Where r4
disagrees with earlier sections, r4 wins; earlier text is preserved
for diff context. No SQL, no migrations, no implementation.

Sections touched: §3.1 (shared vocabulary), §3.3 (areas), §3.5
(completeness), §6 (PII / event metadata), §11 (tests), §12 (locked
decisions). The matching SQL-level details live in
`docs/gate4-0-sql-plan/README.md` r4 §1–§14.

## r4 §A. Enum vs lookup re-split

Hard Postgres enums in Gate 4-0 are **only** the four control/protocol
values:

- `op_type` ∈ {`sale`, `rent`}
- `visibility` ∈ {`private`, `workspace`} (no `shared`/`shared_link`/`public`)
- `area_level` ∈ {`country`, `province`, `district`} (no `neighborhood`)
- `currency_code` ∈ {`TRY`, `USD`, `EUR`, `GBP`}

Product taxonomy is moved to lookup tables (not enums):

- `property_type`, `room_count`, `purpose`, `building_age_bucket`,
  `floor_preference` → rows in a single generic `vocabulary_terms`
  table keyed by `category`.
- `feature_tag` stays as its own lookup table (distinct lifecycle).
- `areas` stays hierarchical (country/province/district only in v1).

Rule: hard enums are **additive-only** after apply; rename/remove
requires a dedicated migration gate. Product taxonomy may evolve via
admin RPC without a schema migration (rows are `deprecated_at`, never
hard-deleted).

## r4 §B. Areas uniqueness & hierarchy invariants

Uniqueness is enforced via two **partial unique indexes** rather than
a coalesced single index:

- root: UNIQUE `(level, slug)` WHERE `parent_id IS NULL AND deleted_at IS NULL`.
- child: UNIQUE `(parent_id, level, slug)` WHERE `parent_id IS NOT NULL AND deleted_at IS NULL`.

Hierarchy trigger enforces: country ⇒ parent NULL; province ⇒
country parent; district ⇒ province parent; no neighborhood; no cycles;
no active child under a deleted parent; cannot soft-delete a parent
that still has active children.

## r4 §C. Seed manifest

Areas/feature_tag/vocabulary seed files carry a manifest:
`seed_source`, `source_version`, `source_url`, `checksum_sha256`,
`slug_strategy`, `province_code_field`, `generated_at`,
`generator_script`. Seed RPC behavior: insert missing; update only
safe label/code metadata; deprecate-with-reason only when the manifest
lists explicit removals; never hard delete; idempotent on re-run.

## r4 §D. RLS posture (vocabulary tables)

- `authenticated`: SELECT active rows only. No write policy → writes
  denied by default.
- `anon`: no policy on any vocabulary table → denied for everything.
- Writes happen only via service-role admin RPCs that verify
  `is_platform_admin(_actor_user_id)`.

## r4 §E. Arrays warning (forward-looking, not decided in 4-0)

4A/4B references to **sets** of `area_id` / `feature_tag_id` /
`vocabulary_terms.id` must explicitly choose between:

- join tables (preferred — FK integrity, indexable, RLS-friendly), or
- `uuid[]` columns with validation triggers / RPC existence checks.

Silent adoption of array columns in 4A/4B is not allowed.

## r4 §F. Event metadata allow-list — forbidden-key additions

Patch to `docs/gate4-security/event-metadata-allowlist.md` §3:
add the following forbidden keys/patterns (also forbidden as nested
paths). Gate 4-0 itself does not change the `app_events` CHECK; the
allow-list doc owns the contract; 4A/4B migrations apply the CHECK.

- generic raw payloads: `payload`, `input`, `output`, `old`, `new`,
  `before`, `after`, `record`, `row`, `patch`, `data`
- AI surfaces: `prompt`, `completion`, `ai_summary`
- address fragments: `address_text`, `address`, `street`,
  `building_no`, `apartment_no`, `postal_code`, `lat`, `lng`,
  `latitude`, `longitude`
- financials: `price`, `expected_price`, `asking_price`,
  `negotiated_price`, `budget`, `budget_min`, `budget_max`, `rent`,
  `deposit`
- malik / contact PII: `malik_name`, `malik_phone`,
  `malik_phone_e164`, `malik_email`, `malik_relationship_note`,
  `malik_negotiation_note`, `phone`, `phone_e164`, `email`,
  `display_name`, `full_name`, `first_name`, `last_name`,
  `company_name`
- free-text narrative: `notes`, `description`, `comment`,
  `internal_comment`, `summary`, `journal`, `body`, `text`,
  `message`, `negotiation_history`, `viewing_notes`

Gate 4-0 emits no business events. The static scan AE-1/AE-2 lands
with 4A/4B alongside the per-event CHECK.

## r4 §G. Tests — Gate 4-0 acceptance set

Authoritative list lives in `docs/gate4-0-sql-plan/README.md` r4 §6
(V-1..V-18, V-A1/A2, V-W1/W2, V-S1/S2, V-E1/E2). Highlights:

- no Talep table, no Property table created by 4-0;
- `visibility` has only `private`/`workspace`; no `shared*`/`public`;
- `area_level` has only `country`/`province`/`district`; no
  `neighborhood`;
- duplicate root country slug rejected; duplicate child slug under
  same parent rejected; same child slug under different parents
  allowed;
- invalid country/province/district parent relationships rejected;
- `authenticated` can read active vocabulary only; `anon` denied;
  `authenticated` cannot insert/update/delete vocabulary;
  service-role admin seed writes succeed;
- `app_events` CHECK unchanged in 4-0.

## r4 §H. Readiness

With r4 applied here and in the Gate 4-0 SQL plan, the Gate 4-0
**review-only migration docs are ready to be drafted**. No SQL is
applied yet. Gate 4A and Gate 4B do not start until Gate 4-0 is
merged and seeded.

Stop here. No implementation.

