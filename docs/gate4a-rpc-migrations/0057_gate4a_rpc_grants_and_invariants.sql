-- REVIEW-ONLY. Do NOT copy into supabase/migrations/.
-- Gate 4A — REVOKE/GRANT for every public RPC + apply-time invariant
-- assertions. Zero data writes. The DO block raises on any violation
-- so the migration cannot be applied while the SQL contract is broken.

-- ===== Public wrappers — service_role only ==================================
do $$
declare r record;
begin
  for r in
    select n.nspname, p.proname,
           pg_get_function_identity_arguments(p.oid) as args
      from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public'
       and p.proname like 'server_gate4a\_%' escape '\'
  loop
    execute format(
      'revoke all on function %I.%I(%s) from public, anon, authenticated;',
      r.nspname, r.proname, r.args);
    execute format(
      'grant execute on function %I.%I(%s) to service_role;',
      r.nspname, r.proname, r.args);
  end loop;
end $$;

-- ===== Apply-time invariants ===============================================
-- Asserts the SQL contract for Gate 4A. Raises gate4a.invariant_* on
-- violation. Mutations are every public.server_gate4a_request_* EXCEPT
-- the read RPC server_gate4a_request_default_list.
do $$
declare
  r record;
  body text;
  args text;
  mutation_count int := 0;
  wrapper_count  int := 0;
begin
  for r in
    select p.oid, p.proname, pg_get_functiondef(p.oid) as def,
           pg_get_function_identity_arguments(p.oid) as args,
           t.typname as rettype
      from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
      join pg_type t on t.oid = p.prorettype
     where n.nspname = 'public'
       and p.proname like 'server_gate4a\_%' escape '\'
  loop
    wrapper_count := wrapper_count + 1;
    body := r.def;
    args := r.args;

    -- INV-1: every public wrapper returns jsonb.
    if r.rettype <> 'jsonb' then
      raise exception 'gate4a.invariant_return_type: %(%): %', r.proname, r.args, r.rettype;
    end if;

    -- INV-2: no public wrapper body references auth.uid().
    if body ~* '\mauth\.uid\s*\(' then
      raise exception 'gate4a.invariant_auth_uid_in_wrapper: %', r.proname;
    end if;
    -- INV-3: no public wrapper body references public.current_user_*.
    if body ~* '\mpublic\.current_user_' or body ~* '\mcurrent_user_is_' or body ~* '\mcurrent_user_has_' then
      raise exception 'gate4a.invariant_current_user_helper_in_wrapper: %', r.proname;
    end if;

    -- INV-4 (mutations only): first arg is _actor_user_id uuid.
    if r.proname <> 'server_gate4a_request_default_list' then
      mutation_count := mutation_count + 1;
      if position('_actor_user_id uuid' in lower(args)) <> 1 then
        raise exception 'gate4a.invariant_first_arg: %(%)', r.proname, args;
      end if;
    end if;

    -- INV-5: every public wrapper has service_role-only EXECUTE
    -- (no grants to public/anon/authenticated remain).
    if exists (
      select 1
        from aclexplode(coalesce(p2.proacl, acldefault('f', p2.proowner))) ae
        join pg_proc p2 on p2.oid = r.oid
        join pg_roles g on g.oid = ae.grantee
       where ae.privilege_type = 'EXECUTE'
         and g.rolname in ('public','anon','authenticated','PUBLIC')
    ) then
      raise exception 'gate4a.invariant_grant_leak: %(%)', r.proname, args;
    end if;
  end loop;

  -- INV-6: at least the expected set of mutation wrappers exists.
  if mutation_count < 13 then
    raise exception 'gate4a.invariant_mutation_count: expected >=13 mutations, got %', mutation_count;
  end if;

  -- INV-7: every set-pref core RPC locks parent customer_requests
  --        BEFORE any DELETE/INSERT on its join table.
  for r in
    select p.proname, pg_get_functiondef(p.oid) as def
      from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'private'
       and p.proname in (
         '_internal_gate4a_request_set_areas',
         '_internal_gate4a_request_set_features',
         '_internal_gate4a_request_set_vocab_purposes',
         '_internal_gate4a_request_set_vocab_property_types',
         '_internal_gate4a_request_set_vocab_room_counts',
         '_internal_gate4a_request_set_vocab_floor_prefs',
         '_internal_gate4a_request_set_vocab_building_age_prefs')
  loop
    if position('for update' in lower(r.def)) = 0
       or position('customer_requests where id = _request_id for update' in lower(r.def)) = 0
    then
      raise exception 'gate4a.invariant_missing_parent_lock: %', r.proname;
    end if;
    -- Sanity: the FOR UPDATE must precede the first delete on a join table.
    if position('for update' in lower(r.def))
       > position('delete from public.customer_request_' in lower(r.def))
    then
      raise exception 'gate4a.invariant_lock_after_delete: %', r.proname;
    end if;
  end loop;

  -- INV-8: no Gate 4A core RPC body references auth.uid() / current_user_*.
  for r in
    select p.proname, pg_get_functiondef(p.oid) as def
      from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'private'
       and p.proname like '_internal_gate4a\_%' escape '\'
  loop
    if r.def ~* '\mauth\.uid\s*\(' then
      raise exception 'gate4a.invariant_auth_uid_in_core: %', r.proname;
    end if;
    if r.def ~* '\mpublic\.current_user_' or r.def ~* '\mcurrent_user_is_' or r.def ~* '\mcurrent_user_has_' then
      raise exception 'gate4a.invariant_current_user_helper_in_core: %', r.proname;
    end if;
  end loop;
end $$;
