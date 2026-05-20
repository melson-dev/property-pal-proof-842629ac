-- REVIEW-ONLY. Do NOT copy to supabase/migrations/ yet.
-- Gate 3 / Sub-gate 3D — Transactional RPCs (10 mutations)
--
-- Mandatory invariants (per Codex v6+):
--   * Every RPC takes `_actor_user_id uuid` as the first parameter.
--   * RPCs do NOT call auth.uid() for end-user authorization.
--   * RPCs do NOT call public.current_user_* wrappers (those bind to auth.uid(),
--     which is the service_role identity inside SECURITY DEFINER and useless for authz).
--   * RPCs authorize via private._internal_* helpers passed `_actor_user_id`.
--   * SECURITY DEFINER, SET search_path = '', fully schema-qualified.
--   * REVOKE ALL FROM public, anon, authenticated.
--   * GRANT EXECUTE TO service_role only.
--   * SELECT ... FOR UPDATE the target row, derive workspace_id from the loaded row,
--     authorize against the derived workspace, validate, mutate, all in one tx.
--   * Map SQLSTATE 23505 on customers (workspace_id, contact_id) WHERE deleted_at IS NULL
--     to typed gate3.active_customer_already_exists.
--   * Return a small non-PII DTO (row_id, workspace_id, event_type, allow-listed metadata).
--
-- Layering: each mutation has a private core `_internal_gate3_<entity>_<action>` and a
-- public thin wrapper `server_gate3_<entity>_<action>`. The wrapper exists only so
-- PostgREST has a callable surface for supabaseAdmin.rpc(...).

-- ============================================================================
-- Shared DTO type
-- ============================================================================
do $$ begin
  if not exists (select 1 from pg_type where typname = 'gate3_mutation_dto') then
    create type private.gate3_mutation_dto as (
      row_id       uuid,
      workspace_id uuid,
      event_type   text,
      metadata     jsonb
    );
  end if;
end $$;

-- ============================================================================
-- 1) contact.create
-- ============================================================================
create or replace function private._internal_gate3_contact_create(
  _actor_user_id uuid,
  _workspace_id  uuid,
  _payload       jsonb
) returns private.gate3_mutation_dto
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row public.contacts;
  v_dto private.gate3_mutation_dto;
begin
  if _actor_user_id is null then raise exception 'gate3.actor_field_required' using errcode='P0001'; end if;
  if _workspace_id  is null then raise exception 'gate3.workspace_id_required' using errcode='P0001'; end if;
  if not private._internal_has_min_workspace_role(_workspace_id, _actor_user_id, 'agent'::public.workspace_role) then
    raise exception 'gate3.forbidden' using errcode='P0001';
  end if;

  insert into public.contacts (
    workspace_id, kind, display_name,
    first_name, last_name, company_name,
    primary_email, primary_phone_e164, primary_phone_raw,
    created_by, updated_by
  ) values (
    _workspace_id,
    coalesce((_payload->>'kind')::public.contact_kind, 'person'),
    coalesce(_payload->>'display_name', 'pending'),    -- trigger overwrites
    _payload->>'first_name',
    _payload->>'last_name',
    _payload->>'company_name',
    nullif(_payload->>'primary_email','')::extensions.citext,
    nullif(_payload->>'primary_phone_e164',''),
    nullif(_payload->>'primary_phone_raw',''),
    _actor_user_id, _actor_user_id
  )
  returning * into v_row;

  v_dto := (v_row.id, v_row.workspace_id, 'contact.created',
            jsonb_build_object('kind', v_row.kind))::private.gate3_mutation_dto;
  return v_dto;
end;
$$;

create or replace function public.server_gate3_contact_create(
  _actor_user_id uuid,
  _workspace_id  uuid,
  _payload       jsonb
) returns private.gate3_mutation_dto
language sql security definer set search_path = ''
as $$ select private._internal_gate3_contact_create(_actor_user_id, _workspace_id, _payload); $$;

