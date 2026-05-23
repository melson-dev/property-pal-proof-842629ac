#requires -Version 5.1
# Gate 2 post-apply read-only verification.
# Uses $env:DB_URL (must be set). Never prints DB_URL.

$ErrorActionPreference = 'Stop'

if (-not $env:DB_URL) {
  Write-Error 'DB_URL is not set in the current shell. Set $env:DB_URL before running.'
  exit 1
}

function Run-Check {
  param([string]$Title, [string]$Sql)
  Write-Host ''
  Write-Host "--- $Title ---"
  & psql $env:DB_URL -v ON_ERROR_STOP=1 -X -A -F ' | ' -P pager=off -c $Sql
  if ($LASTEXITCODE -ne 0) {
    Write-Error "Check failed: $Title"
    exit $LASTEXITCODE
  }
}

Run-Check 'Buckets exist with correct public flag (expect 4 rows; only public-assets public=t)' @"
select id, public
  from storage.buckets
 where id in ('property-photos','generated-documents','temp-uploads','public-assets')
 order by id;
"@

Run-Check 'Gate 2 public tables exist with RLS enabled (expect 3 rows, relrowsecurity=t)' @"
select relname, relrowsecurity
  from pg_class
 where relnamespace = 'public'::regnamespace
   and relname in ('app_events','storage_upload_intents','rate_limit_counters')
 order by relname;
"@

Run-Check 'app_events append-only triggers (expect app_events_no_update, app_events_no_delete)' @"
select tgname
  from pg_trigger
 where tgrelid = 'public.app_events'::regclass
   and not tgisinternal
 order by tgname;
"@

Run-Check 'Private helper functions exist (expect 4 rows)' @"
select n.nspname, p.proname
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'private'
   and p.proname in (
     '_internal_storage_workspace_id',
     '_internal_can_access_workspace_object',
     '_internal_rate_check',
     '_internal_app_events_append_only'
   )
 order by p.proname;
"@

Run-Check 'public.server_consume_rate_limit(uuid,text,int,int) exists' @"
select n.nspname, p.proname, pg_get_function_identity_arguments(p.oid) as args
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public'
   and p.proname = 'server_consume_rate_limit';
"@

Run-Check 'No client INSERT/UPDATE/DELETE policies on storage.objects for tenant buckets (expect 0 rows)' @"
select policyname, cmd
  from pg_policies
 where schemaname = 'storage'
   and tablename  = 'objects'
   and cmd in ('INSERT','UPDATE','DELETE')
   and (
        policyname ilike '%property_photos%'
     or policyname ilike '%generated_documents%'
     or policyname ilike '%temp_uploads%'
   );
"@

Run-Check 'Expected storage SELECT policies present' @"
select policyname, cmd
  from pg_policies
 where schemaname = 'storage'
   and tablename  = 'objects'
   and policyname in (
     'property_photos_select_member',
     'property_photos_select_platform_admin',
     'generated_documents_select_member',
     'generated_documents_select_platform_admin',
     'temp_uploads_select_member',
     'temp_uploads_select_platform_admin',
     'public_assets_select_all'
   )
 order by policyname;
"@

Write-Host ''
Write-Host '=== Gate 2 checks complete. Review output above against expectations. ==='
