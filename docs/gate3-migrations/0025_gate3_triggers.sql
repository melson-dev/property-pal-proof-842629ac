-- REVIEW-ONLY. Do NOT copy to supabase/migrations/ yet.
-- Gate 3 / Sub-gate 3B — Triggers
--
-- Cross-cutting rules:
--   * Triggers maintain timestamps, search, display_name, integrity, invariants.
--   * Triggers do NOT derive actor identity. created_by/updated_by/deleted_by are
--     supplied by the server function and validated by triggers — never set from
--     auth.uid(), never silently NULL-ed.
--   * Every trigger that mutates deleted_at / deleted_by / purge_after is gated by
--     private._internal_is_service_context().
--   * Lock order for triggers that touch both tables: contact -> customers ordered by id ASC.
--   * Typed errors: RAISE EXCEPTION USING ERRCODE = 'P0001', MESSAGE = 'gate3.<name>'.

-- =====================================================================
-- A) Timestamps
-- =====================================================================
create or replace function private._internal_gate3_set_timestamps()
returns trigger language plpgsql set search_path = '' as $$
begin
  if TG_OP = 'INSERT' then
    NEW.created_at := coalesce(NEW.created_at, now());
    NEW.updated_at := now();
  elsif TG_OP = 'UPDATE' then
    NEW.updated_at := now();
  end if;
  return NEW;
end;
$$;

-- =====================================================================
-- B) display_name compute (contacts only)
-- =====================================================================
create or replace function private._internal_gate3_contacts_compute_display_name()
returns trigger language plpgsql set search_path = '' as $$
declare v_name text;
begin
  if NEW.kind = 'person' then
    v_name := nullif(
      trim(coalesce(NEW.first_name,'') || ' ' || coalesce(NEW.last_name,'')),
      ''
    );
    if v_name is null then v_name := NEW.company_name; end if;
  else
    v_name := NEW.company_name;
  end if;

  if v_name is null or length(trim(v_name)) = 0 then
    raise exception 'gate3.display_name_unresolvable' using errcode = 'P0001';
  end if;

  NEW.display_name := substring(v_name from 1 for 200);
  return NEW;
end;
$$;

-- =====================================================================
-- C) Actor-field validation (both tables, parameterized by TG_TABLE_NAME)
-- =====================================================================
create or replace function private._internal_gate3_validate_actor_fields()
returns trigger language plpgsql set search_path = '' as $$
begin
  if TG_OP = 'INSERT' then
    if NEW.created_by is null then
      raise exception 'gate3.actor_field_required: created_by' using errcode = 'P0001';
    end if;
    if NEW.updated_by is null then
      raise exception 'gate3.actor_field_required: updated_by' using errcode = 'P0001';
    end if;
    -- INSERT must not pretend to be trashed.
    if NEW.deleted_at is not null then
      raise exception 'gate3.actor_field_required: cannot insert trashed row' using errcode = 'P0001';
    end if;
  elsif TG_OP = 'UPDATE' then
    if NEW.updated_by is null then
      raise exception 'gate3.actor_field_required: updated_by' using errcode = 'P0001';
    end if;
    -- Trashing transition
    if OLD.deleted_at is null and NEW.deleted_at is not null then
      if NEW.deleted_by is null then
        raise exception 'gate3.actor_field_required: deleted_by' using errcode = 'P0001';
      end if;
    end if;
    -- Restoring transition — force-clear trash fields (defense in depth; RPC also clears).
    if OLD.deleted_at is not null and NEW.deleted_at is null then
      NEW.deleted_by  := null;
      NEW.purge_after := null;
    end if;
  end if;
  return NEW;
end;
$$;

-- =====================================================================
-- D) Immutability (per-table; uses TG_TABLE_NAME)
-- =====================================================================
create or replace function private._internal_gate3_contacts_immutability()
returns trigger language plpgsql set search_path = '' as $$
begin
  if NEW.id           is distinct from OLD.id           then raise exception 'gate3.immutable_field: id'           using errcode='P0001'; end if;
  if NEW.workspace_id is distinct from OLD.workspace_id then raise exception 'gate3.immutable_field: workspace_id' using errcode='P0001'; end if;
  if NEW.created_at   is distinct from OLD.created_at   then raise exception 'gate3.immutable_field: created_at'   using errcode='P0001'; end if;
  if NEW.created_by   is distinct from OLD.created_by   then raise exception 'gate3.immutable_field: created_by'   using errcode='P0001'; end if;
  return NEW;
