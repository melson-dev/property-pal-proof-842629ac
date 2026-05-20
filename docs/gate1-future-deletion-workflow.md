# Gate 1 — Future Workspace / Account Deletion (Design Note)

Status: deferred. Not part of Gate 1.

## Why naive deletion is blocked today

Gate 1 deliberately makes account/workspace deletion non-trivial:

1. `public.workspaces.owner_user_id` references `auth.users(id)` with
   **`ON DELETE RESTRICT`**. Deleting an `auth.users` row that owns any
   workspace will fail.
2. `private.tg_workspace_members_protect_owner` blocks DELETE/demotion of
   the personal workspace owner, and blocks removal of the last `owner`
   of any non-personal workspace.
3. `public.platform_admin_audit` is append-only (trigger-enforced) and
   intentionally has **no FK** to `auth.users`, so deletion of an
   auth user never mutates audit history.

These are not bugs. They are invariants. Any "delete account" or
"delete workspace" UX must be implemented as an explicit, reviewed
server-side workflow that:

- Reassigns or archives owned workspaces before removing the auth user.
- For personal workspaces, hard-deletes the workspace (and its members
  via CASCADE) in a SECURITY DEFINER RPC that explicitly waives the
  owner-protection trigger via `set local session_replication_role`
  (or a dedicated `private.delete_personal_workspace(_user_id uuid)`
  helper that runs as the table owner).
- Writes a `revoked` / dedicated `deleted` audit row in the same
  transaction before removing any state.
- Verifies the caller (self-service deletion vs. platform admin
  deletion vs. GDPR request) and records that in the audit row.

## Out of scope for Gate 1

- No "Delete account" UI.
- No `delete_user(_user_id uuid)` RPC.
- No CASCADE softening, no FK removal, no trigger weakening.

Track this when scoping the account-lifecycle gate.
