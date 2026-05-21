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
--   * REVOKE ALL FROM public, anon, authenticated. GRANT EXECUTE TO service_role only.
--   * SELECT ... FOR UPDATE the target row, derive workspace_id from the loaded row,
--     authorize against the derived workspace, validate, mutate, all in one tx.
--   * Map SQLSTATE 23505 on customers (workspace_id, contact_id) WHERE deleted_at IS NULL
--     to typed gate3.active_customer_already_exists.
--   * Return type: PUBLIC wrappers return `jsonb` (PostgREST-safe; avoids exposing
--     a `private.*` composite over the wire). The composite DTO type is removed.
--     PRIVATE cores also return `jsonb` for simplicity — no internal callers depend
--     on the composite shape.
--
-- Global lock order across Gate 3 (must be observed by every RPC and trigger):
--      contact row FIRST  →  customer row(s) SECOND, ordered by id ASC if multiple.
--
--   * contact.trash:    locks contact → customers (id asc) via the
--                       contacts_block_trash_with_active_customer_bu trigger.
--   * customer.create:  RPC locks contact → INSERT customer. The
--                       customers_validate_contact_workspace_bi trigger re-acquires
--                       the contact lock (no-op).
--   * customer.restore: RPC locks contact FIRST → then locks customer →
--                       re-checks state under both locks. The
--                       customers_validate_contact_workspace_bu_restore trigger
--                       re-acquires the contact lock (no-op).
--   * customer.update / change_status / assign / trash: RPC locks ONLY the
--                       customer row. The contact-workspace trigger does NOT
--                       fire on these paths (split bindings; see 0025).
--
-- Layering: each mutation has a private core `_internal_gate3_<entity>_<action>` and a
-- public thin wrapper `server_gate3_<entity>_<action>`. The wrapper exists only so
-- PostgREST has a callable surface for supabaseAdmin.rpc(...).

