-- REVIEW-ONLY. Do NOT copy into supabase/migrations/.
-- Gate 4A — set-pref core RPCs. Every RPC:
--   1) loads parent customer_requests row FOR UPDATE
--   2) asserts workspace membership + owner
--   3) validates inputs (caps + ranges + overlap)
--   4) deletes the full set + inserts the new set inside the same tx
-- Triggers remain as a backstop for overlap; RPC rejects first.

-- _internal_gate4a_request_set_areas
-- _preferred: jsonb array of {area_id uuid, weight smallint 0..100}
-- _excluded : jsonb array of uuid
create or replace function private._internal_gate4a_request_set_areas(
  _actor_user_id uuid,
  _request_id    uuid,
  _preferred     jsonb default '[]'::jsonb,
  _excluded      jsonb default '[]'::jsonb
) returns jsonb
  language plpgsql
  security definer
  set search_path = public, private
as $$
declare
  _row public.customer_requests;
  _pref_count int;
  _excl_count int;
  _overlap int;
  _bad_weight int;
  _missing int;
begin
  if _actor_user_id is null then perform private._gate4a_raise('not_workspace_member'); end if;
  if _request_id   is null then perform private._gate4a_raise('request_required'); end if;

  select * into _row from public.customer_requests where id = _request_id for update;
  if not found                          then perform private._gate4a_raise('request_not_found'); end if;
  if _row.deleted_at is not null        then perform private._gate4a_raise('request_in_trash');  end if;
  perform private._gate4a_assert_workspace_member(_actor_user_id, _row.workspace_id);
  if _row.owner_user_id <> _actor_user_id then perform private._gate4a_raise('not_owner');       end if;

  -- Normalize inputs into temp CTE-like working tables.
  create temp table _pref(area_id uuid primary key, weight smallint) on commit drop;
  create temp table _excl(area_id uuid primary key) on commit drop;

  insert into _pref(area_id, weight)
    select distinct (e->>'area_id')::uuid,
           coalesce((e->>'weight')::smallint, 0)
      from jsonb_array_elements(coalesce(_preferred, '[]'::jsonb)) e;
  insert into _excl(area_id)
    select distinct (e)::uuid
      from jsonb_array_elements_text(coalesce(_excluded, '[]'::jsonb)) e;

  select count(*) into _pref_count from _pref;
  select count(*) into _excl_count from _excl;

  if _pref_count > private._gate4a_cap_areas() then perform private._gate4a_raise('areas_cap_exceeded'); end if;
  if _excl_count > private._gate4a_cap_areas() then perform private._gate4a_raise('areas_cap_exceeded'); end if;

  select count(*) into _bad_weight from _pref where weight < 0 or weight > 100;
  if _bad_weight > 0 then perform private._gate4a_raise('area_weight_out_of_range'); end if;

  select count(*) into _overlap from _pref p join _excl x on x.area_id = p.area_id;
  if _overlap > 0 then perform private._gate4a_raise('areas_overlap'); end if;

  -- All referenced areas must be active.
  select count(*) into _missing
    from (select area_id from _pref union select area_id from _excl) ids
    left join public.areas a on a.id = ids.area_id and a.deleted_at is null
   where a.id is null;
  if _missing > 0 then perform private._gate4a_raise('area_deleted'); end if;

  delete from public.customer_request_areas_preferred where request_id = _row.id;
  delete from public.customer_request_areas_excluded  where request_id = _row.id;

  insert into public.customer_request_areas_preferred(request_id, area_id, weight)
    select _row.id, area_id, weight from _pref;
  insert into public.customer_request_areas_excluded(request_id, area_id)
    select _row.id, area_id from _excl;

  update public.customer_requests
     set updated_by = _actor_user_id, updated_at = now()
   where id = _row.id;

  return jsonb_build_object(
    'ok', true,
    'request_id', _row.id,
    'workspace_id', _row.workspace_id,
    'customer_id', _row.customer_id,
    'event_type', 'customer_request.areas_set',
    'subject_type','customer_request',
    'subject_id', _row.id,
    'metadata', jsonb_build_object(
      'preferred_count', _pref_count,
      'excluded_count',  _excl_count
    )
  );
end $$;

-- _internal_gate4a_request_set_features
-- _required: jsonb array of feature_tag_id uuid
-- _excluded: jsonb array of feature_tag_id uuid
create or replace function private._internal_gate4a_request_set_features(
  _actor_user_id uuid,
  _request_id    uuid,
  _required      jsonb default '[]'::jsonb,
  _excluded      jsonb default '[]'::jsonb
) returns jsonb
  language plpgsql
  security definer
  set search_path = public, private
