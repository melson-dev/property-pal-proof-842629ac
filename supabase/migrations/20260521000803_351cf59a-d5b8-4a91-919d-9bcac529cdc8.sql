-- Gate 3 / Sub-gate 3A — Extensions + Enums
create extension if not exists citext   with schema extensions;
create extension if not exists pg_trgm  with schema extensions;

do $$
begin
  if not exists (
    select 1
    from pg_extension e
    join pg_namespace n on n.oid = e.extnamespace
    where e.extname = 'citext' and n.nspname = 'extensions'
  ) then
    raise exception 'gate3.extension_schema_mismatch: citext must live in schema `extensions`'
      using errcode = 'P0001';
  end if;

  if not exists (
    select 1
    from pg_extension e
    join pg_namespace n on n.oid = e.extnamespace
    where e.extname = 'pg_trgm' and n.nspname = 'extensions'
  ) then
    raise exception 'gate3.extension_schema_mismatch: pg_trgm must live in schema `extensions`'
      using errcode = 'P0001';
  end if;
END;
$$;

do $$
begin
  if not exists (select 1 from pg_type where typname = 'contact_kind') then
    create type public.contact_kind as enum ('person', 'company');
  end if;
END;
$$;

do $$
begin
  if not exists (select 1 from pg_type where typname = 'customer_status') then
    create type public.customer_status as enum (
      'lead_new','contacted','qualified','proposal','negotiation','won','lost','inactive'
    );
  end if;
END;
$$;

do $$
begin
  if not exists (select 1 from pg_type where typname = 'customer_source') then
    create type public.customer_source as enum (
      'unknown','manual','website_form','referral','phone_inbound','walk_in','import','marketplace','social_media','partner'
    );
  end if;
END;
$$;

do $$
begin
  if not exists (select 1 from pg_type where typname = 'trash_reason') then
    create type public.trash_reason as enum (
      'user_request','duplicate','mistake','not_relevant','other'
    );
  end if;
END;
$$;

