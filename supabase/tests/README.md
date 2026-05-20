# Gate 1 pgTAP Tests (review-only outline)

These tests target the dev/preview database only. Do not run against prod.
They assume `pgtap` is installed in the `extensions` schema in dev:

```sql
create extension if not exists pgtap with schema extensions;
```

## Test files

- `01_signup_atomicity.sql`
- `02_slug_shape_and_uniqueness.sql`
- `03_tenancy_isolation.sql`
- `04_workspaces_immutable_trigger.sql`
- `05_personal_workspace_owner_immutability.sql`
- `06_workspace_members_client_writes_blocked.sql`
- `07_platform_admin_visibility_and_recursion.sql`
- `08_platform_admin_audit_append_only.sql`
- `09_helper_recursion_smoke.sql`
- `10_locale_constraint_extensibility.sql`
- `22_workspaces_id_immutable.sql`
- `23_profiles_display_name_length.sql`
- `24_signup_retry_only_on_slug_collision.sql`
- `25_permissions_anon_no_access.sql`
- `26_permissions_authenticated_minimal.sql`
- `27_workspaces_currency_locale_defaults.sql`
- `28_audit_no_fk_uuids_preserved.sql`
- `29_rls_enabled_on_gate1_tables.sql`
- `30_default_function_privileges_revoked.sql`
- `31_private_schema_locked_down.sql`
- `32_public_schema_create_revoked.sql`
- `33_platform_admin_audit_no_fks.sql`
- `34_ownership_sanity.sql`

## Test outlines (key tests only)

### 08_platform_admin_audit_append_only.sql  (REVISED per v5.3-adjusted)

Does NOT delete auth.users rows (those are blocked by
`workspaces.owner_user_id ON DELETE RESTRICT` for any normally-signed-up
user). Instead:

1. Insert two `platform_admin_audit` rows directly (as the migration role)
   using dummy UUIDs that need not exist in `auth.users`.
2. `SELECT` and assert the `target_user_id` / `actor_user_id` match the
   inserted UUIDs (not NULL).
3. Assert `platform_admin_audit` has zero foreign keys referencing
   `auth.users` (see test 33).
4. Attempt `UPDATE public.platform_admin_audit SET reason = 'x'` → expect
   raise `platform_admin_audit is append-only`.
5. Attempt `DELETE FROM public.platform_admin_audit` → expect same raise.
6. Re-`SELECT` and assert rows + UUIDs are unchanged.

### 28_audit_no_fk_uuids_preserved.sql

Companion to test 08. Inserts an audit row with a random UUID that is
guaranteed NOT to exist in `auth.users`; asserts the insert succeeds and
the UUID is stored verbatim.

### 33_platform_admin_audit_no_fks.sql

```sql
select is(
  (select count(*)::int
     from information_schema.referential_constraints rc
     join information_schema.table_constraints tc
       on tc.constraint_name = rc.constraint_name
    where tc.table_schema = 'public'
      and tc.table_name   = 'platform_admin_audit'),
  0,
  'platform_admin_audit has no foreign keys'
);
```

### 34_ownership_sanity.sql  (NEW per v5.3-adjusted)

Asserts that Gate 1 tables and helper functions are owned by a role that
is not subject to their RLS policies. This is what makes SECURITY DEFINER
helpers safe from recursion.

```sql
-- Tables owned by the migration/table-owner role (e.g. 'postgres' on
-- Supabase). Adjust expected role per environment.
select is(
  (select tableowner from pg_tables
    where schemaname = 'public' and tablename = 'workspace_members'),
  current_setting('app.expected_table_owner', true),
  'workspace_members owned by expected role'
);
-- repeat for profiles, workspaces, platform_admins, platform_admin_audit.

-- Helper functions owned by same role.
select is(
  (select pg_get_userbyid(proowner)
     from pg_proc p
     join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.proname = 'is_platform_admin'),
  current_setting('app.expected_table_owner', true),
  'is_platform_admin owned by expected role'
);
-- repeat for is_workspace_member, has_workspace_role,
-- has_min_workspace_role, current_user_is_platform_admin, and the
-- private.* trigger functions.

-- Sanity: FORCE RLS is NOT set on Gate 1 tables (otherwise the helpers
-- would re-enter policy evaluation as the function owner).
select is(
  (select relforcerowsecurity from pg_class
    where oid = 'public.workspace_members'::regclass),
  false,
  'workspace_members does not use FORCE ROW LEVEL SECURITY'
);
-- repeat for profiles, workspaces, platform_admins, platform_admin_audit.
```

### 29_rls_enabled_on_gate1_tables.sql

For each of `profiles`, `workspaces`, `workspace_members`,
`platform_admins`, `platform_admin_audit`: assert
`pg_class.relrowsecurity = true`.

### 30_default_function_privileges_revoked.sql

Assert `has_function_privilege('anon', '<fn>', 'EXECUTE') = false` and
same for `authenticated` against any future test function created in
`public` / `private` without an explicit grant.

### 32_public_schema_create_revoked.sql

```sql
select is(has_schema_privilege('anon',          'public', 'CREATE'), false,
          'anon cannot CREATE in public');
select is(has_schema_privilege('authenticated', 'public', 'CREATE'), false,
          'authenticated cannot CREATE in public');
```

### 24_signup_retry_only_on_slug_collision.sql

Two scenarios:
- Force a `workspaces_slug_key` collision by stubbing
  `private.gen_workspace_slug()` to return a fixed slug already taken,
  then run a synthetic signup → expect retry then success after
  restoring the helper.
- Force a `workspaces_one_personal_per_owner` collision (insert a fake
  personal workspace for a user, then re-run the trigger) → expect
  immediate raise (NOT a retry loop).

Full SQL bodies will be authored alongside the dev apply.
