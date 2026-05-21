-- REVIEW-ONLY. Do NOT copy to supabase/migrations/ yet.
-- Gate 3 / Sub-gate 3B — Private helper functions

-- 1. Service-context detector. Replaces the (forbidden) `auth.uid() is null` test.
--    Returns true only when the current execution context is the trusted service role.
--    Anon, authenticated, and unknown roles all return false.
create or replace function private._internal_is_service_context()
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_claim_role text;
  v_auth_role  text;
begin
  -- Both checks ORed to tolerate Supabase version differences in trigger context.
  begin
    v_claim_role := current_setting('request.jwt.claim.role', true);
  exception when others then
    v_claim_role := null;
  end;

  begin
    v_auth_role := auth.role();
  exception when others then
    v_auth_role := null;
  end;

  return (v_claim_role = 'service_role') or (v_auth_role = 'service_role');
end;
$$;

revoke all on function private._internal_is_service_context() from public, anon, authenticated;
-- service_role and the function owner can execute; that is sufficient.

comment on function private._internal_is_service_context() is
  'Gate 3 v4: returns true iff current execution context is service_role. NEVER use auth.uid() IS NULL as a proxy.';

-- 2. Turkish fold + lower. Immutable so it is index-safe (used in search_normalized).
create or replace function private._internal_tr_fold(_input text)
returns text
language sql
immutable
set search_path = ''
as $$
  select lower(
    translate(
      coalesce(_input, ''),
      'İIıŞşĞğÜüÖöÇç',
      'iIiSsGgUuOoCc'
    )
  );
$$;

revoke all on function private._internal_tr_fold(text) from public, anon, authenticated;

-- 3. Contact-in-workspace probe. STABLE. Used by customer integrity trigger AFTER
--    the trigger has acquired a row lock on the referenced contact.
create or replace function private._internal_contact_in_workspace(
  _contact_id   uuid,
  _workspace_id uuid
) returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.contacts
    where id = _contact_id
      and workspace_id = _workspace_id
      and deleted_at is null
  );
$$;

revoke all on function private._internal_contact_in_workspace(uuid, uuid) from public, anon, authenticated;

-- NOTE: Gate 1 already provides:
--   private._internal_is_workspace_member(_workspace_id, _user_id)
--   private._internal_has_workspace_role(_workspace_id, _user_id, _role)
--   private._internal_has_min_workspace_role(_workspace_id, _user_id, _min)
--   private._internal_is_platform_admin(_user_id)
-- Gate 3 RPCs MUST call these private helpers with `_actor_user_id`, NOT the
-- public.current_user_* wrappers (those bind to auth.uid(), which is the service-role
-- identity inside SECURITY DEFINER RPCs and would be useless for end-user authz).