end;
$$;

create or replace function private._internal_gate3_customers_immutability()
returns trigger language plpgsql set search_path = '' as $$
begin
  if NEW.id           is distinct from OLD.id           then raise exception 'gate3.immutable_field: id'           using errcode='P0001'; end if;
  if NEW.workspace_id is distinct from OLD.workspace_id then raise exception 'gate3.immutable_field: workspace_id' using errcode='P0001'; end if;
  if NEW.contact_id   is distinct from OLD.contact_id   then raise exception 'gate3.immutable_field: contact_id'   using errcode='P0001'; end if;
  if NEW.created_at   is distinct from OLD.created_at   then raise exception 'gate3.immutable_field: created_at'   using errcode='P0001'; end if;
  if NEW.created_by   is distinct from OLD.created_by   then raise exception 'gate3.immutable_field: created_by'   using errcode='P0001'; end if;
  return NEW;
end;
$$;

-- =====================================================================
-- E) Trash-state guard (service-context only)
-- =====================================================================
create or replace function private._internal_gate3_trash_state_guard()
returns trigger language plpgsql set search_path = '' as $$
begin
  if NEW.deleted_at  is distinct from OLD.deleted_at
     or NEW.deleted_by  is distinct from OLD.deleted_by
     or NEW.purge_after is distinct from OLD.purge_after then
    if not private._internal_is_service_context() then
      raise exception 'gate3.trash_state_requires_service_context' using errcode = 'P0001';
    end if;
  end if;
  return NEW;
end;
$$;

-- =====================================================================
-- F) purge_after / deleted_at coherence
-- =====================================================================
create or replace function private._internal_gate3_validate_purge_after()
returns trigger language plpgsql set search_path = '' as $$
begin
  if NEW.deleted_at is null then
    if NEW.purge_after is not null then
      raise exception 'gate3.active_row_invariant_violation: purge_after must be null' using errcode='P0001';
    end if;
  else
    if NEW.purge_after is null or NEW.purge_after <= NEW.deleted_at then
      raise exception 'gate3.trashed_row_invariant_violation: purge_after must be > deleted_at' using errcode='P0001';
    end if;
  end if;
  return NEW;
end;
$$;

-- =====================================================================
-- G) Search refresh (contacts)
-- =====================================================================
create or replace function private._internal_gate3_contacts_search_refresh()
returns trigger language plpgsql set search_path = '' as $$
declare
  v_concat text;
  v_phone_digits text;
begin
  v_concat := concat_ws(' ',
    NEW.display_name,
    NEW.company_name,
    NEW.first_name,
    NEW.last_name,
    (NEW.primary_email)::text,
    NEW.primary_phone_e164
  );
  v_phone_digits := regexp_replace(coalesce(NEW.primary_phone_e164,'') || ' ' || coalesce(NEW.primary_phone_raw,''), '\D', '', 'g');

  NEW.search_tsv := to_tsvector('simple', coalesce(v_concat,''));
  NEW.search_normalized := private._internal_tr_fold(v_concat) || ' ' || v_phone_digits;
  return NEW;
end;
$$;

-- =====================================================================
-- H) contact trash blocked by active customer (with row lock; aligned lock order)
-- =====================================================================
create or replace function private._internal_gate3_contacts_block_trash_with_active_customer()
returns trigger language plpgsql set search_path = '' as $$
declare v_blocker uuid;
begin
  if OLD.deleted_at is null and NEW.deleted_at is not null then
    -- Acquire row locks on referenced customers in deterministic order to avoid deadlocks
    -- with concurrent customer create/update (which locks contact, then customer in id order).
    perform 1
    from public.customers
    where workspace_id = NEW.workspace_id
      and contact_id   = NEW.id
    order by id asc
    for update;

    select c.id into v_blocker
    from public.customers c
    where c.workspace_id = NEW.workspace_id
      and c.contact_id   = NEW.id
      and c.deleted_at is null
    limit 1;

    if v_blocker is not null then
      raise exception 'gate3.contact_has_active_customer' using errcode='P0001';
    end if;
  end if;
  return NEW;
end;
$$;

