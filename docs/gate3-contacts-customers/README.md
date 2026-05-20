# Gate 3 — Contacts & Customers Foundation (REVIEW-ONLY, v6 patch)

Status: **review-only, v6**. No SQL applied. No UI. No properties. No billing/AI/PDF/admin. Gate 4 not started.

v6 delta vs v5 (per Codex review):
- **Transactional-RPC implementation rule (mandatory).** `SELECT ... FOR UPDATE` only protects against races when it runs in the **same DB transaction** as the mutation it guards. A TanStack server function that issues `supabaseAdmin.from(...).select()` followed by `supabaseAdmin.from(...).update()` runs them as **two separate PostgREST requests in two separate transactions** — the row lock is released immediately after the SELECT, and the race protection is illusory. To close this, every Gate 3 mutation that depends on row locks, atomic validation, loaded-row authorization, or active/trashed uniqueness MUST be implemented as a single service-role-only Postgres RPC and called from the server function via `supabaseAdmin.rpc(...)`. Multi-statement Supabase REST chains for these mutations are forbidden. (§7.4; T96, T98, T99)
- **Default: all Gate 3 mutations use transactional RPCs.** To prevent future accidental split-transaction bugs and to keep behavior uniform, every Gate 3 mutation server function — including `contact.create` and `contact.update` — calls a dedicated RPC. The §7.3 loaded-row authorization spec is implemented **inside** the RPC, in the same transaction as the mutation. (§7.4)
- **RPC surface, grants, and exposure.** New private/public RPC pair per mutation, naming convention `private._internal_gate3_<entity>_<action>(_actor_user_id uuid, _row_id uuid, ...)` (core) and `public.server_gate3_<entity>_<action>(...)` (thin wrapper). `SECURITY DEFINER`, `SET search_path = ''`, fully schema-qualified, owned by a least-privileged role. `REVOKE ALL ... FROM public, anon, authenticated; GRANT EXECUTE ... TO service_role`. Callable only by the TanStack server function via `supabaseAdmin`. The browser/client cannot call them directly (PostgREST RPC is blocked by grants). (§7.4; T97, T100)
- **`app_events` strategy under RPC.** Default: RPC returns a small **non-PII DTO** (`row_id`, `workspace_id`, `event_type`, allow-listed `metadata` keys); TanStack server function calls `recordEventBestEffort` after RPC success. Best-effort is acceptable because Gate 3 does not issue bearer credentials and direct client DML on `contacts`/`customers` is denied. If a future Gate 3 event must be atomic with the mutation, that specific RPC may insert into `app_events` in the same transaction — but Gate 3 ships with the best-effort-after-RPC pattern. (§7.4, §8)
- **Authorization stays loaded-row-based but now executes inside the RPC.** Caller-supplied `workspace_id` on existing-row mutations is rejected or required to match the loaded row's value but **never used for authorization**. RPC performs `SELECT ... FOR UPDATE`, derives `workspace_id`, checks role via `private._internal_*` helpers against the derived workspace, validates trash/active state, validates actor fields, mutates, and returns the DTO — all in one transaction.
- **Platform-admin rule unchanged.** Platform-admin status alone does not authorize any Gate 3 RPC. The RPC's role check requires actual workspace membership at the required role in the loaded row's workspace. (§7.4; T101)

v5 deltas (still in force):
- Authorization is bound to the loaded row's `workspace_id`, never caller input. (§7, §7.3 — now executed inside the RPC.)
- `customer.create` derives `workspace_id` from the referenced contact row. (Inside the RPC.)
- `customer.restore` rejected if linked contact is trashed.
- Concurrent unique violation mapped to typed `gate3.active_customer_already_exists`.
- Active-row invariant trigger on both tables.
- Restore clears `deleted_at` / `deleted_by` / `purge_after`, sets `updated_by`.
- Platform admin remains zero CRM access.

v4 deltas (still in force):
- Service-context detection hardened via `private._internal_is_service_context()` (not `auth.uid() is null`).
- Actor identity (`created_by`/`updated_by`/`deleted_by`) supplied explicitly by server functions; triggers validate non-NULL and never derive from session.
- Contact-trash / customer-create race closed via `SELECT ... FOR UPDATE` on referenced contact with aligned lock order (now executed inside the RPC).
- Restore uniqueness surfaced via typed `gate3.active_customer_already_exists` (also mapped from concurrent 23505).
- Platform admin gets zero CRM access via server functions unless also a workspace member with the required role.
- `app_events` CHECK migrated by named drop/recreate with name-drift assertion.
- `customers.pipeline_stage` and `customers.last_activity_at` deferred.

v4 deltas (still in force):
- Service-context detection hardened via `private._internal_is_service_context()` (not `auth.uid() is null`).
- Actor identity (`created_by`/`updated_by`/`deleted_by`) supplied explicitly by server functions; triggers validate non-NULL and never derive from session.
- Contact-trash / customer-create race closed via `SELECT ... FOR UPDATE` on referenced contact with aligned lock order.
- Restore uniqueness surfaced via typed `gate3.active_customer_already_exists` (now also mapped from concurrent 23505 in the server fn).
- Platform admin gets zero CRM access via server functions unless also a workspace member with the required role.
- `app_events` CHECK migrated by named drop/recreate with name-drift assertion.
- `customers.pipeline_stage` and `customers.last_activity_at` deferred.

v3 deltas (still in force):
- `customer_status` enum: `lead_new`, `contacted`, `qualified`, `proposal`, `negotiation`, `won`, `lost`, `inactive`. `archived` removed.
- Phone normalization moved entirely into server functions (TR-aware rules). DB only enforces safe length/format. `primary_phone_raw` always preserved; `primary_phone_e164` may be null.
- `primary_email` typed as `extensions.citext` with documented `text` + normalized fallback decided before SQL apply.
- `purge_after = now() + interval '30 days'` for all trash server functions. Purge job deferred.
- Trash reason enum: `user_request`, `duplicate`, `mistake`, `not_relevant`, `other`. (`merge` excluded.)

v2 baseline (unchanged):
- All CRM mutations are **server-function mediated**. No client INSERT/UPDATE/DELETE grants on `contacts`/`customers`. Reads stay on RLS SELECT.
- `contacts.notes` is **removed** from Gate 3. Notes/activities land in a later dedicated gate.
- `display_name` is **DB-computed via trigger**; caller value always overwritten.
- Identity and tenancy fields (`id`, `workspace_id`, `created_at`, `created_by`, plus `contact_id` on customers) are **immutable via trigger**.
- Trashing a contact is **blocked if any active customer references it**. No auto-cascade.
- Trash/restore is **server-function mediated**. Clients cannot set `deleted_at` or `purge_after`. Agents cannot trash/restore.
- Extensions: explicit `create extension if not exists citext / pg_trgm with schema extensions;`. UUIDs use `extensions.gen_random_uuid()`.
- `customers.owner_user_id` renamed to `customers.account_owner_user_id`.
- Platform admin invariant preserved: **no** `OR current_user_is_platform_admin()` in CRM RLS.

---

## 1. Proposed tables

Two canonical tables. Both live in `public`.

### 1.1 `contacts` — canonical person/company record

Single source of truth for PII. A contact is a **person or a company**, scoped to a workspace. Customers/leads/assignees/account-owners all reference `contacts.id` (assignees/owners reference workspace members, not contacts — see §2.2).

### 1.2 `customers` — CRM lifecycle record (lead → customer)

A `customer` is a **workspace's relationship with a contact**, with lifecycle status, source, and assignment. One contact can be a customer in multiple workspaces. Within a workspace, `(workspace_id, contact_id)` is unique among active rows.

### 1.3 Deferred to later gates

- `contact_tags`
- `contacts.notes` (free-form notes) — deferred to a dedicated Notes/Activities gate with PII redaction rules
- activities / tasks / deals / properties
- consent / DNC flags
- merge / dedupe workflow

---

## 2. Fields and constraints

### 2.1 `public.contacts`

| column              | type         | null | default                        | notes |
|---------------------|--------------|------|--------------------------------|-------|
| `id`                | uuid         | no   | `extensions.gen_random_uuid()` | PK; **immutable** |
| `workspace_id`      | uuid         | no   | —                              | FK → `workspaces(id)` ON DELETE RESTRICT; **immutable** |
| `kind`              | `contact_kind` enum | no | `'person'`                  | `'person'` \| `'company'` |
| `display_name`      | text         | no   | —                              | **DB-computed by trigger** (see §4.3). Length 1..200. App/server may NOT set this; any value sent is overwritten. |
| `first_name`        | text         | yes  | —                              | ≤100; meaningful when `kind='person'` |
| `last_name`         | text         | yes  | —                              | ≤100; meaningful when `kind='person'` |
| `company_name`      | text         | yes  | —                              | ≤200; required when `kind='company'`; optional employer when `kind='person'` |
| `primary_email`     | citext       | yes  | —                              | normalized lower; format check |
| `primary_phone_e164`| text         | yes  | —                              | E.164 `^\+[1-9]\d{6,14}$` |
| `primary_phone_raw` | text         | yes  | —                              | what the user typed; display/debug |
| `search_tsv`        | tsvector     | yes  | —                              | trigger-populated; see §6 |
| `search_normalized` | text         | yes  | —                              | trigger-populated; see §6 |
| `created_at`        | timestamptz  | no   | `now()`                        | **immutable** |
| `updated_at`        | timestamptz  | no   | `now()`                        | trigger-maintained |
| `created_by`        | uuid         | no   | —                              | server fn must supply on INSERT; **immutable** after insert; trigger rejects NULL |
| `updated_by`        | uuid         | no   | —                              | server fn must supply on every UPDATE; trigger rejects NULL |
| `deleted_at`        | timestamptz  | yes  | —                              | NULL = active; non-NULL = trashed; service-context-only mutation |
| `deleted_by`        | uuid         | yes  | —                              | server fn must supply when toggling `deleted_at` non-NULL; cleared on restore |
| `purge_after`       | timestamptz  | yes  | —                              | server fn sets at trash, clears on restore; service-context-only mutation |

> `notes` is **deliberately absent** in Gate 3. Free-form notes will be modeled in the future Notes/Activities gate, where they get their own table, RLS, audit redaction rules, and PII handling.

Constraints:
- CHECK `kind in ('person','company')`
- CHECK `length(display_name) between 1 and 200`
- CHECK `primary_email is null or primary_email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'`
- CHECK `primary_phone_e164 is null or primary_phone_e164 ~ '^\+[1-9]\d{6,14}$'`
- CHECK `kind <> 'person' or (company_name is not null) or (first_name is not null or last_name is not null)`
- CHECK `kind <> 'company' or company_name is not null`
- Validation trigger (not CHECK) for `purge_after > deleted_at`.

