# Gate 4A Planning — Customer Request / Talep (REVIEW ONLY)

Status: **Plan only.** No SQL, no migrations, no RLS, no RPC, no UI, no implementation.
Gate 4-0 is closed and provides the vocabulary/areas/feature_tag/enums substrate this plan depends on.

---

## 1. Purpose

A **Talep** (customer_request) represents **what a customer is looking for**, in a structured, matching-ready shape.

- It is **structured**: enums + lookup-table FKs + join tables, not prose.
- It is **matching-ready**: every selectable field is something the future matcher can filter on.
- It is **not** a free-form notes table. No `description`, no `summary`, no `ai_summary`, no `journal` in Gate 4A.
- It is **owner-private from day one**. Workspace-wide read is opt-in via `visibility`; edit never leaks beyond the owner.

Out of scope for 4A:
- Customer Memory (Gate 4C).
- Activity notes / timeline (Gate 5).
- Properties + matching engine (Gate 4B and later).
- Any seeded vocabulary content (separate seed PR).

---

## 2. Ownership / privacy model

Tenant + actor boundaries:

- `workspace_id uuid not null` — tenant boundary. Matches Gate 3 conventions.
- `owner_user_id uuid not null` — the agent/user who owns this Talep.
  - **Invariant (create time):** `owner_user_id` MUST be an active member of `workspace_id`.
    Enforced inside the service-role RPC (loaded-row authorization pattern), not via FK to `auth.users`.
- `visibility public.visibility not null default 'private'`
  - `'private'` → only owner can read.
  - `'workspace'` → all active workspace members can **read** (read-only); only the owner can mutate.
- Platform admins have **no data escape hatch** on customer_requests. No `current_user_is_platform_admin()` branch in `customer_requests` SELECT policies.
- `contacts` and `customers` keep their existing Gate 3 workspace-readable posture (transitional). Joining a Talep to a workspace-readable customer must **not** widen Talep visibility — RLS on `customer_requests` is the sole gate for Talep fields.
- Linking a private Talep to a workspace-readable customer MUST NOT leak any Talep field via:
  - views/joins that bypass `customer_requests` RLS,
  - aggregate helpers that count Talep per customer for non-owners,
  - search/match helpers that surface Talep IDs or any Talep column to non-owners.

---

## 3. Relationships

- `customer_id uuid not null references public.customers(id)` (logical; FK enforcement decided at SQL-plan stage).
  - Talep without a customer is **not allowed** in 4A. (If anonymous inbound requests appear later, revisit.)
- **One customer ↔ many Talep:** allowed. A customer can have multiple active requests
  (e.g. one `sale` search and one `rent` search, or two budget bands).
  - Uniqueness constraint: none on `(customer_id, op_type)` in 4A. Re-evaluate after first real usage data.
- **Trash/restore propagation when the linked customer is trashed:**
- **Trash/restore propagation when the linked customer is trashed — separation of concerns:**
  - **Core `customer_requests` RLS is purely about Talep access.** Owner can still read their own Talep even when the linked customer is trashed. Workspace-visible Talep remain workspace-visible. Linked-customer trash does NOT auto-trash Talep, does NOT mutate `customer_requests.deleted_at`, and does NOT remove owner access.
  - **Default-list filtering is a separate concern**, implemented in list/query helpers (server functions or views used by lists), NOT in core RLS. Default lists MAY hide Talep whose linked customer is trashed; a trash/archive view can opt in to showing them.
  - Restore of the customer makes its Talep visible in default lists again automatically; Talep `deleted_at` was never touched.
  - Hard-delete of a customer is blocked while non-trashed Talep exist (enforced in customer trash/purge RPC, not in 4A scope — flagged as cross-gate dependency for the future customer purge workflow).
- **No denormalization onto `customers`:** do NOT copy `budget_*`, `op_type`, `purpose_*`, area preferences, feature preferences, or summary text onto `customers`. Those live only on `customer_requests` and its join tables.

---

## 4. Fields (logical, not SQL)

All references below are to Gate 4-0 substrate.

### 4.1 customer_requests (core row)

