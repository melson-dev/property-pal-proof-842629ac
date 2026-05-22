-- REVIEW-ONLY. Do NOT copy into supabase/migrations/.
-- Gate 4A — core create/update RPCs. PRIVATE schema. No client grants.
--
-- Hardening applied:
--   * search_path = '' everywhere
--   * every table/type/function reference is fully schema-qualified
--   * uses public.currency_code (Gate 4-0 enum; NOT iso_currency_code)
--   * PL/pgSQL terminator: `end;` then `$$;`
--   * explicit REVOKE at the bottom (private core fns have no client grants)

-- _internal_gate4a_request_create
-- Loads the linked customer to derive workspace_id; asserts the actor is
-- a member of that workspace; inserts customer_requests. Returns DTO.
-- Status defaults to 'open' (resolved to active term).
-- (no inner BEGIN; consolidated migration owns the single outer txn)

create or replace function private._internal_gate4a_request_create(
  _actor_user_id   uuid,
  _customer_id     uuid,
  _op_type         public.op_type,
  _currency_code   public.currency_code,
  _visibility      public.visibility default 'private',
  _budget_min      numeric default null,
  _budget_max      numeric default null,
  _min_gross_sqm   int     default null,
  _max_gross_sqm   int     default null,
  _status_slug     text    default 'open'
) returns jsonb
  language plpgsql
  security definer
  set search_path = ''
as $$
declare
  _ws_id uuid;
  _customer_deleted timestamptz;
  _new_id uuid;
  _status_term uuid;
begin
  if _actor_user_id is null then perform private._gate4a_raise('not_workspace_member'); end if;
  if _customer_id   is null then perform private._gate4a_raise('customer_required'); end if;

  -- Load linked customer; lock it to keep workspace_id stable.
  select c.workspace_id, c.deleted_at
    into _ws_id, _customer_deleted
    from public.customers c
   where c.id = _customer_id
   for update;

  if _ws_id is null then perform private._gate4a_raise('customer_not_found'); end if;
  if _customer_deleted is not null then perform private._gate4a_raise('customer_trashed'); end if;

  perform private._gate4a_assert_workspace_member(_actor_user_id, _ws_id);

  if _budget_min is not null and _budget_max is not null and _budget_min > _budget_max then
    perform private._gate4a_raise('budget_range_invalid');
  end if;
  if _min_gross_sqm is not null and _max_gross_sqm is not null and _min_gross_sqm > _max_gross_sqm then
    perform private._gate4a_raise('sqm_range_invalid');
  end if;

  _status_term := private._gate4a_resolve_status_term(coalesce(_status_slug, 'open'));

  insert into public.customer_requests(
    workspace_id, customer_id, owner_user_id,
    op_type, currency_code, visibility,
    budget_min, budget_max, min_gross_sqm, max_gross_sqm,
    status_term_id, created_by, updated_by
  ) values (
    _ws_id, _customer_id, _actor_user_id,
    _op_type, _currency_code, coalesce(_visibility, 'private'::public.visibility),
    _budget_min, _budget_max, _min_gross_sqm, _max_gross_sqm,
    _status_term, _actor_user_id, _actor_user_id
  ) returning id into _new_id;

  return jsonb_build_object(
    'ok', true,
    'request_id',  _new_id,
    'workspace_id', _ws_id,
    'customer_id', _customer_id,
    'event_type',  'customer_request.created',
    'subject_type','customer_request',
    'subject_id',  _new_id,
    'metadata',    jsonb_build_object()  -- PII-safe: empty by design
  );
end;
$$;

-- _internal_gate4a_request_update
-- Narrow typed args. Pass NULL to leave a field unchanged; use
-- _clear_fields to explicitly set a nullable column to NULL.
-- Returns DTO with changed_fields (names only).
create or replace function private._internal_gate4a_request_update(
  _actor_user_id  uuid,
  _request_id     uuid,
  _op_type        public.op_type        default null,
  _currency_code  public.currency_code  default null,
  _budget_min     numeric default null,
  _budget_max     numeric default null,
  _min_gross_sqm  int     default null,
  _max_gross_sqm  int     default null,
  _clear_fields   text[]  default '{}'
) returns jsonb
  language plpgsql
  security definer
  set search_path = ''
as $$
declare
  _row public.customer_requests;
  _changed text[] := '{}';
  _allowed_clear text[] := array['budget_min','budget_max','min_gross_sqm','max_gross_sqm'];
  f text;
