-- REVIEW-ONLY. Do NOT copy to supabase/migrations/ yet.
-- Gate 3 / Sub-gate 3A — Extensions + Enums

-- 1. Extensions in `extensions` schema (Supabase convention).
create extension if not exists citext   with schema extensions;
create extension if not exists pg_trgm  with schema extensions;

-- 1a. Hard-fail if either extension is installed in a non-`extensions` schema.
-- `create extension if not exists` does NOT move an existing extension between
-- schemas; if a prior install placed it in `public` (or elsewhere), every later
-- reference like `extensions.citext` / `extensions.gen_random_uuid` resolves
-- against an empty namespace and breaks types/operators silently.
do $$
begin
  if not exists (
    select 1
    from pg_extension e
    join pg_namespace n on n.oid = e.extnamespace
    where e.extname = 'citext' and n.nspname = 'extensions'
  ) then
    raise exception 'gate3.extension_schema_mismatch: citext must live in schema `extensions`'
      using errcode = 'P0001';
  end if;

  if not exists (
    select 1
    from pg_extension e
    join pg_namespace n on n.oid = e.extnamespace
    where e.extname = 'pg_trgm' and n.nspname = 'extensions'
  ) then
    raise exception 'gate3.extension_schema_mismatch: pg_trgm must live in schema `extensions`'
      using errcode = 'P0001';
  end if;
END;
$$;

-- 2. Enums (idempotent guarded).
do $$
begin
  if not exists (select 1 from pg_type where typname = 'contact_kind') then
    create type public.contact_kind as enum ('person', 'company');
  end if;
END;
$$;

do $$
begin
  if not exists (select 1 from pg_type where typname = 'customer_status') then
    create type public.customer_status as enum (
      'lead_new',
      'contacted',
      'qualified',
      'proposal',
      'negotiation',
      'won',
      'lost',
      'inactive'
    );
  end if;
END;
$$;

do $$
begin
  if not exists (select 1 from pg_type where typname = 'customer_source') then
    create type public.customer_source as enum (
      'unknown',
      'manual',
      'website_form',
      'referral',
      'phone_inbound',
      'walk_in',
      'import',
      'marketplace',
      'social_media',
      'partner'
    );
  end if;
END;
$$;

do $$
begin
  if not exists (select 1 from pg_type where typname = 'trash_reason') then
    create type public.trash_reason as enum (
      'user_request',
      'duplicate',
      'mistake',
      'not_relevant',
      'other'
    );
  end if;
END;
$$;

-- NOTE: 'archived' is intentionally absent from customer_status (trash covers it).
-- NOTE: 'merge' is intentionally absent from trash_reason (merge is a future feature).
-- NOTE: Every DO block in Gate 3 migrations terminates with an explicit `END;`
-- followed by `$$;` on the next line. This is the style Codex enforces; the
-- SQL parseability smoke test (T102) scans for `^end \$\$;` and fails the build.