| Field | Type (logical) | Notes |
|---|---|---|
| `id` | uuid (extensions.gen_random_uuid()) | PK |
| `workspace_id` | uuid not null | tenant |
| `owner_user_id` | uuid not null | private-by-default owner |
| `visibility` | `public.visibility` not null default `'private'` | private \| workspace |
| `customer_id` | uuid not null | links to `public.customers(id)` |
| `op_type` | `public.op_type` not null | sale \| rent |
| `currency_code` | `public.currency_code` not null | hard enum |
| `budget_min` | numeric(14,2) null | nullable; both null = "no budget specified" |
| `budget_max` | numeric(14,2) null | CHECK: if both set, `budget_min <= budget_max` |
| `min_gross_sqm` | int null | optional |
| `max_gross_sqm` | int null | CHECK: if both set, `min_gross_sqm <= max_gross_sqm` |
| `status` | `public.vocabulary_terms.slug` (FK) in category `customer_request_status` | lookup, not enum; see §4.4 for category setup |
| `created_at` / `updated_at` | timestamptz not null default now() | `updated_at` via `private.tg_set_updated_at()` |
| `created_by` / `updated_by` | uuid not null | written by RPC |
| `deleted_at` / `deleted_by` / `purge_after` | nullable | mirrors Gate 3 trash pattern |

Hard enums used: `public.op_type`, `public.currency_code`, `public.visibility` (all from Gate 4-0).
Lookup-table fields used: `status` (new category, see §4.4), plus all join-table targets below.

**Deferred out of 4A (explicitly removed from core row):**
- `urgency` — deferred to a future activity / follow-up / customer-memory gate. No `vocabulary_terms.category='urgency'` is introduced in 4A.
- `follow_up_cadence_days` — deferred to Gate 5 (Activities / Agenda / Follow-ups). Follow-up cadence does not live on Talep.

### 4.2 Join tables (preferred over `uuid[]`)

Rationale: FK integrity, deprecation handling on vocabulary, per-row constraints (e.g. UNIQUE), indexable, and PII-safe analytics. `uuid[]` is rejected in 4A.

| Join table | Columns | Purpose |
|---|---|---|
| `customer_request_areas_preferred` | `(request_id, area_id, weight smallint default 0)` PK `(request_id, area_id)` | preferred areas |
| `customer_request_areas_excluded` | `(request_id, area_id)` PK `(request_id, area_id)` | unwanted areas |
| `customer_request_property_types` | `(request_id, term_id)` PK; `term_id` FK to `vocabulary_terms` filtered to `category='property_type'` | property types |
| `customer_request_room_counts` | `(request_id, term_id)` PK; `vocabulary_terms.category='room_count'` | room count buckets |
| `customer_request_purposes` | `(request_id, term_id)` PK; `vocabulary_terms.category='purpose'` | purposes (residence, investment, …) |
| `customer_request_building_age_prefs` | `(request_id, term_id)` PK; `vocabulary_terms.category='building_age'` | building age buckets |
| `customer_request_floor_prefs` | `(request_id, term_id)` PK; `vocabulary_terms.category='floor_preference'` | floor preferences |
| `customer_request_features_required` | `(request_id, feature_tag_id)` PK | must-have feature tags |
| `customer_request_features_excluded` | `(request_id, feature_tag_id)` PK | unwanted feature tags |

Per-table invariants (to be enforced at SQL-plan stage):
- `preferred ∩ excluded = ∅` for both areas and features. Enforcement is **defense-in-depth**:
  - RPC MUST reject any payload that yields overlap (primary gate).
  - DB-level backstop MUST exist as well — a trigger or, where practical, a partial unique / `EXCLUDE` constraint that fails the transaction if `preferred ∩ excluded ≠ ∅` for a given `request_id`. RPC-only enforcement is not acceptable long-term because future RPCs / admin paths could bypass it.
- Soft-deleted/`deprecated_at`-flagged vocabulary/area/feature rows MUST NOT be insertable as new preferences (enforced in RPC; deprecated-status backstop covered in §4.4).
- Join tables enforce parent-row visibility via RLS — see §6.2 for the explicit predicate choice and constraints.

### 4.3 Explicitly NOT in 4A

