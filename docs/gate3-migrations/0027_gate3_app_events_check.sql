-- REVIEW-ONLY. Do NOT copy to supabase/migrations/ yet.
-- Gate 3 / Sub-gate 3D — app_events event_type CHECK extension
--
-- Strategy: explicit named DROP + CREATE, with name-drift assertion. If the existing
-- constraint name differs from 'app_events_event_type_check' (the Gate 2 name), abort
-- instead of silently creating a second CHECK.

do $$
declare
  v_gate2_constraint constant text := 'app_events_event_type_check';
  v_found_name text;
begin
  -- Find the current CHECK on event_type. There must be exactly one and it must
  -- be the well-known Gate 2 name.
  select c.conname into v_found_name
  from pg_constraint c
  join pg_class t on t.oid = c.conrelid
  join pg_namespace n on n.oid = t.relnamespace
  where n.nspname = 'public'
    and t.relname = 'app_events'
    and c.contype = 'c'
    and pg_get_constraintdef(c.oid) ilike '%event_type%';

  if v_found_name is null then
    raise exception 'gate3.app_events_check_missing: no CHECK constraint on event_type found';
  end if;

  if v_found_name <> v_gate2_constraint then
    raise exception 'gate3.app_events_check_name_drift: expected %, found %',
      v_gate2_constraint, v_found_name;
  end if;

  -- Drop the existing named CHECK, recreate with the extended value set.
  execute format('alter table public.app_events drop constraint %I', v_found_name);

  execute $sql$
    alter table public.app_events
      add constraint app_events_event_type_check check (event_type in (
        -- Gate 2 events (preserved verbatim; update this list if Gate 2 changes)
        'storage.upload.init',
        'storage.upload.commit',
        'storage.upload.temp.deleted',
        'storage.signed_url.read',
        'storage.signed_url.write',
        'storage.cleanup.temp',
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
end $$;

-- NOTE: This migration is idempotent only on the matching pre-state. If re-run after
-- success, the CHECK already includes the Gate 3 values and the inner drop/recreate
-- still produces the same final state (the drift assertion still passes because the
-- name is unchanged). If re-run after partial failure, the operator must inspect.

-- NOTE: PII-safe metadata is enforced at the application layer (server fns / RPCs).
-- The database does not introspect jsonb metadata content; test T78 scans it.
