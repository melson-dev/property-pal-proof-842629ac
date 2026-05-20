-- Gate 1 / 0008_grants.sql
-- v5.3-adjusted (review-only)
--
-- Minimal table-level grants so RLS policies can take effect. (RLS does
-- not bypass GRANT — both must allow the operation.) anon gets nothing.

grant select                       on public.profiles              to authenticated;
grant update (display_name, locale, timezone)
                                   on public.profiles              to authenticated;

grant select                       on public.workspaces            to authenticated;
grant update (name, currency, locale, timezone)
                                   on public.workspaces            to authenticated;

grant select                       on public.workspace_members     to authenticated;

grant select                       on public.platform_admins       to authenticated;

grant select                       on public.platform_admin_audit  to authenticated;