-- ============================================================================
-- 1) contact.create
-- ============================================================================
create or replace function private._internal_gate3_contact_create(
  _actor_user_id uuid,
  _workspace_id  uuid,
  _payload       jsonb
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row public.contacts;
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

  return jsonb_build_object(
    'row_id', v_row.id,
    'workspace_id', v_row.workspace_id,
    'event_type', 'contact.created',
    'metadata', jsonb_build_object('kind', v_row.kind)
  );
end;
$$;

create or replace function public.server_gate3_contact_create(
  _actor_user_id uuid,
  _workspace_id  uuid,
  _payload       jsonb
) returns jsonb
language sql security definer set search_path = ''
as $$ select private._internal_gate3_contact_create(_actor_user_id, _workspace_id, _payload); $$;

-- ============================================================================
-- 2) contact.update
-- ============================================================================
create or replace function private._internal_gate3_contact_update(
  _actor_user_id uuid,
  _contact_id    uuid,
  _payload       jsonb
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_loaded public.contacts;
begin
  if _actor_user_id is null then raise exception 'gate3.actor_field_required' using errcode='P0001'; end if;

  select * into v_loaded from public.contacts where id = _contact_id for update;
  if not found then raise exception 'gate3.row_not_found' using errcode='P0001'; end if;
  if v_loaded.deleted_at is not null then raise exception 'gate3.row_is_trashed' using errcode='P0001'; end if;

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

  return jsonb_build_object(
    'row_id', _contact_id,
    'workspace_id', v_loaded.workspace_id,
    'event_type', 'contact.updated',
    'metadata', '{}'::jsonb
  );
end;
$$;

create or replace function public.server_gate3_contact_update(
  _actor_user_id uuid, _contact_id uuid, _payload jsonb
) returns jsonb
language sql security definer set search_path = ''
as $$ select private._internal_gate3_contact_update(_actor_user_id, _contact_id, _payload); $$;

-- ============================================================================
-- 3) contact.trash
-- ============================================================================
create or replace function private._internal_gate3_contact_trash(
  _actor_user_id uuid, _contact_id uuid, _reason public.trash_reason
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_loaded public.contacts;
begin
  if _actor_user_id is null then raise exception 'gate3.actor_field_required' using errcode='P0001'; end if;
  if _reason is null then raise exception 'gate3.reason_required' using errcode='P0001'; end if;
  -- Lock order: contact first; the block-trash trigger then locks referenced
  -- customers in id ASC order.
  select * into v_loaded from public.contacts where id = _contact_id for update;
  if not found then raise exception 'gate3.row_not_found' using errcode='P0001'; end if;
  if v_loaded.deleted_at is not null then raise exception 'gate3.row_already_trashed' using errcode='P0001'; end if;

  if not private._internal_has_min_workspace_role(v_loaded.workspace_id, _actor_user_id, 'admin'::public.workspace_role) then
    raise exception 'gate3.forbidden' using errcode='P0001';
  end if;

  update public.contacts set
    deleted_at  = now(),
    deleted_by  = _actor_user_id,
    purge_after = now() + interval '30 days',
    updated_by  = _actor_user_id
  where id = _contact_id;

  return jsonb_build_object(
    'row_id', _contact_id,
    'workspace_id', v_loaded.workspace_id,
    'event_type', 'contact.trashed',
    'metadata', jsonb_build_object('reason', _reason)
  );
end;
$$;

create or replace function public.server_gate3_contact_trash(
  _actor_user_id uuid, _contact_id uuid, _reason public.trash_reason
) returns jsonb
language sql security definer set search_path = ''
as $$ select private._internal_gate3_contact_trash(_actor_user_id, _contact_id, _reason); $$;

-- ============================================================================
-- 4) contact.restore
-- ============================================================================
create or replace function private._internal_gate3_contact_restore(
  _actor_user_id uuid, _contact_id uuid
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_loaded public.contacts;
begin
  if _actor_user_id is null then raise exception 'gate3.actor_field_required' using errcode='P0001'; end if;
  select * into v_loaded from public.contacts where id = _contact_id for update;
  if not found then raise exception 'gate3.row_not_found' using errcode='P0001'; end if;
  if v_loaded.deleted_at is null then raise exception 'gate3.row_not_trashed' using errcode='P0001'; end if;

  if not private._internal_has_min_workspace_role(v_loaded.workspace_id, _actor_user_id, 'admin'::public.workspace_role) then
    raise exception 'gate3.forbidden' using errcode='P0001';
  end if;

  update public.contacts set
    deleted_at = null, deleted_by = null, purge_after = null,
    updated_by = _actor_user_id
  where id = _contact_id;

  return jsonb_build_object(
    'row_id', _contact_id,
    'workspace_id', v_loaded.workspace_id,
    'event_type', 'contact.restored',
    'metadata', '{}'::jsonb
  );
end;
$$;

create or replace function public.server_gate3_contact_restore(
  _actor_user_id uuid, _contact_id uuid
) returns jsonb
language sql security definer set search_path = ''
as $$ select private._internal_gate3_contact_restore(_actor_user_id, _contact_id); $$;

-- ============================================================================
-- 5) customer.create  (lock order: contact → INSERT customer)
-- ============================================================================
create or replace function private._internal_gate3_customer_create(
  _actor_user_id uuid, _contact_id uuid, _payload jsonb
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_contact public.contacts;
  v_new_id  uuid;
begin
  if _actor_user_id is null then raise exception 'gate3.actor_field_required' using errcode='P0001'; end if;

  -- Lock contact FIRST. Serializes against contact.trash and aligns with the
  -- global lock order (contact → customer).
  select * into v_contact from public.contacts where id = _contact_id for update;
  if not found then raise exception 'gate3.contact_not_found' using errcode='P0001'; end if;
  if v_contact.deleted_at is not null then raise exception 'gate3.contact_is_trashed' using errcode='P0001'; end if;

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

  return jsonb_build_object(
    'row_id', v_new_id,
    'workspace_id', v_contact.workspace_id,
    'event_type', 'customer.created',
    'metadata', '{}'::jsonb
  );
end;
$$;

create or replace function public.server_gate3_customer_create(
  _actor_user_id uuid, _contact_id uuid, _payload jsonb
) returns jsonb
language sql security definer set search_path = ''
as $$ select private._internal_gate3_customer_create(_actor_user_id, _contact_id, _payload); $$;

-- ============================================================================
-- 6) customer.update  (lock order: customer only; no contact lock)
-- ============================================================================
create or replace function private._internal_gate3_customer_update(
  _actor_user_id uuid, _customer_id uuid, _payload jsonb
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_loaded public.customers;
begin
  if _actor_user_id is null then raise exception 'gate3.actor_field_required' using errcode='P0001'; end if;
  -- Lock customer only. The customers_validate_contact_workspace trigger is
  -- bound BI / BU-restore only and will NOT fire on this path; contact_id and
  -- workspace_id are immutable so no contact validation is needed.
  select * into v_loaded from public.customers where id = _customer_id for update;
  if not found then raise exception 'gate3.row_not_found' using errcode='P0001'; end if;
  if v_loaded.deleted_at is not null then raise exception 'gate3.row_is_trashed' using errcode='P0001'; end if;

  if (_payload ? 'workspace_id')
     and (_payload->>'workspace_id')::uuid is distinct from v_loaded.workspace_id then
    raise exception 'gate3.workspace_id_mismatch' using errcode='P0001';
  end if;

  if not private._internal_has_min_workspace_role(v_loaded.workspace_id, _actor_user_id, 'agent'::public.workspace_role) then
    raise exception 'gate3.forbidden' using errcode='P0001';
  end if;

  update public.customers set
    source                = case when _payload ? 'source'                then (_payload->>'source')::public.customer_source else source end,
    channel               = case when _payload ? 'channel'               then nullif(_payload->>'channel','')               else channel end,
    account_owner_user_id = case when _payload ? 'account_owner_user_id' then nullif(_payload->>'account_owner_user_id','')::uuid else account_owner_user_id end,
    updated_by = _actor_user_id
  where id = _customer_id;

  return jsonb_build_object(
    'row_id', _customer_id,
    'workspace_id', v_loaded.workspace_id,
    'event_type', 'customer.updated',
    'metadata', '{}'::jsonb
  );
end;
$$;

create or replace function public.server_gate3_customer_update(
  _actor_user_id uuid, _customer_id uuid, _payload jsonb
) returns jsonb
language sql security definer set search_path = ''
as $$ select private._internal_gate3_customer_update(_actor_user_id, _customer_id, _payload); $$;

-- ============================================================================
-- 7) customer.changeStatus  (lock order: customer only)
-- ============================================================================
create or replace function private._internal_gate3_customer_change_status(
  _actor_user_id uuid, _customer_id uuid, _to_status public.customer_status
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_loaded public.customers;
  v_from   public.customer_status;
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

  return jsonb_build_object(
    'row_id', _customer_id,
    'workspace_id', v_loaded.workspace_id,
    'event_type', 'customer.status_changed',
    'metadata', jsonb_build_object('from', v_from, 'to', _to_status)
  );
end;
$$;

create or replace function public.server_gate3_customer_change_status(
  _actor_user_id uuid, _customer_id uuid, _to_status public.customer_status
) returns jsonb
language sql security definer set search_path = ''
as $$ select private._internal_gate3_customer_change_status(_actor_user_id, _customer_id, _to_status); $$;

-- ============================================================================
-- 8) customer.assign  (lock order: customer only)
-- ============================================================================
create or replace function private._internal_gate3_customer_assign(
  _actor_user_id uuid, _customer_id uuid, _assigned_to uuid  -- NULL clears assignment
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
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

  return jsonb_build_object(
    'row_id', _customer_id,
    'workspace_id', v_loaded.workspace_id,
    'event_type', 'customer.assigned',
    'metadata', jsonb_build_object('assigned_to_present', _assigned_to is not null)
  );
end;
$$;

create or replace function public.server_gate3_customer_assign(
  _actor_user_id uuid, _customer_id uuid, _assigned_to uuid
) returns jsonb
language sql security definer set search_path = ''
as $$ select private._internal_gate3_customer_assign(_actor_user_id, _customer_id, _assigned_to); $$;

-- ============================================================================
-- 9) customer.trash  (lock order: customer only; no contact lock)
-- ============================================================================
create or replace function private._internal_gate3_customer_trash(
  _actor_user_id uuid, _customer_id uuid, _reason public.trash_reason
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_loaded public.customers;
begin
  if _actor_user_id is null then raise exception 'gate3.actor_field_required' using errcode='P0001'; end if;
  if _reason is null then raise exception 'gate3.reason_required' using errcode='P0001'; end if;
  -- Lock customer only. The customers_validate_contact_workspace trigger is
  -- NOT bound to non-restore UPDATEs, so this path takes no contact lock and
  -- cannot deadlock with concurrent contact.trash (which locks contact then
  -- customers in id ASC order).
  select * into v_loaded from public.customers where id = _customer_id for update;
  if not found then raise exception 'gate3.row_not_found' using errcode='P0001'; end if;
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

  return jsonb_build_object(
    'row_id', _customer_id,
    'workspace_id', v_loaded.workspace_id,
    'event_type', 'customer.trashed',
    'metadata', jsonb_build_object('reason', _reason)
  );
end;
$$;

create or replace function public.server_gate3_customer_trash(
  _actor_user_id uuid, _customer_id uuid, _reason public.trash_reason
) returns jsonb
language sql security definer set search_path = ''
as $$ select private._internal_gate3_customer_trash(_actor_user_id, _customer_id, _reason); $$;

-- ============================================================================
-- 10) customer.restore  (lock order: contact FIRST → customer SECOND; recheck)
-- ============================================================================
create or replace function private._internal_gate3_customer_restore(
  _actor_user_id uuid, _customer_id uuid
) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_peek    public.customers;
  v_loaded  public.customers;
  v_contact public.contacts;
