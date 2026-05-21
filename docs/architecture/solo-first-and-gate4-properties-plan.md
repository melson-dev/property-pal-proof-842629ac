# Solo-First CRM Architecture Decision + Gate 4 Properties Access Model

Status: **REVIEW-ONLY**. No SQL, no migrations, no RPCs, no server-function
changes, no UI changes implied by this document. Gate 3 SQL/RLS/RPCs are
frozen. `assigned_to` / `account_owner_user_id` stay on `customers` as-is.

Companion to:
- `docs/gate3-contacts-customers/README.md`
- `docs/gate3-security/README.md`
- `docs/gate3-migrations/`
- `docs/gate3-server-functions/`

---

## 1. Decision summary

1. **Workspace stays as the technical tenant boundary.** `workspace_id`,
   `workspace_members`, workspace-scoped billing/config/isolation, and all
   existing Gate 1–3 RLS remain unchanged.
2. **Product UX shifts to solo-first.** Default mental model is
   "my contacts / my customers / my properties." Team/workspace language is
   hidden in the solo UI. Office/team mode is an optional, future surface.
3. **Gate 3 contacts/customers remain workspace-readable.** This is a
   documented transitional model. We will not imply true private ownership
   for contacts/customers across multiple workspace members until
   `owner_user_id` + `visibility` are introduced on those tables.
4. **Gate 4 (properties/portfolios) is designed owner-private from day one.**
   Workspace membership alone MUST NOT grant read on a private property.
5. **Sharing model is prepared at schema level in Gate 4.** Share-by-email
   UX may ship as a sub-gate after core property CRUD.
6. **No platform-admin CRM/property data escape hatch.** Same posture as
   Gate 3 §6.

---

## 2. Why "workspace as tenant, solo-first UX" instead of removing workspaces

| Concern | Removing workspaces | Keep workspace, hide UI (chosen) |
|---|---|---|
| Billing/quota boundary | Must be reinvented per-user | Already exists (workspaces) |
| Gate 1–3 RLS / RPC contract | Wholesale rewrite | Untouched |
| Office/team upgrade path | Requires re-introducing a tenant | Native — invite a member |
| Risk of regression | High (touches every Gate 1–3 invariant) | Zero schema risk |
| Time-to-Gate-4 | Weeks | Days (no schema work) |

Workspace stays as the **invisible** tenant. Every new user gets exactly
one `workspaces` row with `is_personal = true` at signup (already on the
schema). The solo UI never names it.

---

## 3. Transitional honesty rule

Until contacts/customers have `owner_user_id` + `visibility`:

- In a **personal workspace with exactly one member**, the UI may say
  "My contacts" / "My customers" — there is exactly one member, so the
  statement is true.
- In a **workspace with ≥2 members**, the UI MUST NOT present
  contacts/customers as private to the viewer. The current RLS makes them
  workspace-readable to every member. Showing them as "mine" would be a
  privacy lie.

This is the contract that gates the Gate 3F solo polish (§4). It is
enforced by the member-count check, not by trust.

---

## 4. Gate 3F solo polish (UI-only, separate approval)

Scope, if approved as a separate small change:

- Hide "Assigned to" controls and columns when `workspace_members` count
  for the current workspace is exactly 1.
- Hide "Account owner" from customer detail/list UI for now (always —
  the column stays in DB; UI just stops rendering it).
- Never render raw `user_id` UUIDs in the UI. If a name is unavailable,
  render a neutral placeholder.
- Replace any visible "workspace" wording in the solo UI with personal
  framing ("My contacts", "My customers"), gated on
  `is_personal = true AND member_count = 1`.

Out of scope for this polish:
- No schema, RLS, RPC, or server-function changes.
- No removal of `assigned_to` / `account_owner_user_id` from DB.
- No team-management UI.
- No invite flow.
- No share UI.

This polish is **proposed, not approved** by this document. Implement only
after explicit go-ahead.

---

