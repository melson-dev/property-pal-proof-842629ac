-- REVIEW-ONLY. Do NOT copy into supabase/migrations/.
-- Gate 4A — final invariant assertions. Every public.server_gate4a_*
-- wrapper was already REVOKEd + GRANTed in 0056_gate4a_rpc_public_wrappers.sql
-- (immediate revoke pattern). This file:
--   * Re-asserts the REVOKE/GRANT contract (idempotent, no-op if already safe).
--   * Performs all SQL-contract invariants in a single DO block. If 0057
--     fails to apply, wrappers are STILL safe because the immediate
--     REVOKE in 0056 already locked them down before this file runs.
--
-- All blocks use `END;` then `$$;`. No `END $$;` form remains anywhere
-- in the Gate 4A RPC pack.

-- ===== Idempotent re-REVOKE / re-GRANT =====================================
-- Belt-and-braces. Safe to run repeatedly.
-- (no inner BEGIN; consolidated migration owns the single outer txn)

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
end;
$$;

-- ===== Apply-time invariants ===============================================
-- Asserts the Gate 4A SQL contract. Raises gate4a.invariant_* on violation.
-- Mutations are every public.server_gate4a_request_* EXCEPT the read RPC
-- server_gate4a_request_default_list.
--
-- Counts:
--   * total public.server_gate4a_* wrappers = 14
--     - 13 mutations
--     - 1 default_list (read)
do $$
declare
  r record;
  body text;
  args text;
  rettype text;
  mutation_count int := 0;
  wrapper_count  int := 0;
  bad_grant      int;