begin
  if _actor_user_id is null then raise exception 'gate3.actor_field_required' using errcode='P0001'; end if;

  -- Peek WITHOUT a lock to discover contact_id. We do not authorize on this
  -- snapshot; everything is re-checked after the FOR UPDATE locks below.
  select * into v_peek from public.customers where id = _customer_id;
  if not found then raise exception 'gate3.row_not_found' using errcode='P0001'; end if;

  -- Lock contact FIRST (global lock order: contact → customer).
  select * into v_contact from public.contacts
    where id = v_peek.contact_id
    for update;
  if not found then raise exception 'gate3.contact_not_found' using errcode='P0001'; end if;
  if v_contact.deleted_at is not null then raise exception 'gate3.contact_is_trashed' using errcode='P0001'; end if;

  -- Lock customer SECOND, then recheck all state under both locks.
  select * into v_loaded from public.customers where id = _customer_id for update;
  if not found then raise exception 'gate3.row_not_found' using errcode='P0001'; end if;
  if v_loaded.contact_id is distinct from v_peek.contact_id then
    -- contact_id is immutable, so this is a tamper / corruption signal.
    raise exception 'gate3.row_not_found' using errcode='P0001';
  end if;
  if v_loaded.workspace_id is distinct from v_contact.workspace_id then
    raise exception 'gate3.contact_workspace_mismatch' using errcode='P0001';
  end if;
  if v_loaded.deleted_at is null then raise exception 'gate3.row_not_trashed' using errcode='P0001'; end if;

  if not private._internal_has_min_workspace_role(v_loaded.workspace_id, _actor_user_id, 'admin'::public.workspace_role) then
    raise exception 'gate3.forbidden' using errcode='P0001';
  end if;

  begin
    update public.customers set
      deleted_at = null, deleted_by = null, purge_after = null,
      updated_by = _actor_user_id
    where id = _customer_id;
  exception when unique_violation then
    -- Backstop only — primary uniqueness guard is the trigger
    -- customers_validate_restore_uniqueness_bu which raises typed
    -- gate3.active_customer_already_exists BEFORE the partial UNIQUE index
    -- can fire SQLSTATE 23505.
    raise exception 'gate3.active_customer_already_exists' using errcode='P0001';
  end;

  return jsonb_build_object(
    'row_id', _customer_id,
    'workspace_id', v_loaded.workspace_id,
    'event_type', 'customer.restored',
    'metadata', '{}'::jsonb
  );
end;
$$;

create or replace function public.server_gate3_customer_restore(
  _actor_user_id uuid, _customer_id uuid
) returns jsonb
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
END;
$$;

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

  -- Every public server_gate3_* wrapper must return jsonb (PostgREST-safe;
  -- avoid exposing a `private.*` composite over the wire).
  select count(*) into v_count
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'public' and p.proname like 'server_gate3_%'
    and format_type(p.prorettype, null) <> 'jsonb';
  if v_count > 0 then
    raise exception 'gate3.rpc_return_type_invariant: % server_gate3_* function(s) do not return jsonb', v_count;
  end if;

  -- No server_gate3_* / _internal_gate3_* body may reference auth.uid() or public.current_user_*.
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
END;
$$;