-- ============================================================================
-- 2) contact.update
-- ============================================================================
create or replace function private._internal_gate3_contact_update(
  _actor_user_id uuid,
  _contact_id    uuid,
  _payload       jsonb
) returns private.gate3_mutation_dto
language plpgsql security definer set search_path = ''
as $$
declare
  v_loaded public.contacts;
  v_dto private.gate3_mutation_dto;
begin
  if _actor_user_id is null then raise exception 'gate3.actor_field_required' using errcode='P0001'; end if;

  select * into v_loaded from public.contacts where id = _contact_id for update;
  if v_loaded.id is null then raise exception 'gate3.row_not_found' using errcode='P0001'; end if;
  if v_loaded.deleted_at is not null then raise exception 'gate3.row_is_trashed' using errcode='P0001'; end if;

  -- Caller-supplied workspace_id is advisory; if present, must match loaded row.
  if (_payload ? 'workspace_id')
     and (_payload->>'workspace_id')::uuid is distinct from v_loaded.workspace_id then
    raise exception 'gate3.workspace_id_mismatch' using errcode='P0001';
  end if;

  if not private._internal_has_min_workspace_role(v_loaded.workspace_id, _actor_user_id, 'agent'::public.workspace_role) then
    raise exception 'gate3.forbidden' using errcode='P0001';
  end if;

  update public.contacts set
    kind               = coalesce((_payload->>'kind')::public.contact_kind, kind),
    first_name         = case when _payload ? 'first_name'         then _payload->>'first_name'         else first_name end,
    last_name          = case when _payload ? 'last_name'          then _payload->>'last_name'          else last_name end,
    company_name       = case when _payload ? 'company_name'       then _payload->>'company_name'       else company_name end,
    primary_email      = case when _payload ? 'primary_email'      then nullif(_payload->>'primary_email','')::extensions.citext else primary_email end,
    primary_phone_e164 = case when _payload ? 'primary_phone_e164' then nullif(_payload->>'primary_phone_e164','') else primary_phone_e164 end,
    primary_phone_raw  = case when _payload ? 'primary_phone_raw'  then nullif(_payload->>'primary_phone_raw','')  else primary_phone_raw end,
    updated_by         = _actor_user_id
  where id = _contact_id;

  v_dto := (_contact_id, v_loaded.workspace_id, 'contact.updated', '{}'::jsonb)::private.gate3_mutation_dto;
  return v_dto;
end;
$$;

create or replace function public.server_gate3_contact_update(
  _actor_user_id uuid, _contact_id uuid, _payload jsonb
) returns private.gate3_mutation_dto
language sql security definer set search_path = ''
as $$ select private._internal_gate3_contact_update(_actor_user_id, _contact_id, _payload); $$;

-- ============================================================================
-- 3) contact.trash
-- ============================================================================
create or replace function private._internal_gate3_contact_trash(
  _actor_user_id uuid, _contact_id uuid, _reason public.trash_reason
) returns private.gate3_mutation_dto
language plpgsql security definer set search_path = ''
as $$
declare v_loaded public.contacts;
begin
  if _actor_user_id is null then raise exception 'gate3.actor_field_required' using errcode='P0001'; end if;
  select * into v_loaded from public.contacts where id = _contact_id for update;
  if v_loaded.id is null then raise exception 'gate3.row_not_found' using errcode='P0001'; end if;
  if v_loaded.deleted_at is not null then raise exception 'gate3.row_already_trashed' using errcode='P0001'; end if;

  if not private._internal_has_min_workspace_role(v_loaded.workspace_id, _actor_user_id, 'admin'::public.workspace_role) then
    raise exception 'gate3.forbidden' using errcode='P0001';
  end if;

  -- The block-trash-with-active-customer trigger will raise gate3.contact_has_active_customer
  -- after acquiring aligned row locks on referenced customers.
  update public.contacts set
    deleted_at  = now(),
    deleted_by  = _actor_user_id,
    purge_after = now() + interval '30 days',
    updated_by  = _actor_user_id
  where id = _contact_id;

  return (_contact_id, v_loaded.workspace_id, 'contact.trashed',
          jsonb_build_object('reason', _reason))::private.gate3_mutation_dto;