begin
  for r in
    select p.oid,
           p.proname,
           p.proacl,
           p.proowner,
           p.prosecdef,
           pg_get_functiondef(p.oid)              as def,
           pg_get_function_identity_arguments(p.oid) as args,
           t.typname                              as rettype
      from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
      join pg_type      t on t.oid = p.prorettype
     where n.nspname = 'public'
       and p.proname like 'server_gate4a\_%' escape '\'
  loop
    wrapper_count := wrapper_count + 1;
    body := r.def;
    args := r.args;
    rettype := r.rettype;

    -- INV-1: every public wrapper returns jsonb.
    if rettype <> 'jsonb' then
      raise exception 'gate4a.invariant_return_type: %(%): %', r.proname, args, rettype;
    end if;

    -- INV-2: every public wrapper is SECURITY DEFINER.
    if not r.prosecdef then
      raise exception 'gate4a.invariant_not_security_definer: %', r.proname;
    end if;

    -- INV-3: every SECURITY DEFINER function has search_path = ''.
    -- proconfig stores per-function GUC overrides as text[] of "key=value".
    if not exists (
      select 1
        from pg_proc p2
        where p2.oid = r.oid
          and 'search_path=' = any(
            coalesce(
              (select array_agg(split_part(c, '=', 1) || '=') from unnest(p2.proconfig) c),
              '{}'::text[]
            )
          )
          and 'search_path=' = any(
            coalesce(
              (select array_agg(split_part(c, '=', 1) || '=') from unnest(p2.proconfig) c
                where c in ('search_path=', 'search_path=""', 'search_path=''''')),
              '{}'::text[]
            )
          )
    ) then
      -- More direct fallback check: proconfig must literally contain
      -- search_path set to empty.
      if not (
        select coalesce(bool_or(c = 'search_path=' or c = 'search_path=""' or c = 'search_path='''''), false)
          from pg_proc p2, unnest(p2.proconfig) c
         where p2.oid = r.oid
      ) then
        raise exception 'gate4a.invariant_search_path_not_empty: %(%) proconfig=%',
          r.proname, args, (select p2.proconfig from pg_proc p2 where p2.oid = r.oid);
      end if;
    end if;

    -- INV-4: no public wrapper body references auth.uid().
    if body ~* '\mauth\.uid\s*\(' then
      raise exception 'gate4a.invariant_auth_uid_in_wrapper: %', r.proname;
    end if;
    -- INV-5: no public wrapper body references public.current_user_*.
    if body ~* '\mpublic\.current_user_' or body ~* '\mcurrent_user_is_' or body ~* '\mcurrent_user_has_' then
      raise exception 'gate4a.invariant_current_user_helper_in_wrapper: %', r.proname;
    end if;

    -- INV-6 (mutations only): first arg is _actor_user_id uuid.
    if r.proname <> 'server_gate4a_request_default_list' then
      mutation_count := mutation_count + 1;
      if position('_actor_user_id uuid' in lower(args)) <> 1 then
        raise exception 'gate4a.invariant_first_arg: %(%)', r.proname, args;
      end if;
    end if;

    -- INV-7: service_role-only EXECUTE.
    -- Detect ALL of:
    --   * PUBLIC grants (aclexplode reports grantee oid 0)
    --   * anon / authenticated grants (resolved via pg_roles)
    -- and reject. Verifies service_role has EXECUTE.
    select count(*) into bad_grant
      from pg_proc p2
      cross join lateral aclexplode(
        coalesce(p2.proacl, acldefault('f', p2.proowner))
      ) ae
      left join pg_roles g on g.oid = ae.grantee
     where p2.oid = r.oid
       and ae.privilege_type = 'EXECUTE'
       and (
         ae.grantee = 0
         or g.rolname in ('anon', 'authenticated')
       );
    if bad_grant > 0 then
      raise exception 'gate4a.invariant_grant_leak: %(%)', r.proname, args;
    end if;

    if not exists (
      select 1
        from pg_proc p2
        cross join lateral aclexplode(
          coalesce(p2.proacl, acldefault('f', p2.proowner))
        ) ae
        join pg_roles g on g.oid = ae.grantee
       where p2.oid = r.oid
         and ae.privilege_type = 'EXECUTE'
         and g.rolname = 'service_role'
    ) then
      raise exception 'gate4a.invariant_service_role_missing: %(%)', r.proname, args;
    end if;
  end loop;

  -- INV-8: exact wrapper counts.
  if wrapper_count <> 14 then
    raise exception 'gate4a.invariant_wrapper_count: expected 14, got %', wrapper_count;
  end if;
  if mutation_count <> 13 then
    raise exception 'gate4a.invariant_mutation_count: expected 13 mutations, got %', mutation_count;
  end if;

  -- INV-9: every set-pref core RPC locks parent customer_requests
  --        BEFORE any DELETE/INSERT on its join table; and uses NO
  --        CREATE TEMP TABLE.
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
    if position('for update' in lower(r.def))
       > position('delete from public.customer_request_' in lower(r.def))
    then
      raise exception 'gate4a.invariant_lock_after_delete: %', r.proname;
    end if;
    if r.def ~* '\mcreate\s+temp\s+table\m' then
      raise exception 'gate4a.invariant_temp_table_used: %', r.proname;
    end if;
  end loop;

  -- INV-10: no Gate 4A core RPC body references auth.uid() / current_user_*.
  for r in
    select p.proname, p.prosecdef, pg_get_functiondef(p.oid) as def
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
    if r.def ~* '\mcreate\s+temp\s+table\m' then
      raise exception 'gate4a.invariant_temp_table_in_core: %', r.proname;
    end if;
    -- All core private fns must also be SECURITY DEFINER with empty search_path.
    if r.prosecdef then
      if not (
        select coalesce(bool_or(c = 'search_path=' or c = 'search_path=""' or c = 'search_path='''''), false)
          from pg_proc p2, unnest(p2.proconfig) c
         where p2.proname = r.proname
           and p2.pronamespace = 'private'::regnamespace
      ) then
        raise exception 'gate4a.invariant_core_search_path_not_empty: %', r.proname;
      end if;
    end if;
  end loop;

  -- INV-11: no public.iso_currency_code remains in any wrapper or core fn.
  for r in
    select p.proname, pg_get_functiondef(p.oid) as def
      from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where (n.nspname = 'public'  and p.proname like 'server_gate4a\_%' escape '\')
        or (n.nspname = 'private' and p.proname like '_internal_gate4a\_%' escape '\')
        or (n.nspname = 'private' and p.proname like '_gate4a\_%' escape '\')
  loop
    if r.def ~* 'iso_currency_code' then
      raise exception 'gate4a.invariant_iso_currency_code_drift: %', r.proname;
    end if;
  end loop;
end;
$$;

-- ===== INV-12 .. INV-16: exact-set & helper-signature invariants ===========
do $$
declare
  expected_public  text[] := array[
    'server_gate4a_request_create',
    'server_gate4a_request_update',
    'server_gate4a_request_set_status',
    'server_gate4a_request_set_visibility',
    'server_gate4a_request_trash',
    'server_gate4a_request_restore',
    'server_gate4a_request_set_areas',
    'server_gate4a_request_set_features',
    'server_gate4a_request_set_vocab_purposes',
    'server_gate4a_request_set_vocab_property_types',
    'server_gate4a_request_set_vocab_room_counts',
    'server_gate4a_request_set_vocab_floor_prefs',
    'server_gate4a_request_set_vocab_building_age_prefs',
    'server_gate4a_request_default_list'
  ];
  expected_private text[] := array[
    '_internal_gate4a_request_create',
    '_internal_gate4a_request_update',
    '_internal_gate4a_request_set_status',
    '_internal_gate4a_request_set_visibility',
    '_internal_gate4a_request_trash',
    '_internal_gate4a_request_restore',
    '_internal_gate4a_request_set_areas',
    '_internal_gate4a_request_set_features',
    '_internal_gate4a_request_set_vocab_purposes',
    '_internal_gate4a_request_set_vocab_property_types',
    '_internal_gate4a_request_set_vocab_room_counts',
    '_internal_gate4a_request_set_vocab_floor_prefs',
    '_internal_gate4a_request_set_vocab_building_age_prefs'
  ];
  actual_public  text[];
  actual_private text[];
  missing text[];
  extra   text[];
  bad     text;
begin
  -- INV-12: exact public.server_gate4a_* name set.
  select coalesce(array_agg(p.proname order by p.proname), '{}') into actual_public
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname like 'server_gate4a\_%' escape '\';

  select coalesce(array_agg(x order by x), '{}') into missing
    from unnest(expected_public) x where x <> all(actual_public);
  select coalesce(array_agg(x order by x), '{}') into extra
    from unnest(actual_public) x where x <> all(expected_public);
  if array_length(missing, 1) is not null then
    raise exception 'gate4a.invariant_public_wrapper_missing: %', missing;
  end if;
  if array_length(extra, 1) is not null then
    raise exception 'gate4a.invariant_public_wrapper_extra: %', extra;
  end if;

  -- INV-13: exact private._internal_gate4a_request_* name set.
  select coalesce(array_agg(p.proname order by p.proname), '{}') into actual_private
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'private' and p.proname like '_internal_gate4a_request\_%' escape '\';

  select coalesce(array_agg(x order by x), '{}') into missing
    from unnest(expected_private) x where x <> all(actual_private);
  select coalesce(array_agg(x order by x), '{}') into extra
    from unnest(actual_private) x where x <> all(expected_private);
  if array_length(missing, 1) is not null then
    raise exception 'gate4a.invariant_private_core_missing: %', missing;
  end if;
  if array_length(extra, 1) is not null then
    raise exception 'gate4a.invariant_private_core_extra: %', extra;
  end if;

  -- INV-14: Gate 1 workspace membership helper exists with exact
  -- signature (_workspace_id uuid, _user_id uuid). Resolved via
  -- to_regprocedure so a typo or signature drift fails apply.
  if to_regprocedure('private._internal_is_workspace_member(uuid, uuid)') is null then
    raise exception 'gate4a.invariant_membership_helper_missing';
  end if;

  -- INV-17: Catalog-based argument NAME and ORDER assertion for the
  -- Gate 1 membership helper. INV-14 above proves the (uuid, uuid)
  -- signature exists; because both args are uuid, signature shape alone
  -- cannot prove order. pg_get_function_arguments() returns the canonical
  -- parameter list including names. The Gate 1 contract is exactly
  -- (_workspace_id uuid, _user_id uuid) — any other order or rename
  -- aborts apply.
  declare _helper_args text;
  begin
    select pg_get_function_arguments(
             to_regprocedure('private._internal_is_workspace_member(uuid, uuid)'))
      into _helper_args;
    if lower(regexp_replace(_helper_args, '\s+', ' ', 'g'))
       <> '_workspace_id uuid, _user_id uuid' then
      raise exception 'gate4a.invariant_membership_helper_arg_order: got [%]', _helper_args;
    end if;
  end;

  -- INV-15: catalog-based SECURITY DEFINER + search_path = '' check for
  -- every Gate 4A function. proconfig is text[] of "key=value" entries.
  -- PostgreSQL stores an empty search_path as the literal entry
  -- 'search_path=""'. We accept only that form (or the bare 'search_path='
  -- fallback some PG versions emit). We REJECT any value containing the
  -- substring 'public' or 'private' to catch drift like
  -- 'search_path=public, private'.
  for bad in
    select n.nspname || '.' || p.proname
      from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
     where (
            (n.nspname = 'public'  and p.proname like 'server_gate4a\_%'       escape '\')
         or (n.nspname = 'private' and p.proname like '_internal_gate4a\_%'    escape '\')
         or (n.nspname = 'private' and p.proname like '_gate4a\_%'             escape '\')
           )
       and p.prosecdef = true
       and (
         p.proconfig is null
         or not exists (
           select 1 from unnest(p.proconfig) c
            where c in ('search_path=', 'search_path=""', 'search_path='''''')
         )
         or exists (
           select 1 from unnest(p.proconfig) c
            where c like 'search_path=%'
              and (lower(c) like '%public%' or lower(c) like '%private%')
         )
       )
  loop
    raise exception 'gate4a.invariant_proconfig_search_path: %', bad;
  end loop;

  -- INV-16: Gate 4A is forbidden from persisting sentinel metadata to
  -- app_events. This is enforced by the server-fn layer (see 0059), but
  -- this DO block documents the contract for SQL reviewers:
  --   * metadata.no_op is a transient server-fn control signal only.
  --   * metadata.slug_redacted is never emitted because set_status
  --     rejects unknown slugs at the RPC layer.
  -- Runtime test G4A-EV-NoOp / G4A-EV-NoRedact assert no
  -- app_events.metadata row contains either key.
end;
$$;

-- (no inner COMMIT; consolidated migration owns the single outer txn)
