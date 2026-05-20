# Gate 1 — Revised Migration Plan (Review-Only)

All 9 corrections from your last message are folded in. Nothing is applied, no files created.

---

## A. Revisions Acknowledged

1. **Slug**: `ws_[a-z0-9]{8}` (8 chars, ~2.8e12 space)
2. **Locale**: `text` column default `'tr'`, CHECK `locale IN ('tr','en')`, named constraint `profiles_locale_check` so future migrations can `DROP CONSTRAINT ... ADD CONSTRAINT` cleanly to add `ru`, `de`, etc.
3. **Bootstrap admin**: manual reviewed SQL seed by known `user_id` post-verification. No self-registration, no claim UI, no editable metadata.
4. **Personal workspace owner**: immutable; only created by signup trigger; RLS forbids client INSERT into `workspace_members` as owner of an existing workspace.
5. **Test harness**: pgTAP-first; SQL-assert fallback acceptable; Vitest later for auth integration only.
6. **Audit target_user_id**: `uuid NULL`, FK `auth.users(id) ON DELETE SET NULL`. Audit rows survive user deletion. `actor_user_id` same treatment.
7. **Immutable fields**: BEFORE UPDATE trigger on `workspaces` blocks changes to `slug`, `owner_user_id`, `is_personal`, `created_at`. RLS still gates *who* may update; trigger gates *what* may change.
8. **Future grant/revoke RPCs**: designed-for, not implemented in Gate 1. Schema and audit table shaped so `grant_platform_admin(target, reason)` / `revoke_platform_admin(target, reason)` can drop in later — requires actor is platform admin, requires reason text, blocks self-revoke, writes audit row in same transaction. Gate 1 only seeds the first admin via reviewed SQL.
9. **Recursion safety**: addressed in section E.

---

## B. Enums

- `workspace_role`: `viewer | agent | admin | owner` (ordinal order = privilege order)
- `platform_admin_audit_action`: `granted | revoked | seeded`

(`seeded` distinguishes the Gate 1 bootstrap row from later RPC grants.)

---

## C. Tables

### `profiles`
- `id uuid PK` → `auth.users(id) ON DELETE CASCADE`
- `display_name text NULL`
- `locale text NOT NULL DEFAULT 'tr'` — CHECK `profiles_locale_check IN ('tr','en')`
- `timezone text NOT NULL DEFAULT 'Europe/Istanbul'`
- `created_at timestamptz NOT NULL DEFAULT now()`
- `updated_at timestamptz NOT NULL DEFAULT now()` (trigger-maintained)

### `workspaces`
- `id uuid PK DEFAULT gen_random_uuid()`
- `slug text NOT NULL UNIQUE` — CHECK `slug ~ '^ws_[a-z0-9]{8}$'`
- `name text NOT NULL` (CHECK length 1..120)
- `owner_user_id uuid NOT NULL` → `auth.users(id) ON DELETE RESTRICT` (deletion of an owner must be handled explicitly later)
- `is_personal boolean NOT NULL DEFAULT false`
- `created_at timestamptz NOT NULL DEFAULT now()`
- `updated_at timestamptz NOT NULL DEFAULT now()`
- Partial unique index: `UNIQUE (owner_user_id) WHERE is_personal` — one personal workspace per user.

### `workspace_members`
- `workspace_id uuid` → `workspaces(id) ON DELETE CASCADE`
- `user_id uuid` → `auth.users(id) ON DELETE CASCADE`
- `role workspace_role NOT NULL`
- `created_at timestamptz NOT NULL DEFAULT now()`
- PK `(workspace_id, user_id)`
- Indexes: `(user_id)`, `(workspace_id, role)`

### `platform_admins`
- `user_id uuid PK` → `auth.users(id) ON DELETE CASCADE`
- `granted_at timestamptz NOT NULL DEFAULT now()`
- `granted_by uuid NULL` → `auth.users(id) ON DELETE SET NULL`
- `reason text NOT NULL` (CHECK length ≥ 3)

### `platform_admin_audit`
- `id bigserial PK`
- `action platform_admin_audit_action NOT NULL`
- `target_user_id uuid NULL` → `auth.users(id) ON DELETE SET NULL`
- `actor_user_id uuid NULL` → `auth.users(id) ON DELETE SET NULL`
- `reason text NOT NULL`
- `created_at timestamptz NOT NULL DEFAULT now()`
- Index `(target_user_id, created_at DESC)`

---

## D. Triggers

1. **`set_updated_at`** — generic BEFORE UPDATE on `profiles`, `workspaces`.
2. **`on_auth_user_created`** — AFTER INSERT on `auth.users`, SECURITY DEFINER, idempotent:
   - INSERT into `profiles` (ON CONFLICT DO NOTHING).
   - Generate `slug` via loop with retry (collision-safe).
   - INSERT personal `workspaces` row (`is_personal = true`, `owner_user_id = NEW.id`); skip if user already has a personal workspace.
   - INSERT `workspace_members(workspace_id, user_id, 'owner')` ON CONFLICT DO NOTHING.
   - Wrapped so a partial failure doesn't break auth signup; logs via `RAISE WARNING`.