Indexes:
- `(workspace_id) WHERE deleted_at is null`
- `(workspace_id, lower(display_name)) WHERE deleted_at is null`
- `(workspace_id, primary_email) WHERE deleted_at is null and primary_email is not null`
- `(workspace_id, primary_phone_e164) WHERE deleted_at is null and primary_phone_e164 is not null`
- GIN `(search_tsv)`
- GIN `(search_normalized extensions.gin_trgm_ops)`
- `(workspace_id, deleted_at)` for trash listing

Uniqueness: no hard unique on email/phone (CRM duplicates are legitimate).

### 2.2 `public.customers`

| column                   | type                   | null | default                        | notes |
|--------------------------|------------------------|------|--------------------------------|-------|
| `id`                     | uuid                   | no   | `extensions.gen_random_uuid()` | PK; **immutable** |
| `workspace_id`           | uuid                   | no   | —                              | FK → `workspaces(id)` ON DELETE RESTRICT; **immutable** |
| `contact_id`             | uuid                   | no   | —                              | FK → `contacts(id)` ON DELETE RESTRICT; same-workspace trigger; **immutable** |
| `status`                 | `customer_status` enum | no   | `'lead_new'`                   | mutated only via `customer.changeStatus` |
| `source`                 | `customer_source` enum | no   | `'unknown'`                    | |
| `channel`                | text                   | yes  | —                              | ≤100 |
| `assigned_to`            | uuid                   | yes  | —                              | workspace member; **workflow only, not authorization**; mutated via `customer.assign` |
| `account_owner_user_id`  | uuid                   | yes  | —                              | optional separate "account owner" (renamed from `owner_user_id` to avoid collision with workspace owner / property owner); workflow only |
| ~~`pipeline_stage`~~     | —                      | —    | —                              | **deferred from Gate 3** (added in future kanban gate when a consumer exists) |
| ~~`last_activity_at`~~   | —                      | —    | —                              | **deferred from Gate 3** (added in future activity gate) |
| `created_at`             | timestamptz            | no   | `now()`                        | **immutable** |
| `updated_at`             | timestamptz            | no   | `now()`                        | |
| `created_by`             | uuid                   | no   | —                              | server fn must supply; **immutable** after insert; trigger rejects NULL |
| `updated_by`             | uuid                   | no   | —                              | server fn must supply on every UPDATE; trigger rejects NULL |
| `deleted_at`             | timestamptz            | yes  | —                              | service-context-only mutation |
| `deleted_by`             | uuid                   | yes  | —                              | server fn must supply when toggling `deleted_at` non-NULL; cleared on restore |
| `purge_after`            | timestamptz            | yes  | —                              | server fn sets at trash, clears on restore; service-context-only mutation |

Constraints:
- UNIQUE `(workspace_id, contact_id) WHERE deleted_at is null`
- Trigger: `contact_id`'s workspace must equal `customers.workspace_id`
- Trigger: `assigned_to` and `account_owner_user_id`, when not null, must be workspace members (write-time only; membership loss does not retroactively null fields)

Indexes:
- `(workspace_id, status) WHERE deleted_at is null`
- `(workspace_id, assigned_to) WHERE deleted_at is null`
- ~~`(workspace_id, last_activity_at desc) WHERE deleted_at is null`~~ — deferred with `last_activity_at`
- `(workspace_id, deleted_at)` for trash listing
- `(contact_id)` for reverse lookup

### 2.3 `customer_status` enum (proposed)

```
lead_new
contacted
qualified
proposal
negotiation
won
lost
inactive
```

`archived` is intentionally **not** in the enum — it overlaps with soft-delete/trash semantics. Use trash (`deleted_at`) for archival in Gate 3.

### 2.4 `customer_source` enum

```
unknown
manual
website_form
referral
phone_inbound
walk_in
import
marketplace
social_media
partner
```

`channel` (text) carries sub-channel detail.

---

## 3. RLS model

RLS enabled on **both** tables. **Platform admin is NOT in any CRM policy.**

### 3.1 `contacts` policies (Gate 3 v2)

- `contacts_select`: `to authenticated using ( deleted_at is null and public.current_user_is_workspace_member(workspace_id) )`
- `contacts_select_trash`: `to authenticated using ( deleted_at is not null and public.current_user_has_min_workspace_role(workspace_id, 'admin') )`
- **No INSERT / UPDATE / DELETE policies for `authenticated`.** All writes go through reviewed server functions running with service-role (`supabaseAdmin`), which bypass RLS but emit `app_events` via `recordEventBestEffort`.

### 3.2 `customers` policies

- `customers_select`: member, not trashed
- `customers_select_trash`: workspace admin, trashed
- **No INSERT / UPDATE / DELETE policies.**

### 3.3 Grants

- `grant select on public.contacts, public.customers to authenticated`
- **No** `insert/update/delete` grants to `authenticated` or `anon`.
- Service-role retains full access (used only by server functions).

### 3.4 What is intentionally NOT in policies

- ❌ `OR public.current_user_is_platform_admin()` — explicitly excluded. Platform admin support access will be a future audited server function logged to `platform_admin_audit`.
- ❌ `assigned_to = auth.uid()` as authorization. Assignment is workflow.
- ❌ Any client write policy. Audit cannot be bypassed because clients cannot write.

### 3.5 Role matrix (effective)

| role           | read active | read trash | create | update | trash | restore | hard delete |
|----------------|-------------|------------|--------|--------|-------|---------|-------------|
| viewer         | ✅ (RLS)    | ❌         | ❌     | ❌     | ❌    | ❌      | ❌          |
| agent          | ✅          | ❌         | ✅ (server fn) | ✅ (server fn) | ❌ | ❌ | ❌ |
| admin          | ✅          | ✅         | ✅ (server fn) | ✅ (server fn) | ✅ (server fn) | ✅ (server fn) | ❌ |
| owner          | ✅          | ✅         | ✅              | ✅              | ✅              | ✅              | ❌ |
| platform admin | ❌ (by design) | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ |

Server functions enforce these role checks **before** mutating; RLS denies all direct writes regardless.

---

## 4. Helper functions and triggers

### 4.1 `private._internal_contact_in_workspace(_contact_id uuid, _workspace_id uuid) returns boolean`

`security definer`, `stable`, `search_path = ''`. True iff a `contacts` row exists with that id, workspace, and `deleted_at is null`. Used by the customers integrity trigger **after** the trigger has acquired a row lock on the referenced contact (see §4.3).

### 4.2 `private._internal_tr_fold(text) returns text`

`immutable`. Turkish-fold + lower; see §6.

### 4.3a `private._internal_is_service_context() returns boolean`

**New in v4.** `security definer`, `stable`, `search_path = ''`.

Returns true **only** when the current execution context is the trusted service role. Concretely it checks `current_setting('request.jwt.claim.role', true) = 'service_role'` **or** `auth.role() = 'service_role'` (whichever Supabase exposes reliably in trigger context — both checked, ORed).

Returns false for:
- anonymous / no-JWT (`auth.role()` returns `'anon'`)
- authenticated end-user sessions (`auth.role() = 'authenticated'`)
- any unknown / unset role

**Trash-state guards and any trigger that permits service-role-only mutation of `deleted_at`/`deleted_by`/`purge_after` MUST call this helper. `auth.uid() is null` is forbidden as a service-context test** because anon/no-JWT contexts also produce `null` `auth.uid()` and could slip past the guard if a future grant or policy mistake allowed an anon UPDATE to reach the trigger.

### 4.3 Triggers (not exposed)

**Cross-cutting rule (v4):** triggers maintain timestamps, search, display_name, and integrity. **Triggers do NOT derive actor identity.** `created_by` / `updated_by` / `deleted_by` are supplied by the server function and validated by triggers — never overwritten to NULL, never silently set from `auth.uid()` for service-role writes.

On `contacts`:
- `contacts_compute_display_name_biud` — BEFORE INSERT/UPDATE: overwrites `NEW.display_name` from `first_name`/`last_name`/`company_name` (rules in §4.4). Trigger ignores any value caller supplied.
- `contacts_set_timestamps_biud` — BEFORE INSERT stamps `created_at = now()`; BEFORE UPDATE stamps `updated_at = now()`. **Does not touch `created_by`/`updated_by`.**
- `contacts_validate_actor_fields_biud` — BEFORE INSERT: raises if `NEW.created_by is null` or `NEW.updated_by is null`. BEFORE UPDATE: raises if `NEW.updated_by is null`. If `OLD.deleted_at is null and NEW.deleted_at is not null` (trashing), raises if `NEW.deleted_by is null`. If `OLD.deleted_at is not null and NEW.deleted_at is null` (restoring), forces `NEW.deleted_by = null` and `NEW.purge_after = null`.
- `contacts_immutability_bu` — BEFORE UPDATE: raises if any of `id`, `workspace_id`, `created_at`, `created_by` change.
- `contacts_search_refresh_biud` — recomputes `search_tsv`, `search_normalized`.
- `contacts_block_trash_with_active_customer_bu` — BEFORE UPDATE: if `OLD.deleted_at is null and NEW.deleted_at is not null`, takes `SELECT ... FOR UPDATE` over `public.customers` rows matching `(workspace_id, contact_id)` in a fixed order (by `id` asc) to match the **global Gate 3 lock order: contact → customer (id asc)**, then raises typed error `gate3.contact_has_active_customer` if any row has `deleted_at is null`. The companion trigger `customers_validate_contact_workspace_*` is split into two bindings (BI and BU-restore only) — it does **not** fire on routine customer UPDATE / change_status / assign / trash, so those paths take no contact lock and cannot deadlock with concurrent `contact.trash`.
- `contacts_trash_state_guard_bu` — BEFORE UPDATE: if `deleted_at` toggles (either direction) OR `purge_after` changes OR `deleted_by` changes, requires `private._internal_is_service_context() = true`. Otherwise raises typed error `gate3.trash_state_requires_service_context`. (Authenticated/anon callers are rejected even if a future grant slipped through.)
- `contacts_validate_purge_after_biud` — when `deleted_at` is not null, `purge_after` must be `> deleted_at`; when `deleted_at` is null, `purge_after` must be null.