-- =====================================================================
-- I) customers integrity: contact same workspace, not trashed (with FOR UPDATE)
-- =====================================================================
--
-- This trigger is bound only to INSERT and to UPDATEs that transition the
-- customer from trashed back to active (the "restore-to-active" path). See
-- the trigger-bindings block below — it is NOT bound to every UPDATE, because
-- contact_id / workspace_id are immutable (see *_immutability triggers) so
-- routine update / change_status / assign / trash never need to re-lock the
-- contact and we must avoid taking a contact lock on those paths to keep the
-- global lock order (contact → customer) intact.
create or replace function private._internal_gate3_customers_validate_contact_workspace()
returns trigger language plpgsql set search_path = '' as $$
declare
  v_contact_workspace uuid;
  v_contact_deleted   timestamptz;
begin
  -- Row lock on the referenced contact; serializes against contact.trash.
  -- Lock order: contact first. The calling RPC (customer.create / customer.restore)
  -- already locked this contact, so this is a no-op re-acquisition.
  select workspace_id, deleted_at
  into v_contact_workspace, v_contact_deleted
  from public.contacts
  where id = NEW.contact_id
  for update;

  if not found then
    raise exception 'gate3.contact_not_found' using errcode='P0001';
  end if;

  if v_contact_workspace is distinct from NEW.workspace_id then
    raise exception 'gate3.contact_workspace_mismatch' using errcode='P0001';
  end if;

  -- The trigger fires only on INSERT or on restore-to-active. In both cases,
  -- the resulting row must be active (deleted_at IS NULL) and the contact
  -- must also be active.
  if v_contact_deleted is not null then
    raise exception 'gate3.contact_is_trashed' using errcode='P0001';
  end if;

  return NEW;
end;
$$;

-- =====================================================================
-- J) customers restore-uniqueness (typed error before 23505)
-- =====================================================================
create or replace function private._internal_gate3_customers_validate_restore_uniqueness()
returns trigger language plpgsql set search_path = '' as $$
begin
  if OLD.deleted_at is not null and NEW.deleted_at is null then
    if exists (
      select 1 from public.customers
      where workspace_id = NEW.workspace_id
        and contact_id   = NEW.contact_id
        and deleted_at is null
        and id <> NEW.id
    ) then
      raise exception 'gate3.active_customer_already_exists' using errcode='P0001';
    end if;
  end if;
  return NEW;
end;
$$;

-- =====================================================================
-- K) customers assignment membership (write-time only)
-- =====================================================================
create or replace function private._internal_gate3_customers_validate_assignment()
returns trigger language plpgsql set search_path = '' as $$
begin
  if NEW.assigned_to is not null
     and not private._internal_is_workspace_member(NEW.workspace_id, NEW.assigned_to) then
    raise exception 'gate3.assigned_to_not_member' using errcode='P0001';
  end if;
  if NEW.account_owner_user_id is not null
     and not private._internal_is_workspace_member(NEW.workspace_id, NEW.account_owner_user_id) then
    raise exception 'gate3.account_owner_not_member' using errcode='P0001';
  end if;
  return NEW;
end;
$$;

-- =====================================================================
-- L) Active-row invariant (AFTER, on both tables)
-- =====================================================================
create or replace function private._internal_gate3_active_row_invariant()
returns trigger language plpgsql set search_path = '' as $$
begin
  if NEW.deleted_at is null then
    if NEW.deleted_by is not null or NEW.purge_after is not null then
      raise exception 'gate3.active_row_invariant_violation' using errcode='P0001';
    end if;
  else
    if NEW.deleted_by is null or NEW.purge_after is null then
      raise exception 'gate3.trashed_row_invariant_violation' using errcode='P0001';
    end if;
  end if;
  return NEW;
end;
$$;

-- =====================================================================
-- Trigger bindings
-- =====================================================================

-- contacts
drop trigger if exists contacts_set_timestamps_biud                       on public.contacts;
drop trigger if exists contacts_compute_display_name_biud                 on public.contacts;
drop trigger if exists contacts_validate_actor_fields_biud                on public.contacts;
drop trigger if exists contacts_immutability_bu                           on public.contacts;
drop trigger if exists contacts_trash_state_guard_bu                      on public.contacts;
drop trigger if exists contacts_validate_purge_after_biud                 on public.contacts;
drop trigger if exists contacts_block_trash_with_active_customer_bu       on public.contacts;
drop trigger if exists contacts_search_refresh_biud                       on public.contacts;
drop trigger if exists contacts_active_row_invariant_aiud                 on public.contacts;