3. **`workspaces_block_immutable_fields`** — BEFORE UPDATE on `workspaces`:
   - If `NEW.slug <> OLD.slug` OR `NEW.owner_user_id <> OLD.owner_user_id` OR `NEW.is_personal <> OLD.is_personal` OR `NEW.created_at <> OLD.created_at` → `RAISE EXCEPTION`.
4. **`workspace_members_block_owner_demotion`** — BEFORE UPDATE/DELETE on `workspace_members`:
   - Prevent removing/demoting the sole `owner` row of a personal workspace.
   - Prevent any role change on the personal workspace owner membership.

---

## E. Helper Functions & Recursion Safety

All helpers are `SECURITY DEFINER`, `STABLE`, `SET search_path = public, pg_temp`, owned by a role whose privileges are limited to the needed tables. Recursion is avoided because **SECURITY DEFINER functions execute with the owner's rights and RLS is not re-evaluated for queries they issue against tables they own** (we explicitly do not enable `FORCE ROW LEVEL SECURITY` on these tables, and the function owner is not subject to the policies).

- `is_workspace_member(_workspace_id uuid, _user_id uuid) → boolean`
  - `SELECT EXISTS (SELECT 1 FROM workspace_members WHERE workspace_id = _workspace_id AND user_id = _user_id)`
  - Safe: policies on `workspace_members` call this function, but the function bypasses those policies via SECURITY DEFINER. No recursion.

- `has_workspace_role(_workspace_id uuid, _user_id uuid, _role workspace_role) → boolean`
  - Exact role match. Same recursion argument.

- `has_min_workspace_role(_workspace_id uuid, _user_id uuid, _min workspace_role) → boolean`
  - Uses enum ordinal comparison.

- `is_platform_admin(_user_id uuid) → boolean`
  - `SELECT EXISTS (SELECT 1 FROM platform_admins WHERE user_id = _user_id)`
  - **Critical**: `platform_admins` policies will reference `is_platform_admin(auth.uid())`. This is safe because:
    1. The function is SECURITY DEFINER; its internal SELECT runs as the function owner.
    2. We do **not** set `FORCE ROW LEVEL SECURITY` on `platform_admins`, so the owner's SELECT is not filtered by RLS.
    3. Therefore the policy → function → table chain terminates without re-entering policy evaluation.
  - Verified by explicit pgTAP test: anonymous role calling `is_platform_admin` on a seeded user returns `true` without recursion error.

- `current_user_is_platform_admin() → boolean` thin wrapper around `is_platform_admin(auth.uid())` for policy readability.

All four are `REVOKE EXECUTE ... FROM public` then `GRANT EXECUTE ... TO authenticated, anon` as appropriate (anon does not need workspace helpers).

---

## F. RLS Policies (summary; full SQL in next document)

RLS enabled on all four public tables. No `FORCE ROW LEVEL SECURITY` (so SECURITY DEFINER helpers work).

### `profiles`
- SELECT: `id = auth.uid() OR current_user_is_platform_admin()`
- UPDATE: `id = auth.uid()` (WITH CHECK same; `id` not in updatable column set via trigger guard if needed)
- INSERT: blocked from client (trigger inserts). Optional policy denies all.
- DELETE: blocked (cascade only from `auth.users`).

### `workspaces`
- SELECT: `is_workspace_member(id, auth.uid()) OR current_user_is_platform_admin()`
- UPDATE: `has_min_workspace_role(id, auth.uid(), 'admin') OR current_user_is_platform_admin()` — immutability enforced by trigger, not policy.
- INSERT: blocked from client in Gate 1 (only signup trigger creates workspaces). Team workspace creation lands in a later gate via RPC.
- DELETE: blocked in Gate 1.

### `workspace_members`
- SELECT: `is_workspace_member(workspace_id, auth.uid()) OR current_user_is_platform_admin()`
- INSERT: blocked from client in Gate 1. Future invite RPC will handle. Explicitly prevents user from inserting themselves as `owner` of an existing workspace.
- UPDATE: blocked from client in Gate 1.
- DELETE: blocked from client in Gate 1.

### `platform_admins`
- SELECT: `current_user_is_platform_admin()` only.
- INSERT/UPDATE/DELETE: blocked from client (`USING (false)`). Only seed SQL and future `grant_platform_admin` / `revoke_platform_admin` SECURITY DEFINER RPCs may write.

### `platform_admin_audit`
- SELECT: `current_user_is_platform_admin()`.
- INSERT/UPDATE/DELETE: blocked from client. Writes only via SECURITY DEFINER RPC or seed.

---

## G. Bootstrap / Seed Approach

1. First admin signs up via normal flow → email verified.
2. Operator runs reviewed SQL (in a migration or one-off seed file under `supabase/seeds/`):
   ```
   -- pseudo: real SQL drafted in next doc
   INSERT platform_admins(user_id, granted_by, reason) VALUES (<known uuid>, NULL, 'Initial bootstrap');
   INSERT platform_admin_audit(action, target_user_id, actor_user_id, reason)
     VALUES ('seeded', <known uuid>, NULL, 'Initial bootstrap');
   ```
