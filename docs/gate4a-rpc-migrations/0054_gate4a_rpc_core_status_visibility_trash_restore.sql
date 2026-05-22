-- REVIEW-ONLY. Do NOT copy into supabase/migrations/.
-- Gate 4A — status / visibility / trash / restore core RPCs.
-- Hardening: search_path = '', full qualification, `end;` terminator,
-- private REVOKE at the bottom.

-- _internal_gate4a_request_set_status
-- (no inner BEGIN; consolidated migration owns the single outer txn)

create or replace function private._internal_gate4a_request_set_status(
  _actor_user_id uuid,
  _request_id    uuid,
  _status_slug   text
) returns jsonb
  language plpgsql
  security definer
  set search_path = ''
as $$
declare
  _row public.customer_requests;
  _from_slug text;
  _to_term uuid;
begin
  if _actor_user_id is null then perform private._gate4a_raise('not_workspace_member'); end if;
  if _request_id   is null then perform private._gate4a_raise('request_required'); end if;

  select * into _row from public.customer_requests where id = _request_id for update;
  if not found                          then perform private._gate4a_raise('request_not_found'); end if;
  if _row.deleted_at is not null        then perform private._gate4a_raise('request_in_trash');  end if;
  perform private._gate4a_assert_workspace_member(_actor_user_id, _row.workspace_id);
  if _row.owner_user_id <> _actor_user_id then perform private._gate4a_raise('not_owner');       end if;

  _to_term   := private._gate4a_resolve_status_term(_status_slug);
  _from_slug := private._gate4a_status_slug_for(_row.status_term_id);

  if _to_term = _row.status_term_id then
    return jsonb_build_object(
      'ok', true,
      'request_id',   _row.id,
      'workspace_id', _row.workspace_id,
      'customer_id',  _row.customer_id,
      'event_type',   'customer_request.status_changed',
      'subject_type', 'customer_request',
      'subject_id',   _row.id,
      'metadata',     jsonb_build_object('no_op', true)
    );
  end if;

  update public.customer_requests
     set status_term_id = _to_term,
         updated_by     = _actor_user_id,
         updated_at     = now()
   where id = _row.id;

  return jsonb_build_object(
    'ok', true,
    'request_id',   _row.id,
    'workspace_id', _row.workspace_id,
    'customer_id',  _row.customer_id,
    'event_type',   'customer_request.status_changed',
    'subject_type', 'customer_request',
    'subject_id',   _row.id,
    'metadata', jsonb_build_object(
      'from_slug',
        case when private._gate4a_safe_status_slug(_from_slug) is not null
             then to_jsonb(_from_slug)
             else jsonb_build_object('slug_redacted', true) end,
      'to_slug',
        case when private._gate4a_safe_status_slug(_status_slug) is not null
             then to_jsonb(_status_slug)
             else jsonb_build_object('slug_redacted', true) end
    )
  );
end;
$$;

-- _internal_gate4a_request_set_visibility
create or replace function private._internal_gate4a_request_set_visibility(
  _actor_user_id uuid,
  _request_id    uuid,
  _visibility    public.visibility
) returns jsonb
  language plpgsql
  security definer
  set search_path = ''
as $$
declare _row public.customer_requests; _from public.visibility;
begin
  if _actor_user_id is null then perform private._gate4a_raise('not_workspace_member'); end if;
  if _request_id   is null then perform private._gate4a_raise('request_required'); end if;
  if _visibility   is null then perform private._gate4a_raise('visibility_required'); end if;

  select * into _row from public.customer_requests where id = _request_id for update;
  if not found                          then perform private._gate4a_raise('request_not_found'); end if;
  if _row.deleted_at is not null        then perform private._gate4a_raise('request_in_trash');  end if;
  perform private._gate4a_assert_workspace_member(_actor_user_id, _row.workspace_id);
  if _row.owner_user_id <> _actor_user_id then perform private._gate4a_raise('not_owner');       end if;

  _from := _row.visibility;
  if _from = _visibility then
    -- No-op: do not bump updated_at; server fn skips event.
    return jsonb_build_object(
      'ok', true,
      'request_id',   _row.id,
      'workspace_id', _row.workspace_id,
      'customer_id',  _row.customer_id,
      'event_type',   'customer_request.visibility_changed',
      'subject_type', 'customer_request',
      'subject_id',   _row.id,
      'metadata',     jsonb_build_object('no_op', true)
    );
  end if;

  update public.customer_requests
     set visibility = _visibility,
         updated_by = _actor_user_id,
         updated_at = now()
   where id = _row.id;

  return jsonb_build_object(
    'ok', true,
    'request_id',   _row.id,
    'workspace_id', _row.workspace_id,
    'customer_id',  _row.customer_id,
    'event_type',   'customer_request.visibility_changed',
    'subject_type', 'customer_request',
    'subject_id',   _row.id,
    'metadata',     jsonb_build_object('from', _from::text, 'to', _visibility::text)
  );
