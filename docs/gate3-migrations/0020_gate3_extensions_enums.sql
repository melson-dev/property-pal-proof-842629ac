-- REVIEW-ONLY. Do NOT copy to supabase/migrations/ yet.
-- Gate 3 / Sub-gate 3A — Extensions + Enums

-- 1. Extensions in `extensions` schema (Supabase convention).
create extension if not exists citext   with schema extensions;
create extension if not exists pg_trgm  with schema extensions;

-- 2. Enums (idempotent guarded).
do $$ begin
  if not exists (select 1 from pg_type where typname = 'contact_kind') then
    create type public.contact_kind as enum ('person', 'company');
  end if;
end $$;

do $$ begin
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
end $$;

do $$ begin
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
end $$;

do $$ begin
  if not exists (select 1 from pg_type where typname = 'trash_reason') then
    create type public.trash_reason as enum (
      'user_request',
      'duplicate',
      'mistake',
      'not_relevant',
      'other'
    );
  end if;
end $$;

-- NOTE: 'archived' is intentionally absent from customer_status (trash covers it).
-- NOTE: 'merge' is intentionally absent from trash_reason (merge is a future feature).
