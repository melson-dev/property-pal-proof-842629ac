# Gate 3 — Contacts & Customers Foundation (REVIEW-ONLY)

Status: **review-only**. No SQL applied. No UI. No properties. No billing/AI/PDF/admin. Gate 4 not started.

This document proposes the data model, RLS posture, helpers, soft-delete approach, search strategy, audit-event taxonomy, and test plan for the Contacts & Customers foundation. Implementation will only proceed after explicit approval and answers to the open questions in §9.

---

## 1. Proposed tables

Two canonical tables plus one join. All live in `public`.

### 1.1 `contacts` — canonical person/company record

The single source of truth for PII. A contact is a **person or a company**, scoped to a workspace. Customers/leads/assignees/owners all reference `contacts.id`.

Rationale: keeping PII in one table avoids duplicating phone/email across `customers`, future `tenants`, future `agents_external`, etc., and gives a single surface for GDPR/KVKK erasure later.

### 1.2 `customers` — CRM lifecycle record (lead → customer)

A `customer` is a **workspace's relationship with a contact**, with lifecycle status, source, assignment, and pipeline metadata. One contact can be a customer in multiple workspaces (different relationship per workspace). Within a single workspace, `(workspace_id, contact_id)` is unique.

> Naming: we deliberately use one table `customers` with a `status` column that includes `lead`, rather than a separate `leads` table. A "lead" is just an early-stage customer; splitting them creates painful row migrations on conversion. This matches the Gate 1 plan language ("customers/leads").

### 1.3 `contact_tags` — optional, deferred

Tagging is **out of scope** for Gate 3. Listed here only to make clear it is intentionally deferred to a later micro-gate. No table created now.

---

## 2. Fields and constraints

### 2.1 `public.contacts`

