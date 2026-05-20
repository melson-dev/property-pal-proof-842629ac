-- 0010_gate2_storage_buckets.sql  (REVIEW-ONLY, NOT APPLIED)
--
-- Gate 2: create storage buckets with explicit privacy, MIME allow-lists, and
-- size caps. Only `public-assets` is public. All tenant buckets are private.
-- See .lovable/plan.md §1 and docs/gate2-migrations/README.md.
--
-- IMPORTANT (Codex clarification): temp-uploads is STAGING ONLY.
-- It is not a final workspace document or property photo store, and Gate 2
-- has no promotion flow. Validated temp objects remain temp objects.

-- property-photos: private CRM property images.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'property-photos',
  'property-photos',
  false,
  15 * 1024 * 1024,
  array['image/jpeg','image/png','image/webp','image/heic','image/heif']
)
on conflict (id) do update
  set public = excluded.public,
      file_size_limit = excluded.file_size_limit,
      allowed_mime_types = excluded.allowed_mime_types;

-- generated-documents: private, future server-generated PDFs only.
-- No client write path exists for this bucket in Gate 2 (or ever directly).
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'generated-documents',
  'generated-documents',
  false,
  25 * 1024 * 1024,
  array['application/pdf']
)
on conflict (id) do update
  set public = excluded.public,
      file_size_limit = excluded.file_size_limit,
      allowed_mime_types = excluded.allowed_mime_types;

-- temp-uploads: private STAGING bucket. The ONLY bucket clients can write to in
-- Gate 2, exclusively via signed-upload URLs issued by storage.uploadInit
-- with target_kind='workspace_temp_upload'.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'temp-uploads',
  'temp-uploads',
  false,
  25 * 1024 * 1024,
  array[
    'image/jpeg','image/png','image/webp','image/heic','image/heif',
    'application/pdf'
  ]
)
on conflict (id) do update
  set public = excluded.public,
      file_size_limit = excluded.file_size_limit,
      allowed_mime_types = excluded.allowed_mime_types;

-- public-assets: the ONLY public bucket. Marketing/app static assets only.
-- Never holds tenant data. No tenant write path.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'public-assets',
  'public-assets',
  true,
  5 * 1024 * 1024,
  array['image/jpeg','image/png','image/webp','image/svg+xml','font/woff2','text/css']
)
on conflict (id) do update
  set public = excluded.public,
      file_size_limit = excluded.file_size_limit,
      allowed_mime_types = excluded.allowed_mime_types;

-- Post-apply assertion (informational; the test suite enforces this via T57):
--   select id, public from storage.buckets
--    where id in ('property-photos','generated-documents','temp-uploads','public-assets')
--    order by id;
--   Expected: only 'public-assets'.public = true.
