-- REVIEW-ONLY. Do NOT copy to supabase/migrations/ yet.
-- Gate 3 / Sub-gate 3D — app_events.event_type CHECK extension
--
-- Strategy:
--   * Enforce that EXACTLY ONE existing CHECK constraint on `app_events.event_type`
--     is found, with the well-known Gate 2 name `app_events_event_type_check`.
--   * If zero or multiple matching CHECK constraints are found, abort with a typed
--     gate3 error (silent SELECT INTO picking one is forbidden — would silently
--     mask drift / accidental duplicate constraints).
--   * Drop that single named CHECK and recreate with Gate 2 + Gate 3 event values.

do $$
declare
  v_gate2_constraint constant text := 'app_events_event_type_check';
  v_match_count int;
  v_found_name text;
begin
  -- Count CHECK constraints on public.app_events that reference event_type.
  select count(*), max(c.conname)
  into v_match_count, v_found_name
  from pg_constraint c
  join pg_class    t on t.oid = c.conrelid
  join pg_namespace n on n.oid = t.relnamespace
  where n.nspname = 'public'
    and t.relname = 'app_events'
    and c.contype = 'c'
    and pg_get_constraintdef(c.oid) ilike '%event_type%';

  if v_match_count = 0 then
    raise exception 'gate3.app_events_check_missing: no CHECK constraint on event_type found'
      using errcode = 'P0001';
  end if;

  if v_match_count > 1 then
    raise exception 'gate3.app_events_check_ambiguous: % CHECK constraints reference event_type; expected exactly 1', v_match_count
      using errcode = 'P0001';
  end if;

  if v_found_name is distinct from v_gate2_constraint then
    raise exception 'gate3.app_events_check_name_drift: expected %, found %',
      v_gate2_constraint, v_found_name
      using errcode = 'P0001';
  end if;

  -- Drop the existing named CHECK, recreate with the extended value set.
  execute format('alter table public.app_events drop constraint %I', v_found_name);

  execute $sql$
    alter table public.app_events
      add constraint app_events_event_type_check check (event_type in (
        -- Gate 2 events (verbatim from Gate 2 server fn EventType union, see
        -- src/lib/app-events.server.ts METADATA_ALLOWLIST keys).
        'storage.upload_init',
        'storage.signed_url_issued',
        'storage.upload_validated',
        'storage.delete',
        'storage.cleanup_temp',
        -- Gate 3 contact events
        'contact.created',
        'contact.updated',
        'contact.trashed',
        'contact.restored',
        -- Gate 3 customer events
        'customer.created',
        'customer.updated',
        'customer.status_changed',
        'customer.assigned',
        'customer.trashed',
        'customer.restored'
      ))
  $sql$;
END;
$$;

-- NOTE: PII-safe metadata is enforced at the application layer (server fns / RPCs).
-- The database does not introspect jsonb metadata content; test T78 scans it.
--
-- NOTE on idempotency: this migration is idempotent only on the matching pre-state.
-- After successful apply, the CHECK still has the Gate 2 name; re-running drops and
-- recreates it identically. If a partial failure leaves no CHECK at all, the second
-- run aborts with `gate3.app_events_check_missing` and must be inspected manually.
