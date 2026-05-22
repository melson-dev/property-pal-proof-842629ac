-- REVIEW-ONLY. Do NOT copy into supabase/migrations/.
-- Gate 4A — set-pref core RPCs. Every RPC:
--   1) loads parent customer_requests row FOR UPDATE
--   2) asserts workspace membership + owner
--   3) validates inputs (caps + ranges + overlap)
--   4) deletes the full set + inserts the new set inside the same tx
-- Triggers remain as a backstop for overlap; RPC rejects first.
--
-- Hardening:
--   * search_path = '' everywhere; full schema-qualification.
--   * NO temp tables. Inputs are parsed in-line via jsonb_to_recordset /
--     jsonb_array_elements_text, normalized in CTEs, and held in
--     PL/pgSQL local arrays.
--   * Vocab categories match the Gate 4-0 vocabulary_terms category set:
--       property_type, room_count, purpose,
--       building_age_bucket, floor_preference.
--   * `end;` then `$$;` terminator.
--   * private REVOKE at the bottom.

-- ============================================================================
-- _internal_gate4a_request_set_areas
-- _preferred: jsonb array of {area_id uuid, weight smallint 0..100}
-- _excluded : jsonb array of uuid strings
-- ============================================================================
-- (no inner BEGIN; consolidated migration owns the single outer txn)

create or replace function private._internal_gate4a_request_set_areas(
  _actor_user_id uuid,
  _request_id    uuid,
  _preferred     jsonb default '[]'::jsonb,
  _excluded      jsonb default '[]'::jsonb
) returns jsonb
  language plpgsql
  security definer
  set search_path = ''
as $$
declare
  _row public.customer_requests;
  _pref_ids    uuid[];
  _pref_weights smallint[];
  _excl_ids    uuid[];
  _pref_count int;
  _excl_count int;
  _bad_weight int;
  _overlap    int;
  _missing    int;
begin
  if _actor_user_id is null then perform private._gate4a_raise('not_workspace_member'); end if;
  if _request_id   is null then perform private._gate4a_raise('request_required'); end if;

  select * into _row from public.customer_requests where id = _request_id for update;
  if not found                            then perform private._gate4a_raise('request_not_found'); end if;
  if _row.deleted_at is not null          then perform private._gate4a_raise('request_in_trash');  end if;
  perform private._gate4a_assert_workspace_member(_actor_user_id, _row.workspace_id);
  if _row.owner_user_id <> _actor_user_id then perform private._gate4a_raise('not_owner');         end if;

  -- Normalize preferred (distinct on area_id; last weight wins is fine for v1).
  with raw as (
    select (r->>'area_id')::uuid as area_id,
           coalesce((r->>'weight')::smallint, 0::smallint) as weight
      from jsonb_array_elements(coalesce(_preferred, '[]'::jsonb)) r
  ),
  dedup as (
    select distinct on (area_id) area_id, weight from raw order by area_id
  )
  select coalesce(array_agg(area_id), '{}'::uuid[]),
         coalesce(array_agg(weight),  '{}'::smallint[])
    into _pref_ids, _pref_weights
    from dedup;

  with raw as (
    select (e)::uuid as area_id
      from jsonb_array_elements_text(coalesce(_excluded, '[]'::jsonb)) e
  )
  select coalesce(array_agg(distinct area_id), '{}'::uuid[])
    into _excl_ids
    from raw;

  _pref_count := coalesce(array_length(_pref_ids, 1), 0);
  _excl_count := coalesce(array_length(_excl_ids, 1), 0);

  if _pref_count > private._gate4a_cap_areas() then perform private._gate4a_raise('areas_cap_exceeded'); end if;
  if _excl_count > private._gate4a_cap_areas() then perform private._gate4a_raise('areas_cap_exceeded'); end if;

  select count(*) into _bad_weight
    from unnest(_pref_weights) w where w < 0 or w > 100;
  if _bad_weight > 0 then perform private._gate4a_raise('area_weight_out_of_range'); end if;

  select count(*) into _overlap
    from unnest(_pref_ids) p
    join unnest(_excl_ids) x on x = p;
  if _overlap > 0 then perform private._gate4a_raise('areas_overlap'); end if;

  -- All referenced areas must exist and be active.
  with ids as (
    select unnest(_pref_ids) as area_id
    union
    select unnest(_excl_ids)
  )
  select count(*) into _missing
    from ids
    left join public.areas a
      on a.id = ids.area_id and a.deleted_at is null
   where a.id is null;
  if _missing > 0 then perform private._gate4a_raise('area_deleted'); end if;

  delete from public.customer_request_areas_preferred where request_id = _row.id;
  delete from public.customer_request_areas_excluded  where request_id = _row.id;

  insert into public.customer_request_areas_preferred(request_id, area_id, weight)
    select _row.id, p.area_id, p.weight
      from unnest(_pref_ids, _pref_weights) as p(area_id, weight);

  insert into public.customer_request_areas_excluded(request_id, area_id)
    select _row.id, x from unnest(_excl_ids) x;

  update public.customer_requests
     set updated_by = _actor_user_id, updated_at = now()
   where id = _row.id;

  return jsonb_build_object(
    'ok', true,
    'request_id',   _row.id,
    'workspace_id', _row.workspace_id,
    'customer_id',  _row.customer_id,
    'event_type',   'customer_request.areas_set',
    'subject_type', 'customer_request',
    'subject_id',   _row.id,
    'metadata',     jsonb_build_object(
      'preferred_count', _pref_count,
      'excluded_count',  _excl_count
    )
  );
