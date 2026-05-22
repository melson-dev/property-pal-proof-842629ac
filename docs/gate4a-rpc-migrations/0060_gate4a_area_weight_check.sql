-- REVIEW-ONLY. Do NOT copy into supabase/migrations/.
-- Gate 4A — DB-level backstop for area weight range.
--
-- The RPC layer (private._internal_gate4a_request_set_areas) already
-- rejects weights outside 0..100 with gate4a.area_weight_out_of_range.
-- This file adds a NAMED CHECK constraint at the table level so that
-- ANY write path (including direct service-role SQL, future RPCs, or
-- accidental DML bypassing the wrapper) is bounded by the same range.
--
-- Constraint name is fixed so we can detect/skip if it already exists.
-- Apply atomically. If the constraint already exists with the same name
-- and definition, this is a no-op.

-- (no inner BEGIN; consolidated migration owns the single outer txn)

do $$
declare
  _has_constraint boolean;
  _existing_def   text;
  _is_validated   boolean;
begin
  select exists (
    select 1
      from pg_constraint c
      join pg_class      t on t.oid = c.conrelid
      join pg_namespace  n on n.oid = t.relnamespace
     where n.nspname = 'public'
       and t.relname = 'customer_request_areas_preferred'
       and c.conname = 'customer_request_areas_preferred_weight_range_chk'
  ) into _has_constraint;

  if _has_constraint then
    select pg_get_constraintdef(c.oid), c.convalidated
      into _existing_def, _is_validated
      from pg_constraint c
      join pg_class      t on t.oid = c.conrelid
      join pg_namespace  n on n.oid = t.relnamespace
     where n.nspname = 'public'
       and t.relname = 'customer_request_areas_preferred'
       and c.conname = 'customer_request_areas_preferred_weight_range_chk';

    -- Assert the existing constraint matches the intended definition.
    if position('weight' in lower(_existing_def)) = 0
       or position('0' in _existing_def) = 0
       or position('100' in _existing_def) = 0
    then
      raise exception 'gate4a.invariant_weight_check_drift: existing definition = %', _existing_def;
    end if;

    -- A NOT VALID constraint silently lets pre-existing bad rows survive
    -- and provides no real backstop. Abort with a typed error so the
    -- operator either runs `VALIDATE CONSTRAINT` first or drops + recreates.
    if not _is_validated then
      raise exception 'gate4a.invariant_weight_check_not_validated: constraint exists but convalidated = false';
    end if;
  else
    alter table public.customer_request_areas_preferred
      add constraint customer_request_areas_preferred_weight_range_chk
      check (weight between 0 and 100);
  end if;
end;
$$;

-- (no inner COMMIT; consolidated migration owns the single outer txn)