On `customers`:
- `customers_set_timestamps_biud` — same pattern; does not touch actor fields.
- `customers_validate_actor_fields_biud` — same INSERT/UPDATE/trash/restore rules as contacts.
- `customers_immutability_bu` — BEFORE UPDATE: raises if any of `id`, `workspace_id`, `contact_id`, `created_at`, `created_by` change.
- `customers_validate_contact_workspace_biud` — BEFORE INSERT/UPDATE: executes `SELECT id, workspace_id, deleted_at FROM public.contacts WHERE id = NEW.contact_id FOR UPDATE` (row lock on referenced contact). Then validates: row exists, `workspace_id = NEW.workspace_id`, `deleted_at is null` (only for inserts and for updates that leave the customer active, i.e. `NEW.deleted_at is null`). Raises typed errors `gate3.contact_not_found`, `gate3.contact_workspace_mismatch`, `gate3.contact_is_trashed`. This `FOR UPDATE` lock serializes customer create/update against `contact.trash`, closing the race that could otherwise leave an active customer referencing a trashed contact.
- `customers_validate_restore_uniqueness_bu` — BEFORE UPDATE: if `OLD.deleted_at is not null and NEW.deleted_at is null` (restore), raise typed error `gate3.active_customer_already_exists` if `exists (select 1 from public.customers where workspace_id = NEW.workspace_id and contact_id = NEW.contact_id and deleted_at is null and id <> NEW.id)`. Surfaces a known error type rather than letting the partial UNIQUE index fire a generic `23505`.
- `customers_validate_assignment_biud` — `assigned_to` / `account_owner_user_id` must be workspace members at write time.
- `customers_trash_state_guard_bu` — same posture as contacts; gated by `private._internal_is_service_context()`.
- `customers_validate_purge_after_biud`.

**Active-row invariant (v5)** — applies to BOTH `contacts` and `customers`:
- `contacts_active_row_invariant_aiud` / `customers_active_row_invariant_aiud` — AFTER INSERT/UPDATE. Runs after BEFORE triggers have normalized fields. Enforces final stored state:
  - If `NEW.deleted_at IS NULL` → require `NEW.deleted_by IS NULL` AND `NEW.purge_after IS NULL`, else raise typed `gate3.active_row_invariant_violation`.
  - If `NEW.deleted_at IS NOT NULL` → require `NEW.deleted_by IS NOT NULL` AND `NEW.purge_after IS NOT NULL`, else raise typed `gate3.trashed_row_invariant_violation`.
  Closes the gap where a buggy or partial UPDATE could leave an active row with stale `purge_after`/`deleted_by` set, or a trashed row with NULL `purge_after`/`deleted_by`. AFTER timing lets restore-clearing BEFORE triggers/payloads complete before assertion.

### 4.4 `display_name` compute rules

- `kind = 'person'`: `display_name := nullif(trim(coalesce(first_name,'') || ' ' || coalesce(last_name,'')), '')`. If still null, fall back to `company_name`. If still null, raise (caught by the NOT NULL + length CHECK).
- `kind = 'company'`: `display_name := company_name`.
- Caller-supplied `display_name` is always overwritten. A future gate may introduce `display_name_override` if a manual-naming use case appears; not in scope here.

---

## 5. Soft-delete / trash approach

- `deleted_at`, `deleted_by`, `purge_after` on both tables; semantics in §4.3.
- **All trash/restore goes through server functions** (`contact.trash`, `contact.restore`, `customer.trash`, `customer.restore`). The triggers in §4.3 make direct authenticated UPDATEs impossible (no UPDATE policy + service-context guard).
- Server functions enforce role ≥ admin via workspace-role helpers (platform-admin status alone is not sufficient), and explicitly set on the payload: `deleted_at = now()`, `deleted_by = <caller_user_id>`, `updated_by = <caller_user_id>`, `purge_after = now() + interval '30 days'`. Trigger `*_validate_actor_fields_biud` enforces non-NULL `deleted_by` on trash.
- Restore server functions explicitly set on the payload: `deleted_at = null`, `deleted_by = null`, `purge_after = null`, `updated_by = <caller_user_id>`. Trigger `customers_validate_restore_uniqueness_bu` raises `gate3.active_customer_already_exists` if another active customer for the same `(workspace_id, contact_id)` exists.
- **Trashing a contact is blocked if any active customer references it.** Trigger raises `gate3.contact_has_active_customer`; server fn surfaces the typed error. No auto-cascade. Locking order (contact → customers ordered by id) is the same as `customers_validate_contact_workspace_biud` to prevent deadlock with concurrent customer create.
- No hard delete in Gate 3. Future workflow is referenced in `docs/gate1-future-deletion-workflow.md`.

---

## 6. Search strategy (Turkish names / phones / emails)

### 6.1 Layer A — `tsvector`

`search_tsv = to_tsvector('simple', coalesce(display_name,'') || ' ' || coalesce(company_name,'') || ' ' || coalesce(primary_email::text,'') || ' ' || coalesce(primary_phone_e164,''))`. Notes intentionally excluded (notes column does not exist).

### 6.2 Layer B — folded + `pg_trgm`

`search_normalized = private._internal_tr_fold(...)` over the same fields plus a digits-only copy of phone. GIN trigram index supports `ILIKE` and similarity queries.

Folding: `İ/I/ı → i`, `Ş/ş → s`, `Ğ/ğ → g`, `Ü/ü → u`, `Ö/ö → o`, `Ç/ç → c`, then `lower()`.

### 6.3 Phone

Normalization is **server-side only** (see §7.1). DB enforces only the E.164 format CHECK and length. `primary_phone_raw` is always preserved exactly as entered; `primary_phone_e164` may be NULL when the server cannot produce a confident E.164. Search uses both: `primary_phone_e164` for exact match and the digit-folded copy in `search_normalized` for fuzzy match.

### 6.4 Email

`extensions.citext` (case-insensitive equality); also folded into `search_normalized`. Fallback: if `extensions.citext` cannot be referenced in this Supabase setup, switch to `text` plus a server/trigger-normalized lowercase column **before SQL is applied** — never silently swapped during apply.

---

## 7. Server functions (Gate 3 surface)

All under `src/lib/` as `*.functions.ts` + `*.server.ts` per the Gate 2B layering convention. All use `requireSupabaseAuth`. All call `recordEventBestEffort` after the DB mutation.

- `contact.create`
- `contact.update`
- `contact.trash`
- `contact.restore`
- `customer.create`
- `customer.update`
- `customer.changeStatus`
- `customer.assign`
- `customer.trash`
- `customer.restore`

Common contract:
- Validate input with Zod (no PII echoed in error messages). Input schemas use **row ids** (`contact_id` / `customer_id`) for all non-create mutations.
- **Authorization rule (v5, mandatory):** for every mutation other than `*.create`, the server function MUST:
  1. Open `supabaseAdmin` and `SELECT ... FOR UPDATE` the target row by its row id.
  2. If the row does not exist (or is filtered by trash semantics inappropriate for the call), return typed `gate3.row_not_found`.
  3. Derive `workspace_id` from the **loaded row** — never from caller input.
  4. Assert caller role against that derived `workspace_id` via existing Gate 1 helpers (`current_user_has_min_workspace_role`, `current_user_is_workspace_member`). Reject otherwise.
  5. If the input schema permits a `workspace_id` field, **either reject any caller-supplied `workspace_id` outright (preferred), or require it to equal the loaded value**; never use it as the authorization source.
- **`*.create` authorization:** `contact.create` accepts caller `workspace_id` and checks role against it. `customer.create` accepts `contact_id`; server loads the contact `FOR UPDATE`, rejects if trashed (`gate3.contact_is_trashed`), derives `workspace_id` from the contact row, then asserts caller role against that derived workspace. Caller-supplied `workspace_id` on `customer.create` is rejected or must match the contact's workspace — but is not the authorization source.
- **Platform-admin status alone gives no Gate 3 CRM access.** A platform admin who is not also a workspace member with the required role in the **loaded row's workspace** MUST be rejected by the server function before any DB mutation. There is no platform-admin escape hatch in Gate 3.
- Mutate via `supabaseAdmin` (service-role) so triggers see `private._internal_is_service_context() = true` and the trash-state-guard accepts the toggle. The trigger does NOT use `auth.uid() is null` for this decision.
- **Server function explicitly supplies actor fields on every mutation:**
  - `*.create`: payload includes `created_by = caller_user_id` and `updated_by = caller_user_id`.
  - `*.update` / `*.changeStatus` / `*.assign`: payload includes `updated_by = caller_user_id`.
  - `*.trash`: payload includes `updated_by = caller_user_id`, `deleted_by = caller_user_id`, `deleted_at = now()`, `purge_after = now() + interval '30 days'`.
  - `*.restore`: payload includes `updated_by = caller_user_id`, `deleted_at = null`, `deleted_by = null`, `purge_after = null`.
  - Triggers raise typed errors if any required actor field is NULL. Triggers never overwrite actor fields to NULL and never set actor from `auth.uid()` for service-role writes.
- For `*.update` server fns, server explicitly excludes immutable columns (`id`, `workspace_id`, `contact_id`, `created_at`, `created_by`) from the update payload — defense in depth on top of the immutability trigger.
- **Error mapping (v5):** server functions catch Postgres SQLSTATE `23505` on `customers (workspace_id, contact_id) WHERE deleted_at is null` and map to typed `gate3.active_customer_already_exists`. Other unique violations re-raise.
- Emit one `app_events` row via `recordEventBestEffort` with allow-listed metadata (§8). Metadata never contains names, emails, phones, addresses, notes. `actor_user_id = caller_user_id`, `workspace_id = loaded_row.workspace_id`.

### 7.1 Phone normalizer (server-side, TR-aware)

Applied inside `contact.create` / `contact.update` before DB write. Pure TypeScript, no external library in Gate 3.

1. Capture `primary_phone_raw` = input exactly as entered (trimmed only).
2. Build `cleaned` = strip spaces, hyphens, parentheses, dots.
3. Map to E.164 candidate:
   - starts with `+90` → keep `+90` + digits.
   - starts with `0090` → replace leading `0090` with `+90`.
   - starts with `05` and total digits = 11 (TR mobile/local pattern) → `+90` + digits after the leading `0`.
   - starts with `5` and digits = 10 (TR mobile without leading `0`) → `+90` + digits.
   - already starts with `+` and matches `^\+[1-9]\d{6,14}$` → keep as-is.
   - otherwise → `primary_phone_e164 = null`.
4. If candidate matches `^\+[1-9]\d{6,14}$`, store in `primary_phone_e164`; else null.
5. Always store `primary_phone_raw` regardless of normalization outcome.