end;
$$;

-- _internal_gate4a_request_trash
create or replace function private._internal_gate4a_request_trash(
  _actor_user_id uuid,
  _request_id    uuid,
  _reason        public.trash_reason
) returns jsonb
  language plpgsql
  security definer
  set search_path = ''
as $$
declare _row public.customer_requests;
begin
  if _actor_user_id is null then perform private._gate4a_raise('not_workspace_member'); end if;
  if _request_id   is null then perform private._gate4a_raise('request_required'); end if;
  if _reason       is null then perform private._gate4a_raise('trash_reason_required'); end if;

  select * into _row from public.customer_requests where id = _request_id for update;
  if not found                          then perform private._gate4a_raise('request_not_found');     end if;
  if _row.deleted_at is not null        then perform private._gate4a_raise('request_already_trashed'); end if;
  perform private._gate4a_assert_workspace_member(_actor_user_id, _row.workspace_id);
  if _row.owner_user_id <> _actor_user_id then perform private._gate4a_raise('not_owner');           end if;

  update public.customer_requests
     set deleted_at  = now(),
         deleted_by  = _actor_user_id,
         purge_after = now() + interval '30 days',
         updated_by  = _actor_user_id,
         updated_at  = now()
   where id = _row.id;

  return jsonb_build_object(
    'ok', true,
    'request_id',   _row.id,
    'workspace_id', _row.workspace_id,
    'customer_id',  _row.customer_id,
    'event_type',   'customer_request.trashed',
    'subject_type', 'customer_request',
    'subject_id',   _row.id,
    'metadata',     jsonb_build_object('reason', _reason::text)
  );
end;
$$;

-- _internal_gate4a_request_restore
create or replace function private._internal_gate4a_request_restore(
  _actor_user_id uuid,
  _request_id    uuid
) returns jsonb
  language plpgsql
  security definer
  set search_path = ''
as $$
declare _row public.customer_requests;
begin
  if _actor_user_id is null then perform private._gate4a_raise('not_workspace_member'); end if;
  if _request_id   is null then perform private._gate4a_raise('request_required'); end if;

  select * into _row from public.customer_requests where id = _request_id for update;
  if not found                          then perform private._gate4a_raise('request_not_found');  end if;
  if _row.deleted_at is null            then perform private._gate4a_raise('request_not_trashed'); end if;
  perform private._gate4a_assert_workspace_member(_actor_user_id, _row.workspace_id);
  if _row.owner_user_id <> _actor_user_id then perform private._gate4a_raise('not_owner'); end if;

  update public.customer_requests
     set deleted_at  = null,
         deleted_by  = null,
         purge_after = null,
         updated_by  = _actor_user_id,
         updated_at  = now()
   where id = _row.id;
  -- status_term_id deliberately preserved.

  return jsonb_build_object(
    'ok', true,
    'request_id',   _row.id,
    'workspace_id', _row.workspace_id,
    'customer_id',  _row.customer_id,
    'event_type',   'customer_request.restored',
    'subject_type', 'customer_request',
    'subject_id',   _row.id,
    'metadata',     jsonb_build_object()
  );
end;
$$;

revoke all on function private._internal_gate4a_request_set_status(uuid, uuid, text)         from public, anon, authenticated;
revoke all on function private._internal_gate4a_request_set_visibility(uuid, uuid, public.visibility) from public, anon, authenticated;
revoke all on function private._internal_gate4a_request_trash(uuid, uuid, public.trash_reason)       from public, anon, authenticated;
revoke all on function private._internal_gate4a_request_restore(uuid, uuid)                          from public, anon, authenticated;

-- (no inner COMMIT; consolidated migration owns the single outer txn)