create trigger contacts_set_timestamps_biud
  before insert or update on public.contacts
  for each row execute function private._internal_gate3_set_timestamps();

create trigger contacts_compute_display_name_biud
  before insert or update on public.contacts
  for each row execute function private._internal_gate3_contacts_compute_display_name();

create trigger contacts_validate_actor_fields_biud
  before insert or update on public.contacts
  for each row execute function private._internal_gate3_validate_actor_fields();

create trigger contacts_immutability_bu
  before update on public.contacts
  for each row execute function private._internal_gate3_contacts_immutability();

create trigger contacts_trash_state_guard_bu
  before update on public.contacts
  for each row execute function private._internal_gate3_trash_state_guard();

create trigger contacts_validate_purge_after_biud
  before insert or update on public.contacts
  for each row execute function private._internal_gate3_validate_purge_after();

create trigger contacts_block_trash_with_active_customer_bu
  before update on public.contacts
  for each row execute function private._internal_gate3_contacts_block_trash_with_active_customer();

create trigger contacts_search_refresh_biud
  before insert or update on public.contacts
  for each row execute function private._internal_gate3_contacts_search_refresh();

create trigger contacts_active_row_invariant_aiud
  after insert or update on public.contacts
  for each row execute function private._internal_gate3_active_row_invariant();

-- customers
drop trigger if exists customers_set_timestamps_biud                       on public.customers;
drop trigger if exists customers_validate_actor_fields_biud                on public.customers;
drop trigger if exists customers_immutability_bu                           on public.customers;
drop trigger if exists customers_trash_state_guard_bu                      on public.customers;
drop trigger if exists customers_validate_purge_after_biud                 on public.customers;
drop trigger if exists customers_validate_contact_workspace_biud           on public.customers;
drop trigger if exists customers_validate_contact_workspace_bi             on public.customers;
drop trigger if exists customers_validate_contact_workspace_bu_restore     on public.customers;
drop trigger if exists customers_validate_restore_uniqueness_bu            on public.customers;
drop trigger if exists customers_validate_assignment_biud                  on public.customers;
drop trigger if exists customers_active_row_invariant_aiud                 on public.customers;

create trigger customers_set_timestamps_biud
  before insert or update on public.customers
  for each row execute function private._internal_gate3_set_timestamps();

create trigger customers_validate_actor_fields_biud
  before insert or update on public.customers
  for each row execute function private._internal_gate3_validate_actor_fields();

create trigger customers_immutability_bu
  before update on public.customers
  for each row execute function private._internal_gate3_customers_immutability();

create trigger customers_trash_state_guard_bu
  before update on public.customers
  for each row execute function private._internal_gate3_trash_state_guard();

create trigger customers_validate_purge_after_biud
  before insert or update on public.customers
  for each row execute function private._internal_gate3_validate_purge_after();

-- Split into two bindings so routine UPDATE / change_status / assign / trash
-- do NOT take a contact FOR UPDATE lock. The trigger only fires on:
--   (a) INSERT (customer.create)
--   (b) restore-to-active UPDATE (customer.restore)
-- Both paths are guaranteed by the calling RPC to have already locked the
-- contact FIRST, so the trigger's re-acquisition is a no-op and lock order
-- (contact → customer) holds globally.
create trigger customers_validate_contact_workspace_bi
  before insert on public.customers
  for each row
  execute function private._internal_gate3_customers_validate_contact_workspace();

create trigger customers_validate_contact_workspace_bu_restore
  before update on public.customers
  for each row
  when (OLD.deleted_at is not null and NEW.deleted_at is null)
  execute function private._internal_gate3_customers_validate_contact_workspace();

create trigger customers_validate_restore_uniqueness_bu
  before update on public.customers
  for each row execute function private._internal_gate3_customers_validate_restore_uniqueness();

create trigger customers_validate_assignment_biud
  before insert or update on public.customers
  for each row execute function private._internal_gate3_customers_validate_assignment();

create trigger customers_active_row_invariant_aiud
  after insert or update on public.customers
  for each row execute function private._internal_gate3_active_row_invariant();
