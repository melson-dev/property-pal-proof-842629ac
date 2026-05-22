-- REVIEW-ONLY. Do NOT copy into supabase/migrations/.
-- Gate 4A — public.server_gate4a_* wrappers. Every wrapper:
--   * is SECURITY DEFINER
--   * accepts _actor_user_id uuid as first arg
--   * returns jsonb
--   * delegates immediately to private._internal_gate4a_*
--   * does NOT reference auth.uid() or public.current_user_*
-- Wrapper-level array caps short-circuit oversized payloads before the
-- core RPC also enforces them (defense in depth per Codex).

-- create
create or replace function public.server_gate4a_request_create(
  _actor_user_id   uuid,
  _customer_id     uuid,
  _op_type         public.op_type,
  _currency_code   public.iso_currency_code,
  _visibility      public.visibility default 'private',
  _budget_min      numeric default null,
  _budget_max      numeric default null,
  _min_gross_sqm   int     default null,
  _max_gross_sqm   int     default null,
  _status_slug     text    default 'open'
) returns jsonb language sql security definer set search_path = public, private as $$
  select private._internal_gate4a_request_create(
    _actor_user_id, _customer_id, _op_type, _currency_code, _visibility,
    _budget_min, _budget_max, _min_gross_sqm, _max_gross_sqm, _status_slug);
$$;

-- update
create or replace function public.server_gate4a_request_update(
  _actor_user_id uuid,
  _request_id    uuid,
  _op_type        public.op_type           default null,
  _currency_code  public.iso_currency_code default null,
  _budget_min     numeric default null,
  _budget_max     numeric default null,
  _min_gross_sqm  int     default null,
  _max_gross_sqm  int     default null,
  _clear_fields   text[]  default '{}'
) returns jsonb language sql security definer set search_path = public, private as $$
  select private._internal_gate4a_request_update(
    _actor_user_id, _request_id, _op_type, _currency_code,
    _budget_min, _budget_max, _min_gross_sqm, _max_gross_sqm, _clear_fields);
$$;

-- set_status
create or replace function public.server_gate4a_request_set_status(
  _actor_user_id uuid, _request_id uuid, _status_slug text
) returns jsonb language sql security definer set search_path = public, private as $$
  select private._internal_gate4a_request_set_status(_actor_user_id, _request_id, _status_slug);
$$;

-- set_visibility
create or replace function public.server_gate4a_request_set_visibility(
  _actor_user_id uuid, _request_id uuid, _visibility public.visibility
) returns jsonb language sql security definer set search_path = public, private as $$
  select private._internal_gate4a_request_set_visibility(_actor_user_id, _request_id, _visibility);
$$;

-- trash
create or replace function public.server_gate4a_request_trash(
  _actor_user_id uuid, _request_id uuid, _reason public.trash_reason
) returns jsonb language sql security definer set search_path = public, private as $$
  select private._internal_gate4a_request_trash(_actor_user_id, _request_id, _reason);
$$;

-- restore
create or replace function public.server_gate4a_request_restore(
  _actor_user_id uuid, _request_id uuid
) returns jsonb language sql security definer set search_path = public, private as $$
  select private._internal_gate4a_request_restore(_actor_user_id, _request_id);
$$;

-- set_areas — wrapper enforces caps first (defense in depth).
create or replace function public.server_gate4a_request_set_areas(
  _actor_user_id uuid, _request_id uuid,
  _preferred jsonb default '[]'::jsonb,
  _excluded  jsonb default '[]'::jsonb
) returns jsonb language plpgsql security definer set search_path = public, private as $$
begin
  if jsonb_array_length(coalesce(_preferred,'[]'::jsonb)) > private._gate4a_cap_areas()
     or jsonb_array_length(coalesce(_excluded,'[]'::jsonb)) > private._gate4a_cap_areas()
  then perform private._gate4a_raise('areas_cap_exceeded'); end if;
  return private._internal_gate4a_request_set_areas(_actor_user_id, _request_id, _preferred, _excluded);
end $$;

-- set_features
create or replace function public.server_gate4a_request_set_features(
  _actor_user_id uuid, _request_id uuid,
  _required jsonb default '[]'::jsonb,
  _excluded jsonb default '[]'::jsonb
) returns jsonb language plpgsql security definer set search_path = public, private as $$
begin
  if jsonb_array_length(coalesce(_required,'[]'::jsonb)) > private._gate4a_cap_features()
     or jsonb_array_length(coalesce(_excluded,'[]'::jsonb)) > private._gate4a_cap_features()
  then perform private._gate4a_raise('features_cap_exceeded'); end if;
  return private._internal_gate4a_request_set_features(_actor_user_id, _request_id, _required, _excluded);
end $$;

-- vocab setters (five). Each enforces the wrapper-level cap before delegating.
create or replace function public.server_gate4a_request_set_vocab_purposes(
  _actor_user_id uuid, _request_id uuid, _term_ids jsonb default '[]'::jsonb
) returns jsonb language plpgsql security definer set search_path = public, private as $$
begin
  if jsonb_array_length(coalesce(_term_ids,'[]'::jsonb)) > private._gate4a_cap_vocab()
  then perform private._gate4a_raise('vocab_cap_exceeded'); end if;
  return private._internal_gate4a_request_set_vocab_purposes(_actor_user_id, _request_id, _term_ids);
