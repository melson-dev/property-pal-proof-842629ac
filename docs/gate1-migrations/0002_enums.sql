-- Gate 1 / 0002_enums.sql
-- v5.3-adjusted (review-only)

do $$ begin
  create type public.workspace_role as enum ('viewer', 'agent', 'admin', 'owner');
exception when duplicate_object then null; end $$;

do $$ begin
  create type public.platform_admin_audit_action as enum ('granted', 'revoked', 'seeded');
exception when duplicate_object then null; end $$;