DB enforces only the E.164 regex CHECK on `primary_phone_e164` and a reasonable max length on `primary_phone_raw` (≤ 64). No DB-side phone intelligence.

### 7.2 Trash defaults (server-side)

`contact.trash` / `customer.trash` server functions set on the UPDATE payload:

```
deleted_at   = now()
deleted_by   = caller_user_id      -- explicitly supplied by the server fn
updated_by   = caller_user_id      -- explicitly supplied by the server fn
purge_after  = now() + interval '30 days'
```

`contact.restore` / `customer.restore` set:

```
deleted_at   = null
deleted_by   = null
purge_after  = null
updated_by   = caller_user_id
```

Triggers reject the mutation if `private._internal_is_service_context()` is false or if required actor fields are NULL. The active-row invariant trigger additionally enforces that restore actually clears `deleted_at`/`deleted_by`/`purge_after` and that trash sets all three. Gate 3 does **not** implement the purge job — sweeping `purge_after <= now()` is deferred to a later hardening gate (see `docs/gate1-future-deletion-workflow.md`).

### 7.3 Per-function authorization spec (v5)

Canonical pseudocode for the loaded-row authorization rule. Every server function below opens a single `supabaseAdmin` transaction.

**`contact.create({ workspace_id, ...fields })`**
1. Assert caller has role ≥ `agent` in `workspace_id` (caller-supplied is OK here — it is the row's tenancy).
2. INSERT with `created_by = caller_user_id`, `updated_by = caller_user_id`.

**`contact.update({ contact_id, ...patch })`** / **`contact.trash({ contact_id, reason })`** / **`contact.restore({ contact_id })`**
1. `SELECT id, workspace_id, deleted_at FROM public.contacts WHERE id = :contact_id FOR UPDATE` → if null, return `gate3.row_not_found`.
2. `derived_workspace_id := row.workspace_id`. If input contains `workspace_id` and ≠ derived, return `gate3.workspace_id_mismatch`. **Authorization uses `derived_workspace_id` only.**
3. Role check: `update` → ≥ `agent`; `trash`/`restore` → ≥ `admin` in `derived_workspace_id`. Reject otherwise.
4. UPDATE with explicit actor fields per §7 / §7.2. Exclude immutable columns from payload.

**`customer.create({ contact_id, ...fields })`** (caller `workspace_id` is rejected or must match)
1. `SELECT id, workspace_id, deleted_at FROM public.contacts WHERE id = :contact_id FOR UPDATE`.
2. If null → `gate3.contact_not_found`. If `deleted_at IS NOT NULL` → `gate3.contact_is_trashed`.
3. `derived_workspace_id := contact.workspace_id`. If input contains `workspace_id` and ≠ derived → `gate3.workspace_id_mismatch`.
4. Role check ≥ `agent` in `derived_workspace_id`.
5. INSERT customer with `workspace_id = derived_workspace_id`, `contact_id`, actor fields.

**`customer.update({ customer_id, ...patch })`** / **`customer.changeStatus({ customer_id, to_status })`** / **`customer.assign({ customer_id, assigned_to })`** / **`customer.trash({ customer_id, reason })`**
1. `SELECT id, workspace_id, contact_id, deleted_at FROM public.customers WHERE id = :customer_id FOR UPDATE` → null → `gate3.row_not_found`.
2. `derived_workspace_id := row.workspace_id`. Input `workspace_id` rejected or must match.
3. Role check against `derived_workspace_id`: `update`/`changeStatus`/`assign` → ≥ `agent`; `trash` → ≥ `admin`.
4. UPDATE with explicit actor fields.

**`customer.restore({ customer_id })`** — patched in v7 to **lock contact FIRST, then customer**, matching the global Gate 3 lock order (contact → customer). The previous v6 order (customer → contact) is forbidden because it inverts the order taken by `contact.trash` and would deadlock under concurrency.

1. **Peek** `SELECT contact_id, workspace_id FROM public.customers WHERE id = :customer_id` WITHOUT a lock. Authorization is NOT performed on this snapshot. If null → `gate3.row_not_found`.
2. **Lock contact FIRST:** `SELECT ... FROM public.contacts WHERE id = peek.contact_id FOR UPDATE`. Null → `gate3.contact_not_found`. `deleted_at IS NOT NULL` → `gate3.contact_is_trashed`.
3. **Lock customer SECOND:** `SELECT ... FROM public.customers WHERE id = :customer_id FOR UPDATE`. Null → `gate3.row_not_found`.
4. **Recheck under both locks:** `customer.contact_id` unchanged (immutable; defense in depth), `customer.workspace_id = contact.workspace_id` (else `gate3.contact_workspace_mismatch`), `customer.deleted_at IS NOT NULL` (else `gate3.row_not_trashed`).
5. `derived_workspace_id := customer.workspace_id`. Caller-supplied `workspace_id` is advisory; reject on mismatch. Role check ≥ `admin` against `derived_workspace_id`.
6. UPDATE customer clearing `deleted_at` / `deleted_by` / `purge_after`, setting `updated_by`.
7. Trigger `customers_validate_restore_uniqueness_bu` is the primary uniqueness guard. If a concurrent transaction commits first and triggers SQLSTATE `23505` on the partial UNIQUE index, the RPC's `EXCEPTION WHEN unique_violation` catches and maps to typed `gate3.active_customer_already_exists`.

All caller-supplied `workspace_id` values are advisory only. The authorization decision and the persisted `workspace_id` come from the loaded row (or, for `customer.create`, from the referenced contact row).

The pseudocode above describes the **logical** authorization steps. The **physical** implementation lives inside a single transactional Postgres RPC per mutation — see §7.4.

---

### 7.4 Transactional RPC implementation rule (v6, mandatory)

**Problem.** `SELECT ... FOR UPDATE` only protects against races when it runs in the **same Postgres transaction** as the subsequent UPDATE/INSERT. A TanStack server function calling:

```ts
const { data: row } = await supabaseAdmin.from('contacts').select(...).eq('id', id).single(); // tx 1
// ...validate in JS...
const { error } = await supabaseAdmin.from('contacts').update({ ... }).eq('id', id);          // tx 2
```

issues **two separate PostgREST requests in two separate transactions**. The row lock from `tx 1` is released immediately. Any concurrent writer can interleave between `tx 1` and `tx 2`, defeating §7.3's loaded-row authorization, contact-trash/customer-create serialization, and restore-uniqueness check.

**Rule.** Every Gate 3 mutation that depends on row locks, atomic validation, loaded-row authorization, or active/trashed uniqueness MUST be implemented as a single service-role-only Postgres RPC and invoked via `supabaseAdmin.rpc(...)`. Multi-statement Supabase REST chains (`.select()` followed by `.update()`/`.insert()`/`.delete()`) for these mutations are **forbidden**.

**Default in Gate 3: ALL mutations are RPC-implemented**, to keep behavior uniform and prevent future regressions:

| server function           | RPC                                                | reason RPC is required                                  |
|---------------------------|----------------------------------------------------|---------------------------------------------------------|
| `contact.create`          | `server_gate3_contact_create`                      | uniform pattern; transactional actor/identity guards    |
| `contact.update`          | `server_gate3_contact_update`                      | loaded-row authorization + immutability in one tx       |
| `contact.trash`           | `server_gate3_contact_trash`                       | locks customers, blocks if active customer references   |
| `contact.restore`         | `server_gate3_contact_restore`                     | locks row, validates trash state, clears trash fields   |
| `customer.create`         | `server_gate3_customer_create`                     | locks contact, derives workspace, uniqueness, insert    |
| `customer.update`         | `server_gate3_customer_update`                     | loaded-row authorization + immutable field protection   |
| `customer.changeStatus`   | `server_gate3_customer_change_status`              | loaded-row authorization + active/trash state           |
| `customer.assign`         | `server_gate3_customer_assign`                     | loaded-row authorization + assignment membership check  |
| `customer.trash`          | `server_gate3_customer_trash`                      | atomic state + actor validation                         |
| `customer.restore`        | `server_gate3_customer_restore`                    | locks **contact then customer** (global lock order), rechecks state, uniqueness, clears trash |

**Function categorization (per Codex):**
- **A. Non-race-sensitive simple operations** — none in Gate 3. (No Gate 3 mutation qualifies; all are loaded-row-authorized.)
- **B. Lock-sensitive operations requiring transactional RPC** — every Gate 3 mutation above.

#### 7.4.1 RPC layering

Two-layer pattern per mutation:

- `private._internal_gate3_<entity>_<action>(_actor_user_id uuid, _row_id uuid, _payload jsonb)` — core. Performs `SELECT ... FOR UPDATE`, derives workspace, role check, trash/state validation, mutation, returns DTO.
- `public.server_gate3_<entity>_<action>(...)` — thin wrapper. Calls the private core. Exists only so PostgREST has a callable surface for `supabaseAdmin.rpc(...)`. No logic beyond delegating to the private core.

All RPCs:
- `LANGUAGE plpgsql`
- `SECURITY DEFINER`
- `SET search_path = ''`
- Every reference fully schema-qualified (`public.contacts`, `private._internal_*`, `extensions.*`).
- Owned by the least-privileged role permitted by Supabase (the default `postgres` superuser is acceptable in Lovable Cloud; if a dedicated owner role is later introduced, RPCs must be re-owned).

#### 7.4.2 RPC grants (mandatory)

For both private and public RPCs:

```sql
REVOKE ALL ON FUNCTION public.server_gate3_<entity>_<action>(...) FROM public, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.server_gate3_<entity>_<action>(...) TO service_role;
```

The private `_internal_*` RPCs are not granted to any role (only the SECURITY DEFINER wrapper can reach them through `private` schema usage; `private` schema USAGE is granted only to `service_role` per Gate 1 conventions).

The browser/client **cannot** call these RPCs directly — PostgREST will return `42501 permission denied for function`. The only call site is the TanStack server function running with `supabaseAdmin`.

#### 7.4.3 RPC inputs and DTO

Inputs: `_actor_user_id uuid` (passed from the TanStack server function's authenticated `userId`; the RPC does **not** call `auth.uid()` — it runs under service role), `_row_id uuid` (or `_contact_id uuid` for `customer.create`), `_payload jsonb` (mutation-specific, validated by Zod at the server-function layer and re-validated by RPC where structurally necessary).

Returns: a small **non-PII DTO** with:
- `row_id uuid` (the mutated row)
- `workspace_id uuid` (loaded-row value, for audit binding)
- `event_type text` (e.g. `'contact.trashed'`)
- `metadata jsonb` (allow-listed keys only per §8 — no names/emails/phones/notes/addresses)

The TanStack server function uses the DTO to call `recordEventBestEffort({...})` after the RPC succeeds.

#### 7.4.4 Typed errors

RPCs raise with stable error codes (`gate3.row_not_found`, `gate3.workspace_id_mismatch`, `gate3.forbidden`, `gate3.contact_is_trashed`, `gate3.contact_has_active_customer`, `gate3.active_customer_already_exists`, `gate3.active_row_invariant_violation`, `gate3.trashed_row_invariant_violation`, `gate3.actor_field_required`). The TanStack server function maps these to the public error envelope and HTTP status. SQLSTATE `23505` from the partial UNIQUE index is mapped (by the RPC, before it returns) to `gate3.active_customer_already_exists`.

#### 7.4.5 Server-function obligations (unchanged + reaffirmed)

The TanStack `createServerFn` layer still:
- requires an authenticated user via `requireSupabaseAuth`;
- validates input with Zod (no PII echoed in errors);
- passes `caller_user_id` as `_actor_user_id`;
- calls the RPC using the service-role `supabaseAdmin` client;
- does **not** trust caller-supplied `workspace_id` for existing-row mutations (either rejects the field at the Zod layer, or forwards for RPC-side equality check; never uses it for authorization);
- maps typed DB errors to stable API errors;
- calls `recordEventBestEffort` with the DTO returned by the RPC after success;
- never issues separate REST `.select()` + `.update()`/`.insert()` chains for Gate 3 mutations (T99 static scan enforces this).

#### 7.4.6 `app_events` strategy under the RPC model

Gate 3 default: **best-effort after successful RPC**. Rationale:
- Direct client DML on `contacts`/`customers` is denied (no policy, no grant), so audit cannot be bypassed by clients.
- Gate 3 does not issue bearer credentials.
- `recordEventStrict` is reserved for future bearer-issuing flows (signed URLs, etc.).

If a future Gate 3 sub-event must be atomic with the mutation (none currently identified), that specific RPC may insert into `public.app_events` in the same transaction. Gate 3 ships with the best-effort-after-RPC pattern as the documented default.

---





## 8. `app_events` integration

Extend the existing `event_type` CHECK on `public.app_events` (Option A). Allow-list table (Option B) deferred.

| event_type                | subject_type | metadata keys (allow-listed)                          | issuer    | strictness  |
|---------------------------|--------------|--------------------------------------------------------|-----------|-------------|
| `contact.created`         | `contact`    | `kind`                                                 | server fn | best-effort |
| `contact.updated`         | `contact`    | `changed_fields` (column names only)                   | server fn | best-effort |
| `contact.trashed`         | `contact`    | `reason` (`trash_reason` enum, §8.1)                   | server fn | best-effort |
| `contact.restored`        | `contact`    | —                                                      | server fn | best-effort |
| `customer.created`        | `customer`   | `status`, `source`, `contact_id`                       | server fn | best-effort |
| `customer.updated`        | `customer`   | `changed_fields`                                       | server fn | best-effort |
| `customer.status_changed` | `customer`   | `from_status`, `to_status`                             | server fn | best-effort |
| `customer.assigned`       | `customer`   | `from_assignee`, `to_assignee`                         | server fn | best-effort |
| `customer.trashed`        | `customer`   | `reason` (`trash_reason` enum, §8.1)                   | server fn | best-effort |
| `customer.restored`       | `customer`   | —                                                      | server fn | best-effort |

### 8.1 `trash_reason` enum

```
user_request
duplicate
mistake
not_relevant
other
```

`merge` intentionally excluded — merge/dedupe is not a Gate 3 feature.

### 8.2 CHECK constraint migration (explicit)

The Gate 2 migration `docs/gate2-migrations/0013_gate2_app_events.sql` creates the `event_type` CHECK as part of the inline `CREATE TABLE`, which means Postgres auto-names it `app_events_event_type_check` (table name + column name + `_check`).

Gate 3 migration must:

1. Assert the existing constraint name in `pg_constraint` matches the expected `app_events_event_type_check` (joined via `conrelid = 'public.app_events'::regclass` and `contype = 'c'`). If the name does not match, the migration **fails loudly** with a `RAISE EXCEPTION 'gate3.app_events_check_name_drift: expected app_events_event_type_check, found %', actual_name` — no silent fix-up.
2. `ALTER TABLE public.app_events DROP CONSTRAINT app_events_event_type_check;`
3. `ALTER TABLE public.app_events ADD CONSTRAINT app_events_event_type_check CHECK (event_type IN (` *all Gate 2 values* + *all Gate 3 values from the §8 table* `));`

Re-using the original constraint name keeps the schema stable and prevents a second conflicting CHECK from being added accidentally. The migration is idempotent for the Gate 3 value set (drop + recreate with deterministic value list).

Rules:
- **No PII** (no names, emails, phones, notes, addresses) in metadata. Only IDs, enums, and column-name lists.
- Best-effort is acceptable because **clients cannot write CRM tables**, so direct DML cannot bypass audit. Bearer credentials are not issued in Gate 3, so `recordEventStrict` is not required.
- `actor_user_id = caller_user_id` (explicitly supplied by the server fn), `workspace_id = record.workspace_id`.

---

## 9. Test plan

Vitest harness (`src/lib/tests/`), dev only.

### 9.1 RLS — read visibility

- T1 agent in ws A creates contact via server fn → visible to themself.
- T2 agent in ws A → invisible to member of ws B.
- T3 viewer in ws A → SELECT only.
- T4 anon → 0 rows.
- T5 **platform admin (not a member) → 0 rows for contacts and customers in ws A.** Critical invariant.
- T6 trash row not visible via `*_select` to agent.
- T7 trash row visible via `*_select_trash` to admin; not to agent or viewer.

### 9.2 Direct client writes are denied

- T8 authenticated client `INSERT` on `contacts` → denied (no policy).
- T9 authenticated client `UPDATE` on `contacts` → denied.
- T10 authenticated client `DELETE` on `contacts` → denied.
- T11–T13 same for `customers`.
- T14 service-role bypasses RLS (sanity check; used only by server fns).

### 9.3 Server functions emit audit

- T15 `contact.create` inserts row AND emits `contact.created` with allow-listed metadata only.
- T16 `contact.update` emits `contact.updated` with `changed_fields` (column names, no values).
- T17 `customer.changeStatus` emits `customer.status_changed` with `from_status`/`to_status`.
- T18 `customer.assign` emits `customer.assigned` with `from_assignee`/`to_assignee`.
- T19 `*.trash` / `*.restore` emit corresponding events.
- T20 Regex assertion: no metadata row contains names, emails, phones, notes, or address-like strings.

### 9.4 Trash/restore behavior

- T21 Agent calls `contact.trash` → server fn rejects (role < admin).
- T22 Admin calls `contact.trash` with no referencing active customer → success; `deleted_by`, `purge_after` set.
- T23 Admin calls `contact.trash` while an active customer references it → **rejected** (trigger raises; server fn returns typed error).
- T24 Admin trashes the customer, then trashes the contact → success.
- T25 Admin calls `contact.restore` → success, `deleted_at = null`.
- T26 Agent calls `customer.trash`/`restore` → rejected.

### 9.5 Immutability

- T27 Update attempting to change `workspace_id` on contacts → trigger raises.
- T28 Update attempting to change `id` / `created_at` / `created_by` on contacts → trigger raises.
- T29 Update attempting to change `customers.contact_id` → trigger raises.
- T30 Update attempting to change `customers.workspace_id` / `id` / `created_at` / `created_by` → trigger raises.
- T31 Client attempt to set `purge_after` (even if a write policy existed) → trash-state-guard raises.

### 9.6 `display_name` compute

- T32 Insert person with `first_name='İrem'`, `last_name='Şahin'`, `display_name='HACKED'` → stored `display_name = 'İrem Şahin'`.
- T33 Update person `last_name` → `display_name` recomputed automatically.
- T34 Company insert with `company_name='Çiğdem A.Ş.'`, `display_name='x'` → stored = `'Çiğdem A.Ş.'`.

### 9.7 Cross-workspace and assignment integrity

- T35 `customer.create` with `contact_id` from another workspace → rejected.
- T36 `customer.assign` with non-member user → rejected.
- T37 Unique `(workspace_id, contact_id) where deleted_at is null` enforced; trash → new active insert succeeds.

### 9.8 Search

- T38 "İrem Şahin" → matches "irem sahin", "IREM", "şahin", "sahin".
- T39 Phone `+905321234567` → matches `0532 123 45 67` (digit folding).
- T40 Email prefix `ire` → matches.
- T41 Trashed contacts excluded from active search.
- T42 Search scoped to workspace; no cross-workspace leak.
- T43 `EXPLAIN` confirms trigram index used for ILIKE.

### 9.9 Schema / posture invariants

- T44 `information_schema.columns` shows **no `notes` column** on `contacts`.
- T45 `pg_extension` shows `citext` and `pg_trgm` installed in `extensions` schema.
- T46 `pg_indexes` shows the GIN trigram index on `contacts.search_normalized`.
- T47 No `OR current_user_is_platform_admin()` substring in any `contacts`/`customers` policy (asserted via `pg_policies`).
- T48 `supabase linter` reports 0 new findings.
- T49 Gate 2 import-boundary and storage tests still pass.

### 9.10 Service-context guard & actor identity (v4)

- T50 `private._internal_is_service_context()` returns **true** under the service-role client.
- T51 `private._internal_is_service_context()` returns **false** under an authenticated end-user client.
- T52 `private._internal_is_service_context()` returns **false** under an anon (no-JWT) client.
- T53 Direct authenticated UPDATE attempting to toggle `contacts.deleted_at` (even if a future grant slipped through) → trash-state guard raises `gate3.trash_state_requires_service_context`. **Critical: `auth.uid()` is null is NOT a bypass path** — anon UPDATE with no `auth.uid()` is also rejected by the same guard.
- T54 Service-role UPDATE that toggles `contacts.deleted_at` succeeds when actor fields are supplied.
- T55 Service-role INSERT on `contacts` with `created_by = null` → `contacts_validate_actor_fields_biud` raises.
- T56 Service-role INSERT on `contacts` with `updated_by = null` → raises.
- T57 Service-role UPDATE on `contacts` with `updated_by = null` → raises.
- T58 Service-role trash UPDATE with `deleted_by = null` → raises.
- T59 `contact.create` populates `created_by` and `updated_by` from the caller's `userId`; values match `auth.users.id` of the calling persona.
- T60 `contact.update` populates `updated_by` from the caller; `created_by` unchanged.
- T61 `contact.trash` populates `deleted_by` and `updated_by` from the caller; sets `purge_after = now() + interval '30 days'`.
- T62 `contact.restore` clears `deleted_at`, `deleted_by`, `purge_after`; updates `updated_by` to the caller.
- T63 Same actor-identity assertions for `customer.create`/`update`/`changeStatus`/`assign`/`trash`/`restore` (T63a..T63f).

### 9.11 Race conditions & restore uniqueness (v4)

- T64 Concurrent execution: in two parallel transactions, T_A calls `contact.trash(c1)` and T_B calls `customer.create(workspace, contact=c1)`. Whichever commits first wins; the loser fails with a typed error (`gate3.contact_has_active_customer` for the trash or `gate3.contact_is_trashed` for the customer). **No interleaving leaves an active customer referencing a trashed contact.** Repeat N=20 iterations.
- T65 `customer.create` against an already-trashed contact → rejected with `gate3.contact_is_trashed`.
- T66 `customer.update` that would move an active customer onto a trashed contact → rejected (same trigger covers both).
- T67 `customer.restore` succeeds when no other active customer for `(workspace_id, contact_id)` exists.
- T68 `customer.restore` fails with typed error `gate3.active_customer_already_exists` when another active customer for `(workspace_id, contact_id)` already exists (trash A, create A', then try to restore A).

### 9.12 Platform-admin server-function isolation (v4)

- T69 Platform admin who is **not** a member of workspace W → `contact.create` in W rejected (membership check fails before any DB write).
- T70 Same for `contact.update` / `contact.trash` / `contact.restore` in W.
- T71 Same for `customer.create` / `update` / `changeStatus` / `assign` / `trash` / `restore` in W.
- T72 Platform admin who is also a workspace admin of W → server functions succeed iff workspace-role check (≥ admin where required) passes; platform-admin status does not lower the role threshold.

### 9.13 `app_events` CHECK migration (v4)

- T73 Pre-migration: `pg_constraint` for `public.app_events` contains `app_events_event_type_check` with the Gate 2 value set only.
- T74 Post-migration: the constraint exists with the **same name** and the value set is exactly Gate 2 ∪ Gate 3 (no duplicates, no extras).
- T75 Inserting each Gate 3 `event_type` via service-role succeeds.
- T76 Inserting an unknown `event_type` is rejected by the CHECK.
- T77 If the migration is run against a DB where the constraint name differs (simulated by renaming first), it raises `gate3.app_events_check_name_drift` and does not create a second CHECK.
- T78 PII-safe metadata: scanning all Gate 3 `app_events` rows produced during the test suite, no metadata field contains a name, email, phone number, address, or notes-shaped string (regex assertion; case-insensitive).

### 9.14 Loaded-row authorization & cross-workspace spoof (v5)

Personas: `userA` is admin of `wsA` only; `userB` is admin of `wsB` only. A `contactB` and `customerB` are seeded in `wsB` via direct service-role inserts in the fixture.

- T79 `contact.update({ contact_id: contactB.id, workspace_id: wsA.id, ...patch })` called as `userA` → rejected with role-check failure against derived `wsB`; `contactB` row unchanged (assert by row hash / `updated_at`).
- T80 `contact.trash({ contact_id: contactB.id, workspace_id: wsA.id })` called as `userA` → rejected; `contactB.deleted_at` still NULL.
- T81 `contact.restore({ contact_id: contactB_trashed.id, workspace_id: wsA.id })` called as `userA` → rejected; row unchanged.
- T82 `customer.update({ customer_id: customerB.id, workspace_id: wsA.id, ...patch })` as `userA` → rejected; row unchanged.
- T83 `customer.changeStatus({ customer_id: customerB.id, workspace_id: wsA.id, to_status: 'won' })` as `userA` → rejected; status unchanged.
- T84 `customer.assign({ customer_id: customerB.id, workspace_id: wsA.id, assigned_to: userA.id })` as `userA` → rejected; `assigned_to` unchanged.
- T85 `customer.trash({ customer_id: customerB.id, workspace_id: wsA.id })` as `userA` → rejected; row unchanged.
- T86 `customer.restore({ customer_id: customerB_trashed.id, workspace_id: wsA.id })` as `userA` → rejected; row unchanged.
- T87 `customer.create({ contact_id: contactB.id, workspace_id: wsA.id, ... })` as `userA` → rejected (`gate3.workspace_id_mismatch` or role-check failure against derived `wsB`); no customer row created in either workspace.
- T88 `customer.create({ contact_id: contactA.id, ... })` (no `workspace_id` supplied) as `userA` → succeeds; persisted `customers.workspace_id = contactA.workspace_id = wsA.id` (asserted by reload).
- T89 `contact.restore({ contact_id: contactA_trashed.id })` as `userA` (admin in wsA) → succeeds; reloaded row has `deleted_at IS NULL AND deleted_by IS NULL AND purge_after IS NULL`; `updated_by = userA.id`.
- T90 `customer.restore({ customer_id: customerA_trashed.id })` as `userA` → succeeds; reloaded row has `deleted_at IS NULL AND deleted_by IS NULL AND purge_after IS NULL`; `updated_by = userA.id`.
- T91 `customer.restore({ customer_id: customerA_trashed.id })` where `contactA` is currently trashed → rejected with typed `gate3.contact_is_trashed`; customer row unchanged.
- T92 Concurrent restore race: trash customer X, create active customer X' for same `(workspace_id, contact_id)`, then call `customer.restore({ customer_id: X.id })` from two parallel transactions where the trigger check passes in both due to timing. The transaction that loses the partial-UNIQUE 23505 surfaces typed `gate3.active_customer_already_exists` (mapped from SQLSTATE 23505) — not a raw Postgres error. Repeat N=20.
- T93 Active-row invariant — INSERT: service-role INSERT of an active contact with `deleted_by = some_uuid` → AFTER trigger raises `gate3.active_row_invariant_violation`.
- T94 Active-row invariant — UPDATE: service-role UPDATE that clears `deleted_at` but leaves `purge_after` non-NULL → raises `gate3.active_row_invariant_violation`. Same assertion for `customers`.
- T95 Trashed-row invariant: service-role UPDATE that sets `deleted_at = now()` but leaves `deleted_by IS NULL` → raises (also caught by `*_validate_actor_fields_biud`, but T95 asserts the AFTER invariant fires too if BEFORE is bypassed). Service-role trash UPDATE with `purge_after = NULL` → raises `gate3.trashed_row_invariant_violation`.

### 9.15 Transactional RPC implementation (v6)

- T96 Lock-sensitive mutations run in **one DB transaction**: for each Gate 3 mutation, the server function makes exactly one `supabaseAdmin.rpc('server_gate3_*', ...)` call and no separate `.select()`/`.update()`/`.insert()`/`.delete()` calls on `contacts`/`customers` before or after. Verified per-mutation by spying on the `supabaseAdmin` client in a test harness.
- T97 RPC grants: each `public.server_gate3_*` function has `EXECUTE` granted **only** to `service_role`; calling it as `authenticated` returns SQLSTATE `42501`; calling it as `anon` returns `42501`. Asserted via `information_schema.role_routine_grants` (or `pg_proc` + `has_function_privilege`).
- T98 Contact-trash / customer-create concurrency runs against the **real DB RPC**: in two parallel transactions, T_A calls `server_gate3_contact_trash(_actor, c1)` and T_B calls `server_gate3_customer_create(_actor, c1, ...)`. Repeat N=20. The loser surfaces typed `gate3.contact_has_active_customer` or `gate3.contact_is_trashed`. **No interleaving leaves an active customer referencing a trashed contact.** Replaces the v4 T64 mock-handler variant for the lock-sensitive path.
- T99 Static scan: an AST-based test (or `ts-morph` walk) over `src/lib/*.functions.ts` and `*.server.ts` asserts that for each Gate 3 mutation server function, the handler body contains exactly one `supabaseAdmin.rpc('server_gate3_*', ...)` call and zero `supabaseAdmin.from('contacts'|'customers').(select|update|insert|delete|upsert)(...)` calls. Catches future split-transaction regressions at PR time.
- T100 Browser/client cannot call Gate 3 mutation RPCs directly: from a persona's RLS-scoped Supabase client (`anon`/`authenticated`), `client.rpc('server_gate3_contact_trash', {...})` returns `42501 permission denied for function`. Repeated for one representative RPC per entity.
- T101 Platform admin without workspace membership cannot mutate via either path: (a) calling the TanStack server function as a platform-admin-only persona → rejected before RPC; (b) calling `supabaseAdmin.rpc('server_gate3_*', { _actor_user_id: platform_admin.id, ... })` directly → the RPC's internal role check against the loaded row's workspace rejects with `gate3.forbidden`. Asserts the RPC enforces the rule independently of the server-function layer.

---





## 10. Open questions — all resolved (v3)

| # | Question | Resolution |
|---|----------|------------|
| Q1 | `pg_trgm` / `citext` extensions | Explicit `create extension if not exists ... with schema extensions;` in leading sub-migration. |
| Q2 | contacts vs separate companies table | Single table with `kind` discriminator. |
| Q3 | `customer_status` enum | `lead_new`, `contacted`, `qualified`, `proposal`, `negotiation`, `won`, `lost`, `inactive`. No `archived`. |
| Q4 | helper redundancy | Skip `_internal_user_is_active_workspace_member`; reuse existing helper. |
| Q5 | phone normalizer | Server-side TR-aware, no library (§7.1). DB enforces only safe format. |
| Q6 | `app_events` allow-list mechanism | Option A — extend CHECK. |
| Q7 | `owner_user_id` | Keep; renamed to `account_owner_user_id`. |
| Q8 | trash cascade | No auto-cascade; trash blocked when active customer references contact. |
| Q9 | consent / DNC flags | Deferred. |
| Q10 | platform-admin CRM access | Zero RLS visibility; future audited server fn only. |
| Q11 | `citext` reference | Use `extensions.citext`. Fallback: `text` + normalized columns, decided **before** SQL apply if `extensions.citext` cannot be referenced — never silently swapped. |
| Q12 | `purge_after` interval | `now() + interval '30 days'`. Purge job deferred. |
| Q13 | trash reason enum | `user_request`, `duplicate`, `mistake`, `not_relevant`, `other`. No `merge`. |

No open questions remain. Plan is ready for Codex final review before SQL.

---

## 11. Risks & mitigations

| risk | mitigation |
|------|------------|
| Audit bypass via direct client DML | **No client write grants**; server fns are the only mutation path; T8–T13 enforce |
| Platform admin accidentally gains CRM visibility | T5 + §3.4 + grep test T47 |
| Turkish folding wrong | `_internal_tr_fold` + tests T38 |
| Cross-workspace `customer.contact_id` | integrity trigger + T35 |
| Assignment used as authorization later | documented (§3.4); no `assigned_to` in RLS |
| Hard delete leaked | no DELETE policy/grant; no server fn |
| PII in `app_events` | allow-listed metadata; T20 regex assertion |
| `display_name` tampering | DB-computed trigger; T32–T34 |
| Trash of referenced contact orphans customers | T23 — trash blocked when active customer exists |
| Immutable identity columns mutated | immutability triggers + T27–T31 |
| Notes added back accidentally | T44 schema assertion (no `notes` column) |
| `auth.uid() is null` mistaken for service-context | replaced by `private._internal_is_service_context()`; T50–T53 enforce |
| Trigger silently sets actor from session | triggers never derive actor; T55–T58 enforce non-NULL; T59–T63 enforce caller identity |
| Contact-trash / customer-create race orphans data | `SELECT ... FOR UPDATE` on referenced contact in `customers_validate_contact_workspace_biud`; aligned lock order in contact-trash trigger; T64–T66 enforce |
| Generic 23505 on restore confuses callers | `customers_validate_restore_uniqueness_bu` raises typed `gate3.active_customer_already_exists`; T67–T68 enforce |
| Platform admin gains CRM mutation via server fn | server fn membership check rejects platform-admin-only callers; T69–T72 enforce |
| `app_events` CHECK silently duplicated or drifted | named constraint drop/recreate with name-drift assertion; T73–T77 enforce |
| `pipeline_stage`/`last_activity_at` re-introduced without consumer | deferred from Gate 3; absent in §2.2; future gate adds with explicit non-authorization marking |
| Cross-workspace spoof via caller-supplied `workspace_id` under service-role | §7.3 loaded-row authorization rule executed inside transactional RPC (§7.4); T79–T88 enforce |
| Restore leaves stale `purge_after`/`deleted_by` on active row | active-row invariant trigger `*_active_row_invariant_aiud`; T93–T95 enforce |
| `customer.restore` revives onto a now-trashed contact | RPC locks customer + contact, raises `gate3.contact_is_trashed`; T91 enforces |
| Concurrent 23505 leaks raw Postgres error | RPC maps SQLSTATE 23505 to typed `gate3.active_customer_already_exists`; T92 enforces |
| Split-transaction race (REST `.select()` + `.update()`) silently defeats lock-based protection | **Transactional-RPC rule (§7.4)**: all Gate 3 mutations implemented as single service-role-only RPCs; T96 (single-rpc-call), T98 (real-DB concurrency), T99 (static AST scan) enforce |
| Gate 3 mutation RPC accidentally callable by `authenticated` or `anon` | `REVOKE ALL ... FROM public, anon, authenticated; GRANT EXECUTE TO service_role`; T97, T100 enforce |
| Platform admin bypasses RPC role check | RPC performs its own role check against loaded row's workspace independently of server-fn layer; T101 enforces |

---

## 12. Out of scope (Gate 3 non-goals)

- ❌ Properties / listings / deals / tasks / activities / notes
- ❌ Tags, merge/dedupe, bulk import
- ❌ Consent / DNC flags
- ❌ Any UI
- ❌ Billing, AI, PDF, admin panel, support UI
- ❌ Storage policy changes
- ❌ Hard-delete workflow
- ❌ Platform-admin CRM access path
- ❌ `display_name_override`

---

**Next step:** Codex final review of v6. After sign-off, Gate 3 will be split into:
- 3A — extensions (`citext`, `pg_trgm` in `extensions`) + enums (`contact_kind`, `customer_status`, `customer_source`, `trash_reason`) + tables + indexes
- 3B — triggers (display_name, immutability, timestamps, actor-field validation, integrity with `FOR UPDATE` lock, trash-state-guard via `_internal_is_service_context()`, trash-block-with-active-customer, restore-uniqueness, active-row invariant, search) + `private._internal_is_service_context()` helper
- 3C — RLS policies + read-only grants
- 3D — `app_events` CHECK migration (named drop/recreate with drift assertion) + **transactional RPCs** (`private._internal_gate3_*` + `public.server_gate3_*` per §7.4, with `SECURITY DEFINER`, `search_path = ''`, `REVOKE ALL ... GRANT EXECUTE TO service_role`) implementing §7.3 loaded-row authorization + actor-field payloads + platform-admin isolation + 23505 → typed-error mapping. TanStack server functions become thin RPC callers.
- 3E — runtime test suite G3-T1..T101 (includes static AST scan T99 and real-DB concurrency T98)

---

## Gate 3 v6 final summary

### Final tables
- `public.contacts`
- `public.customers`

(No `contact_tags`, no `notes` table, no activities/properties/deals.)

### Final enums
- `contact_kind`: `person`, `company`
- `customer_status`: `lead_new`, `contacted`, `qualified`, `proposal`, `negotiation`, `won`, `lost`, `inactive`
- `customer_source`: `unknown`, `manual`, `website_form`, `referral`, `phone_inbound`, `walk_in`, `import`, `marketplace`, `social_media`, `partner`
- `trash_reason`: `user_request`, `duplicate`, `mistake`, `not_relevant`, `other`

### Final server functions (Gate 3 surface)
- `contact.create`, `contact.update`, `contact.trash`, `contact.restore`
- `customer.create`, `customer.update`, `customer.changeStatus`, `customer.assign`, `customer.trash`, `customer.restore`
- Each server function is a **thin RPC caller**: it requires `requireSupabaseAuth`, validates input with Zod, calls exactly one `supabaseAdmin.rpc('server_gate3_*', ...)`, maps typed errors, and emits `recordEventBestEffort` using the DTO returned by the RPC. No `.select()` / `.update()` / `.insert()` / `.delete()` chains for Gate 3 mutations.

### Final RPC surface (v6)
- `public.server_gate3_contact_create`, `..._contact_update`, `..._contact_trash`, `..._contact_restore`
- `public.server_gate3_customer_create`, `..._customer_update`, `..._customer_change_status`, `..._customer_assign`, `..._customer_trash`, `..._customer_restore`
- Each wraps a `private._internal_gate3_*` core. `SECURITY DEFINER`, `SET search_path = ''`, fully schema-qualified. `REVOKE ALL ... FROM public, anon, authenticated; GRANT EXECUTE ... TO service_role`. Browser/client cannot invoke directly.

### Final RLS posture
- SELECT-only for `authenticated` on both tables (active rows for members; trash for ≥ admin).
- **No** INSERT/UPDATE/DELETE policies. **No** write grants to `authenticated`/`anon`.
- **No** `current_user_is_platform_admin()` in any CRM policy. Server functions and RPCs both reject platform-admin-only callers; **authorization is bound to the loaded row's `workspace_id` (v5) and executed inside a transactional RPC (v6)**, not caller input.
- Triggers enforce immutability, actor-field validation (non-NULL on create/update/trash), trash-state-guard via `private._internal_is_service_context()` (not `auth.uid() is null`), trash-block-with-active-customer (with row lock), restore-uniqueness, active-row invariant, integrity (with `FOR UPDATE` on referenced contact), display_name compute, timestamps, search refresh.

### Final `app_events` additions
`contact.created`, `contact.updated`, `contact.trashed`, `contact.restored`, `customer.created`, `customer.updated`, `customer.status_changed`, `customer.assigned`, `customer.trashed`, `customer.restored` — all best-effort, allow-listed metadata, no PII. CHECK constraint migrated by named drop/recreate with drift assertion (§8.2). `workspace_id` recorded from the **loaded row** (via DTO returned by the RPC). Best-effort-after-RPC is the documented Gate 3 default (§7.4.6).

### Final test list
G3-T1..T101 (§9). v6 adds T96–T101: single-RPC-call assertion per mutation (T96), RPC grants (T97), real-DB concurrency against the RPC (T98), AST static scan forbidding split-transaction REST chains (T99), client-cannot-call-RPC (T100), and platform-admin-cannot-mutate-via-either-path (T101).

### Remaining risks (post-v6)
- `extensions.citext` reference fails on this Supabase setup → mitigated by the documented fallback path: switch to `text` + normalized columns **before** SQL apply.
- Server phone normalizer produces a false-negative E.164 → mitigated by always preserving `primary_phone_raw` and including digit-folded copy in search.
- 30-day `purge_after` with no purge job → trashed rows accumulate; acceptable until the hardening gate ships the purge sweeper.
- `customer_status` enum churn → additive-only ALTER TYPE in future gates.
- `auth.role()` semantics in trigger context vary across Supabase versions → `_internal_is_service_context()` ORs `current_setting('request.jwt.claim.role', true)` with `auth.role()`; T50 must pass against the actual deployed environment before 3B is merged.
- Lock-order regressions in future triggers that touch both `contacts` and `customers` → §4.3 documents the canonical order (contact → customers ordered by id); future triggers (and RPCs) must follow it.
- A future contributor implements a Gate 3 mutation as REST `.select()` + `.update()` → T99 static scan fails CI; §7.4 is the canonical reference.
- A future Gate 3 RPC is granted to `authenticated` or `anon` by mistake → T97 / T100 fail.

### Readiness
**Ready for Codex final review before SQL and server-function docs.** All v5 Codex feedback items addressed (transactional-RPC blocker resolved). No open questions. No deferred decisions blocking 3A.

---

## Gate 3 v6 patch report

Changes applied vs v5:
1. **Transactional-RPC implementation rule** added as new §7.4. `SELECT ... FOR UPDATE` from PostgREST runs in its own transaction; lock-based race protection requires the mutation to run in the **same** transaction. Therefore every Gate 3 mutation that depends on row locks, atomic validation, loaded-row authorization, or active/trashed uniqueness MUST be a single service-role-only Postgres RPC invoked via `supabaseAdmin.rpc(...)`. Multi-statement REST chains for these mutations are forbidden. (§7.4; T96, T98, T99)
2. **Default: all Gate 3 mutations use transactional RPCs** (including `contact.create` and `contact.update`) to keep behavior uniform and prevent future accidental split-transaction bugs. The §7.3 loaded-row authorization spec is now executed **inside** the RPC, in the same transaction as the mutation. (§7.4; full RPC surface listed)
3. **Two-layer RPC pattern**: `private._internal_gate3_<entity>_<action>` core + `public.server_gate3_<entity>_<action>` thin wrapper. `SECURITY DEFINER`, `SET search_path = ''`, fully schema-qualified. (§7.4.1)
4. **RPC grants** specified: `REVOKE ALL ON FUNCTION ... FROM public, anon, authenticated; GRANT EXECUTE ON FUNCTION ... TO service_role`. Private cores not granted to any role. Browser/client cannot call directly — PostgREST returns `42501`. (§7.4.2; T97, T100)
5. **RPC inputs/DTO**: `_actor_user_id` is passed from the TanStack server-function layer; RPC does not call `auth.uid()` (it runs under service role). RPC returns a small **non-PII DTO** (`row_id`, `workspace_id`, `event_type`, allow-listed `metadata`). (§7.4.3)
6. **Typed errors centralized in the RPC**: `gate3.row_not_found`, `gate3.workspace_id_mismatch`, `gate3.forbidden`, `gate3.contact_is_trashed`, `gate3.contact_has_active_customer`, `gate3.active_customer_already_exists`, `gate3.active_row_invariant_violation`, `gate3.trashed_row_invariant_violation`, `gate3.actor_field_required`. SQLSTATE 23505 → `gate3.active_customer_already_exists` mapped inside the RPC. (§7.4.4)
7. **Server-function obligations reaffirmed**: outer `requireSupabaseAuth`, Zod input validation, pass `caller_user_id` as `_actor_user_id`, never trust caller `workspace_id` for existing-row mutations, map typed DB errors to stable API errors, call `recordEventBestEffort` with RPC DTO after success. No separate REST select/update chains for Gate 3 mutations. (§7.4.5)
8. **`app_events` strategy under RPC**: default = best-effort after successful RPC (Gate 3 does not issue bearer credentials; direct client DML is denied). Atomic in-RPC insert is permitted for future events that need it; none required in Gate 3. (§7.4.6, §8)
9. **Function categorization**: per Codex — A (non-race-sensitive simple ops, may use REST): **none in Gate 3**. B (lock-sensitive, requires transactional RPC): **all 10 Gate 3 mutations**. (§7.4)
10. **Tests added** (T96–T101): single-RPC-call assertion, RPC grants, real-DB concurrency, AST static scan, client-cannot-call-RPC, platform-admin-cannot-mutate-via-either-path. Test count grows from 95 → 101. (§9.15)
11. **Sub-gate breakdown updated**: 3D now produces the RPC pair per mutation plus the thin server-function callers; 3E runs G3-T1..T101.
12. **Risks table extended** with 3 v6-specific risks (split-transaction race, RPC-granted-to-wrong-role, platform-admin-bypasses-RPC). (§11)

All previously approved decisions preserved:
- server-function-mediated writes (now RPC-backed)
- no client INSERT/UPDATE/DELETE on contacts/customers
- SELECT-only RLS
- no platform-admin CRM RLS escape hatch
- `contacts.notes` absent
- `display_name` DB-computed
- identity/tenancy immutability
- contact trash blocked by active customers
- customer create locks referenced contact row (inside RPC)
- service context helper, not `auth.uid() is null`
- actor fields explicitly passed by server functions to RPC
- row-derived authorization (executed inside RPC)
- Turkish search
- PII-safe `app_events`
- no UI, no SQL yet, no implementation yet

**Readiness: ready for Codex final review before SQL and server-function docs.**

---

## Gate 3 v5 patch report

Changes applied vs v4:
1. **Loaded-row authorization rule** added to §7 common contract and formalized per-function in new §7.3. All non-create server functions take a row id, `SELECT ... FOR UPDATE` the target row, derive `workspace_id` from the loaded row, and authorize against that derived workspace. Caller-supplied `workspace_id` is advisory/rejected and never the auth source. Closes the cross-workspace spoof path under service-role mutation. (§7, §7.3; T79–T86)
2. **`customer.create` derives workspace from contact row.** Server loads `contact_id` `FOR UPDATE`, rejects if trashed, derives `workspace_id` from the contact, then authorizes and inserts with the derived value. Caller `workspace_id` mismatch → `gate3.workspace_id_mismatch`. (§7.3; T87–T88)
3. **`customer.restore` rejected if linked contact trashed.** Server fn additionally loads the contact `FOR UPDATE` and raises `gate3.contact_is_trashed` before the customer UPDATE. (§7.3; T91)
4. **Restore cleanup fully specified.** `contact.restore` and `customer.restore` clear `deleted_at`, `deleted_by`, `purge_after` and set `updated_by = caller_user_id`. (§7.2; T89–T90)
5. **Active-row invariant trigger** added on both tables (`*_active_row_invariant_aiud`, AFTER INSERT/UPDATE). Final stored state: active rows must have `deleted_by IS NULL AND purge_after IS NULL`; trashed rows must have both non-NULL. Typed errors `gate3.active_row_invariant_violation` / `gate3.trashed_row_invariant_violation`. (§4.3; T93–T95)
6. **Concurrent unique-violation mapping.** Server functions catch SQLSTATE 23505 on the partial UNIQUE `(workspace_id, contact_id) WHERE deleted_at is null` and map to typed `gate3.active_customer_already_exists`. Complements the BEFORE trigger which handles the non-racing case. (§7 common contract, §7.3; T92)
7. **Platform-admin rule reaffirmed against the loaded row.** Platform-admin status alone gives no Gate 3 CRM mutation access; caller must hold the required role in the **loaded row's** workspace. (§7 common contract)
8. Sub-gate breakdown updated: 3B adds active-row invariant trigger; 3D adds §7.3 loaded-row spec and 23505 mapping. Test count grows from 78 → 95.

All previously approved decisions preserved:
- server-function-mediated writes only
- no client INSERT/UPDATE/DELETE on contacts/customers
- SELECT-only RLS
- no platform-admin CRM RLS escape hatch
- `contacts.notes` absent
- `display_name` DB-computed
- identity/tenancy immutability
- contact trash blocked by active customers
- customer create locks referenced contact row
- service context helper, not `auth.uid() is null`
- actor fields explicitly set by server functions
- Turkish search
- PII-safe `app_events`
- no UI, no SQL yet, no implementation yet

**Readiness: ready for Codex final review before SQL.**

---

## Gate 3 v4 patch report

Changes applied vs v3:
1. New helper `private._internal_is_service_context()` (§4.3a). Trash-state guards and any trigger permitting service-role-only mutation of `deleted_at`/`deleted_by`/`purge_after` switched from `auth.uid() is null` to this helper. (§4.3, §5, §7.2; T50–T53)
2. Actor identity now supplied explicitly by server functions on every mutation. Triggers (`*_validate_actor_fields_biud`) validate non-NULL and never overwrite. `contacts_set_audit_fields_biud` split into `contacts_set_timestamps_biud` (timestamps only) + `contacts_validate_actor_fields_biud` (actor non-NULL). Same on `customers`. (§4.3, §7 common contract, §7.2; T55–T63)
3. `customers_validate_contact_workspace_biud` now `SELECT ... FOR UPDATE` on the referenced contact before validating, serializing customer create/update against contact trash. Contact-trash trigger uses aligned lock order over `customers` (by id asc). (§4.3, §5; T64–T66)
4. `customers_validate_restore_uniqueness_bu` added: restore fails with typed `gate3.active_customer_already_exists` if another active customer for the same `(workspace_id, contact_id)` exists. (§4.3, §5; T67–T68)
5. Platform-admin status alone gives no Gate 3 CRM access. Server functions require workspace membership/role via existing Gate 1 helpers. (§3 reaffirmed, §7 common contract; T69–T72)
6. `app_events` CHECK migration made explicit: drop existing named constraint `app_events_event_type_check`, recreate with same name and expanded value set, with `gate3.app_events_check_name_drift` raise if the pre-existing name doesn't match. (§8.2; T73–T77)
7. `customers.pipeline_stage` and `customers.last_activity_at` deferred from Gate 3 schema (struck through in §2.2 and §2.2 indexes). Will be added in a future gate where they have a consumer; if reinstated they must be reserved/nullable and excluded from authorization. (§2.2)
8. Trash defaults updated to show explicit `caller_user_id` payload (§7.2). Restore explicitly clears `deleted_at` / `deleted_by` / `purge_after` and sets `updated_by`. (§7.2)
9. Risks table extended with eight v4-specific risks (§11). Sub-gate breakdown updated for v4 (3B helper + actor validation; 3D explicit CHECK migration). Test count grows from 49 → 78.

All previously approved v3 decisions preserved:
- server-function mediated writes only; no client INSERT/UPDATE/DELETE on `contacts`/`customers`
- SELECT-only RLS; no platform-admin CRM RLS escape hatch
- `contacts.notes` absent
- `display_name` DB-computed
- identity/tenancy immutability
- contact trash blocked by active customers
- Turkish search with `pg_trgm` + `extensions.citext` (fallback documented)
- `app_events` PII-safe metadata
- no UI, no SQL yet, no implementation yet

---

## Gate 3 v3 final summary (historical)

---

## Gate 3 v2 patch report

Changes applied vs v1:
1. CRM mutations moved entirely to server functions; client INSERT/UPDATE/DELETE grants removed. SELECT-only RLS for `authenticated`. (§3, §7)
2. `contacts.notes` removed from schema and search payload; deferred to Notes/Activities gate. (§1.3, §2.1, §6.1, T44)
3. `display_name` is DB-computed via trigger; caller value always overwritten. (§4.3, §4.4, T32–T34)
4. Immutability triggers added for `contacts.{id, workspace_id, created_at, created_by}` and `customers.{id, workspace_id, contact_id, created_at, created_by}`. (§4.3, T27–T31)
5. Trash blocked when active customer references contact. No auto-cascade. (§5, T23)
6. Trash/restore are server-function-only; trash-state-guard trigger blocks any authenticated UPDATE of `deleted_at`/`purge_after`. (§4.3, §5, §7)
7. Extensions made explicit (`citext`, `pg_trgm` in `extensions`); UUID generation schema-qualified. (§10 resolved Q1)
8. `customers.owner_user_id` → `customers.account_owner_user_id`. (§2.2)
9. `app_events` stays best-effort but documented as un-bypassable in Gate 3 because no client writes exist. (§8)
10. Test plan expanded with T5, T8–T14, T15–T20, T23, T27–T31, T32–T34, T44, T47.