as $$
declare
  _row public.customer_requests;
  _req_count int; _exc_count int; _overlap int; _missing int;
begin
  if _actor_user_id is null then perform private._gate4a_raise('not_workspace_member'); end if;
  if _request_id   is null then perform private._gate4a_raise('request_required'); end if;

  select * into _row from public.customer_requests where id = _request_id for update;
  if not found                          then perform private._gate4a_raise('request_not_found'); end if;
  if _row.deleted_at is not null        then perform private._gate4a_raise('request_in_trash');  end if;
  perform private._gate4a_assert_workspace_member(_actor_user_id, _row.workspace_id);
  if _row.owner_user_id <> _actor_user_id then perform private._gate4a_raise('not_owner');       end if;

  create temp table _req(feature_tag_id uuid primary key) on commit drop;
  create temp table _exc(feature_tag_id uuid primary key) on commit drop;
  insert into _req select distinct (e)::uuid from jsonb_array_elements_text(coalesce(_required,'[]'::jsonb)) e;
  insert into _exc select distinct (e)::uuid from jsonb_array_elements_text(coalesce(_excluded,'[]'::jsonb)) e;

  select count(*) into _req_count from _req;
  select count(*) into _exc_count from _exc;

  if _req_count > private._gate4a_cap_features() then perform private._gate4a_raise('features_cap_exceeded'); end if;
  if _exc_count > private._gate4a_cap_features() then perform private._gate4a_raise('features_cap_exceeded'); end if;

  select count(*) into _overlap from _req r join _exc x on x.feature_tag_id = r.feature_tag_id;
  if _overlap > 0 then perform private._gate4a_raise('features_overlap'); end if;

  select count(*) into _missing
    from (select feature_tag_id from _req union select feature_tag_id from _exc) ids
    left join public.feature_tag f on f.id = ids.feature_tag_id and f.deprecated_at is null
   where f.id is null;
  if _missing > 0 then perform private._gate4a_raise('feature_deprecated'); end if;

  delete from public.customer_request_features_required where request_id = _row.id;
  delete from public.customer_request_features_excluded where request_id = _row.id;
  insert into public.customer_request_features_required(request_id, feature_tag_id)
    select _row.id, feature_tag_id from _req;
  insert into public.customer_request_features_excluded(request_id, feature_tag_id)
    select _row.id, feature_tag_id from _exc;

  update public.customer_requests set updated_by=_actor_user_id, updated_at=now() where id=_row.id;

  return jsonb_build_object(
    'ok', true,
    'request_id', _row.id,
    'workspace_id', _row.workspace_id,
    'customer_id', _row.customer_id,
    'event_type', 'customer_request.features_set',
    'subject_type','customer_request',
    'subject_id', _row.id,
    'metadata', jsonb_build_object(
      'required_count', _req_count,
      'excluded_count', _exc_count
    )
  );
end $$;

-- Generic vocab set-pref factory implemented as five named RPCs. Each
-- accepts an array of vocabulary_terms.id and writes to its own join
-- table. Category mismatch → gate4a.vocab_wrong_category.

-- ---- purposes ----
create or replace function private._internal_gate4a_request_set_vocab_purposes(
  _actor_user_id uuid,
  _request_id    uuid,
  _term_ids      jsonb default '[]'::jsonb
) returns jsonb
  language plpgsql security definer set search_path = public, private
as $$
declare _row public.customer_requests; _n int; _bad int;
begin
  if _actor_user_id is null then perform private._gate4a_raise('not_workspace_member'); end if;
  if _request_id   is null then perform private._gate4a_raise('request_required'); end if;
  select * into _row from public.customer_requests where id = _request_id for update;
  if not found                          then perform private._gate4a_raise('request_not_found'); end if;
  if _row.deleted_at is not null        then perform private._gate4a_raise('request_in_trash');  end if;
  perform private._gate4a_assert_workspace_member(_actor_user_id, _row.workspace_id);
  if _row.owner_user_id <> _actor_user_id then perform private._gate4a_raise('not_owner');       end if;

  create temp table _ids(term_id uuid primary key) on commit drop;
  insert into _ids select distinct (e)::uuid from jsonb_array_elements_text(coalesce(_term_ids,'[]'::jsonb)) e;
  select count(*) into _n from _ids;
  if _n > private._gate4a_cap_vocab() then perform private._gate4a_raise('vocab_cap_exceeded'); end if;
  select count(*) into _bad from _ids i
    left join public.vocabulary_terms v
      on v.id = i.term_id and v.category = 'customer_request_purpose' and v.deprecated_at is null
   where v.id is null;
  if _bad > 0 then perform private._gate4a_raise('vocab_wrong_category'); end if;

  delete from public.customer_request_purposes where request_id = _row.id;
  insert into public.customer_request_purposes(request_id, term_id)
    select _row.id, term_id from _ids;
  update public.customer_requests set updated_by=_actor_user_id, updated_at=now() where id=_row.id;
  return jsonb_build_object('ok',true,'request_id',_row.id,'workspace_id',_row.workspace_id,
    'customer_id',_row.customer_id,'event_type','customer_request.vocab_set',
    'subject_type','customer_request','subject_id',_row.id,
    'metadata', jsonb_build_object('category','purposes','count',_n));