| column              | type                          | null | default                       | notes |
|---------------------|-------------------------------|------|-------------------------------|-------|
| `id`                | uuid                          | no   | `extensions.gen_random_uuid()`| PK |
| `workspace_id`      | uuid                          | no   | —                             | FK → `workspaces(id)` ON DELETE RESTRICT |
| `kind`              | `contact_kind` enum           | no   | `'person'`                    | `'person' | 'company'` |
| `display_name`      | text                          | no   | —                             | length 1..200, computed by app, stored for search/sort |
| `first_name`        | text                          | yes  | —                             | length ≤ 100; only meaningful when `kind='person'` |
| `last_name`         | text                          | yes  | —                             | length ≤ 100; only meaningful when `kind='person'` |
| `company_name`      | text                          | yes  | —                             | length ≤ 200; only meaningful when `kind='company'` (or person's employer) |
| `primary_email`     | citext                        | yes  | —                             | normalized lower; format check |
| `primary_phone_e164`| text                          | yes  | —                             | normalized to E.164 (`^\+[1-9]\d{6,14}$`) |
| `primary_phone_raw` | text                          | yes  | —                             | what user typed; for display/debug |
| `notes`             | text                          | yes  | —                             | length ≤ 4000; PII — never logged |
| `search_tsv`        | tsvector                      | yes  | —                             | populated by trigger; see §6 |
| `search_normalized` | text                          | yes  | —                             | Turkish-folded concat for trigram; see §6 |
| `created_at`        | timestamptz                   | no   | `now()`                       | |
| `updated_at`        | timestamptz                   | no   | `now()`                       | bump via trigger |
| `created_by`        | uuid                          | yes  | —                             | auth.uid() at insert; nullable for service-role/system creates |
| `updated_by`        | uuid                          | yes  | —                             | auth.uid() at update |
| `deleted_at`        | timestamptz                   | yes  | —                             | NULL = active; non-NULL = trashed |
| `deleted_by`        | uuid                          | yes  | —                             | actor who trashed |
| `purge_after`       | timestamptz                   | yes  | —                             | scheduled hard-delete eligibility (future workflow) |

Constraints:
- CHECK `kind in ('person','company')`
- CHECK `length(display_name) between 1 and 200`
- CHECK `primary_email is null or primary_email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'`
- CHECK `primary_phone_e164 is null or primary_phone_e164 ~ '^\+[1-9]\d{6,14}$'`
- CHECK `kind <> 'person' or (company_name is not null) or (first_name is not null or last_name is not null)` — a person must have at least one name field, but may also carry company_name (employer)
- CHECK `kind <> 'company' or company_name is not null`
- Validation **trigger** (not CHECK) for any time-based rules (e.g. `purge_after > deleted_at`) — per project convention.

Indexes:
- `(workspace_id) WHERE deleted_at is null`
- `(workspace_id, lower(display_name)) WHERE deleted_at is null`
- `(workspace_id, primary_email) WHERE deleted_at is null and primary_email is not null`
- `(workspace_id, primary_phone_e164) WHERE deleted_at is null and primary_phone_e164 is not null`
- GIN `(search_tsv)`
- GIN `(search_normalized gin_trgm_ops)` (requires `pg_trgm`; already enabled by Gate 1 extensions migration — to be confirmed in §9 Q1)
- `(workspace_id, deleted_at)` for trash listing

Uniqueness:
- No hard unique on email/phone. Duplicates happen in CRM (shared family phone, role mailbox). Surface "possible duplicate" in UI later, but do not block writes.

### 2.2 `public.customers`

| column              | type                              | null | default                       | notes |
|---------------------|-----------------------------------|------|-------------------------------|-------|
| `id`                | uuid                              | no   | `extensions.gen_random_uuid()`| PK |
| `workspace_id`      | uuid                              | no   | —                             | FK → `workspaces(id)` ON DELETE RESTRICT |
| `contact_id`        | uuid                              | no   | —                             | FK → `contacts(id)` ON DELETE RESTRICT; **same workspace** enforced by trigger |
| `status`            | `customer_status` enum            | no   | `'lead_new'`                  | see §2.3 |
| `source`            | `customer_source` enum            | no   | `'unknown'`                   | see §2.4 |
| `channel`           | text                              | yes  | —                             | free-form sub-channel (e.g. specific campaign name, ≤100 chars) |
| `assigned_to`       | uuid                              | yes  | —                             | workspace member responsible. **Workflow only. Not authorization.** |
| `owner_user_id`     | uuid                              | yes  | —                             | optional separate "account owner"; same scope rule as assigned_to. Workflow only. |
| `pipeline_stage`    | text                              | yes  | —                             | reserved for future kanban; ≤50 chars. No enum yet to avoid early lock-in. |
| `last_activity_at`  | timestamptz                       | yes  | —                             | denormalized; updated by future activity triggers |
| `created_at`        | timestamptz                       | no   | `now()`                       | |
| `updated_at`        | timestamptz                       | no   | `now()`                       | |
| `created_by`        | uuid                              | yes  | —                             | |
| `updated_by`        | uuid                              | yes  | —                             | |
| `deleted_at`        | timestamptz                       | yes  | —                             | |
| `deleted_by`        | uuid                              | yes  | —                             | |
| `purge_after`       | timestamptz                       | yes  | —                             | |

Constraints:
- UNIQUE `(workspace_id, contact_id) WHERE deleted_at is null` — one active customer record per contact per workspace
- Trigger: `contact_id`'s workspace must equal `customers.workspace_id`
- Trigger: if `assigned_to is not null`, that user must be a member of `workspace_id` (via `private._internal_is_workspace_member`). Same for `owner_user_id`. Enforced at write time only — membership loss does **not** retroactively null the field; it is a soft signal handled by the UI later.

Indexes:
- `(workspace_id, status) WHERE deleted_at is null`
- `(workspace_id, assigned_to) WHERE deleted_at is null`
- `(workspace_id, last_activity_at desc) WHERE deleted_at is null`
- `(workspace_id, deleted_at)` for trash listing
- `(contact_id)` for reverse lookup

### 2.3 `customer_status` enum

Lifecycle, ordered by intent. Final set TBD in §9 Q3; proposed:

```
lead_new          -- just captured, untouched
lead_contacted    -- outreach attempted
lead_qualified    -- meets ICP
lead_unqualified  -- explicitly disqualified (kept for analytics)
customer_active   -- has an active relationship / deal / property mandate
customer_inactive -- past customer, no current engagement
archived          -- explicitly archived by user (separate from soft-delete)
```

Not in enum (handled elsewhere): `deleted` (use `deleted_at`), `do_not_contact` (will be a separate boolean on `contacts`, deferred to consent micro-gate).

### 2.4 `customer_source` enum

```
unknown
manual
website_form
referral
phone_inbound
walk_in
import
marketplace        -- e.g. sahibinden, hepsiemlak (real-estate-flavored but generic enough)
social_media
partner
```

`channel` (text) carries the specific sub-channel (campaign id, marketplace listing id, referrer name).

---

## 3. RLS model

RLS enabled on **both** tables. **Platform admin is NOT in any CRM policy.** This is the key Gate 3 invariant.

### 3.1 `contacts` policies

- `contacts_select`: `to authenticated using ( deleted_at is null and public.current_user_is_workspace_member(workspace_id) )`
- `contacts_select_trash`: `to authenticated using ( deleted_at is not null and public.current_user_has_min_workspace_role(workspace_id, 'admin') )` — only workspace admins/owners see trash.
- `contacts_insert`: `to authenticated with check ( public.current_user_has_min_workspace_role(workspace_id, 'agent') and created_by = auth.uid() )`
- `contacts_update`: `to authenticated using ( deleted_at is null and public.current_user_has_min_workspace_role(workspace_id, 'agent') ) with check ( public.current_user_has_min_workspace_role(workspace_id, 'agent') and updated_by = auth.uid() )`
- **No DELETE policy.** Hard delete is not available to clients. Soft-delete is an UPDATE that sets `deleted_at`; restore is an UPDATE that clears it. Both require ≥ admin (see §5).

### 3.2 `customers` policies

Same shape as `contacts`:
- `customers_select`: member, not trashed
- `customers_select_trash`: workspace admin, trashed
- `customers_insert`: ≥ agent, `created_by = auth.uid()`
- `customers_update`: ≥ agent, not trashed
- **No DELETE policy.**

### 3.3 What's intentionally NOT in the policies

- ❌ `OR public.current_user_is_platform_admin()` — explicitly excluded per Gate 3 brief. Platform admin uses service-role + audited admin endpoints (future gate) for support access; they do not silently appear in workspace listings.
- ❌ `assigned_to = auth.uid()` as a gating clause. Assignment is **workflow**, not authorization. A workspace member sees all workspace contacts/customers regardless of assignment.
- ❌ Viewer-write. Viewers (`workspace_role = 'viewer'`) can SELECT but not INSERT/UPDATE.

### 3.4 Role matrix

| role     | select active | select trash | insert | update | trash (soft-delete) | restore | hard delete |
|----------|---------------|--------------|--------|--------|---------------------|---------|-------------|
| viewer   | ✅            | ❌           | ❌     | ❌     | ❌                  | ❌      | ❌          |
| agent    | ✅            | ❌           | ✅     | ✅     | ❌                  | ❌      | ❌          |
| admin    | ✅            | ✅           | ✅     | ✅     | ✅                  | ✅      | ❌          |
| owner    | ✅            | ✅           | ✅     | ✅     | ✅                  | ✅      | ❌          |
| platform admin | ❌ (by design) | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ (only via audited future workflow) |

---

## 4. Helper functions

Add **two** small SECURITY DEFINER helpers in `private` with `public` wrappers, matching Gate 1 conventions.

### 4.1 `private._internal_contact_in_workspace(_contact_id uuid, _workspace_id uuid) returns boolean`

Used by the cross-workspace integrity trigger on `customers` (ensures `customers.contact_id` belongs to the same `workspace_id`). SQL `stable`, `security definer`, `search_path = ''`. Returns true iff a contact row exists with that id and workspace_id and `deleted_at is null`.

### 4.2 `private._internal_user_is_active_workspace_member(_user_id uuid, _workspace_id uuid) returns boolean`

Thin alias that re-uses existing `private._internal_is_workspace_member`. Listed so the assignment trigger has a clear named dependency. May be skipped if we just call the existing helper directly — TBD in §9 Q4.

### 4.3 Triggers (not exposed)

- `contacts_set_audit_fields_biud` — sets `updated_at = now()`, `updated_by = auth.uid()` on UPDATE; on INSERT sets `created_at`, `created_by`. Bypassed (`created_by` may stay NULL) when run by service-role with no JWT.
- `contacts_search_refresh_biud` — recomputes `display_name` (if not provided), `search_tsv`, `search_normalized`. See §6.
- `customers_set_audit_fields_biud` — same as above.
- `customers_validate_contact_workspace_biud` — calls `private._internal_contact_in_workspace`; raises if mismatch.
- `customers_validate_assignment_biud` — verifies `assigned_to` / `owner_user_id` are workspace members.
- Trash guards on both tables: forbid UPDATE that would change `deleted_at` unless caller has ≥ admin (enforced in trigger because RLS UPDATE policy can't distinguish "edit fields" vs "trash"). See §5.

---

## 5. Soft-delete / trash approach

- `deleted_at` / `deleted_by` / `purge_after` on both tables.
- "Trash" = `deleted_at is not null`.
- Active-list policies filter `deleted_at is null`. Trash-list policies require admin.
- **No client DELETE.** Soft-delete is a normal UPDATE, but a BEFORE UPDATE trigger checks: if `OLD.deleted_at is null and NEW.deleted_at is not null` (trashing), or `OLD.deleted_at is not null and NEW.deleted_at is null` (restoring), require `public.current_user_has_min_workspace_role(workspace_id, 'admin')` OR service-role (no `auth.uid()`).
- `purge_after` is set by server logic, not client. Hard-delete is a future server-only workflow (already referenced in `docs/gate1-future-deletion-workflow.md`); Gate 3 does not implement it.
- Customers trash is independent of contacts trash. Trashing a contact does NOT auto-trash customers; we surface it in UI later. Trashing must not violate the unique `(workspace_id, contact_id) where deleted_at is null` constraint — trashing the customer frees that slot for a new active customer record, which is the desired behavior.

---

## 6. Search strategy (Turkish names / phones / emails)

Turkish search is the hard part: `İ/i/I/ı`, `Ş/ş`, `Ğ/ğ`, `Ü/ü`, `Ö/ö`, `Ç/ç`. Postgres `lower()` is locale-broken for Turkish in the default collation; `İ`→`i̇` (with combining mark). We use a two-layer approach.

### 6.1 Layer A — `tsvector` for tokenized prefix search

- `search_tsv` = `to_tsvector('simple', coalesce(display_name,'') || ' ' || coalesce(company_name,'') || ' ' || coalesce(primary_email,'') || ' ' || coalesce(primary_phone_e164,''))`
- Use `'simple'` config (not `'turkish'`) to avoid stemming surprises on proper nouns. Query with `plainto_tsquery('simple', q)` + `:*` for prefix.

### 6.2 Layer B — folded text + `pg_trgm` for fuzzy / accent-insensitive

- `search_normalized` = lowercased Turkish-folded concat of name + email + phone-digits. Folding rules:
  - `İ`→`i`, `I`→`i`, `ı`→`i`, `Ş`→`s`, `ş`→`s`, `Ğ`→`g`, `ğ`→`g`, `Ü`→`u`, `ü`→`u`, `Ö`→`o`, `ö`→`o`, `Ç`→`c`, `ç`→`c`
  - then `lower()`
  - strip all non-alphanumeric from a phone-only copy and append (so `+90 532 ...` is also searchable as digit-run)
- Implemented in a SQL function `private._internal_tr_fold(text) returns text` (immutable). Trigger writes it on insert/update.
- GIN trigram index on `search_normalized` → supports `ILIKE '%...%'` and `% similarity` queries.
- Query path (server-side later): fold input the same way, do `search_normalized ILIKE '%' || folded || '%'`.

### 6.3 Phone

- Always store E.164 in `primary_phone_e164`. Search either by exact match (cheap index hit) or via `search_normalized` (because we appended the digit run).
- Server normalizes input before storing; client never sets `primary_phone_e164` directly. Decision on normalizer (libphonenumber-js vs hand-rolled TR-only) → §9 Q5.

### 6.4 Email

- Stored in `citext` so case-insensitive equality is free. Also included in `search_normalized`.

---

## 7. `app_events` integration

Extend the `event_type` CHECK on `public.app_events` (currently storage-only). Two options in §9 Q6:

- **Option A (preferred):** add new event_type values directly to the existing CHECK constraint.
- **Option B:** drop the CHECK and replace with an allow-list table.

Either way, Gate 3 will introduce these event types:

| event_type                  | subject_type | metadata keys (allow-listed)                                    | issuer | strictness |
|-----------------------------|--------------|------------------------------------------------------------------|--------|------------|
| `contact.created`           | `contact`    | `kind`                                                           | server fn | best-effort |
| `contact.updated`           | `contact`    | `changed_fields` (array of column names; **never values**)       | server fn | best-effort |
| `contact.trashed`           | `contact`    | `reason` (enum: `user_request`, `merge`, `duplicate`, `other`)   | server fn | best-effort |
| `contact.restored`          | `contact`    | —                                                                 | server fn | best-effort |
| `customer.created`          | `customer`   | `status`, `source`, `contact_id`                                 | server fn | best-effort |
| `customer.updated`          | `customer`   | `changed_fields`                                                 | server fn | best-effort |
| `customer.status_changed`   | `customer`   | `from_status`, `to_status`                                       | server fn | best-effort |
| `customer.assigned`         | `customer`   | `from_assignee`, `to_assignee`                                   | server fn | best-effort |
| `customer.trashed`          | `customer`   | `reason`                                                         | server fn | best-effort |
| `customer.restored`         | `customer`   | —                                                                 | server fn | best-effort |

Rules:
- **No PII in metadata.** Never log names, emails, phones, notes. Only IDs, enums, and column-name lists.
- All events go through `recordEventBestEffort` (per Gate 2B taxonomy). No bearer credentials are issued in CRM flows yet, so `recordEventStrict` is not needed in Gate 3.
- `actor_user_id` = `auth.uid()`; `workspace_id` = the record's workspace.

---

## 8. Test plan

All tests run in dev only, via the existing Vitest harness (`src/lib/tests/`).

### 8.1 RLS — visibility (G3-T1..T12)

- T1: agent in ws A inserts contact → visible to themself
- T2: agent in ws A inserts contact → invisible to member of ws B
- T3: viewer in ws A → can SELECT, cannot INSERT, cannot UPDATE
- T4: agent in ws A → can INSERT and UPDATE active rows
- T5: anon → 0 rows for SELECT, denied for INSERT/UPDATE
- T6: platform admin (with no membership in ws A) → **0 rows visible** from `contacts`/`customers` in ws A. This is the critical Gate 3 invariant.
- T7: trash row not visible via default `contacts_select` to agent
- T8: trash row visible via `contacts_select_trash` to workspace admin
- T9: trash row NOT visible via `contacts_select_trash` to agent (insufficient role)
- T10: viewer cannot see trash
- T11–T12: same matrix for `customers`

### 8.2 RLS — writes (G3-T13..T22)

- T13: insert with `created_by != auth.uid()` → denied (WITH CHECK)
- T14: update without bumping `updated_by = auth.uid()` → denied
- T15: client `DELETE` on contacts → denied (no policy)
- T16: agent attempts to set `deleted_at` → trigger raises (needs admin)
- T17: admin sets `deleted_at` → success, `deleted_by` set
- T18: admin restores (`deleted_at = null`) → success
- T19: agent attempts to set `purge_after` → denied
- T20: customer insert with `contact_id` from another workspace → trigger raises
- T21: customer insert with `assigned_to` who is not a workspace member → trigger raises
- T22: unique `(workspace_id, contact_id) where deleted_at is null` — second active customer for same contact → constraint violation; after trashing the first, second insert succeeds

### 8.3 Search (G3-T23..T32)

- T23: insert contact "İrem Şahin" → search "irem sahin" hits
- T24: search "IREM" hits same contact
- T25: search "şahin" and "sahin" both hit
- T26: insert contact with phone `+905321234567` → search `0532 123 45 67` hits (via digit folding)
- T27: search by partial email prefix `ire` hits
- T28: company contact "Çiğdem Gayrimenkul A.Ş." → search "cigdem" hits
- T29: tsv prefix `sah:*` hits "Şahin"
- T30: trashed contacts excluded from active search
- T31: search scoped to workspace (no leak across workspaces)
- T32: trigram similarity finds "Mehemt" → "Mehmet" within threshold (decision on threshold deferred; just verify the index is used via `EXPLAIN`)

### 8.4 Audit events (G3-T33..T40)

- T33–T40: every server function emits the right event_type, correct workspace/actor, only allow-listed metadata keys, and **no PII strings appear in the row** (assert by regex on the JSON).

### 8.5 Constraints (G3-T41..T48)

- T41: `display_name` length 0 → rejected
- T42: bad email format → rejected
- T43: bad phone format (not E.164) → rejected
- T44: `kind='person'` with no name fields → rejected
- T45: `kind='company'` with null `company_name` → rejected
- T46: status not in enum → rejected
- T47: source not in enum → rejected
- T48: `purge_after < deleted_at` → trigger raises

### 8.6 Linter & posture

- Run `supabase linter` after migration; expect 0 new findings.
- Re-run Gate 2 storage import-boundary tests to confirm no regressions.

---

## 9. Open questions (must answer before writing SQL)

1. **`pg_trgm` & `citext` extensions.** Gate 1 `0001_extensions_and_schemas.sql` should be checked. If `pg_trgm` and `citext` are not already enabled, Gate 3 will add `create extension if not exists` for both, in the `extensions` schema, in a leading sub-migration. Confirm this is OK.
2. **`contacts` vs separate `companies` table.** Proposal merges person+company into one `contacts` table with a `kind` discriminator. Alternative is two tables (`contacts`, `companies`) and a join (`contact_company_links`). Confirm the single-table approach.
3. **`customer_status` enum values.** Confirm the §2.3 list, or trim/extend.
4. **Helper #4.2 redundancy.** Skip `_internal_user_is_active_workspace_member` and call existing `_internal_is_workspace_member` directly? Default = skip.
5. **Phone normalizer.** Server-side normalization choice:
   - (a) `libphonenumber-js` (bundle cost ~140 KB, correct globally), OR
   - (b) hand-rolled TR-only normalizer (`+90` default, strip non-digits, validate length).
   Default proposal = (b) for now, with a TODO to switch to (a) when we go multi-region.
6. **`app_events.event_type` allow-list mechanism.** Option A (extend CHECK) vs Option B (allow-list table). Default = A — minimal change, matches current Gate 2 posture.
7. **`owner_user_id` on `customers`.** Keep it now, or defer until we actually have an "owner ≠ assignee" workflow? Default proposal = keep the column NULL-able and don't expose it in UI yet; cheaper than adding it later.
8. **Soft-delete cascade.** When a contact is trashed, should related active customers be auto-trashed? Default proposal = **no auto-cascade**; surface a warning in UI later and let the user trash the customer explicitly. Confirm.
9. **`do_not_contact` / consent flags.** Out of scope for Gate 3? Default = yes, out of scope; goes in a later "consent & communication preferences" micro-gate.
10. **Platform-admin access path.** Confirm that platform-admin CRM access will go through a **future** audited server function (logged to `platform_admin_audit`) rather than any RLS escape hatch. Gate 3 ships with **zero** platform-admin visibility into CRM data.

---

## 10. Risks & mitigations

| risk | mitigation |
|------|------------|
| Platform admin accidentally gets CRM visibility via copy-pasted policy template | Explicit Gate 3 test T6; PR checklist item; this README's §3.3 |
| Turkish case-folding wrong → search misses for "İrem" | Custom `_internal_tr_fold` + trigram index; tests T23–T28 |
| Cross-workspace contact reuse via `customers.contact_id` | `_internal_contact_in_workspace` trigger; test T20 |
| Assignment used as authorization in future code | Documented here (§3.3); future RLS PRs must not reference `assigned_to` in `using`/`with check` |
| Hard delete leaked into client | No DELETE policy; trigger blocks `deleted_at` toggles for non-admin; tests T15–T18 |
| PII leaked into `app_events.metadata` | Allow-listed keys per event type (§7); test T33–T40 asserts no PII regex match |
| Soft-delete breaks unique customer constraint | Partial unique index `where deleted_at is null`; test T22 |
| Future hard-delete workflow forgets `purge_after` semantics | `purge_after` already reserved; linked to `docs/gate1-future-deletion-workflow.md` |
| Enum churn (`customer_status`) requires painful ALTER TYPE | Lock the set in §9 Q3 before applying; add new values via additive migrations only |
| `search_tsv` / `search_normalized` triggers slow bulk inserts | Acceptable for foreseeable volume; revisit when bulk import gate lands |

---

## 11. Out of scope (explicit non-goals for Gate 3)

- ❌ Properties / listings tables
- ❌ Deals / pipeline kanban behavior
- ❌ Activities / notes / tasks tables
- ❌ Tags
- ❌ Merge / dedupe workflow
- ❌ Bulk import
- ❌ Consent / DNC flags
- ❌ Any UI
- ❌ Billing, AI, PDF, admin panel, support UI
- ❌ Storage policy changes
- ❌ Hard-delete workflow (already deferred per `docs/gate1-future-deletion-workflow.md`)
- ❌ Platform-admin CRM access path (separate audited gate later)

---

**Next step:** answer §9 open questions. After approval, Gate 3 will be split into:
- 3A — extensions + enums + tables + indexes + triggers
- 3B — RLS policies + grants
- 3C — `app_events` event_type extension + server functions for create/update/trash/restore (with audit)
- 3D — runtime test suite G3-T1..T48