- `notes`, `description`, `summary`, `ai_summary`, `journal`, `internal_note`, `customer_memory`, free-text comments. → Gate 4C / Gate 5.
- `urgency` (any form). → future activity/follow-up/customer-memory gate.
- `follow_up_cadence_days`, follow-up scheduling, agenda. → Gate 5.
- Match results cache. → Gate 4B+.
- Attachments. → later.

### 4.4 New vocabulary category: `customer_request_status` (Gate 4A pre-migration)

`status` on `customer_requests` is a lookup, not an enum, because the business will iterate on it. Gate 4-0 did **not** ship a `customer_request_status` category, and the Gate 4-0 `vocabulary_terms_category_chk` does **not** include it. Therefore Gate 4A SQL MUST, **before** the `customer_requests` table references it:

1. **Deliberately alter `public.vocabulary_terms_category_chk`** to add `'customer_request_status'` to the allowed category set. This is an intentional Gate 4A pre-migration, not an accidental reference to a nonexistent category. The migration file must be ordered to run before `customer_requests` creation.
2. **Seed the initial status slugs** in the Gate 4A seed/admin step (separate seed PR, not in the schema migration):
   - `open` — active search
   - `paused` — temporarily on hold
   - `fulfilled` — customer found a match (final)
   - `cancelled` — customer abandoned the search (final)

   These are the proposed minimal slugs. Better minimal alternatives may be substituted at seed-PR review; the schema does not depend on the specific slugs, only on the category existing.
3. **Deprecation rule:** rows where `vocabulary_terms.deprecated_at IS NOT NULL` for category `customer_request_status` MUST NOT be assignable as a **new** status via the RPC. Existing rows that already carry a now-deprecated status remain valid until the owner changes them. Enforced in `server_gate4a_customer_request_set_status`.
4. The `customer_requests.status` FK/CHECK must require the referenced term to belong to `category='customer_request_status'` (e.g. via composite FK `(slug, category)` or a validation trigger — decided at SQL-plan stage).

### 4.5 Required relationships (confirmed)

- `customer_id` is **NOT NULL** in 4A. Every Talep is linked to an existing customer. Unlinked / anonymous inbound requests are deferred to a future inbound-lead gate and are not modeled here.
- **Multiple active Talep per customer are allowed.** No uniqueness constraint on `(customer_id, op_type)` or `(customer_id, status)` in 4A. One customer may have, for example, both a `sale` search and a `rent` search, or two simultaneous open `sale` searches with different budgets.


---

## 5. Join-table vs array decision

**Decision: join tables for every multi-valued field.** `uuid[]` is not used in 4A.

Reasons:
- FK enforcement against `areas`, `vocabulary_terms`, `feature_tag`.
- Automatic exclusion of deprecated/soft-deleted vocab via SELECT predicates and RPC checks.
- Per-pair metadata (e.g. `weight` for preferred areas) without schema churn.
- Indexable both directions: `(request_id)` for fetch, `(area_id)` / `(term_id)` / `(feature_tag_id)` for reverse lookups by future matcher.
- Avoids the validation-trigger debt that `uuid[]` always brings.

If a future field is genuinely set-typed, immutable, and validated by a hard enum (not a lookup), an array MAY be reconsidered with explicit justification. Not in 4A.

---

## 6. RLS / RPC model

### 6.1 SELECT predicates (customer_requests)

Two policies, both `authenticated`:

```
-- private read
USING (
  deleted_at IS NULL
  AND visibility = 'private'
  AND owner_user_id = auth.uid()
  AND current_user_is_workspace_member(workspace_id)
)

-- workspace-visible read
USING (
  deleted_at IS NULL
  AND visibility = 'workspace'
  AND current_user_is_workspace_member(workspace_id)
)
```

- No platform-admin SELECT branch.
- A `_trash` SELECT policy (workspace admins only) MAY be added for parity with Gate 3, but only after owner trash semantics are settled. Defaulting **off** in 4A plan.

### 6.2 SELECT predicates (join tables)

Join-table RLS MUST run in **invoker context**. It MUST NOT use a `SECURITY DEFINER` helper that bypasses `customer_requests` RLS to "check existence" — that would silently leak existence/visibility of private parent rows through the join tables.

Two acceptable shapes (Gate 4A SQL docs MUST pick exactly one and run the full join-table test set against the actual chosen shape):