end;
$$;

create or replace function public.server_gate3_contact_trash(
  _actor_user_id uuid, _contact_id uuid, _reason public.trash_reason
) returns private.gate3_mutation_dto
language sql security definer set search_path = ''
as $$ select private._internal_gate3_contact_trash(_actor_user_id, _contact_id, _reason); $$;

-- ============================================================================
-- 4) contact.restore
-- ============================================================================
create or replace function private._internal_gate3_contact_restore(
  _actor_user_id uuid, _contact_id uuid
) returns private.gate3_mutation_dto
language plpgsql security definer set search_path = ''
as $$
declare v_loaded public.contacts;
begin
  if _actor_user_id is null then raise exception 'gate3.actor_field_required' using errcode='P0001'; end if;
  select * into v_loaded from public.contacts where id = _contact_id for update;
  if v_loaded.id is null then raise exception 'gate3.row_not_found' using errcode='P0001'; end if;
  if v_loaded.deleted_at is null then raise exception 'gate3.row_not_trashed' using errcode='P0001'; end if;

  if not private._internal_has_min_workspace_role(v_loaded.workspace_id, _actor_user_id, 'admin'::public.workspace_role) then
    raise exception 'gate3.forbidden' using errcode='P0001';
  end if;

  update public.contacts set
    deleted_at = null, deleted_by = null, purge_after = null,
    updated_by = _actor_user_id
  where id = _contact_id;

  return (_contact_id, v_loaded.workspace_id, 'contact.restored', '{}'::jsonb)::private.gate3_mutation_dto;
end;
$$;

create or replace function public.server_gate3_contact_restore(
  _actor_user_id uuid, _contact_id uuid
) returns private.gate3_mutation_dto
language sql security definer set search_path = ''
as $$ select private._internal_gate3_contact_restore(_actor_user_id, _contact_id); $$;

-- ============================================================================
-- 5) customer.create
-- ============================================================================
create or replace function private._internal_gate3_customer_create(
  _actor_user_id uuid, _contact_id uuid, _payload jsonb
) returns private.gate3_mutation_dto
language plpgsql security definer set search_path = ''
as $$
declare
  v_contact public.contacts;
  v_new_id uuid;
begin
  if _actor_user_id is null then raise exception 'gate3.actor_field_required' using errcode='P0001'; end if;

  -- Lock referenced contact; serializes against contact.trash.
  select * into v_contact from public.contacts where id = _contact_id for update;
  if v_contact.id is null then raise exception 'gate3.contact_not_found' using errcode='P0001'; end if;
  if v_contact.deleted_at is not null then raise exception 'gate3.contact_is_trashed' using errcode='P0001'; end if;

  -- Caller-supplied workspace_id (if any) must match contact's workspace.
  if (_payload ? 'workspace_id')
     and (_payload->>'workspace_id')::uuid is distinct from v_contact.workspace_id then
    raise exception 'gate3.workspace_id_mismatch' using errcode='P0001';
  end if;

  if not private._internal_has_min_workspace_role(v_contact.workspace_id, _actor_user_id, 'agent'::public.workspace_role) then
    raise exception 'gate3.forbidden' using errcode='P0001';
  end if;

  begin
    insert into public.customers (
      workspace_id, contact_id, status, source, channel,
      assigned_to, account_owner_user_id, created_by, updated_by
    ) values (
      v_contact.workspace_id, _contact_id,
      coalesce((_payload->>'status')::public.customer_status, 'lead_new'),
      coalesce((_payload->>'source')::public.customer_source, 'unknown'),
      nullif(_payload->>'channel',''),
      nullif(_payload->>'assigned_to','')::uuid,
      nullif(_payload->>'account_owner_user_id','')::uuid,
      _actor_user_id, _actor_user_id
    ) returning id into v_new_id;
  exception when unique_violation then
    raise exception 'gate3.active_customer_already_exists' using errcode='P0001';
  end;

  return (v_new_id, v_contact.workspace_id, 'customer.created', '{}'::jsonb)::private.gate3_mutation_dto;
