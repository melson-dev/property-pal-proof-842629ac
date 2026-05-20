-- Gate 1 / 0001_extensions_and_schemas.sql (v5.3-adjusted)
create schema if not exists extensions;
create extension if not exists pgcrypto with schema extensions;

create schema if not exists private;

revoke all on schema private from public;
revoke all on schema private from anon, authenticated;

revoke create on schema public from public;
revoke create on schema public from anon, authenticated;

alter default privileges in schema public
  revoke execute on functions from public;
alter default privileges in schema public
  revoke execute on functions from anon, authenticated;

alter default privileges in schema private
  revoke execute on functions from public;
alter default privileges in schema private
  revoke execute on functions from anon, authenticated;