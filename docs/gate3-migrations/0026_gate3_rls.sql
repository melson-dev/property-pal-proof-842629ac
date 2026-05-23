-- REVIEW-ONLY. Do NOT copy to supabase/migrations/ yet.
-- Gate 3 / Sub-gate 3C — RLS + grants
--
-- Posture: SELECT-only for authenticated workspace members. No INSERT/UPDATE/DELETE
-- policies. No write grants to authenticated/anon. No platform-admin escape hatch.

alter table public.contacts  enable row level security;
alter table public.customers enable row level security;

-- contacts: read active rows for members
drop policy if exists contacts_select on public.contacts;
create policy contacts_select
  on public.contacts
  for select
  to authenticated
  using (
    deleted_at is null
    and public.current_user_is_workspace_member(workspace_id)
  );

-- contacts: read trash for workspace admins+
drop policy if exists contacts_select_trash on public.contacts;
create policy contacts_select_trash
  on public.contacts
  for select
  to authenticated
  using (
    deleted_at is not null
    and public.current_user_has_min_workspace_role(workspace_id, 'admin'::public.workspace_role)
  );

-- customers: same posture
drop policy if exists customers_select on public.customers;
create policy customers_select
  on public.customers
  for select
  to authenticated
  using (
    deleted_at is null
    and public.current_user_is_workspace_member(workspace_id)
  );

drop policy if exists customers_select_trash on public.customers;
create policy customers_select_trash
  on public.customers
  for select
  to authenticated
  using (
    deleted_at is not null
    and public.current_user_has_min_workspace_role(workspace_id, 'admin'::public.workspace_role)
  );

-- Grants: SELECT only.
grant select on public.contacts  to authenticated;
grant select on public.customers to authenticated;

revoke insert, update, delete on public.contacts  from authenticated, anon, public;
revoke insert, update, delete on public.customers from authenticated, anon, public;

-- Also revoke TRUNCATE/REFERENCES/TRIGGER, which Supabase's default
-- public-schema privileges otherwise grant to anon/authenticated/PUBLIC
-- on every new table. TRUNCATE in particular bypasses RLS entirely.
-- For environments that already replayed Gate 3 before this line existed,
-- the corrective migration is 0029_gate3_revoke_client_table_write_privileges.sql.
revoke truncate, references, trigger on public.contacts  from authenticated, anon, public;
revoke truncate, references, trigger on public.customers from authenticated, anon, public;

-- service_role keeps full access (default) — used only by reviewed RPCs in 0028.

-- ============================================================================
-- Intentionally absent (do not add):
--   * OR public.current_user_is_platform_admin() in any policy.
--   * Any FOR INSERT / FOR UPDATE / FOR DELETE policy on contacts or customers.
--   * Any grant of INSERT/UPDATE/DELETE on contacts/customers to authenticated/anon.
--   * Any policy using assigned_to or account_owner_user_id as authorization.
-- ============================================================================

comment on policy contacts_select          on public.contacts  is 'Gate 3: members read active contacts; no platform-admin escape hatch.';
comment on policy contacts_select_trash    on public.contacts  is 'Gate 3: workspace admins read trashed contacts; no platform-admin escape hatch.';
comment on policy customers_select         on public.customers is 'Gate 3: members read active customers; no platform-admin escape hatch.';
comment on policy customers_select_trash   on public.customers is 'Gate 3: workspace admins read trashed customers; no platform-admin escape hatch.';