end;
$$;

create or replace function public.server_gate3_customer_create(
  _actor_user_id uuid, _contact_id uuid, _payload jsonb
) returns private.gate3_mutation_dto
language sql security definer set search_path = ''
as $$ select private._internal_gate3_customer_create(_actor_user_id, _contact_id, _payload); $$;

-- ============================================================================
-- 6) customer.update
-- ============================================================================
create or replace function private._internal_gate3_customer_update(
  _actor_user_id uuid, _customer_id uuid, _payload jsonb
) returns private.gate3_mutation_dto
language plpgsql security definer set search_path = ''
as $$
declare v_loaded public.customers;
begin
  if _actor_user_id is null then raise exception 'gate3.actor_field_required' using errcode='P0001'; end if;
  select * into v_loaded from public.customers where id = _customer_id for update;
  if v_loaded.id is null then raise exception 'gate3.row_not_found' using errcode='P0001'; end if;
  if v_loaded.deleted_at is not null then raise exception 'gate3.row_is_trashed' using errcode='P0001'; end if;

  if (_payload ? 'workspace_id')
     and (_payload->>'workspace_id')::uuid is distinct from v_loaded.workspace_id then
    raise exception 'gate3.workspace_id_mismatch' using errcode='P0001';
  end if;

  if not private._internal_has_min_workspace_role(v_loaded.workspace_id, _actor_user_id, 'agent'::public.workspace_role) then
    raise exception 'gate3.forbidden' using errcode='P0001';
  end if;

  -- Note: status/assigned_to changes have dedicated RPCs (change_status, assign).
  -- customer.update covers source, channel, account_owner_user_id only.
  update public.customers set
    source                = case when _payload ? 'source'                then (_payload->>'source')::public.customer_source else source end,
    channel               = case when _payload ? 'channel'               then nullif(_payload->>'channel','')               else channel end,
    account_owner_user_id = case when _payload ? 'account_owner_user_id' then nullif(_payload->>'account_owner_user_id','')::uuid else account_owner_user_id end,
    updated_by = _actor_user_id
  where id = _customer_id;

  return (_customer_id, v_loaded.workspace_id, 'customer.updated', '{}'::jsonb)::private.gate3_mutation_dto;
end;
$$;

create or replace function public.server_gate3_customer_update(
  _actor_user_id uuid, _customer_id uuid, _payload jsonb
) returns private.gate3_mutation_dto
language sql security definer set search_path = ''
as $$ select private._internal_gate3_customer_update(_actor_user_id, _customer_id, _payload); $$;

-- ============================================================================
-- 7) customer.changeStatus
-- ============================================================================
create or replace function private._internal_gate3_customer_change_status(
  _actor_user_id uuid, _customer_id uuid, _to_status public.customer_status
) returns private.gate3_mutation_dto
language plpgsql security definer set search_path = ''
as $$
declare
  v_loaded public.customers;
  v_from   public.customer_status;
begin
  if _actor_user_id is null then raise exception 'gate3.actor_field_required' using errcode='P0001'; end if;
  if _to_status     is null then raise exception 'gate3.invalid_argument: to_status' using errcode='P0001'; end if;

  select * into v_loaded from public.customers where id = _customer_id for update;
  if v_loaded.id is null then raise exception 'gate3.row_not_found' using errcode='P0001'; end if;
  if v_loaded.deleted_at is not null then raise exception 'gate3.row_is_trashed' using errcode='P0001'; end if;

  if not private._internal_has_min_workspace_role(v_loaded.workspace_id, _actor_user_id, 'agent'::public.workspace_role) then
    raise exception 'gate3.forbidden' using errcode='P0001';
  end if;

  v_from := v_loaded.status;
  update public.customers set status = _to_status, updated_by = _actor_user_id where id = _customer_id;

  return (_customer_id, v_loaded.workspace_id, 'customer.status_changed',
          jsonb_build_object('from', v_from, 'to', _to_status))::private.gate3_mutation_dto;
