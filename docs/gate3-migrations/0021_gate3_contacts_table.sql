-- REVIEW-ONLY. Do NOT copy to supabase/migrations/ yet.
-- Gate 3 / Sub-gate 3A — public.contacts table

create table if not exists public.contacts (
  id                   uuid primary key default extensions.gen_random_uuid(),
  workspace_id         uuid not null references public.workspaces(id) on delete restrict,
  kind                 public.contact_kind not null default 'person',
  display_name         text not null,                       -- DB-computed by trigger (see 0025)
  first_name           text,
  last_name            text,
  company_name         text,
  primary_email        extensions.citext,                   -- fallback path: text + normalized column, decided BEFORE apply
  primary_phone_e164   text,
  primary_phone_raw    text,
  search_tsv           tsvector,                            -- trigger-populated
  search_normalized    text,                                -- trigger-populated (Turkish-fold)
  created_at           timestamptz not null default now(),
  updated_at           timestamptz not null default now(),
  created_by           uuid not null,
  updated_by           uuid not null,
  deleted_at           timestamptz,
  deleted_by           uuid,
  purge_after          timestamptz,

  -- CHECK constraints (immutable expressions only)
  constraint contacts_display_name_len_chk
    check (length(display_name) between 1 and 200),
  constraint contacts_first_name_len_chk
    check (first_name is null or length(first_name) <= 100),
  constraint contacts_last_name_len_chk
    check (last_name is null or length(last_name) <= 100),
  constraint contacts_company_name_len_chk
    check (company_name is null or length(company_name) <= 200),
  constraint contacts_primary_email_fmt_chk
    check (primary_email is null
           or (primary_email)::text ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  constraint contacts_primary_phone_e164_chk
    check (primary_phone_e164 is null
           or primary_phone_e164 ~ '^\+[1-9]\d{6,14}$'),
  constraint contacts_primary_phone_raw_len_chk
    check (primary_phone_raw is null or length(primary_phone_raw) <= 64),
  constraint contacts_kind_person_chk
    check (kind <> 'person'
           or company_name is not null
           or first_name is not null
           or last_name is not null),
  constraint contacts_kind_company_chk
    check (kind <> 'company' or company_name is not null)
);

-- NOTE: contacts.notes is intentionally absent. Notes live in a future gate.
-- NOTE: purge_after > deleted_at is validated by a trigger (not a CHECK), since
--       both columns can change together and CHECKs must be immutable.
-- NOTE: No UNIQUE on email/phone — CRM duplicates are legitimate.

comment on table public.contacts is
  'Gate 3 canonical person/company record. PII source of truth. Mutations only via service_role RPCs.';
