-- 0012_gate2_storage_policies.sql  (REVIEW-ONLY, NOT APPLIED)
--
-- storage.objects RLS posture for Gate 2.
-- Tenant buckets: SELECT-only for members, plus metadata-SELECT for platform
-- admin. NO client INSERT/UPDATE/DELETE policies. All writes flow through
-- service-role server functions.
-- public-assets: SELECT for anon + authenticated. No client writes.
-- See .lovable/plan.md §5, §3.

-- NOTE: storage.objects RLS is enabled by Supabase by default. We intentionally
-- do NOT run `alter table storage.objects enable row level security;` here
-- because the migration role is not the owner of storage.objects in managed
-- Supabase. The Gate 2 test T71 verifies relrowsecurity = true post-apply.

-- ============== property-photos ==============
drop policy if exists property_photos_select_member on storage.objects;
create policy property_photos_select_member
  on storage.objects
  for select
  to authenticated
  using (
    bucket_id = 'property-photos'
    and private._internal_can_access_workspace_object(name)
  );

drop policy if exists property_photos_select_platform_admin on storage.objects;
create policy property_photos_select_platform_admin
  on storage.objects
  for select
  to authenticated
  using (
    bucket_id = 'property-photos'
    and public.current_user_is_platform_admin()
  );

-- ============== generated-documents ==============
drop policy if exists generated_documents_select_member on storage.objects;
create policy generated_documents_select_member
  on storage.objects
  for select
  to authenticated
  using (
    bucket_id = 'generated-documents'
    and private._internal_can_access_workspace_object(name)
  );

drop policy if exists generated_documents_select_platform_admin on storage.objects;
create policy generated_documents_select_platform_admin
  on storage.objects
  for select
  to authenticated
  using (
    bucket_id = 'generated-documents'
    and public.current_user_is_platform_admin()
  );

-- ============== temp-uploads ==============
-- Member SELECT on temp-uploads metadata is allowed at the storage.objects
-- layer (so .list() and admin tools work), but the actor-bound restriction
-- for signed read URLs is enforced in the server fn (storage.signedReadUrl),
-- not in storage.objects RLS. See server-function contract docs.
drop policy if exists temp_uploads_select_member on storage.objects;
create policy temp_uploads_select_member
  on storage.objects
  for select
  to authenticated
  using (
    bucket_id = 'temp-uploads'
    and private._internal_can_access_workspace_object(name)
  );

drop policy if exists temp_uploads_select_platform_admin on storage.objects;
create policy temp_uploads_select_platform_admin
  on storage.objects
  for select
  to authenticated
  using (
    bucket_id = 'temp-uploads'
    and public.current_user_is_platform_admin()
  );

-- ============== public-assets ==============
drop policy if exists public_assets_select_all on storage.objects;
create policy public_assets_select_all
  on storage.objects
  for select
  to anon, authenticated
  using (bucket_id = 'public-assets');

-- NOTE: no INSERT/UPDATE/DELETE policies on any of these buckets are created
-- in Gate 2. Service-role bypasses RLS and is the only writer.