end $$;

-- ---- property_types ----
create or replace function private._internal_gate4a_request_set_vocab_property_types(
  _actor_user_id uuid, _request_id uuid, _term_ids jsonb default '[]'::jsonb
) returns jsonb language plpgsql security definer set search_path = public, private as $$
declare _row public.customer_requests; _n int; _bad int;
begin
  if _actor_user_id is null then perform private._gate4a_raise('not_workspace_member'); end if;
  if _request_id   is null then perform private._gate4a_raise('request_required'); end if;
  select * into _row from public.customer_requests where id = _request_id for update;
  if not found                          then perform private._gate4a_raise('request_not_found'); end if;
  if _row.deleted_at is not null        then perform private._gate4a_raise('request_in_trash');  end if;
  perform private._gate4a_assert_workspace_member(_actor_user_id, _row.workspace_id);
  if _row.owner_user_id <> _actor_user_id then perform private._gate4a_raise('not_owner');       end if;
  create temp table _ids(term_id uuid primary key) on commit drop;
  insert into _ids select distinct (e)::uuid from jsonb_array_elements_text(coalesce(_term_ids,'[]'::jsonb)) e;
  select count(*) into _n from _ids;
  if _n > private._gate4a_cap_vocab() then perform private._gate4a_raise('vocab_cap_exceeded'); end if;
  select count(*) into _bad from _ids i
    left join public.vocabulary_terms v on v.id=i.term_id and v.category='property_type' and v.deprecated_at is null
   where v.id is null;
  if _bad > 0 then perform private._gate4a_raise('vocab_wrong_category'); end if;
  delete from public.customer_request_property_types where request_id = _row.id;
  insert into public.customer_request_property_types(request_id, term_id) select _row.id, term_id from _ids;
  update public.customer_requests set updated_by=_actor_user_id, updated_at=now() where id=_row.id;
  return jsonb_build_object('ok',true,'request_id',_row.id,'workspace_id',_row.workspace_id,
    'customer_id',_row.customer_id,'event_type','customer_request.vocab_set',
    'subject_type','customer_request','subject_id',_row.id,
    'metadata', jsonb_build_object('category','property_types','count',_n));
end $$;

-- ---- room_counts ----
create or replace function private._internal_gate4a_request_set_vocab_room_counts(
  _actor_user_id uuid, _request_id uuid, _term_ids jsonb default '[]'::jsonb
) returns jsonb language plpgsql security definer set search_path = public, private as $$
declare _row public.customer_requests; _n int; _bad int;
begin
  if _actor_user_id is null then perform private._gate4a_raise('not_workspace_member'); end if;
  if _request_id   is null then perform private._gate4a_raise('request_required'); end if;
  select * into _row from public.customer_requests where id = _request_id for update;
  if not found                          then perform private._gate4a_raise('request_not_found'); end if;
  if _row.deleted_at is not null        then perform private._gate4a_raise('request_in_trash');  end if;
  perform private._gate4a_assert_workspace_member(_actor_user_id, _row.workspace_id);
  if _row.owner_user_id <> _actor_user_id then perform private._gate4a_raise('not_owner');       end if;
  create temp table _ids(term_id uuid primary key) on commit drop;
  insert into _ids select distinct (e)::uuid from jsonb_array_elements_text(coalesce(_term_ids,'[]'::jsonb)) e;
  select count(*) into _n from _ids;
  if _n > private._gate4a_cap_vocab() then perform private._gate4a_raise('vocab_cap_exceeded'); end if;
  select count(*) into _bad from _ids i
    left join public.vocabulary_terms v on v.id=i.term_id and v.category='room_count' and v.deprecated_at is null
   where v.id is null;
  if _bad > 0 then perform private._gate4a_raise('vocab_wrong_category'); end if;
  delete from public.customer_request_room_counts where request_id = _row.id;
  insert into public.customer_request_room_counts(request_id, term_id) select _row.id, term_id from _ids;
  update public.customer_requests set updated_by=_actor_user_id, updated_at=now() where id=_row.id;
  return jsonb_build_object('ok',true,'request_id',_row.id,'workspace_id',_row.workspace_id,
    'customer_id',_row.customer_id,'event_type','customer_request.vocab_set',
    'subject_type','customer_request','subject_id',_row.id,
    'metadata', jsonb_build_object('category','room_counts','count',_n));