## 5. Gate 4 Properties access model (review-only target)

### 5.1 Tenancy

- `properties.workspace_id NOT NULL` — tenant boundary, same role as
  Gate 3 tables.
- Workspace membership remains a **necessary** precondition for any read
  or write. It is **not sufficient** for private rows.

### 5.2 Ownership

- `properties.owner_user_id uuid NOT NULL` — the user who owns the
  property record. Set at create-time from the authenticated actor; not
  re-assignable in v1 (transfer is a future feature behind its own RPC).
- `owner_user_id` is the **authorization principal** for private rows,
  not an analytics field.

### 5.3 Visibility

- `properties.visibility property_visibility NOT NULL DEFAULT 'private'`
- Enum candidates (final names TBD in Gate 4 plan):
  - `private` — only owner + accepted shares can read/write.
  - `workspace` — every workspace member can read; write rules per role.
  - (Reserved for later: `shared_link`, `public`. Not in v1.)
- Default `private` is intentional: solo users get the right behavior with
  no UI choice required.

### 5.4 RLS shape (target, not SQL)

Read policy on `properties` is the AND of:
1. `deleted_at IS NULL`
2. `current_user_is_workspace_member(workspace_id)` (tenant gate)
3. One of:
   - `visibility = 'workspace'`, OR
   - `owner_user_id = auth.uid()`, OR
   - `EXISTS (accepted share row for (property_id, auth.uid()))`

Write surface is service-role-only RPCs (same pattern as Gate 3):
`server_gate4_property_{create,update,trash,restore,share,unshare,...}`,
each enforcing owner-or-accepted-edit-share authorization on the
loaded row, with `_actor_user_id` explicit. **`auth.uid()` is not used
for authorization inside service-role RPCs** (Gate 3 §3 still applies).

Trash visibility: owner sees own trash; workspace admin sees workspace
trash for `visibility='workspace'` rows only. Private trashed rows are
**not** visible to workspace admins who are not the owner.

### 5.5 Platform admin

No RLS escape hatch on `properties`. Same posture as Gate 3 §6. A future
audited admin-access RPC may be added, separately scoped.

---

## 6. Sharing model (schema-ready in Gate 4; UX may sub-gate)

### 6.1 Table sketch (review-only, not SQL)

`resource_shares`:

| Column | Notes |
|---|---|
| `id uuid PK` | |
| `workspace_id uuid NOT NULL` | tenant binding |
| `resource_type text NOT NULL` | `'property'` in v1; extensible |
| `resource_id uuid NOT NULL` | FK enforced per-type via trigger, not hard FK |
| `owner_user_id uuid NOT NULL` | who granted the share |
| `shared_with_email citext NOT NULL` | normalized lowercase |
| `shared_with_user_id uuid NULL` | filled when the invitee signs in / matches |
| `permission share_permission NOT NULL` | `view` \| `edit` |
| `status share_status NOT NULL DEFAULT 'pending'` | `pending` \| `accepted` \| `revoked` |
| `created_at`, `updated_at`, `created_by`, `updated_by` | standard audit |
| `accepted_at`, `revoked_at` | lifecycle timestamps |
| unique `(resource_type, resource_id, shared_with_email) where status <> 'revoked'` | one active share per invitee per resource |

### 6.2 Lifecycle

1. **Create share** (RPC): owner provides email + permission. Row inserted
   `status='pending'`. App event recorded.
2. **Accept** (RPC, called by the invitee on first sight): if
   `shared_with_user_id IS NULL` and the invitee's email matches,
   bind `shared_with_user_id = auth.uid()`, set `status='accepted'`,
   set `accepted_at`. Read access begins now.
3. **Revoke** (RPC, by owner): `status='revoked'`, `revoked_at` set.
   Read access ends immediately.
4. **Permission change**: revoke + recreate, or dedicated RPC. TBD.

Pending shares grant **no** read access. Authorization requires
`status='accepted'` AND `shared_with_user_id = auth.uid()`.