**Option A — delegate to parent RLS via invoker-context EXISTS:**

```
USING (
  EXISTS (
    SELECT 1 FROM public.customer_requests r
    WHERE r.id = request_id
    -- r is filtered by customer_requests RLS in invoker context;
    -- if the caller cannot see r, EXISTS is false.
  )
)
```

This relies on the parent SELECT policy being evaluated in the same invoker context — verified by tests, not assumed.

**Option B — mirror the parent visibility predicate explicitly on each join table:**

```
USING (
  EXISTS (
    SELECT 1 FROM public.customer_requests r
    WHERE r.id = request_id
      AND r.deleted_at IS NULL
      AND (
        (r.visibility = 'private' AND r.owner_user_id = auth.uid()
           AND current_user_is_workspace_member(r.workspace_id))
        OR
        (r.visibility = 'workspace'
           AND current_user_is_workspace_member(r.workspace_id))
      )
  )
)
```

This duplicates predicate logic but is robust if any future helper or view changes invoker context. SQL docs MUST justify the choice.

Either way:
- No `SECURITY DEFINER` "is_visible(request_id)" helper that returns true without re-checking visibility.
- Join tables MUST have their own SELECT policy explicitly (not relying on table-default-deny + an implicit assumption).
- Every join table MUST have parent-row visibility tests in the V-set (see §8).


### 6.3 No client DML

- `INSERT / UPDATE / DELETE` are **revoked** from `anon` and `authenticated` on `customer_requests` and every `customer_request_*` join table.
- All mutations go through service-role RPCs.

### 6.4 Service-role RPC surface (signatures only, no bodies)

All RPCs are `SECURITY DEFINER`, `SET search_path = ''`, take an explicit `_actor_user_id uuid`, and follow the loaded-row authorization pattern (existing-row mutations load the row, derive `workspace_id`/`owner_user_id`/`visibility` from it, and authorize from the loaded values — never from `auth.uid()` inside the body).

- `server_gate4a_customer_request_create(_actor_user_id, _workspace_id, _customer_id, _payload jsonb) returns jsonb`
- `server_gate4a_customer_request_update(_actor_user_id, _request_id, _payload jsonb) returns jsonb`
- `server_gate4a_customer_request_set_visibility(_actor_user_id, _request_id, _visibility public.visibility) returns jsonb`
- `server_gate4a_customer_request_set_status(_actor_user_id, _request_id, _status_slug text) returns jsonb`
- `server_gate4a_customer_request_trash(_actor_user_id, _request_id, _reason trash_reason) returns jsonb`
- `server_gate4a_customer_request_restore(_actor_user_id, _request_id) returns jsonb`
- Pref-set mutators (idempotent set-replace, validated against active vocab):
  - `server_gate4a_customer_request_set_areas(_actor_user_id, _request_id, _preferred uuid[], _excluded uuid[]) returns jsonb`
  - `server_gate4a_customer_request_set_property_types(...)`, `_room_counts`, `_purposes`, `_building_age_prefs`, `_floor_prefs`
  - `server_gate4a_customer_request_set_features(_actor_user_id, _request_id, _required uuid[], _excluded uuid[]) returns jsonb`

(Arrays here are RPC inputs only — they do not become storage shape; the RPC writes to join tables.)

Authorization rules inside RPC bodies (all enforced server-side, never delegated to RLS for writes):
- Caller membership: `_actor_user_id` must be active member of the loaded `workspace_id`.
- Mutation: only `owner_user_id = _actor_user_id` may mutate. Workspace members with `visibility='workspace'` get read access via RLS but are rejected here.
- Create: `owner_user_id` defaults to `_actor_user_id`; must be active member at create time.
- Visibility change: owner only.
- Vocabulary inputs: every referenced `area_id`/`term_id`/`feature_tag_id` must exist and be non-deprecated/non-deleted at write time.
- Preferred ∩ excluded must be empty.
- Customer link: customer must be in the same `workspace_id` and not trashed.

---

## 7. app_events

### 7.1 Event types (proposed)