end $$;

-- ---- floor_prefs ----
create or replace function private._internal_gate4a_request_set_vocab_floor_prefs(
  _actor_user_id uuid, _request_id uuid, _term_ids jsonb default '[]'::jsonb
) returns jsonb language plpgsql security definer set search_path = public, private as $$
declare _row public.customer_requests; _n int; _bad int;
begin
  if _actor_user_id is null then perform private._gate4a_raise('not_workspace_member'); end if;
  if _request_id   is null then perform private._gate4a_raise('request_required'); end if;
  select * into _row from public.customer_requests where id = _request_id for update;
  if not found                          then perform private._gate4a_raise('request_not_found'); end if;
  if _row.deleted_at is not null        then perform private._gate4a_raise('request_in_trash');  end if;
  perform private._gate4a_assert_workspace_member(_actor_user_id, _row.workspace_id);
  if _row.owner_user_id <> _actor_user_id then perform private._gate4a_raise('not_owner');       end if;
  create temp table _ids(term_id uuid primary key) on commit drop;
  insert into _ids select distinct (e)::uuid from jsonb_array_elements_text(coalesce(_term_ids,'[]'::jsonb)) e;
  select count(*) into _n from _ids;
  if _n > private._gate4a_cap_vocab() then perform private._gate4a_raise('vocab_cap_exceeded'); end if;
  select count(*) into _bad from _ids i
    left join public.vocabulary_terms v on v.id=i.term_id and v.category='floor_pref' and v.deprecated_at is null
   where v.id is null;
  if _bad > 0 then perform private._gate4a_raise('vocab_wrong_category'); end if;
  delete from public.customer_request_floor_prefs where request_id = _row.id;
  insert into public.customer_request_floor_prefs(request_id, term_id) select _row.id, term_id from _ids;
  update public.customer_requests set updated_by=_actor_user_id, updated_at=now() where id=_row.id;
  return jsonb_build_object('ok',true,'request_id',_row.id,'workspace_id',_row.workspace_id,
    'customer_id',_row.customer_id,'event_type','customer_request.vocab_set',
    'subject_type','customer_request','subject_id',_row.id,
    'metadata', jsonb_build_object('category','floor_prefs','count',_n));
end $$;

-- ---- building_age_prefs ----
create or replace function private._internal_gate4a_request_set_vocab_building_age_prefs(
  _actor_user_id uuid, _request_id uuid, _term_ids jsonb default '[]'::jsonb
) returns jsonb language plpgsql security definer set search_path = public, private as $$
declare _row public.customer_requests; _n int; _bad int;
begin
  if _actor_user_id is null then perform private._gate4a_raise('not_workspace_member'); end if;
  if _request_id   is null then perform private._gate4a_raise('request_required'); end if;
  select * into _row from public.customer_requests where id = _request_id for update;
  if not found                          then perform private._gate4a_raise('request_not_found'); end if;
  if _row.deleted_at is not null        then perform private._gate4a_raise('request_in_trash');  end if;
  perform private._gate4a_assert_workspace_member(_actor_user_id, _row.workspace_id);
  if _row.owner_user_id <> _actor_user_id then perform private._gate4a_raise('not_owner');       end if;
  create temp table _ids(term_id uuid primary key) on commit drop;
  insert into _ids select distinct (e)::uuid from jsonb_array_elements_text(coalesce(_term_ids,'[]'::jsonb)) e;
  select count(*) into _n from _ids;
  if _n > private._gate4a_cap_vocab() then perform private._gate4a_raise('vocab_cap_exceeded'); end if;
  select count(*) into _bad from _ids i
    left join public.vocabulary_terms v on v.id=i.term_id and v.category='building_age_pref' and v.deprecated_at is null
   where v.id is null;
  if _bad > 0 then perform private._gate4a_raise('vocab_wrong_category'); end if;
  delete from public.customer_request_building_age_prefs where request_id = _row.id;
  insert into public.customer_request_building_age_prefs(request_id, term_id) select _row.id, term_id from _ids;
  update public.customer_requests set updated_by=_actor_user_id, updated_at=now() where id=_row.id;
  return jsonb_build_object('ok',true,'request_id',_row.id,'workspace_id',_row.workspace_id,
    'customer_id',_row.customer_id,'event_type','customer_request.vocab_set',
    'subject_type','customer_request','subject_id',_row.id,
    'metadata', jsonb_build_object('category','building_age_prefs','count',_n));
end $$;