-- contacts table
create table if not exists public.contacts (
  id                   uuid primary key default extensions.gen_random_uuid(),
  workspace_id         uuid not null references public.workspaces(id) on delete restrict,
  kind                 public.contact_kind not null default 'person',
  display_name         text not null,
  first_name           text,
  last_name            text,
  company_name         text,
  primary_email        extensions.citext,
  primary_phone_e164   text,
  primary_phone_raw    text,
  search_tsv           tsvector,
  search_normalized    text,
  created_at           timestamptz not null default now(),
  updated_at           timestamptz not null default now(),
  created_by           uuid not null,
  updated_by           uuid not null,
  deleted_at           timestamptz,
  deleted_by           uuid,
  purge_after          timestamptz,
  constraint contacts_display_name_len_chk    check (length(display_name) between 1 and 200),
  constraint contacts_first_name_len_chk      check (first_name is null or length(first_name) <= 100),
  constraint contacts_last_name_len_chk       check (last_name is null or length(last_name) <= 100),
  constraint contacts_company_name_len_chk    check (company_name is null or length(company_name) <= 200),
  constraint contacts_primary_email_fmt_chk   check (primary_email is null or (primary_email)::text ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  constraint contacts_primary_phone_e164_chk  check (primary_phone_e164 is null or primary_phone_e164 ~ '^\+[1-9]\d{6,14}$'),
  constraint contacts_primary_phone_raw_len_chk check (primary_phone_raw is null or length(primary_phone_raw) <= 64),
  constraint contacts_kind_person_chk         check (kind <> 'person' or company_name is not null or first_name is not null or last_name is not null),
  constraint contacts_kind_company_chk        check (kind <> 'company' or company_name is not null)
);
comment on table public.contacts is 'Gate 3 canonical person/company record. PII source of truth. Mutations only via service_role RPCs.';

-- customers table
create table if not exists public.customers (
  id                       uuid primary key default extensions.gen_random_uuid(),
  workspace_id             uuid not null references public.workspaces(id) on delete restrict,
  contact_id               uuid not null references public.contacts(id)   on delete restrict,
  status                   public.customer_status not null default 'lead_new',
  source                   public.customer_source not null default 'unknown',
  channel                  text,
  assigned_to              uuid,
  account_owner_user_id    uuid,
  created_at               timestamptz not null default now(),
  updated_at               timestamptz not null default now(),
  created_by               uuid not null,
  updated_by               uuid not null,
  deleted_at               timestamptz,
  deleted_by               uuid,
  purge_after              timestamptz,
  constraint customers_channel_len_chk check (channel is null or length(channel) <= 100)
);
create unique index if not exists customers_workspace_contact_active_uq
  on public.customers (workspace_id, contact_id) where deleted_at is null;
comment on table public.customers is 'Gate 3 CRM lifecycle record. Mutations only via service_role RPCs. Authorization is loaded-row-based, executed inside the RPC.';

-- indexes
create index if not exists contacts_workspace_active_idx                on public.contacts (workspace_id) where deleted_at is null;
create index if not exists contacts_workspace_display_name_active_idx   on public.contacts (workspace_id, lower(display_name)) where deleted_at is null;
create index if not exists contacts_workspace_email_active_idx          on public.contacts (workspace_id, primary_email) where deleted_at is null and primary_email is not null;
create index if not exists contacts_workspace_phone_active_idx          on public.contacts (workspace_id, primary_phone_e164) where deleted_at is null and primary_phone_e164 is not null;
create index if not exists contacts_workspace_trash_idx                 on public.contacts (workspace_id, deleted_at);
create index if not exists contacts_search_tsv_gin                      on public.contacts using gin (search_tsv);
create index if not exists contacts_search_normalized_trgm_gin          on public.contacts using gin (search_normalized extensions.gin_trgm_ops);
create index if not exists customers_workspace_status_active_idx        on public.customers (workspace_id, status) where deleted_at is null;
create index if not exists customers_workspace_assigned_active_idx      on public.customers (workspace_id, assigned_to) where deleted_at is null;
create index if not exists customers_workspace_trash_idx                on public.customers (workspace_id, deleted_at);
create index if not exists customers_contact_idx                        on public.customers (contact_id);

-- private helpers
create or replace function private._internal_is_service_context()
returns boolean language plpgsql stable security definer set search_path = '' as $$
declare v_claim_role text; v_auth_role text;
begin
  begin v_claim_role := current_setting('request.jwt.claim.role', true); exception when others then v_claim_role := null; end;
  begin v_auth_role  := auth.role(); exception when others then v_auth_role := null; end;
  return (v_claim_role = 'service_role') or (v_auth_role = 'service_role');
end;
$$;
revoke all on function private._internal_is_service_context() from public, anon, authenticated;
comment on function private._internal_is_service_context() is 'Gate 3: returns true iff current execution context is service_role.';

create or replace function private._internal_tr_fold(_input text)
returns text language sql immutable set search_path = '' as $$
  select lower(translate(coalesce(_input,''),'İIıŞşĞğÜüÖöÇç','iIiSsGgUuOoCc'));
$$;
revoke all on function private._internal_tr_fold(text) from public, anon, authenticated;

create or replace function private._internal_contact_in_workspace(_contact_id uuid, _workspace_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.contacts where id = _contact_id and workspace_id = _workspace_id and deleted_at is null);
$$;
revoke all on function private._internal_contact_in_workspace(uuid, uuid) from public, anon, authenticated;

-- triggers (functions)
create or replace function private._internal_gate3_set_timestamps()
returns trigger language plpgsql set search_path = '' as $$
begin
  if TG_OP = 'INSERT' then NEW.created_at := coalesce(NEW.created_at, now()); NEW.updated_at := now();
  elsif TG_OP = 'UPDATE' then NEW.updated_at := now(); end if;
  return NEW;
end;
$$;

create or replace function private._internal_gate3_contacts_compute_display_name()
returns trigger language plpgsql set search_path = '' as $$
declare v_name text;
begin
  if NEW.kind = 'person' then
    v_name := nullif(trim(coalesce(NEW.first_name,'') || ' ' || coalesce(NEW.last_name,'')),'');
    if v_name is null then v_name := NEW.company_name; end if;
  else v_name := NEW.company_name; end if;
  if v_name is null or length(trim(v_name)) = 0 then raise exception 'gate3.display_name_unresolvable' using errcode='P0001'; end if;
  NEW.display_name := substring(v_name from 1 for 200);
  return NEW;
end;
$$;

create or replace function private._internal_gate3_validate_actor_fields()
returns trigger language plpgsql set search_path = '' as $$
begin
  if TG_OP = 'INSERT' then
    if NEW.created_by is null then raise exception 'gate3.actor_field_required: created_by' using errcode='P0001'; end if;
    if NEW.updated_by is null then raise exception 'gate3.actor_field_required: updated_by' using errcode='P0001'; end if;
    if NEW.deleted_at is not null then raise exception 'gate3.actor_field_required: cannot insert trashed row' using errcode='P0001'; end if;
  elsif TG_OP = 'UPDATE' then
    if NEW.updated_by is null then raise exception 'gate3.actor_field_required: updated_by' using errcode='P0001'; end if;
    if OLD.deleted_at is null and NEW.deleted_at is not null then
      if NEW.deleted_by is null then raise exception 'gate3.actor_field_required: deleted_by' using errcode='P0001'; end if;
    end if;
    if OLD.deleted_at is not null and NEW.deleted_at is null then
      NEW.deleted_by := null; NEW.purge_after := null;
    end if;
  end if;
  return NEW;
end;
$$;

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

create or replace function private._internal_gate3_trash_state_guard()
returns trigger language plpgsql set search_path = '' as $$
begin
  if NEW.deleted_at is distinct from OLD.deleted_at
     or NEW.deleted_by is distinct from OLD.deleted_by
     or NEW.purge_after is distinct from OLD.purge_after then
    if not private._internal_is_service_context() then
      raise exception 'gate3.trash_state_requires_service_context' using errcode='P0001';
    end if;
  end if;
  return NEW;
end;
$$;

create or replace function private._internal_gate3_validate_purge_after()
returns trigger language plpgsql set search_path = '' as $$
begin
  if NEW.deleted_at is null then
    if NEW.purge_after is not null then raise exception 'gate3.active_row_invariant_violation: purge_after must be null' using errcode='P0001'; end if;
  else
    if NEW.purge_after is null or NEW.purge_after <= NEW.deleted_at then
      raise exception 'gate3.trashed_row_invariant_violation: purge_after must be > deleted_at' using errcode='P0001';
    end if;
  end if;
  return NEW;
end;
$$;

create or replace function private._internal_gate3_contacts_search_refresh()
returns trigger language plpgsql set search_path = '' as $$
declare v_concat text; v_phone_digits text;
begin
  v_concat := concat_ws(' ', NEW.display_name, NEW.company_name, NEW.first_name, NEW.last_name, (NEW.primary_email)::text, NEW.primary_phone_e164);
  v_phone_digits := regexp_replace(coalesce(NEW.primary_phone_e164,'') || ' ' || coalesce(NEW.primary_phone_raw,''), '\D', '', 'g');
  NEW.search_tsv := to_tsvector('simple', coalesce(v_concat,''));
  NEW.search_normalized := private._internal_tr_fold(v_concat) || ' ' || v_phone_digits;
  return NEW;
end;
$$;

create or replace function private._internal_gate3_contacts_block_trash_with_active_customer()
returns trigger language plpgsql set search_path = '' as $$
declare v_blocker uuid;
begin
  if OLD.deleted_at is null and NEW.deleted_at is not null then
    perform 1 from public.customers
      where workspace_id = NEW.workspace_id and contact_id = NEW.id
      order by id asc for update;
    select c.id into v_blocker from public.customers c
      where c.workspace_id = NEW.workspace_id and c.contact_id = NEW.id and c.deleted_at is null limit 1;
    if v_blocker is not null then raise exception 'gate3.contact_has_active_customer' using errcode='P0001'; end if;
  end if;
  return NEW;
end;
$$;

create or replace function private._internal_gate3_customers_validate_contact_workspace()
returns trigger language plpgsql set search_path = '' as $$
declare v_contact_workspace uuid; v_contact_deleted timestamptz;
begin
  select workspace_id, deleted_at into v_contact_workspace, v_contact_deleted
    from public.contacts where id = NEW.contact_id for update;
  if not found then raise exception 'gate3.contact_not_found' using errcode='P0001'; end if;
  if v_contact_workspace is distinct from NEW.workspace_id then raise exception 'gate3.contact_workspace_mismatch' using errcode='P0001'; end if;
  if v_contact_deleted is not null then raise exception 'gate3.contact_is_trashed' using errcode='P0001'; end if;
  return NEW;
end;
$$;

create or replace function private._internal_gate3_customers_validate_restore_uniqueness()
returns trigger language plpgsql set search_path = '' as $$
begin
  if OLD.deleted_at is not null and NEW.deleted_at is null then
    if exists (select 1 from public.customers
               where workspace_id = NEW.workspace_id and contact_id = NEW.contact_id
                 and deleted_at is null and id <> NEW.id) then
      raise exception 'gate3.active_customer_already_exists' using errcode='P0001';
    end if;
  end if;
  return NEW;
end;
$$;

create or replace function private._internal_gate3_customers_validate_assignment()
returns trigger language plpgsql set search_path = '' as $$
begin
  if NEW.assigned_to is not null and not private._internal_is_workspace_member(NEW.workspace_id, NEW.assigned_to) then
    raise exception 'gate3.assigned_to_not_member' using errcode='P0001';
  end if;
  if NEW.account_owner_user_id is not null and not private._internal_is_workspace_member(NEW.workspace_id, NEW.account_owner_user_id) then
    raise exception 'gate3.account_owner_not_member' using errcode='P0001';
  end if;
  return NEW;
end;
$$;

create or replace function private._internal_gate3_active_row_invariant()
returns trigger language plpgsql set search_path = '' as $$
begin
  if NEW.deleted_at is null then
    if NEW.deleted_by is not null or NEW.purge_after is not null then raise exception 'gate3.active_row_invariant_violation' using errcode='P0001'; end if;
  else
    if NEW.deleted_by is null or NEW.purge_after is null then raise exception 'gate3.trashed_row_invariant_violation' using errcode='P0001'; end if;
  end if;
  return NEW;
end;
$$;

-- trigger bindings: contacts
drop trigger if exists contacts_set_timestamps_biud                       on public.contacts;
drop trigger if exists contacts_compute_display_name_biud                 on public.contacts;
drop trigger if exists contacts_validate_actor_fields_biud                on public.contacts;
drop trigger if exists contacts_immutability_bu                           on public.contacts;
drop trigger if exists contacts_trash_state_guard_bu                      on public.contacts;
drop trigger if exists contacts_validate_purge_after_biud                 on public.contacts;
drop trigger if exists contacts_block_trash_with_active_customer_bu       on public.contacts;
drop trigger if exists contacts_search_refresh_biud                       on public.contacts;
drop trigger if exists contacts_active_row_invariant_aiud                 on public.contacts;

create trigger contacts_set_timestamps_biud                       before insert or update on public.contacts for each row execute function private._internal_gate3_set_timestamps();
create trigger contacts_compute_display_name_biud                 before insert or update on public.contacts for each row execute function private._internal_gate3_contacts_compute_display_name();
create trigger contacts_validate_actor_fields_biud                before insert or update on public.contacts for each row execute function private._internal_gate3_validate_actor_fields();
create trigger contacts_immutability_bu                           before update           on public.contacts for each row execute function private._internal_gate3_contacts_immutability();
create trigger contacts_trash_state_guard_bu                      before update           on public.contacts for each row execute function private._internal_gate3_trash_state_guard();
create trigger contacts_validate_purge_after_biud                 before insert or update on public.contacts for each row execute function private._internal_gate3_validate_purge_after();
create trigger contacts_block_trash_with_active_customer_bu       before update           on public.contacts for each row execute function private._internal_gate3_contacts_block_trash_with_active_customer();
create trigger contacts_search_refresh_biud                       before insert or update on public.contacts for each row execute function private._internal_gate3_contacts_search_refresh();
create trigger contacts_active_row_invariant_aiud                 after insert or update  on public.contacts for each row execute function private._internal_gate3_active_row_invariant();

-- trigger bindings: customers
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

create trigger customers_set_timestamps_biud           before insert or update on public.customers for each row execute function private._internal_gate3_set_timestamps();
create trigger customers_validate_actor_fields_biud    before insert or update on public.customers for each row execute function private._internal_gate3_validate_actor_fields();
create trigger customers_immutability_bu               before update           on public.customers for each row execute function private._internal_gate3_customers_immutability();
create trigger customers_trash_state_guard_bu          before update           on public.customers for each row execute function private._internal_gate3_trash_state_guard();
create trigger customers_validate_purge_after_biud     before insert or update on public.customers for each row execute function private._internal_gate3_validate_purge_after();
create trigger customers_validate_contact_workspace_bi before insert           on public.customers for each row execute function private._internal_gate3_customers_validate_contact_workspace();
create trigger customers_validate_contact_workspace_bu_restore before update on public.customers
  for each row when (OLD.deleted_at is not null and NEW.deleted_at is null)
  execute function private._internal_gate3_customers_validate_contact_workspace();
create trigger customers_validate_restore_uniqueness_bu before update on public.customers for each row execute function private._internal_gate3_customers_validate_restore_uniqueness();
create trigger customers_validate_assignment_biud      before insert or update on public.customers for each row execute function private._internal_gate3_customers_validate_assignment();
create trigger customers_active_row_invariant_aiud     after insert or update  on public.customers for each row execute function private._internal_gate3_active_row_invariant();

-- RLS
alter table public.contacts  enable row level security;
alter table public.customers enable row level security;

drop policy if exists contacts_select on public.contacts;
create policy contacts_select on public.contacts for select to authenticated
  using (deleted_at is null and public.current_user_is_workspace_member(workspace_id));

drop policy if exists contacts_select_trash on public.contacts;
create policy contacts_select_trash on public.contacts for select to authenticated
  using (deleted_at is not null and public.current_user_has_min_workspace_role(workspace_id, 'admin'::public.workspace_role));

drop policy if exists customers_select on public.customers;
create policy customers_select on public.customers for select to authenticated
  using (deleted_at is null and public.current_user_is_workspace_member(workspace_id));

drop policy if exists customers_select_trash on public.customers;
create policy customers_select_trash on public.customers for select to authenticated
  using (deleted_at is not null and public.current_user_has_min_workspace_role(workspace_id, 'admin'::public.workspace_role));

grant select on public.contacts  to authenticated;
grant select on public.customers to authenticated;
revoke insert, update, delete on public.contacts  from authenticated, anon, public;
revoke insert, update, delete on public.customers from authenticated, anon, public;

comment on policy contacts_select          on public.contacts  is 'Gate 3: members read active contacts; no platform-admin escape hatch.';
comment on policy contacts_select_trash    on public.contacts  is 'Gate 3: workspace admins read trashed contacts; no platform-admin escape hatch.';
comment on policy customers_select         on public.customers is 'Gate 3: members read active customers; no platform-admin escape hatch.';
comment on policy customers_select_trash   on public.customers is 'Gate 3: workspace admins read trashed customers; no platform-admin escape hatch.';

-- app_events.event_type CHECK extension
do $$
declare v_gate2_constraint constant text := 'app_events_event_type_check'; v_match_count int; v_found_name text;
begin
  select count(*), max(c.conname) into v_match_count, v_found_name
  from pg_constraint c join pg_class t on t.oid = c.conrelid join pg_namespace n on n.oid = t.relnamespace
  where n.nspname='public' and t.relname='app_events' and c.contype='c' and pg_get_constraintdef(c.oid) ilike '%event_type%';

  if v_match_count = 0 then raise exception 'gate3.app_events_check_missing: no CHECK constraint on event_type found' using errcode='P0001'; end if;
  if v_match_count > 1 then raise exception 'gate3.app_events_check_ambiguous: % CHECK constraints reference event_type; expected exactly 1', v_match_count using errcode='P0001'; end if;
  if v_found_name is distinct from v_gate2_constraint then
    raise exception 'gate3.app_events_check_name_drift: expected %, found %', v_gate2_constraint, v_found_name using errcode='P0001';
  end if;

  execute format('alter table public.app_events drop constraint %I', v_found_name);
  execute $sql$
    alter table public.app_events
      add constraint app_events_event_type_check check (event_type in (
        'storage.upload_init','storage.signed_url_issued','storage.upload_validated','storage.delete','storage.cleanup_temp',
        'contact.created','contact.updated','contact.trashed','contact.restored',
        'customer.created','customer.updated','customer.status_changed','customer.assigned','customer.trashed','customer.restored'
      ))
  $sql$;
END;
$$;

-- RPCs
create or replace function private._internal_gate3_contact_create(_actor_user_id uuid, _workspace_id uuid, _payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_row public.contacts;
begin
  if _actor_user_id is null then raise exception 'gate3.actor_field_required' using errcode='P0001'; end if;
  if _workspace_id  is null then raise exception 'gate3.workspace_id_required' using errcode='P0001'; end if;
  if not private._internal_has_min_workspace_role(_workspace_id, _actor_user_id, 'agent'::public.workspace_role) then
    raise exception 'gate3.forbidden' using errcode='P0001';
  end if;
  insert into public.contacts (workspace_id, kind, display_name, first_name, last_name, company_name, primary_email, primary_phone_e164, primary_phone_raw, created_by, updated_by)
  values (_workspace_id, coalesce((_payload->>'kind')::public.contact_kind,'person'), coalesce(_payload->>'display_name','pending'),
          _payload->>'first_name', _payload->>'last_name', _payload->>'company_name',
          nullif(_payload->>'primary_email','')::extensions.citext, nullif(_payload->>'primary_phone_e164',''), nullif(_payload->>'primary_phone_raw',''),
          _actor_user_id, _actor_user_id)
  returning * into v_row;
  return jsonb_build_object('row_id', v_row.id, 'workspace_id', v_row.workspace_id, 'event_type', 'contact.created', 'metadata', jsonb_build_object('kind', v_row.kind));
end;
$$;
create or replace function public.server_gate3_contact_create(_actor_user_id uuid, _workspace_id uuid, _payload jsonb)
returns jsonb language sql security definer set search_path = '' as $$ select private._internal_gate3_contact_create(_actor_user_id, _workspace_id, _payload); $$;

create or replace function private._internal_gate3_contact_update(_actor_user_id uuid, _contact_id uuid, _payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_loaded public.contacts;
begin
  if _actor_user_id is null then raise exception 'gate3.actor_field_required' using errcode='P0001'; end if;
  select * into v_loaded from public.contacts where id = _contact_id for update;
  if not found then raise exception 'gate3.row_not_found' using errcode='P0001'; end if;
  if v_loaded.deleted_at is not null then raise exception 'gate3.row_is_trashed' using errcode='P0001'; end if;
  if (_payload ? 'workspace_id') and (_payload->>'workspace_id')::uuid is distinct from v_loaded.workspace_id then
    raise exception 'gate3.workspace_id_mismatch' using errcode='P0001';
  end if;
  if not private._internal_has_min_workspace_role(v_loaded.workspace_id, _actor_user_id, 'agent'::public.workspace_role) then
    raise exception 'gate3.forbidden' using errcode='P0001';
  end if;
  update public.contacts set
    kind = coalesce((_payload->>'kind')::public.contact_kind, kind),
    first_name = case when _payload ? 'first_name' then _payload->>'first_name' else first_name end,
    last_name  = case when _payload ? 'last_name'  then _payload->>'last_name'  else last_name end,
    company_name = case when _payload ? 'company_name' then _payload->>'company_name' else company_name end,
    primary_email = case when _payload ? 'primary_email' then nullif(_payload->>'primary_email','')::extensions.citext else primary_email end,
    primary_phone_e164 = case when _payload ? 'primary_phone_e164' then nullif(_payload->>'primary_phone_e164','') else primary_phone_e164 end,
    primary_phone_raw  = case when _payload ? 'primary_phone_raw'  then nullif(_payload->>'primary_phone_raw','')  else primary_phone_raw end,
    updated_by = _actor_user_id
  where id = _contact_id;
  return jsonb_build_object('row_id', _contact_id, 'workspace_id', v_loaded.workspace_id, 'event_type', 'contact.updated', 'metadata', '{}'::jsonb);
end;
$$;
create or replace function public.server_gate3_contact_update(_actor_user_id uuid, _contact_id uuid, _payload jsonb)
returns jsonb language sql security definer set search_path = '' as $$ select private._internal_gate3_contact_update(_actor_user_id, _contact_id, _payload); $$;

create or replace function private._internal_gate3_contact_trash(_actor_user_id uuid, _contact_id uuid, _reason public.trash_reason)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_loaded public.contacts;
begin
  if _actor_user_id is null then raise exception 'gate3.actor_field_required' using errcode='P0001'; end if;
  if _reason is null then raise exception 'gate3.reason_required' using errcode='P0001'; end if;
  select * into v_loaded from public.contacts where id = _contact_id for update;
  if not found then raise exception 'gate3.row_not_found' using errcode='P0001'; end if;
  if v_loaded.deleted_at is not null then raise exception 'gate3.row_already_trashed' using errcode='P0001'; end if;
  if not private._internal_has_min_workspace_role(v_loaded.workspace_id, _actor_user_id, 'admin'::public.workspace_role) then
    raise exception 'gate3.forbidden' using errcode='P0001';
  end if;
  update public.contacts set deleted_at = now(), deleted_by = _actor_user_id, purge_after = now() + interval '30 days', updated_by = _actor_user_id where id = _contact_id;
  return jsonb_build_object('row_id', _contact_id, 'workspace_id', v_loaded.workspace_id, 'event_type', 'contact.trashed', 'metadata', jsonb_build_object('reason', _reason));
end;
$$;
create or replace function public.server_gate3_contact_trash(_actor_user_id uuid, _contact_id uuid, _reason public.trash_reason)
returns jsonb language sql security definer set search_path = '' as $$ select private._internal_gate3_contact_trash(_actor_user_id, _contact_id, _reason); $$;

create or replace function private._internal_gate3_contact_restore(_actor_user_id uuid, _contact_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_loaded public.contacts;
begin
  if _actor_user_id is null then raise exception 'gate3.actor_field_required' using errcode='P0001'; end if;
  select * into v_loaded from public.contacts where id = _contact_id for update;
  if not found then raise exception 'gate3.row_not_found' using errcode='P0001'; end if;
  if v_loaded.deleted_at is null then raise exception 'gate3.row_not_trashed' using errcode='P0001'; end if;
  if not private._internal_has_min_workspace_role(v_loaded.workspace_id, _actor_user_id, 'admin'::public.workspace_role) then
    raise exception 'gate3.forbidden' using errcode='P0001';
  end if;
  update public.contacts set deleted_at = null, deleted_by = null, purge_after = null, updated_by = _actor_user_id where id = _contact_id;
  return jsonb_build_object('row_id', _contact_id, 'workspace_id', v_loaded.workspace_id, 'event_type', 'contact.restored', 'metadata', '{}'::jsonb);
end;
$$;
create or replace function public.server_gate3_contact_restore(_actor_user_id uuid, _contact_id uuid)
returns jsonb language sql security definer set search_path = '' as $$ select private._internal_gate3_contact_restore(_actor_user_id, _contact_id); $$;

create or replace function private._internal_gate3_customer_create(_actor_user_id uuid, _contact_id uuid, _payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_contact public.contacts; v_new_id uuid;
begin
  if _actor_user_id is null then raise exception 'gate3.actor_field_required' using errcode='P0001'; end if;
  select * into v_contact from public.contacts where id = _contact_id for update;
  if not found then raise exception 'gate3.contact_not_found' using errcode='P0001'; end if;
  if v_contact.deleted_at is not null then raise exception 'gate3.contact_is_trashed' using errcode='P0001'; end if;
  if (_payload ? 'workspace_id') and (_payload->>'workspace_id')::uuid is distinct from v_contact.workspace_id then
    raise exception 'gate3.workspace_id_mismatch' using errcode='P0001';
  end if;
  if not private._internal_has_min_workspace_role(v_contact.workspace_id, _actor_user_id, 'agent'::public.workspace_role) then
    raise exception 'gate3.forbidden' using errcode='P0001';
  end if;
  begin
    insert into public.customers (workspace_id, contact_id, status, source, channel, assigned_to, account_owner_user_id, created_by, updated_by)
    values (v_contact.workspace_id, _contact_id,
            coalesce((_payload->>'status')::public.customer_status,'lead_new'),
            coalesce((_payload->>'source')::public.customer_source,'unknown'),
            nullif(_payload->>'channel',''),
            nullif(_payload->>'assigned_to','')::uuid,
            nullif(_payload->>'account_owner_user_id','')::uuid,
            _actor_user_id, _actor_user_id)
    returning id into v_new_id;
  exception when unique_violation then raise exception 'gate3.active_customer_already_exists' using errcode='P0001';
  end;
  return jsonb_build_object('row_id', v_new_id, 'workspace_id', v_contact.workspace_id, 'event_type', 'customer.created', 'metadata', '{}'::jsonb);
end;
$$;
create or replace function public.server_gate3_customer_create(_actor_user_id uuid, _contact_id uuid, _payload jsonb)
returns jsonb language sql security definer set search_path = '' as $$ select private._internal_gate3_customer_create(_actor_user_id, _contact_id, _payload); $$;

create or replace function private._internal_gate3_customer_update(_actor_user_id uuid, _customer_id uuid, _payload jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_loaded public.customers;
begin
  if _actor_user_id is null then raise exception 'gate3.actor_field_required' using errcode='P0001'; end if;
  select * into v_loaded from public.customers where id = _customer_id for update;
  if not found then raise exception 'gate3.row_not_found' using errcode='P0001'; end if;
  if v_loaded.deleted_at is not null then raise exception 'gate3.row_is_trashed' using errcode='P0001'; end if;
  if (_payload ? 'workspace_id') and (_payload->>'workspace_id')::uuid is distinct from v_loaded.workspace_id then
    raise exception 'gate3.workspace_id_mismatch' using errcode='P0001';
  end if;
  if not private._internal_has_min_workspace_role(v_loaded.workspace_id, _actor_user_id, 'agent'::public.workspace_role) then
    raise exception 'gate3.forbidden' using errcode='P0001';
  end if;
  update public.customers set
    source  = case when _payload ? 'source'  then (_payload->>'source')::public.customer_source else source end,
    channel = case when _payload ? 'channel' then nullif(_payload->>'channel','') else channel end,
    account_owner_user_id = case when _payload ? 'account_owner_user_id' then nullif(_payload->>'account_owner_user_id','')::uuid else account_owner_user_id end,
    updated_by = _actor_user_id
  where id = _customer_id;
  return jsonb_build_object('row_id', _customer_id, 'workspace_id', v_loaded.workspace_id, 'event_type', 'customer.updated', 'metadata', '{}'::jsonb);
end;
$$;
create or replace function public.server_gate3_customer_update(_actor_user_id uuid, _customer_id uuid, _payload jsonb)
returns jsonb language sql security definer set search_path = '' as $$ select private._internal_gate3_customer_update(_actor_user_id, _customer_id, _payload); $$;

create or replace function private._internal_gate3_customer_change_status(_actor_user_id uuid, _customer_id uuid, _to_status public.customer_status)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_loaded public.customers; v_from public.customer_status;
begin
  if _actor_user_id is null then raise exception 'gate3.actor_field_required' using errcode='P0001'; end if;
  if _to_status     is null then raise exception 'gate3.invalid_argument: to_status' using errcode='P0001'; end if;
  select * into v_loaded from public.customers where id = _customer_id for update;
  if not found then raise exception 'gate3.row_not_found' using errcode='P0001'; end if;
  if v_loaded.deleted_at is not null then raise exception 'gate3.row_is_trashed' using errcode='P0001'; end if;
  if not private._internal_has_min_workspace_role(v_loaded.workspace_id, _actor_user_id, 'agent'::public.workspace_role) then
    raise exception 'gate3.forbidden' using errcode='P0001';
  end if;
  v_from := v_loaded.status;
  update public.customers set status = _to_status, updated_by = _actor_user_id where id = _customer_id;
  return jsonb_build_object('row_id', _customer_id, 'workspace_id', v_loaded.workspace_id, 'event_type', 'customer.status_changed', 'metadata', jsonb_build_object('from', v_from, 'to', _to_status));
end;
$$;
create or replace function public.server_gate3_customer_change_status(_actor_user_id uuid, _customer_id uuid, _to_status public.customer_status)
returns jsonb language sql security definer set search_path = '' as $$ select private._internal_gate3_customer_change_status(_actor_user_id, _customer_id, _to_status); $$;

create or replace function private._internal_gate3_customer_assign(_actor_user_id uuid, _customer_id uuid, _assigned_to uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_loaded public.customers;
begin
  if _actor_user_id is null then raise exception 'gate3.actor_field_required' using errcode='P0001'; end if;
  select * into v_loaded from public.customers where id = _customer_id for update;
  if not found then raise exception 'gate3.row_not_found' using errcode='P0001'; end if;
  if v_loaded.deleted_at is not null then raise exception 'gate3.row_is_trashed' using errcode='P0001'; end if;
  if not private._internal_has_min_workspace_role(v_loaded.workspace_id, _actor_user_id, 'agent'::public.workspace_role) then
    raise exception 'gate3.forbidden' using errcode='P0001';
  end if;
  update public.customers set assigned_to = _assigned_to, updated_by = _actor_user_id where id = _customer_id;
  return jsonb_build_object('row_id', _customer_id, 'workspace_id', v_loaded.workspace_id, 'event_type', 'customer.assigned', 'metadata', jsonb_build_object('assigned_to_present', _assigned_to is not null));
end;
$$;
create or replace function public.server_gate3_customer_assign(_actor_user_id uuid, _customer_id uuid, _assigned_to uuid)
returns jsonb language sql security definer set search_path = '' as $$ select private._internal_gate3_customer_assign(_actor_user_id, _customer_id, _assigned_to); $$;

create or replace function private._internal_gate3_customer_trash(_actor_user_id uuid, _customer_id uuid, _reason public.trash_reason)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_loaded public.customers;
begin
  if _actor_user_id is null then raise exception 'gate3.actor_field_required' using errcode='P0001'; end if;
  if _reason is null then raise exception 'gate3.reason_required' using errcode='P0001'; end if;
  select * into v_loaded from public.customers where id = _customer_id for update;
  if not found then raise exception 'gate3.row_not_found' using errcode='P0001'; end if;
  if v_loaded.deleted_at is not null then raise exception 'gate3.row_already_trashed' using errcode='P0001'; end if;
  if not private._internal_has_min_workspace_role(v_loaded.workspace_id, _actor_user_id, 'admin'::public.workspace_role) then
    raise exception 'gate3.forbidden' using errcode='P0001';
  end if;
  update public.customers set deleted_at = now(), deleted_by = _actor_user_id, purge_after = now() + interval '30 days', updated_by = _actor_user_id where id = _customer_id;
  return jsonb_build_object('row_id', _customer_id, 'workspace_id', v_loaded.workspace_id, 'event_type', 'customer.trashed', 'metadata', jsonb_build_object('reason', _reason));
end;
$$;
create or replace function public.server_gate3_customer_trash(_actor_user_id uuid, _customer_id uuid, _reason public.trash_reason)
returns jsonb language sql security definer set search_path = '' as $$ select private._internal_gate3_customer_trash(_actor_user_id, _customer_id, _reason); $$;

create or replace function private._internal_gate3_customer_restore(_actor_user_id uuid, _customer_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_peek public.customers; v_loaded public.customers; v_contact public.contacts;
begin
  if _actor_user_id is null then raise exception 'gate3.actor_field_required' using errcode='P0001'; end if;
  select * into v_peek from public.customers where id = _customer_id;
  if not found then raise exception 'gate3.row_not_found' using errcode='P0001'; end if;
  select * into v_contact from public.contacts where id = v_peek.contact_id for update;
  if not found then raise exception 'gate3.contact_not_found' using errcode='P0001'; end if;
  if v_contact.deleted_at is not null then raise exception 'gate3.contact_is_trashed' using errcode='P0001'; end if;
  select * into v_loaded from public.customers where id = _customer_id for update;
  if not found then raise exception 'gate3.row_not_found' using errcode='P0001'; end if;
  if v_loaded.contact_id is distinct from v_peek.contact_id then raise exception 'gate3.row_not_found' using errcode='P0001'; end if;
  if v_loaded.workspace_id is distinct from v_contact.workspace_id then raise exception 'gate3.contact_workspace_mismatch' using errcode='P0001'; end if;
  if v_loaded.deleted_at is null then raise exception 'gate3.row_not_trashed' using errcode='P0001'; end if;
  if not private._internal_has_min_workspace_role(v_loaded.workspace_id, _actor_user_id, 'admin'::public.workspace_role) then
    raise exception 'gate3.forbidden' using errcode='P0001';
  end if;
  begin
    update public.customers set deleted_at = null, deleted_by = null, purge_after = null, updated_by = _actor_user_id where id = _customer_id;
  exception when unique_violation then raise exception 'gate3.active_customer_already_exists' using errcode='P0001';
  end;
  return jsonb_build_object('row_id', _customer_id, 'workspace_id', v_loaded.workspace_id, 'event_type', 'customer.restored', 'metadata', '{}'::jsonb);
end;
$$;
create or replace function public.server_gate3_customer_restore(_actor_user_id uuid, _customer_id uuid)
returns jsonb language sql security definer set search_path = '' as $$ select private._internal_gate3_customer_restore(_actor_user_id, _customer_id); $$;

-- Grants
do $$
declare r record;
begin
  for r in
    select 'public.' || p.proname || '(' || pg_get_function_identity_arguments(p.oid) || ')' as sig
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.proname like 'server_gate3_%'
  loop
    execute format('revoke all on function %s from public, anon, authenticated', r.sig);
    execute format('grant execute on function %s to service_role', r.sig);
  end loop;
  for r in
    select 'private.' || p.proname || '(' || pg_get_function_identity_arguments(p.oid) || ')' as sig
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'private' and p.proname like '_internal_gate3_%'
  loop
    execute format('revoke all on function %s from public, anon, authenticated', r.sig);
  end loop;
END;
$$;

-- Self-checks
do $$
declare v_count int;
begin
  select count(*) into v_count from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname='public' and p.proname like 'server_gate3_%'
    and (coalesce(p.proargnames[1],'') <> '_actor_user_id' or format_type(p.proargtypes[0], null) <> 'uuid');
  if v_count > 0 then raise exception 'gate3.rpc_signature_invariant: % server_gate3_* function(s) missing _actor_user_id uuid first param', v_count; end if;

  select count(*) into v_count from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname='public' and p.proname like 'server_gate3_%' and format_type(p.prorettype, null) <> 'jsonb';
  if v_count > 0 then raise exception 'gate3.rpc_return_type_invariant: % server_gate3_* function(s) do not return jsonb', v_count; end if;

  select count(*) into v_count from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname in ('public','private')
    and (p.proname like 'server_gate3_%' or p.proname like '_internal_gate3_%')
    and (pg_get_functiondef(p.oid) ~* 'auth\.uid\s*\(' or pg_get_functiondef(p.oid) ~* 'public\.current_user_');
  if v_count > 0 then raise exception 'gate3.rpc_authz_invariant: % RPC(s) reference auth.uid() or public.current_user_*', v_count; end if;
END;
$$;