end $$;

create or replace function public.server_gate4a_request_set_vocab_property_types(
  _actor_user_id uuid, _request_id uuid, _term_ids jsonb default '[]'::jsonb
) returns jsonb language plpgsql security definer set search_path = public, private as $$
begin
  if jsonb_array_length(coalesce(_term_ids,'[]'::jsonb)) > private._gate4a_cap_vocab()
  then perform private._gate4a_raise('vocab_cap_exceeded'); end if;
  return private._internal_gate4a_request_set_vocab_property_types(_actor_user_id, _request_id, _term_ids);
end $$;

create or replace function public.server_gate4a_request_set_vocab_room_counts(
  _actor_user_id uuid, _request_id uuid, _term_ids jsonb default '[]'::jsonb
) returns jsonb language plpgsql security definer set search_path = public, private as $$
begin
  if jsonb_array_length(coalesce(_term_ids,'[]'::jsonb)) > private._gate4a_cap_vocab()
  then perform private._gate4a_raise('vocab_cap_exceeded'); end if;
  return private._internal_gate4a_request_set_vocab_room_counts(_actor_user_id, _request_id, _term_ids);
end $$;

create or replace function public.server_gate4a_request_set_vocab_floor_prefs(
  _actor_user_id uuid, _request_id uuid, _term_ids jsonb default '[]'::jsonb
) returns jsonb language plpgsql security definer set search_path = public, private as $$
begin
  if jsonb_array_length(coalesce(_term_ids,'[]'::jsonb)) > private._gate4a_cap_vocab()
  then perform private._gate4a_raise('vocab_cap_exceeded'); end if;
  return private._internal_gate4a_request_set_vocab_floor_prefs(_actor_user_id, _request_id, _term_ids);
end $$;

create or replace function public.server_gate4a_request_set_vocab_building_age_prefs(
  _actor_user_id uuid, _request_id uuid, _term_ids jsonb default '[]'::jsonb
) returns jsonb language plpgsql security definer set search_path = public, private as $$
begin
  if jsonb_array_length(coalesce(_term_ids,'[]'::jsonb)) > private._gate4a_cap_vocab()
  then perform private._gate4a_raise('vocab_cap_exceeded'); end if;
  return private._internal_gate4a_request_set_vocab_building_age_prefs(_actor_user_id, _request_id, _term_ids);
end $$;

-- default_list (READ).
-- Returns a jsonb { ok, rows: jsonb[] } — server fn maps to typed rows.
-- Re-asserts workspace membership; selects only actor-visible rows
-- (owner-private OR workspace-visibility); excludes requests whose
-- linked customer is soft-trashed. No count over hidden rows. No
-- subquery exposes private foreign IDs through workspace-readable
-- customer joins. NOTE on signature: _actor_user_id stays first
-- (matches mutation convention). default_list is a read RPC, so it is
-- exempt from the "first arg is actor" invariant for mutations.
create or replace function public.server_gate4a_request_default_list(
  _actor_user_id uuid,
  _workspace_id  uuid,
  _limit         int default 50,
  _offset        int default 0
) returns jsonb
  language plpgsql security definer set search_path = public, private
as $$
declare _rows jsonb;
begin
  if _actor_user_id is null then perform private._gate4a_raise('not_workspace_member'); end if;
  if _workspace_id  is null then perform private._gate4a_raise('workspace_required'); end if;
  perform private._gate4a_assert_workspace_member(_actor_user_id, _workspace_id);

  _limit  := least(greatest(coalesce(_limit, 50), 1), 200);
  _offset := greatest(coalesce(_offset, 0), 0);

  select coalesce(jsonb_agg(r), '[]'::jsonb) into _rows from (
    select jsonb_build_object(
        'id',             cr.id,
        'workspace_id',   cr.workspace_id,
        'customer_id',    cr.customer_id,
        'owner_user_id',  cr.owner_user_id,
        'op_type',        cr.op_type,
        'currency_code',  cr.currency_code,
        'budget_min',     cr.budget_min,
        'budget_max',     cr.budget_max,
        'min_gross_sqm',  cr.min_gross_sqm,
        'max_gross_sqm',  cr.max_gross_sqm,
        'visibility',     cr.visibility,
        'status_term_id', cr.status_term_id,
        'created_at',     cr.created_at,
        'updated_at',     cr.updated_at
      ) as r
      from public.customer_requests cr
      join public.customers c on c.id = cr.customer_id
     where cr.workspace_id = _workspace_id
       and cr.deleted_at is null
       and c.deleted_at  is null
       and (
         (cr.visibility = 'private'   and cr.owner_user_id = _actor_user_id)
         or
         (cr.visibility = 'workspace')
       )
     order by cr.updated_at desc, cr.id desc
     limit _limit offset _offset
  ) s;

  return jsonb_build_object('ok', true, 'rows', _rows);
end $$;