begin
  if _actor_user_id is null then perform private._gate4a_raise('not_workspace_member'); end if;
  if _request_id   is null then perform private._gate4a_raise('request_required'); end if;

  select * into _row from public.customer_requests where id = _request_id for update;
  if not found                                    then perform private._gate4a_raise('request_not_found');   end if;
  if _row.deleted_at is not null                  then perform private._gate4a_raise('request_in_trash');    end if;
  perform private._gate4a_assert_workspace_member(_actor_user_id, _row.workspace_id);
  if _row.owner_user_id <> _actor_user_id         then perform private._gate4a_raise('not_owner');           end if;

  -- Validate _clear_fields contents against the allow-list.
  foreach f in array coalesce(_clear_fields, '{}') loop
    if not (f = any(_allowed_clear)) then perform private._gate4a_raise('update_field_invalid'); end if;
  end loop;

  -- Apply explicit clears.
  if 'budget_min'    = any(_clear_fields) and _row.budget_min    is not null then _row.budget_min    := null; _changed := _changed || 'budget_min';    end if;
  if 'budget_max'    = any(_clear_fields) and _row.budget_max    is not null then _row.budget_max    := null; _changed := _changed || 'budget_max';    end if;
  if 'min_gross_sqm' = any(_clear_fields) and _row.min_gross_sqm is not null then _row.min_gross_sqm := null; _changed := _changed || 'min_gross_sqm'; end if;
  if 'max_gross_sqm' = any(_clear_fields) and _row.max_gross_sqm is not null then _row.max_gross_sqm := null; _changed := _changed || 'max_gross_sqm'; end if;

  -- Apply non-null updates only when value differs.
  if _op_type       is not null and _op_type       is distinct from _row.op_type       then _row.op_type       := _op_type;       _changed := _changed || 'op_type';       end if;
  if _currency_code is not null and _currency_code is distinct from _row.currency_code then _row.currency_code := _currency_code; _changed := _changed || 'currency_code'; end if;
  if _budget_min    is not null and _budget_min    is distinct from _row.budget_min    then _row.budget_min    := _budget_min;    _changed := _changed || 'budget_min';    end if;
  if _budget_max    is not null and _budget_max    is distinct from _row.budget_max    then _row.budget_max    := _budget_max;    _changed := _changed || 'budget_max';    end if;
  if _min_gross_sqm is not null and _min_gross_sqm is distinct from _row.min_gross_sqm then _row.min_gross_sqm := _min_gross_sqm; _changed := _changed || 'min_gross_sqm'; end if;
  if _max_gross_sqm is not null and _max_gross_sqm is distinct from _row.max_gross_sqm then _row.max_gross_sqm := _max_gross_sqm; _changed := _changed || 'max_gross_sqm'; end if;

  if _row.budget_min is not null and _row.budget_max is not null and _row.budget_min > _row.budget_max then
    perform private._gate4a_raise('budget_range_invalid');
  end if;
  if _row.min_gross_sqm is not null and _row.max_gross_sqm is not null and _row.min_gross_sqm > _row.max_gross_sqm then
    perform private._gate4a_raise('sqm_range_invalid');
  end if;

  if array_length(_changed, 1) is null then
    return jsonb_build_object(
      'ok', true,
      'request_id',   _row.id,
      'workspace_id', _row.workspace_id,
      'customer_id',  _row.customer_id,
      'event_type',   'customer_request.updated',
      'subject_type', 'customer_request',
      'subject_id',   _row.id,
      'metadata',     jsonb_build_object('no_op', true)
    );
  end if;

  update public.customer_requests
     set op_type       = _row.op_type,
         currency_code = _row.currency_code,
         budget_min    = _row.budget_min,
         budget_max    = _row.budget_max,
         min_gross_sqm = _row.min_gross_sqm,
         max_gross_sqm = _row.max_gross_sqm,
         updated_by    = _actor_user_id,
         updated_at    = now()
   where id = _row.id;

  return jsonb_build_object(
    'ok', true,
    'request_id',   _row.id,
    'workspace_id', _row.workspace_id,
    'customer_id',  _row.customer_id,
    'event_type',   'customer_request.updated',
    'subject_type', 'customer_request',
    'subject_id',   _row.id,
    'metadata',     jsonb_build_object('changed_fields', to_jsonb(_changed))
  );
end;
$$;

-- Private core RPCs: no client grants.
revoke all on function private._internal_gate4a_request_create(uuid, uuid, public.op_type, public.currency_code, public.visibility, numeric, numeric, int, int, text)
  from public, anon, authenticated;
revoke all on function private._internal_gate4a_request_update(uuid, uuid, public.op_type, public.currency_code, numeric, numeric, int, int, text[])
  from public, anon, authenticated;

-- (no inner COMMIT; consolidated migration owns the single outer txn)