### 6.3 UX filters (target)

List filters on Properties:
- **Mine** — `owner_user_id = auth.uid()`
- **Shared with me** — accepted share where `shared_with_user_id = auth.uid()`
- **Shared by me** — owner with at least one non-revoked share

### 6.4 Sub-gate option

If Gate 4 scope grows, ship the schema (`owner_user_id`, `visibility`,
`resource_shares`) with core property CRUD first, and ship the
share-by-email UX as Gate 4.1. The schema must be sharing-ready on day
one regardless.

---

## 7. What this means for existing Gate 3 data (deferred)

Explicitly **not done now**:

- No `owner_user_id` / `visibility` on `contacts` / `customers`.
- No `resource_shares` rows for contacts/customers.
- No drop of `assigned_to` / `account_owner_user_id`.
- No backfill, no migration.

When we later migrate Gate 3 to the same model, the planned path is:

1. Add nullable `owner_user_id` and `visibility` to `contacts` / `customers`.
2. Backfill `owner_user_id = created_by`, `visibility = 'workspace'` (this
   preserves current behavior exactly).
3. Set NOT NULL.
4. Extend RLS to the same shape as §5.4.
5. Decide fate of `assigned_to` / `account_owner_user_id` (likely keep as
   workflow metadata in office mode; hide in solo UI).

None of that happens in this gate.

---

## 8. Platform-admin & audit posture

Unchanged from Gate 3 §6:

- No `OR current_user_is_platform_admin()` in any property or
  resource_shares read policy.
- Service-role RPCs continue to require workspace membership + (owner OR
  accepted edit share) on the loaded row.
- A future audited admin-access path is a separate, named feature with
  its own `platform_admin_audit` writes and a distinct `app_events` type.

---

## 9. App events (target)

New event types proposed for Gate 4 (final names in Gate 4 plan):

- `property.created`, `property.updated`, `property.trashed`,
  `property.restored`
- `property.share.created`, `property.share.accepted`,
  `property.share.revoked`

Metadata follows the Gate 2/3 allow-list rule: IDs, statuses, enum
values, hashes — never PII (no emails in cleartext beyond the
`shared_with_email` column itself, never in `app_events.metadata`).

---

## 10. What MUST NOT happen as a result of this document

- No SQL written.
- No migrations created.
- No RLS edits.
- No RPC edits.
- No server-function edits.
- No removal of `assigned_to` / `account_owner_user_id`.
- No Gate 4 implementation kickoff.
- No UI changes (the Gate 3F solo polish in §4 is a separate proposal
  awaiting its own approval).
- No share UI, no team UI, no invite flow.

---

## 11. Open questions to resolve before Gate 4 SQL plan

1. Final name of the visibility enum and its values (`private` /
   `workspace` confirmed; any third value at v1?).
2. Whether `properties` needs a `portfolio_id` from day one or
   portfolios land as Gate 4.1.
3. Transfer-of-ownership semantics: out of scope for v1 (confirm).
4. Whether `resource_shares` is generic from day one or
   `property_shares`-only with a rename later. Recommendation:
   generic (`resource_type`) — costs nothing now, avoids a rename.
5. Pending-share discovery: do invitees see pending shares before
   accepting? Recommendation: no read of resource until accepted;
   surface "X invited you to a property" via a notifications surface
   later.
6. Rate-limit posture for `share.create` (abuse vector: email spam).
   Reuse Gate 2 `rate_limit_counters`.

These are the items the Gate 4 SQL/RLS plan will answer. They are
**not** decisions for this document.

---

## 12. Next step

Await explicit approval to proceed in one of:

- **(a)** Implement the Gate 3F solo UI polish in §4 (UI-only).
- **(b)** Produce the Gate 4 SQL/RLS/RPC plan (still review-only, no
  migrations) based on §5–§9.
- **(c)** Both, in that order.

Stop here.