end;
$$;

-- ============================================================================
-- _internal_gate4a_request_set_features
-- _required: jsonb array of feature_tag_id uuid strings
-- _excluded: jsonb array of feature_tag_id uuid strings
-- ============================================================================
create or replace function private._internal_gate4a_request_set_features(
  _actor_user_id uuid,
  _request_id    uuid,
  _required      jsonb default '[]'::jsonb,
  _excluded      jsonb default '[]'::jsonb
) returns jsonb
  language plpgsql
  security definer
  set search_path = ''
as $$
declare
  _row public.customer_requests;
  _req_ids uuid[];
  _exc_ids uuid[];
  _req_count int; _exc_count int; _overlap int; _missing int;
begin
  if _actor_user_id is null then perform private._gate4a_raise('not_workspace_member'); end if;
  if _request_id   is null then perform private._gate4a_raise('request_required'); end if;

  select * into _row from public.customer_requests where id = _request_id for update;
  if not found                            then perform private._gate4a_raise('request_not_found'); end if;
  if _row.deleted_at is not null          then perform private._gate4a_raise('request_in_trash');  end if;
  perform private._gate4a_assert_workspace_member(_actor_user_id, _row.workspace_id);
  if _row.owner_user_id <> _actor_user_id then perform private._gate4a_raise('not_owner');         end if;

  select coalesce(array_agg(distinct (e)::uuid), '{}'::uuid[])
    into _req_ids
    from jsonb_array_elements_text(coalesce(_required, '[]'::jsonb)) e;

  select coalesce(array_agg(distinct (e)::uuid), '{}'::uuid[])
    into _exc_ids
    from jsonb_array_elements_text(coalesce(_excluded, '[]'::jsonb)) e;

  _req_count := coalesce(array_length(_req_ids, 1), 0);
  _exc_count := coalesce(array_length(_exc_ids, 1), 0);

  if _req_count > private._gate4a_cap_features() then perform private._gate4a_raise('features_cap_exceeded'); end if;
  if _exc_count > private._gate4a_cap_features() then perform private._gate4a_raise('features_cap_exceeded'); end if;

  select count(*) into _overlap
    from unnest(_req_ids) r
    join unnest(_exc_ids) x on x = r;
  if _overlap > 0 then perform private._gate4a_raise('features_overlap'); end if;

  with ids as (
    select unnest(_req_ids) as feature_tag_id
    union
    select unnest(_exc_ids)
  )
  select count(*) into _missing
    from ids
    left join public.feature_tag f
      on f.id = ids.feature_tag_id and f.deprecated_at is null
   where f.id is null;
  if _missing > 0 then perform private._gate4a_raise('feature_deprecated'); end if;

  delete from public.customer_request_features_required where request_id = _row.id;
  delete from public.customer_request_features_excluded where request_id = _row.id;

  insert into public.customer_request_features_required(request_id, feature_tag_id)
    select _row.id, r from unnest(_req_ids) r;
  insert into public.customer_request_features_excluded(request_id, feature_tag_id)
    select _row.id, x from unnest(_exc_ids) x;

  update public.customer_requests set updated_by = _actor_user_id, updated_at = now() where id = _row.id;

  return jsonb_build_object(
    'ok', true,
    'request_id',   _row.id,
    'workspace_id', _row.workspace_id,
    'customer_id',  _row.customer_id,
    'event_type',   'customer_request.features_set',
    'subject_type', 'customer_request',
    'subject_id',   _row.id,
    'metadata',     jsonb_build_object(
      'required_count', _req_count,
      'excluded_count', _exc_count
    )
  );