- `customer_request.created`
- `customer_request.updated`
- `customer_request.visibility_changed`
- `customer_request.status_changed`
- `customer_request.trashed`
- `customer_request.restored`
- `customer_request.areas_set`
- `customer_request.features_set`
- `customer_request.vocab_set` (single event for property_type/room_count/purpose/building_age/floor, with `field` in metadata)

`app_events.event_type` CHECK constraint is **not** changed in 4-0 / 4A by this plan; addition of these strings to the allowlist is part of the Gate 4A SQL PR, not now.

### 7.2 Metadata allow-list (PII-safe, tightened)

Strict rule: **counts and field names only**. No data values from the Talep payload, no vocabulary values, no PII. The only vocabulary value permitted is the `status` slug (and only because status slugs are intentionally safe, low-cardinality, and already business-public).

Allowed keys only:

- `request_id` (uuid)
- `customer_id` (uuid)
- `visibility_from`, `visibility_to` (enum value of `public.visibility`)
- `status_from_slug`, `status_to_slug` (vocab slug for `customer_request_status` only — explicitly allowed)
- `field` (string label only, for `vocab_set`: e.g. `"property_type"`, `"room_count"`)
- `count_added`, `count_removed` (small ints) — counts only, never values
- `trash_reason` (enum value of `trash_reason`)

Explicitly **forbidden** in metadata:
- `budget_min`, `budget_max`, any numeric budget value
- `currency_code`, `op_type`, and any other Talep enum value (drop from allow-list — counts/field-name only)
- area IDs, area names, area slugs
- feature tag IDs / labels / slugs
- vocabulary term IDs / labels / slugs for property_type / room_count / purpose / building_age / floor (slugs included)
- `min_gross_sqm`, `max_gross_sqm`, any numeric area value
- any free text, note, description, summary
- phone numbers, email addresses, names of customers/contacts
- raw row dumps, full payloads, JSON snapshots, diffs of payloads

---

## 8. Tests (V-set for Gate 4A SQL PR — listed, not run now)

Owner / visibility / membership:
- T-1 Owner can SELECT own private Talep.
- T-2 Owner can UPDATE own Talep.
- T-3 Non-owner workspace member CANNOT SELECT another owner's `private` Talep.
- T-4 Non-owner workspace member CAN SELECT `workspace`-visible Talep.
- T-5 Non-owner workspace member CANNOT UPDATE `workspace`-visible Talep (no client DML + RPC rejects non-owner).
- T-6 Non-member of workspace CANNOT SELECT any Talep in that workspace, regardless of visibility.
- T-7 Platform admin CANNOT SELECT another workspace's Talep (no admin escape hatch in customer_requests RLS).

Linked-customer trash semantics (RLS vs default-list separation):
- T-8a Owner CAN still SELECT own Talep when the linked customer is trashed (core RLS unaffected).
- T-8b Workspace-visible Talep remain SELECT-able by workspace members when the linked customer is trashed (core RLS unaffected).
- T-8c Linked-customer trash does NOT mutate `customer_requests.deleted_at`.
- T-8d Default-list helper (the documented list query/server fn) EXCLUDES Talep whose linked customer is trashed.
- T-8e A trash/archive view (if shipped) CAN opt in to including them; documented separately.

Linkage / leakage:
- T-9 Joining a `workspace`-readable customer to a `private` Talep does not expose Talep fields to non-owner workspace members via any provided view/helper.
- T-10 No helper/view exposes per-customer Talep counts to non-owners of private Talep (count leakage check).
- T-11 No helper (search, match preview) returns Talep IDs or columns to non-owners of private Talep.

DML lockdown:
- T-12 Direct `INSERT`/`UPDATE`/`DELETE` from `authenticated` on `customer_requests` is denied.
- T-13 Direct DML on every `customer_request_*` join table from `authenticated` is denied (one assertion per join table).

Join-table parent visibility (one matrix per join table — areas_preferred, areas_excluded, property_types, room_counts, purposes, building_age_prefs, floor_prefs, features_required, features_excluded):
- T-14a Owner sees join-table rows for own `private` parent.
- T-14b Non-owner workspace member CANNOT see join-table rows for another owner's `private` parent.
- T-14c Workspace member CAN see join-table rows only when the parent's `visibility = 'workspace'`.
- T-14d Non-member of the parent's workspace CANNOT see join-table rows under any visibility.

