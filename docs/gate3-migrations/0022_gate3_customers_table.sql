-- REVIEW-ONLY. Do NOT copy to supabase/migrations/ yet.
-- Gate 3 / Sub-gate 3A — public.customers table

create table if not exists public.customers (
  id                       uuid primary key default extensions.gen_random_uuid(),
  workspace_id             uuid not null references public.workspaces(id) on delete restrict,
  contact_id               uuid not null references public.contacts(id)   on delete restrict,
  status                   public.customer_status not null default 'lead_new',
  source                   public.customer_source not null default 'unknown',
  channel                  text,
  assigned_to              uuid,                              -- workspace member; workflow only
  account_owner_user_id    uuid,                              -- workflow only (renamed from owner_user_id)
  created_at               timestamptz not null default now(),
  updated_at               timestamptz not null default now(),
  created_by               uuid not null,
  updated_by               uuid not null,
  deleted_at               timestamptz,
  deleted_by               uuid,
  purge_after              timestamptz,

  constraint customers_channel_len_chk
    check (channel is null or length(channel) <= 100)
);

-- Partial UNIQUE: only one active (workspace, contact) pair at a time.
create unique index if not exists customers_workspace_contact_active_uq
  on public.customers (workspace_id, contact_id)
  where deleted_at is null;

-- NOTE: customers.pipeline_stage and customers.last_activity_at are deliberately
-- deferred to future kanban/activity gates.
-- NOTE: contact_id workspace match is enforced by trigger (with FOR UPDATE row lock)
-- in 0025, not by FK alone.
-- NOTE: assigned_to / account_owner_user_id are NOT FKs to auth.users. Membership
-- is validated by trigger at write time (workspace member check).

comment on table public.customers is
  'Gate 3 CRM lifecycle record. Mutations only via service_role RPCs. Authorization is loaded-row-based, executed inside the RPC.';