end;
$$;

-- ============================================================================
-- Vocab setters. One function per join table. Categories are the
-- canonical Gate 4-0 values:
--   purposes              -> category = 'purpose'
--   property_types        -> category = 'property_type'
--   room_counts           -> category = 'room_count'
--   floor_prefs           -> category = 'floor_preference'
--   building_age_prefs    -> category = 'building_age_bucket'
-- Metadata.category mirrors the table-suffix label for consumer DX.
-- ============================================================================

-- ---- purposes (category = 'purpose') ----
create or replace function private._internal_gate4a_request_set_vocab_purposes(
  _actor_user_id uuid,
  _request_id    uuid,
  _term_ids      jsonb default '[]'::jsonb
) returns jsonb
  language plpgsql
  security definer
  set search_path = ''
as $$
declare _row public.customer_requests; _ids uuid[]; _n int; _bad int;
begin
  if _actor_user_id is null then perform private._gate4a_raise('not_workspace_member'); end if;
  if _request_id   is null then perform private._gate4a_raise('request_required'); end if;
  select * into _row from public.customer_requests where id = _request_id for update;
  if not found                            then perform private._gate4a_raise('request_not_found'); end if;
  if _row.deleted_at is not null          then perform private._gate4a_raise('request_in_trash');  end if;
  perform private._gate4a_assert_workspace_member(_actor_user_id, _row.workspace_id);
  if _row.owner_user_id <> _actor_user_id then perform private._gate4a_raise('not_owner');         end if;

  select coalesce(array_agg(distinct (e)::uuid), '{}'::uuid[])
    into _ids
    from jsonb_array_elements_text(coalesce(_term_ids, '[]'::jsonb)) e;
  _n := coalesce(array_length(_ids, 1), 0);
  if _n > private._gate4a_cap_vocab() then perform private._gate4a_raise('vocab_cap_exceeded'); end if;

  select count(*) into _bad
    from unnest(_ids) i
    left join public.vocabulary_terms v
      on v.id = i and v.category = 'purpose' and v.deprecated_at is null
   where v.id is null;
  if _bad > 0 then perform private._gate4a_raise('vocab_wrong_category'); end if;

  delete from public.customer_request_purposes where request_id = _row.id;
  insert into public.customer_request_purposes(request_id, term_id)
    select _row.id, t from unnest(_ids) t;
  update public.customer_requests set updated_by = _actor_user_id, updated_at = now() where id = _row.id;

  return jsonb_build_object(
    'ok', true, 'request_id', _row.id, 'workspace_id', _row.workspace_id,
    'customer_id', _row.customer_id, 'event_type', 'customer_request.vocab_set',
    'subject_type', 'customer_request', 'subject_id', _row.id,
    'metadata', jsonb_build_object('category', 'purposes', 'count', _n)
  );
end;
$$;

-- ---- property_types (category = 'property_type') ----
create or replace function private._internal_gate4a_request_set_vocab_property_types(
  _actor_user_id uuid, _request_id uuid, _term_ids jsonb default '[]'::jsonb
) returns jsonb
  language plpgsql security definer set search_path = ''
as $$
declare _row public.customer_requests; _ids uuid[]; _n int; _bad int;
begin
  if _actor_user_id is null then perform private._gate4a_raise('not_workspace_member'); end if;
  if _request_id   is null then perform private._gate4a_raise('request_required'); end if;
  select * into _row from public.customer_requests where id = _request_id for update;
  if not found                            then perform private._gate4a_raise('request_not_found'); end if;
  if _row.deleted_at is not null          then perform private._gate4a_raise('request_in_trash');  end if;
  perform private._gate4a_assert_workspace_member(_actor_user_id, _row.workspace_id);
  if _row.owner_user_id <> _actor_user_id then perform private._gate4a_raise('not_owner');         end if;

  select coalesce(array_agg(distinct (e)::uuid), '{}'::uuid[])
    into _ids from jsonb_array_elements_text(coalesce(_term_ids, '[]'::jsonb)) e;
  _n := coalesce(array_length(_ids, 1), 0);
  if _n > private._gate4a_cap_vocab() then perform private._gate4a_raise('vocab_cap_exceeded'); end if;

  select count(*) into _bad
    from unnest(_ids) i
    left join public.vocabulary_terms v
      on v.id = i and v.category = 'property_type' and v.deprecated_at is null
   where v.id is null;
  if _bad > 0 then perform private._gate4a_raise('vocab_wrong_category'); end if;

  delete from public.customer_request_property_types where request_id = _row.id;
  insert into public.customer_request_property_types(request_id, term_id)
    select _row.id, t from unnest(_ids) t;
  update public.customer_requests set updated_by = _actor_user_id, updated_at = now() where id = _row.id;

  return jsonb_build_object(
    'ok', true, 'request_id', _row.id, 'workspace_id', _row.workspace_id,
    'customer_id', _row.customer_id, 'event_type', 'customer_request.vocab_set',
    'subject_type', 'customer_request', 'subject_id', _row.id,
    'metadata', jsonb_build_object('category', 'property_types', 'count', _n)
  );