Vocab integrity & overlap:
- T-15 RPC rejects deprecated/soft-deleted area / vocabulary_term / feature_tag references.
- T-16a RPC rejects `preferred ∩ excluded ≠ ∅` for both areas and features.
- T-16b DB-level backstop (trigger or constraint) rejects `preferred ∩ excluded ≠ ∅` even when DML is forced via service-role bypassing the RPC.
- T-17 RPC rejects `budget_min > budget_max` and `min_gross_sqm > max_gross_sqm`.
- T-18 RPC rejects creating a Talep where `owner_user_id` is not an active member of `workspace_id`.
- T-19 RPC rejects linking a customer from a different workspace, or a trashed customer.

Status / category integrity:
- T-20 Migration ordering: `vocabulary_terms_category_chk` includes `'customer_request_status'` BEFORE `customer_requests` table is created (asserted by inspecting the applied migration set, not by SQL alone).
- T-21 RPC rejects assigning a `vocabulary_terms` row whose `category <> 'customer_request_status'` as `status`.
- T-22 RPC rejects assigning a `vocabulary_terms` row with `deprecated_at IS NOT NULL` as a NEW status (assignment); existing rows already carrying a now-deprecated status remain readable and are not auto-changed.

Events / PII:
- T-23 `app_events.event_type` CHECK allow-list includes ONLY the new `customer_request.*` event types from §7.1 (no accidental additions, no unrelated event types added in the same migration).
- T-24 `app_events` rows for `customer_request.*` contain only keys from the §7.2 allow-list.
- T-25 No event row contains budget values, area/feature/vocab values (other than the explicitly-allowed status slug), currency or op_type values, gross sqm values, free text, phone, email, or customer/contact names.

---

## 9. Open questions (need decisions before Gate 4A SQL docs)

Resolved by this patch:

- ~~`status` source of truth~~ — **resolved:** lookup table with new `customer_request_status` category added by Gate 4A pre-migration (§4.4).
- ~~`urgency`~~ — **resolved: deferred** out of 4A.
- ~~`follow_up_cadence_days`~~ — **resolved: deferred** to Gate 5.
- ~~Trash semantics on linked customer trash~~ — **resolved:** core RLS unaffected; default-list filtering only (§3, T-8a..e).
- ~~Multiple active Talep per `(customer_id, op_type)`~~ — **resolved:** no uniqueness constraint in 4A (§4.5).
- ~~`customer_id` required~~ — **resolved:** NOT NULL in 4A (§4.5).

Still open for Codex / product before SQL docs:

1. **Join-table RLS shape**: §6.2 Option A (delegate to parent RLS) vs Option B (mirror predicate). SQL docs must pick one; recommendation pending Codex preference.
2. **`_trash` SELECT policy for workspace admins on `customer_requests`**: include in 4A, or defer until owner trash UX exists?
3. **Currency mismatch with workspace default `currency`**: allow freely, warn at RPC, or reject? Plan currently allows freely; matcher will handle conversions later.
4. **`weight` on `customer_request_areas_preferred`**: keep now or defer? Adding later requires backfill; keeping it cheap if scoped `smallint default 0`.
5. **FK target for `owner_user_id` / `created_by` / `updated_by`**: per workspace convention, no FK to `auth.users`. Confirm same approach here.
6. **`vocab_set` event granularity**: one consolidated event per pref-set call (current plan) vs per-category events.
7. **DB-level overlap backstop shape (T-16b)**: trigger vs partial-unique/EXCLUDE constraint. SQL docs must pick one and prove it.
8. **Initial `customer_request_status` slugs**: confirm `open / paused / fulfilled / cancelled` or propose better minimal set.


---

## 10. Out-of-scope reminders

- No SQL written.
- No migration files.
- No RLS, RPC, or server-function code.
- No UI.
- No seed data.
- Gate 4-0 substrate untouched (`areas`, `vocabulary_terms`, `feature_tag`, enums, `private.tg_set_updated_at`).
- `app_events` CHECK untouched in this plan.
- `contacts` / `customers` Gate 3 RLS/RPC untouched.

Stop here. Awaiting Codex review before drafting Gate 4A SQL docs.