3. All subsequent grants go through (future) `grant_platform_admin` RPC.

The seed file is reviewed in PR; the `<known uuid>` is supplied at apply time, not committed.

---

## H. Test Plan (pgTAP-first)

Test groups:

1. **Signup atomicity**
   - Inserting an `auth.users` row creates exactly one `profiles`, one personal `workspaces`, one `workspace_members(owner)`.
   - Re-running trigger is idempotent (no duplicate personal workspace, partial unique index holds).
2. **Slug shape & uniqueness**
   - Generated slug matches `^ws_[a-z0-9]{8}$`.
   - Forced collision path retries and succeeds.
3. **Tenancy isolation**
   - User A cannot SELECT user B's workspace, members, profile.
   - User A cannot UPDATE user B's workspace name even with crafted payload.
4. **Immutable field trigger**
   - UPDATE attempting to change `slug`, `owner_user_id`, `is_personal`, `created_at` → exception, regardless of caller role.
   - UPDATE to `name` by admin/owner succeeds.
5. **Personal workspace owner immutability**
   - DELETE/UPDATE on the personal-workspace owner membership → exception.
6. **workspace_members client INSERT blocked**
   - Authenticated user cannot insert self as `owner` into another user's workspace.
7. **Platform admin**
   - Non-admin SELECT on `platform_admins` returns 0 rows.
   - Admin SELECT returns all rows.
   - `is_platform_admin` returns expected boolean for seeded vs unseeded user without recursion error (explicit recursion regression test).
8. **Audit survival**
   - Insert audit row referencing target user → DELETE the user → audit row remains, `target_user_id` is NULL.
9. **Helper recursion regression**
   - Each helper called from within an RLS policy context completes in < N ms and returns correct result (smoke test that no infinite recursion was reintroduced).
10. **Locale constraint extensibility**
    - DROP + re-ADD `profiles_locale_check` to `('tr','en','ru')` in a test transaction succeeds and accepts `'ru'`.

If pgTAP setup is friction-heavy in the Supabase environment, the same coverage is delivered as numbered SQL assert scripts (`DO $$ BEGIN ASSERT ... END $$;`).

---

## I. Risks

| Risk | Mitigation |
|---|---|
| Signup trigger failure breaks auth | Trigger wraps inserts in `BEGIN ... EXCEPTION WHEN OTHERS THEN RAISE WARNING`; auth row still created; cleanup job (later gate) backfills missing profile/workspace. |
| SECURITY DEFINER over-privilege | Functions owned by dedicated low-privilege role; `search_path` pinned; `REVOKE ALL FROM public` then grant only to `authenticated`/`anon` as needed. |
| Helper recursion regression | Explicit pgTAP recursion test (group 9); we do **not** enable `FORCE ROW LEVEL SECURITY` on the four tables. |
| Slug collision | 8-char space (~2.8e12) + retry loop in trigger + UNIQUE constraint as ultimate guard. |
| First admin seed leaks into repo | UUID supplied at apply time, never committed; seed file template uses placeholder. |
| Future `grant_platform_admin` RPC accidentally bypassed | Gate 1 already blocks client INSERT on `platform_admins`; only SECURITY DEFINER code paths can write. |
| Audit table grows unbounded | Acceptable for V1; partition/retention in later hardening gate. |

---

## J. Rollback Considerations

- Each Gate 1 migration is single-purpose and reversible:
  - `down`: DROP POLICY → DROP TRIGGER → DROP FUNCTION → DROP TABLE (reverse dep order) → DROP TYPE.
- `auth.users` is untouched structurally; only a trigger is attached and can be dropped cleanly.
- Seed inserts to `platform_admins` are reversible via DELETE + matching audit row.
- Because no business tables exist yet, full Gate 1 rollback is low-risk. We will still take a logical backup before applying in production.
- Locale CHECK is named so future migrations alter it without table rewrite.

---

## K. What is explicitly NOT in Gate 1

- Team workspace creation, invites, role changes (later gate, via RPCs).
- `grant_platform_admin` / `revoke_platform_admin` RPC implementation (designed-for, not built).
- Any business domain table (contacts, properties, deals, etc.).
- Storage buckets, signed URL flows.
- Billing, Iyzico, AI gateway, PDF.
- Admin panel UI, support UI, public landing.
- i18n switcher UI (only the `locale` column lands).
- Vitest integration suites (later).

---

## L. Open items before SQL drafting

Please confirm or correct:

1. `workspaces.owner_user_id ON DELETE RESTRICT` (vs CASCADE). RESTRICT forces explicit handling when deleting a user who owns workspaces — safer for V1.
2. `platform_admin_audit_action` includes `seeded` as a distinct value from `granted`. OK?
3. Seed file location `supabase/seeds/0001_bootstrap_platform_admin.sql` (gitignored template + reviewed apply), vs inlining into a migration. Preference?
4. pgTAP extension install: Supabase allows it; OK to add `CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;` in a dev-only migration, not in prod?

Once you confirm items 1–4, I will produce the actual SQL migration files as the next review-only document (enums, tables, functions, triggers, policies, seed template, pgTAP tests) — still nothing applied.