end;
$$;

-- ---- room_counts (category = 'room_count') ----
create or replace function private._internal_gate4a_request_set_vocab_room_counts(
  _actor_user_id uuid, _request_id uuid, _term_ids jsonb default '[]'::jsonb
) returns jsonb
  language plpgsql security definer set search_path = ''
as $$
declare _row public.customer_requests; _ids uuid[]; _n int; _bad int;
begin
  if _actor_user_id is null then perform private._gate4a_raise('not_workspace_member'); end if;
  if _request_id   is null then perform private._gate4a_raise('request_required'); end if;
  select * into _row from public.customer_requests where id = _request_id for update;
  if not found                            then perform private._gate4a_raise('request_not_found'); end if;
  if _row.deleted_at is not null          then perform private._gate4a_raise('request_in_trash');  end if;
  perform private._gate4a_assert_workspace_member(_actor_user_id, _row.workspace_id);
  if _row.owner_user_id <> _actor_user_id then perform private._gate4a_raise('not_owner');         end if;

  select coalesce(array_agg(distinct (e)::uuid), '{}'::uuid[])
    into _ids from jsonb_array_elements_text(coalesce(_term_ids, '[]'::jsonb)) e;
  _n := coalesce(array_length(_ids, 1), 0);
  if _n > private._gate4a_cap_vocab() then perform private._gate4a_raise('vocab_cap_exceeded'); end if;

  select count(*) into _bad
    from unnest(_ids) i
    left join public.vocabulary_terms v
      on v.id = i and v.category = 'room_count' and v.deprecated_at is null
   where v.id is null;
  if _bad > 0 then perform private._gate4a_raise('vocab_wrong_category'); end if;

  delete from public.customer_request_room_counts where request_id = _row.id;
  insert into public.customer_request_room_counts(request_id, term_id)
    select _row.id, t from unnest(_ids) t;
  update public.customer_requests set updated_by = _actor_user_id, updated_at = now() where id = _row.id;

  return jsonb_build_object(
    'ok', true, 'request_id', _row.id, 'workspace_id', _row.workspace_id,
    'customer_id', _row.customer_id, 'event_type', 'customer_request.vocab_set',
    'subject_type', 'customer_request', 'subject_id', _row.id,
    'metadata', jsonb_build_object('category', 'room_counts', 'count', _n)
  );
end;
$$;

-- ---- floor_prefs (category = 'floor_preference') ----
create or replace function private._internal_gate4a_request_set_vocab_floor_prefs(
  _actor_user_id uuid, _request_id uuid, _term_ids jsonb default '[]'::jsonb
) returns jsonb
  language plpgsql security definer set search_path = ''
as $$
declare _row public.customer_requests; _ids uuid[]; _n int; _bad int;
begin
  if _actor_user_id is null then perform private._gate4a_raise('not_workspace_member'); end if;
  if _request_id   is null then perform private._gate4a_raise('request_required'); end if;
  select * into _row from public.customer_requests where id = _request_id for update;
  if not found                            then perform private._gate4a_raise('request_not_found'); end if;
  if _row.deleted_at is not null          then perform private._gate4a_raise('request_in_trash');  end if;
  perform private._gate4a_assert_workspace_member(_actor_user_id, _row.workspace_id);
  if _row.owner_user_id <> _actor_user_id then perform private._gate4a_raise('not_owner');         end if;

  select coalesce(array_agg(distinct (e)::uuid), '{}'::uuid[])
    into _ids from jsonb_array_elements_text(coalesce(_term_ids, '[]'::jsonb)) e;
  _n := coalesce(array_length(_ids, 1), 0);
  if _n > private._gate4a_cap_vocab() then perform private._gate4a_raise('vocab_cap_exceeded'); end if;

  select count(*) into _bad
    from unnest(_ids) i
    left join public.vocabulary_terms v
      on v.id = i and v.category = 'floor_preference' and v.deprecated_at is null
   where v.id is null;
  if _bad > 0 then perform private._gate4a_raise('vocab_wrong_category'); end if;

  delete from public.customer_request_floor_prefs where request_id = _row.id;
  insert into public.customer_request_floor_prefs(request_id, term_id)
    select _row.id, t from unnest(_ids) t;
  update public.customer_requests set updated_by = _actor_user_id, updated_at = now() where id = _row.id;

  return jsonb_build_object(
    'ok', true, 'request_id', _row.id, 'workspace_id', _row.workspace_id,
    'customer_id', _row.customer_id, 'event_type', 'customer_request.vocab_set',
    'subject_type', 'customer_request', 'subject_id', _row.id,
    'metadata', jsonb_build_object('category', 'floor_prefs', 'count', _n)
  );