end;
$$;

create or replace function public.server_gate3_customer_change_status(
  _actor_user_id uuid, _customer_id uuid, _to_status public.customer_status
) returns private.gate3_mutation_dto
language sql security definer set search_path = ''
as $$ select private._internal_gate3_customer_change_status(_actor_user_id, _customer_id, _to_status); $$;

-- ============================================================================
-- 8) customer.assign
-- ============================================================================
create or replace function private._internal_gate3_customer_assign(
  _actor_user_id uuid, _customer_id uuid, _assigned_to uuid  -- NULL clears assignment
) returns private.gate3_mutation_dto
language plpgsql security definer set search_path = ''
as $$
declare v_loaded public.customers;
begin
  if _actor_user_id is null then raise exception 'gate3.actor_field_required' using errcode='P0001'; end if;
  select * into v_loaded from public.customers where id = _customer_id for update;
  if v_loaded.id is null then raise exception 'gate3.row_not_found' using errcode='P0001'; end if;
  if v_loaded.deleted_at is not null then raise exception 'gate3.row_is_trashed' using errcode='P0001'; end if;

  if not private._internal_has_min_workspace_role(v_loaded.workspace_id, _actor_user_id, 'agent'::public.workspace_role) then
    raise exception 'gate3.forbidden' using errcode='P0001';
  end if;

  -- The customers_validate_assignment trigger enforces _assigned_to membership in workspace.
  update public.customers set assigned_to = _assigned_to, updated_by = _actor_user_id where id = _customer_id;

  return (_customer_id, v_loaded.workspace_id, 'customer.assigned',
          jsonb_build_object('assigned_to_present', _assigned_to is not null))::private.gate3_mutation_dto;
end;
$$;

create or replace function public.server_gate3_customer_assign(
  _actor_user_id uuid, _customer_id uuid, _assigned_to uuid
) returns private.gate3_mutation_dto
language sql security definer set search_path = ''
as $$ select private._internal_gate3_customer_assign(_actor_user_id, _customer_id, _assigned_to); $$;

-- ============================================================================
-- 9) customer.trash
-- ============================================================================
create or replace function private._internal_gate3_customer_trash(
  _actor_user_id uuid, _customer_id uuid, _reason public.trash_reason
) returns private.gate3_mutation_dto
language plpgsql security definer set search_path = ''
as $$
declare v_loaded public.customers;
begin
  if _actor_user_id is null then raise exception 'gate3.actor_field_required' using errcode='P0001'; end if;
  select * into v_loaded from public.customers where id = _customer_id for update;
  if v_loaded.id is null then raise exception 'gate3.row_not_found' using errcode='P0001'; end if;
  if v_loaded.deleted_at is not null then raise exception 'gate3.row_already_trashed' using errcode='P0001'; end if;

  if not private._internal_has_min_workspace_role(v_loaded.workspace_id, _actor_user_id, 'admin'::public.workspace_role) then
    raise exception 'gate3.forbidden' using errcode='P0001';
  end if;

  update public.customers set
    deleted_at  = now(),
    deleted_by  = _actor_user_id,
    purge_after = now() + interval '30 days',
    updated_by  = _actor_user_id
  where id = _customer_id;

  return (_customer_id, v_loaded.workspace_id, 'customer.trashed',
          jsonb_build_object('reason', _reason))::private.gate3_mutation_dto;
end;
$$;

create or replace function public.server_gate3_customer_trash(
  _actor_user_id uuid, _customer_id uuid, _reason public.trash_reason
) returns private.gate3_mutation_dto
language sql security definer set search_path = ''
as $$ select private._internal_gate3_customer_trash(_actor_user_id, _customer_id, _reason); $$;

