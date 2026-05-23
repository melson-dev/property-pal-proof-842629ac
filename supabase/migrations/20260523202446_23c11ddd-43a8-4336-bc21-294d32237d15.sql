CREATE OR REPLACE FUNCTION private._internal_gate4a_request_update(_actor_user_id uuid, _request_id uuid, _op_type op_type DEFAULT NULL::op_type, _currency_code currency_code DEFAULT NULL::currency_code, _budget_min numeric DEFAULT NULL::numeric, _budget_max numeric DEFAULT NULL::numeric, _min_gross_sqm integer DEFAULT NULL::integer, _max_gross_sqm integer DEFAULT NULL::integer, _clear_fields text[] DEFAULT '{}'::text[])
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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

  -- Apply explicit clears. Use array_append to avoid text[] || unknown
  -- being mis-resolved as text[] || text[] (PG tries to parse the literal
  -- as an array literal => 22P02 malformed array literal).
  if 'budget_min'    = any(_clear_fields) and _row.budget_min    is not null then _row.budget_min    := null; _changed := array_append(_changed, 'budget_min');    end if;
  if 'budget_max'    = any(_clear_fields) and _row.budget_max    is not null then _row.budget_max    := null; _changed := array_append(_changed, 'budget_max');    end if;
  if 'min_gross_sqm' = any(_clear_fields) and _row.min_gross_sqm is not null then _row.min_gross_sqm := null; _changed := array_append(_changed, 'min_gross_sqm'); end if;
  if 'max_gross_sqm' = any(_clear_fields) and _row.max_gross_sqm is not null then _row.max_gross_sqm := null; _changed := array_append(_changed, 'max_gross_sqm'); end if;

  -- Apply non-null updates only when value differs.
  if _op_type       is not null and _op_type       is distinct from _row.op_type       then _row.op_type       := _op_type;       _changed := array_append(_changed, 'op_type');       end if;
  if _currency_code is not null and _currency_code is distinct from _row.currency_code then _row.currency_code := _currency_code; _changed := array_append(_changed, 'currency_code'); end if;
  if _budget_min    is not null and _budget_min    is distinct from _row.budget_min    then _row.budget_min    := _budget_min;    _changed := array_append(_changed, 'budget_min');    end if;
  if _budget_max    is not null and _budget_max    is distinct from _row.budget_max    then _row.budget_max    := _budget_max;    _changed := array_append(_changed, 'budget_max');    end if;
  if _min_gross_sqm is not null and _min_gross_sqm is distinct from _row.min_gross_sqm then _row.min_gross_sqm := _min_gross_sqm; _changed := array_append(_changed, 'min_gross_sqm'); end if;
  if _max_gross_sqm is not null and _max_gross_sqm is distinct from _row.max_gross_sqm then _row.max_gross_sqm := _max_gross_sqm; _changed := array_append(_changed, 'max_gross_sqm'); end if;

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
$function$;

-- Static verification: fail loudly if the buggy pattern is ever re-introduced.
DO $verify$
declare
  _src text;
begin
  select pg_get_functiondef(p.oid) into _src
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'private' and p.proname = '_internal_gate4a_request_update';
  if _src ~ '_changed\s*:=\s*_changed\s*\|\|\s*''' then
    raise exception 'Gate 4A RPC update still contains buggy "_changed := _changed || ''<field>''" pattern';
  end if;
end;
$verify$;