end;
$$;

-- ---- building_age_prefs (category = 'building_age_bucket') ----
create or replace function private._internal_gate4a_request_set_vocab_building_age_prefs(
  _actor_user_id uuid, _request_id uuid, _term_ids jsonb default '[]'::jsonb
) returns jsonb
  language plpgsql security definer set search_path = ''
as $$
declare _row public.customer_requests; _ids uuid[]; _n int; _bad int;
begin
  if _actor_user_id is null then perform private._gate4a_raise('not_workspace_member'); end if;
  if _request_id   is null then perform private._gate4a_raise('request_required'); end if;
  select * into _row from public.customer_requests where id = _request_id for update;
  if not found                            then perform private._gate4a_raise('request_not_found'); end if;
  if _row.deleted_at is not null          then perform private._gate4a_raise('request_in_trash');  end if;
  perform private._gate4a_assert_workspace_member(_actor_user_id, _row.workspace_id);
  if _row.owner_user_id <> _actor_user_id then perform private._gate4a_raise('not_owner');         end if;

  select coalesce(array_agg(distinct (e)::uuid), '{}'::uuid[])
    into _ids from jsonb_array_elements_text(coalesce(_term_ids, '[]'::jsonb)) e;
  _n := coalesce(array_length(_ids, 1), 0);
  if _n > private._gate4a_cap_vocab() then perform private._gate4a_raise('vocab_cap_exceeded'); end if;

  select count(*) into _bad
    from unnest(_ids) i
    left join public.vocabulary_terms v
      on v.id = i and v.category = 'building_age_bucket' and v.deprecated_at is null
   where v.id is null;
  if _bad > 0 then perform private._gate4a_raise('vocab_wrong_category'); end if;

  delete from public.customer_request_building_age_prefs where request_id = _row.id;
  insert into public.customer_request_building_age_prefs(request_id, term_id)
    select _row.id, t from unnest(_ids) t;
  update public.customer_requests set updated_by = _actor_user_id, updated_at = now() where id = _row.id;

  return jsonb_build_object(
    'ok', true, 'request_id', _row.id, 'workspace_id', _row.workspace_id,
    'customer_id', _row.customer_id, 'event_type', 'customer_request.vocab_set',
    'subject_type', 'customer_request', 'subject_id', _row.id,
    'metadata', jsonb_build_object('category', 'building_age_prefs', 'count', _n)
  );
end;
$$;

-- Private core RPCs: no client grants.
revoke all on function private._internal_gate4a_request_set_areas(uuid, uuid, jsonb, jsonb)              from public, anon, authenticated;
revoke all on function private._internal_gate4a_request_set_features(uuid, uuid, jsonb, jsonb)           from public, anon, authenticated;
revoke all on function private._internal_gate4a_request_set_vocab_purposes(uuid, uuid, jsonb)            from public, anon, authenticated;
revoke all on function private._internal_gate4a_request_set_vocab_property_types(uuid, uuid, jsonb)      from public, anon, authenticated;
revoke all on function private._internal_gate4a_request_set_vocab_room_counts(uuid, uuid, jsonb)         from public, anon, authenticated;
revoke all on function private._internal_gate4a_request_set_vocab_floor_prefs(uuid, uuid, jsonb)         from public, anon, authenticated;
revoke all on function private._internal_gate4a_request_set_vocab_building_age_prefs(uuid, uuid, jsonb)  from public, anon, authenticated;

-- (no inner COMMIT; consolidated migration owns the single outer txn)
