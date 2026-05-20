-- Gate 1 / 0001_extensions_and_schemas.sql
-- v5.3-adjusted (review-only; not yet applied)
--
-- Purpose:
--   * Install pgcrypto into a dedicated `extensions` schema.
--   * Create `private` schema for internal helpers / triggers.
--   * Lock down default privileges on `public` and `private`.
--   * Optional hardening: revoke CREATE on `public` from clients.
--
-- Notes:
--   * `ALTER DEFAULT PRIVILEGES` only affects objects created by the role
--     that runs this statement. Future migrations run by other roles may
--     need their own ALTER DEFAULT PRIVILEGES, or FOR ROLE <other>.

create schema if not exists extensions;
create extension if not exists pgcrypto with schema extensions;

create schema if not exists private;

-- Lock private from anon/authenticated entirely.
revoke all on schema private from public;
revoke all on schema private from anon, authenticated;

-- Optional hardening: forbid clients from creating objects in public.
revoke create on schema public from public;
revoke create on schema public from anon, authenticated;

-- Default privileges: future functions in public/private must NOT be
-- executable by public/anon/authenticated unless explicitly granted.
alter default privileges in schema public
  revoke execute on functions from public;
alter default privileges in schema public
  revoke execute on functions from anon, authenticated;

alter default privileges in schema private
  revoke execute on functions from public;
alter default privileges in schema private
  revoke execute on functions from anon, authenticated;
