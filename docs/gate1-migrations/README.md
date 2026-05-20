# Gate 1 Migration Files — v5.3-adjusted (review-only)

These SQL files are the exact bodies to be fed, one at a time and in
order, through the Lovable Cloud migration tool when you approve apply.

They are staged under `docs/gate1-migrations/` (not `supabase/migrations/`)
because writing into `supabase/migrations/` is reserved for the apply
path, which would execute them — and you explicitly asked for files-only,
no apply.

## File list (apply order)

1. `0001_extensions_and_schemas.sql`
2. `0002_enums.sql`
3. `0003_tables.sql`           ← includes immediate `ENABLE RLS` + baseline `REVOKE`
4. `0004_functions_private.sql`
5. `0005_functions_public.sql`
6. `0006_triggers.sql`
7. `0007_rls_policies.sql`
8. `0008_grants.sql`

Companion review-only artifacts (already in the repo):

- `supabase/seeds/template/0001_bootstrap_platform_admin.sql.template`
  — bootstrap admin seed template (gitignored when filled in).
- `supabase/tests/README.md` — pgTAP test list (01–10, 22–34) with full
  outlines for tests 08, 28, 32, 33, **34 (ownership sanity)**.
- `docs/gate1-future-deletion-workflow.md` — design note on why naive
  account/workspace deletion is blocked, and what a future reviewed
  server-side deletion workflow must do.

## Deviations from v5.3

1. **Test 08 rewritten.** No longer requires deleting `auth.users` rows
   (which would fail due to `workspaces.owner_user_id ON DELETE
   RESTRICT` and is unrelated to audit append-only behavior). Test 08
   now: inserts audit rows with dummy UUIDs that need not exist in
   `auth.users`, asserts UUIDs are preserved verbatim (never NULL),
   asserts no FKs on the audit table (delegated to test 33), and
   asserts direct UPDATE/DELETE raises `platform_admin_audit is
   append-only`. (`supabase/tests/README.md` — test 08.)
2. **Optional hardening added.** `0001_extensions_and_schemas.sql` now
   contains `REVOKE CREATE ON SCHEMA public FROM public, anon,
   authenticated;`. Defense in depth — clients cannot create objects in
   `public`. Verified by new test 32.
3. **Ownership sanity test added.** New test 34 asserts Gate 1 tables
   and helper functions are owned by the expected migration/table-owner
   role (read via `current_setting('app.expected_table_owner', true)`),
   and that `FORCE ROW LEVEL SECURITY` is NOT set on any Gate 1 table.
   This is the structural guarantee that backs SECURITY DEFINER
   recursion safety. (`supabase/tests/README.md` — test 34.)
4. **Future deletion workflow documented.** New
   `docs/gate1-future-deletion-workflow.md` explains why
   `workspaces.owner_user_id ON DELETE RESTRICT`, last-owner protection,
   and the audit table's lack of FKs are intentional, and what an
   eventual account-lifecycle gate must implement.

No other changes from v5.3. Logic for:

- `private` schema isolation
- `SET search_path = ''` in every SECURITY DEFINER function
- `extensions.gen_random_uuid()` / `extensions.gen_random_bytes()`
- `ws_[a-f0-9]{12}` slug
- workspace currency / locale / timezone defaults + `currency IN
  ('TRY','USD','EUR')` check
- personal workspace owner immutability + last-owner invariant with
  `FOR UPDATE` lock
- workspace `id`/`slug`/`owner_user_id`/`is_personal`/`created_at`
  immutability trigger
- profile `id`/`created_at` immutability trigger
- `workspace_members.workspace_id`/`user_id` immutability trigger
- profile `display_name` length check + signup truncation
- explicit role ranking (CTE, not enum ordering)
- selective signup retry only on `workspaces_slug_key`
- `platform_admin_audit` append-only trigger
- platform admin removed from workspace UPDATE policy
- seed rollback via compensating audit rows (no DELETEs)
- pgTAP dev/preview only

…is unchanged from v5.3.

## Apply plan (when you say go)

For each file in order, I will call the Lovable Cloud migration tool
with the SQL body, wait for confirmation, then move to the next. No UI,
no business tables, no storage, no billing, no AI, no PDF will be
touched in this pass.

Status now: **files staged, nothing applied.**
