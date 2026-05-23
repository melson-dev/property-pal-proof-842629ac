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

-- Defensive revoke of all client write / RLS-bypass / DDL-adjacent
-- privileges. TRUNCATE bypasses RLS entirely; REFERENCES and TRIGGER are
-- unnecessary on the client surface; INSERT/UPDATE/DELETE are revoked
-- defensively even if Supabase's current defaults do not grant them, so a
-- future default-privileges drift cannot silently re-open a write surface.
-- Client SELECT is preserved (granted above). service_role keeps default
-- ALL privileges and is the only path through which server RPCs in 0028
-- mutate these tables.
--
-- For environments that already replayed Gate 3 before this block existed,
-- the corrective migration is
-- 0029_gate3_revoke_client_table_write_privileges.sql.
-- MAINTAIN (PostgreSQL 17+) is included so client roles cannot run
-- VACUUM / ANALYZE / CLUSTER / REFRESH MATERIALIZED VIEW / REINDEX /
-- LOCK TABLE on app tables (tenant-wide DoS surface). For environments
-- already replayed before MAINTAIN was added here, the forward-only
-- corrective is 0030_gate3_revoke_client_table_maintain_privileges.sql.
REVOKE INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER, MAINTAIN
  ON TABLE public.contacts, public.customers
  FROM anon, authenticated, PUBLIC;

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
