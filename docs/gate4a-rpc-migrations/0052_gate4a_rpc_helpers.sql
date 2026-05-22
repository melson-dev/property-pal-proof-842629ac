-- REVIEW-ONLY. Do NOT copy into supabase/migrations/.
-- Gate 4A — RPC helpers (internal). All objects live in `private`.
-- Side-effect contract for this file: zero data writes. CREATE OR REPLACE
-- only; no INSERT/UPDATE/DELETE.
--
-- Hardening rules applied (Codex blockers):
--   * Every SECURITY DEFINER body uses SET search_path = ''.
--   * Every table, type, function reference is fully schema-qualified.
--   * PL/pgSQL terminators use `end;` BEFORE the dollar-quote close.
--   * All private helpers REVOKE EXECUTE from public/anon/authenticated.
--
-- ATOMIC APPLY (review-only note): when this pack is promoted to a real
-- migration, 0052..0057 (+ 0060) MUST be consolidated into ONE migration
-- file with EXACTLY ONE outer `BEGIN;` and ONE outer `COMMIT;`. This
-- fragment intentionally has NO inner BEGIN/COMMIT. Partial install of
-- the public wrapper surface is NOT acceptable. `psql --single-transaction`
-- across multiple files with inner commits is NOT acceptable for this pack.

-- (no inner BEGIN; consolidated migration owns the single outer txn)

begin;

-- Caps (kept as IMMUTABLE SQL fns rather than CHECKs so the values are
-- visible to both core RPCs and the public wrappers).
create or replace function private._gate4a_cap_areas() returns int
  language sql immutable
  set search_path = ''
as $$ select 64 $$;

create or replace function private._gate4a_cap_features() returns int
  language sql immutable
  set search_path = ''
as $$ select 64 $$;

create or replace function private._gate4a_cap_vocab() returns int
  language sql immutable
  set search_path = ''
as $$ select 32 $$;

-- Typed error raiser. ERRCODE='P0001'; MESSAGE='gate4a.<code>'. Server-fn
-- error mapper extracts the prefix and translates to a UI code.
create or replace function private._gate4a_raise(_code text) returns void
  language plpgsql immutable
  set search_path = ''
as $$
begin
  raise exception 'gate4a.%', _code using errcode = 'P0001';
end;
$$;

-- Workspace membership re-check. Wraps the canonical Gate 1 helper
-- `private._internal_is_workspace_member(_workspace_id, _user_id)` so
-- Gate 4A inherits the exact "active workspace member" semantics defined
-- in Gate 1 (0009_gate1_corrective_spec_alignment.sql). Does NOT use
-- auth.uid() or public.current_user_*; takes the actor id as an explicit
-- argument.
create or replace function private._gate4a_assert_workspace_member(
  _actor_user_id uuid,
  _workspace_id  uuid
) returns void
  language plpgsql
  security definer
  set search_path = ''
as $$
begin
  if _actor_user_id is null or _workspace_id is null then
    perform private._gate4a_raise('not_workspace_member');
  end if;
  if not private._internal_is_workspace_member(_workspace_id, _actor_user_id) then
    perform private._gate4a_raise('not_workspace_member');
  end if;
end;
$$;

-- Approved status slugs allowed in event metadata.
create or replace function private._gate4a_is_approved_status_slug(_slug text)
  returns boolean
  language sql immutable
  set search_path = ''
as $$
  select _slug in ('open','paused','fulfilled','cancelled')
$$;

-- Resolve a status slug to an active customer_request_status term_id.
-- Raises gate4a.status_invalid_slug for unknown/missing; raises
-- gate4a.status_deprecated for deprecated rows.
create or replace function private._gate4a_resolve_status_term(_slug text)
  returns uuid
  language plpgsql
  security definer
  set search_path = ''
as $$
declare _id uuid; _depr timestamptz;
begin
  if _slug is null then perform private._gate4a_raise('status_invalid_slug'); end if;
  select id, deprecated_at into _id, _depr
    from public.vocabulary_terms
   where category = 'customer_request_status' and slug = _slug
   limit 1;
  if _id is null then perform private._gate4a_raise('status_invalid_slug'); end if;
  if _depr is not null then perform private._gate4a_raise('status_deprecated'); end if;
  return _id;
end;
$$;

-- Look up the slug for a status_term_id, if any. Returns NULL when the
-- term id does not resolve to a customer_request_status row.
create or replace function private._gate4a_status_slug_for(_term_id uuid)
  returns text
  language sql stable
  security definer
  set search_path = ''
as $$
  select slug
    from public.vocabulary_terms
   where id = _term_id
     and category = 'customer_request_status'
$$;

-- Sanitize a candidate status slug for event metadata. Returns the slug
-- if approved, NULL otherwise. The DTO layer wraps NULL into
-- `{ slug_redacted: true }`.
create or replace function private._gate4a_safe_status_slug(_slug text)
  returns text
  language sql immutable
  set search_path = ''
as $$
  select case
    when _slug is not null
     and _slug in ('open','paused','fulfilled','cancelled')
    then _slug
    else null
  end
$$;

-- ============================================================================
-- Explicit REVOKE for every private helper introduced by this file.
-- Private helpers must have NO client grants under any circumstance.
-- ============================================================================
revoke all on function private._gate4a_cap_areas()                                from public, anon, authenticated;
revoke all on function private._gate4a_cap_features()                             from public, anon, authenticated;
revoke all on function private._gate4a_cap_vocab()                                from public, anon, authenticated;
revoke all on function private._gate4a_raise(text)                                from public, anon, authenticated;
revoke all on function private._gate4a_assert_workspace_member(uuid, uuid)        from public, anon, authenticated;
revoke all on function private._gate4a_is_approved_status_slug(text)              from public, anon, authenticated;
revoke all on function private._gate4a_resolve_status_term(text)                  from public, anon, authenticated;
revoke all on function private._gate4a_status_slug_for(uuid)                      from public, anon, authenticated;
revoke all on function private._gate4a_safe_status_slug(text)                     from public, anon, authenticated;

-- Structural notes (asserted by 0057's DO block, not enforced here):
--   * Every server_gate4a_* function returns jsonb.
--   * Every server_gate4a_* mutation has _actor_user_id uuid as arg 1.
--   * No server_gate4a_* body contains 'auth.uid' or 'current_user_'.
--   * Every SECURITY DEFINER body has SET search_path = ''.

-- (no inner COMMIT; consolidated migration owns the single outer txn)