-- ============================================================================
-- 10) customer.restore
-- ============================================================================
create or replace function private._internal_gate3_customer_restore(
  _actor_user_id uuid, _customer_id uuid
) returns private.gate3_mutation_dto
language plpgsql security definer set search_path = ''
as $$
declare
  v_loaded  public.customers;
  v_contact public.contacts;
begin
  if _actor_user_id is null then raise exception 'gate3.actor_field_required' using errcode='P0001'; end if;
  select * into v_loaded from public.customers where id = _customer_id for update;
  if v_loaded.id is null then raise exception 'gate3.row_not_found' using errcode='P0001'; end if;
  if v_loaded.deleted_at is null then raise exception 'gate3.row_not_trashed' using errcode='P0001'; end if;

  if not private._internal_has_min_workspace_role(v_loaded.workspace_id, _actor_user_id, 'admin'::public.workspace_role) then
    raise exception 'gate3.forbidden' using errcode='P0001';
  end if;

  -- Lock the contact to serialize with concurrent contact.trash.
  select * into v_contact from public.contacts
    where id = v_loaded.contact_id and workspace_id = v_loaded.workspace_id
    for update;
  if v_contact.id is null then raise exception 'gate3.contact_not_found' using errcode='P0001'; end if;
  if v_contact.deleted_at is not null then raise exception 'gate3.contact_is_trashed' using errcode='P0001'; end if;

  begin
    update public.customers set
      deleted_at = null, deleted_by = null, purge_after = null,
      updated_by = _actor_user_id
    where id = _customer_id;
  exception when unique_violation then
    raise exception 'gate3.active_customer_already_exists' using errcode='P0001';
  end;

  return (_customer_id, v_loaded.workspace_id, 'customer.restored', '{}'::jsonb)::private.gate3_mutation_dto;
end;
$$;

create or replace function public.server_gate3_customer_restore(
  _actor_user_id uuid, _customer_id uuid
) returns private.gate3_mutation_dto
language sql security definer set search_path = ''
as $$ select private._internal_gate3_customer_restore(_actor_user_id, _customer_id); $$;

-- ============================================================================
-- Grants — service_role only on every public wrapper. Private cores get no grants.
-- ============================================================================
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

  -- private._internal_gate3_* explicit revoke (grants already absent under private schema).
  for r in
    select 'private.' || p.proname || '(' || pg_get_function_identity_arguments(p.oid) || ')' as sig
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'private' and p.proname like '_internal_gate3_%'
  loop
    execute format('revoke all on function %s from public, anon, authenticated', r.sig);
  end loop;
end $$;

-- ============================================================================
-- Self-checks (assertions; raise at apply time if invariants drift):
-- ============================================================================
do $$
declare v_count int;
begin
  -- Every server_gate3_* RPC must take _actor_user_id as the first parameter.
  select count(*) into v_count
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'public' and p.proname like 'server_gate3_%'
    and (
      coalesce(p.proargnames[1], '') <> '_actor_user_id'
      or format_type(p.proargtypes[0], null) <> 'uuid'
    );
  if v_count > 0 then
    raise exception 'gate3.rpc_signature_invariant: % server_gate3_* function(s) missing _actor_user_id uuid first param', v_count;
  end if;

  -- No server_gate3_* body may reference auth.uid() or public.current_user_*.
  select count(*) into v_count
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
  where n.nspname in ('public','private')
    and (p.proname like 'server_gate3_%' or p.proname like '_internal_gate3_%')
    and (pg_get_functiondef(p.oid) ~* 'auth\.uid\s*\('
         or pg_get_functiondef(p.oid) ~* 'public\.current_user_');
  if v_count > 0 then
    raise exception 'gate3.rpc_authz_invariant: % RPC(s) reference auth.uid() or public.current_user_*', v_count;
  end if;
end $$;
