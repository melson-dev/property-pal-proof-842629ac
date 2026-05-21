-- REVIEW-ONLY. Do NOT copy to supabase/migrations/ yet.
-- Gate 3 / Sub-gate 3A — Indexes

-- contacts: active-row scoped indexes
create index if not exists contacts_workspace_active_idx
  on public.contacts (workspace_id)
  where deleted_at is null;

create index if not exists contacts_workspace_display_name_active_idx
  on public.contacts (workspace_id, lower(display_name))
  where deleted_at is null;

create index if not exists contacts_workspace_email_active_idx
  on public.contacts (workspace_id, primary_email)
  where deleted_at is null and primary_email is not null;

create index if not exists contacts_workspace_phone_active_idx
  on public.contacts (workspace_id, primary_phone_e164)
  where deleted_at is null and primary_phone_e164 is not null;

create index if not exists contacts_workspace_trash_idx
  on public.contacts (workspace_id, deleted_at);

-- contacts: search
create index if not exists contacts_search_tsv_gin
  on public.contacts using gin (search_tsv);

create index if not exists contacts_search_normalized_trgm_gin
  on public.contacts using gin (search_normalized extensions.gin_trgm_ops);

-- customers
create index if not exists customers_workspace_status_active_idx
  on public.customers (workspace_id, status)
  where deleted_at is null;

create index if not exists customers_workspace_assigned_active_idx
  on public.customers (workspace_id, assigned_to)
  where deleted_at is null;

create index if not exists customers_workspace_trash_idx
  on public.customers (workspace_id, deleted_at);

create index if not exists customers_contact_idx
  on public.customers (contact_id);

-- NOTE: customers_workspace_last_activity_idx is deferred with last_activity_at.
-- NOTE: The partial UNIQUE customers_workspace_contact_active_uq is created in 0022.
