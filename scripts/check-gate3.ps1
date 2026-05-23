# scripts/check-gate3.ps1
# Read-only Gate 3 post-apply verification. Never prints $env:DB_URL.
# Each check runs as a single SELECT and compares row count / values.

$ErrorActionPreference = 'Stop'

if (-not $env:DB_URL) {
  Write-Error 'DB_URL is not set. Set $env:DB_URL to your proof DB connection string and re-run.'
  exit 1
}

function Run-Check {
  param(
    [Parameter(Mandatory=$true)][string]$Label,
    [Parameter(Mandatory=$true)][string]$Sql,
    [int]$ExpectedMinRows = 1,
    [Nullable[int]]$ExpectedExactRows = $null
  )
  Write-Host ""
  Write-Host "== $Label =="
  $out = & psql "$env:DB_URL" -X -A -F ' | ' -v ON_ERROR_STOP=1 -c $Sql
  if ($LASTEXITCODE -ne 0) {
    Write-Error "psql failed on check: $Label"
    exit $LASTEXITCODE
  }
  $lines = @($out | Where-Object { $_ -and $_ -notmatch '^\(\d+ rows?\)$' })
  # Drop the header row (psql -A still emits a header line first).
  $dataLines = if ($lines.Count -ge 1) { $lines[1..($lines.Count - 1)] } else { @() }
  $rowCount = $dataLines.Count
  foreach ($l in $dataLines) { Write-Host "  $l" }
  if ($ExpectedExactRows -ne $null) {
    if ($rowCount -ne $ExpectedExactRows) {
      Write-Error "FAIL: $Label — expected exactly $ExpectedExactRows row(s), got $rowCount"
      exit 1
    }
  } elseif ($rowCount -lt $ExpectedMinRows) {
    Write-Error "FAIL: $Label — expected at least $ExpectedMinRows row(s), got $rowCount"
    exit 1
  }
  Write-Host "OK: $Label ($rowCount row(s))"
}

# 1) Extensions citext + pg_trgm live in `extensions` schema
Run-Check 'Extensions citext + pg_trgm in schema `extensions` (expect 2 rows)' @"
select e.extname, n.nspname
  from pg_extension e
  join pg_namespace n on n.oid = e.extnamespace
 where e.extname in ('citext','pg_trgm')
   and n.nspname = 'extensions'
 order by e.extname;
"@ -ExpectedExactRows 2

# 2) Tables contacts + customers exist with RLS enabled
Run-Check 'public.contacts + public.customers exist with RLS enabled (expect 2 rows, both t)' @"
select c.relname, c.relrowsecurity
  from pg_class c
  join pg_namespace n on n.oid = c.relnamespace
 where n.nspname = 'public'
   and c.relname in ('contacts','customers')
 order by c.relname;
"@ -ExpectedExactRows 2

# 3) Expected Gate 3 indexes exist
Run-Check 'Expected Gate 3 indexes exist (expect 12 rows)' @"
select indexname
  from pg_indexes
 where schemaname = 'public'
   and indexname in (
     'contacts_workspace_active_idx',
     'contacts_workspace_display_name_active_idx',
     'contacts_workspace_email_active_idx',
     'contacts_workspace_phone_active_idx',
     'contacts_workspace_trash_idx',
     'contacts_search_tsv_gin',
     'contacts_search_normalized_trgm_gin',
     'customers_workspace_status_active_idx',
     'customers_workspace_assigned_active_idx',
     'customers_workspace_trash_idx',
     'customers_contact_idx',
     'customers_workspace_contact_active_uq'
   )
 order by indexname;
"@ -ExpectedExactRows 12

# 4) Expected triggers exist on contacts + customers
Run-Check 'Expected Gate 3 triggers exist on contacts + customers (expect 18+ rows)' @"
select event_object_table, trigger_name
  from information_schema.triggers
 where event_object_schema = 'public'
   and event_object_table in ('contacts','customers')
   and trigger_name in (
     'contacts_set_timestamps_biud',
     'contacts_compute_display_name_biud',
     'contacts_validate_actor_fields_biud',
     'contacts_immutability_bu',
     'contacts_trash_state_guard_bu',
     'contacts_validate_purge_after_biud',
     'contacts_block_trash_with_active_customer_bu',
     'contacts_search_refresh_biud',
     'contacts_active_row_invariant_aiud',
     'customers_set_timestamps_biud',
     'customers_validate_actor_fields_biud',
     'customers_immutability_bu',
     'customers_trash_state_guard_bu',
     'customers_validate_purge_after_biud',
     'customers_validate_contact_workspace_bi',
     'customers_validate_contact_workspace_bu_restore',
     'customers_validate_restore_uniqueness_bu',
     'customers_validate_assignment_biud',
     'customers_active_row_invariant_aiud'
   )
 group by event_object_table, trigger_name
 order by event_object_table, trigger_name;
"@ -ExpectedMinRows 18

# 5) Expected Gate 3 private helper / internal functions exist
Run-Check 'Expected private Gate 3 helper + internal functions exist (expect 16+ rows)' @"
select p.proname
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'private'
   and p.proname in (
     '_internal_is_service_context',
     '_internal_tr_fold',
     '_internal_contact_in_workspace',
     '_internal_gate3_set_timestamps',
     '_internal_gate3_contacts_compute_display_name',
     '_internal_gate3_validate_actor_fields',
     '_internal_gate3_contacts_immutability',
     '_internal_gate3_customers_immutability',
     '_internal_gate3_trash_state_guard',
     '_internal_gate3_validate_purge_after',
     '_internal_gate3_contacts_block_trash_with_active_customer',
     '_internal_gate3_customers_validate_contact_workspace',
     '_internal_gate3_customers_validate_restore_uniqueness',
     '_internal_gate3_customers_validate_assignment',
     '_internal_gate3_active_row_invariant',
     '_internal_gate3_contacts_search_refresh'
   )
 order by p.proname;
"@ -ExpectedMinRows 16

# 6) Expected public Gate 3 RPC wrappers exist (10)
Run-Check 'public.server_gate3_* RPC wrappers exist (expect 10 rows)' @"
select p.proname
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public'
   and p.proname in (
     'server_gate3_contact_create',
     'server_gate3_contact_update',
     'server_gate3_contact_trash',
     'server_gate3_contact_restore',
     'server_gate3_customer_create',
     'server_gate3_customer_update',
     'server_gate3_customer_change_status',
     'server_gate3_customer_assign',
     'server_gate3_customer_trash',
     'server_gate3_customer_restore'
   )
 order by p.proname;
"@ -ExpectedExactRows 10

# 7) Expected private Gate 3 RPC cores exist (10)
Run-Check 'private._internal_gate3_<entity>_<action> RPC cores exist (expect 10 rows)' @"
select p.proname
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'private'
   and p.proname in (
     '_internal_gate3_contact_create',
     '_internal_gate3_contact_update',
     '_internal_gate3_contact_trash',
     '_internal_gate3_contact_restore',
     '_internal_gate3_customer_create',
     '_internal_gate3_customer_update',
     '_internal_gate3_customer_change_status',
     '_internal_gate3_customer_assign',
     '_internal_gate3_customer_trash',
     '_internal_gate3_customer_restore'
   )
 order by p.proname;
"@ -ExpectedExactRows 10

# 8) app_events.event_type CHECK includes Gate 2 + Gate 3 values
Run-Check 'app_events_event_type_check includes all Gate 2 + Gate 3 event types (expect 1 row)' @"
select c.conname
  from pg_constraint c
  join pg_class    t on t.oid = c.conrelid
  join pg_namespace n on n.oid = t.relnamespace
 where n.nspname = 'public'
   and t.relname = 'app_events'
   and c.contype = 'c'
   and c.conname = 'app_events_event_type_check'
   and pg_get_constraintdef(c.oid) like '%storage.upload_init%'
   and pg_get_constraintdef(c.oid) like '%storage.signed_url_issued%'
   and pg_get_constraintdef(c.oid) like '%storage.upload_validated%'
   and pg_get_constraintdef(c.oid) like '%storage.delete%'
   and pg_get_constraintdef(c.oid) like '%storage.cleanup_temp%'
   and pg_get_constraintdef(c.oid) like '%contact.created%'
   and pg_get_constraintdef(c.oid) like '%contact.updated%'
   and pg_get_constraintdef(c.oid) like '%contact.trashed%'
   and pg_get_constraintdef(c.oid) like '%contact.restored%'
   and pg_get_constraintdef(c.oid) like '%customer.created%'
   and pg_get_constraintdef(c.oid) like '%customer.updated%'
   and pg_get_constraintdef(c.oid) like '%customer.status_changed%'
   and pg_get_constraintdef(c.oid) like '%customer.assigned%'
   and pg_get_constraintdef(c.oid) like '%customer.trashed%'
   and pg_get_constraintdef(c.oid) like '%customer.restored%';
"@ -ExpectedExactRows 1

# 9) Public Gate 3 RPCs are service_role-only (no execute for anon/authenticated/public)
Run-Check 'public.server_gate3_* RPCs not executable by anon/authenticated/public (expect 0 rows)' @"
with funcs as (
  select p.oid, n.nspname, p.proname,
         pg_catalog.pg_get_function_identity_arguments(p.oid) as args
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public'
     and p.proname like 'server_gate3_%'
)
select nspname, proname, args, grantee
  from funcs f,
       lateral (
         select unnest(array['anon','authenticated','public']) as grantee
       ) g
 where has_function_privilege(g.grantee, f.oid, 'EXECUTE');
"@ -ExpectedExactRows 0

# 10) RLS posture: contacts/customers expose ONLY SELECT policies (no INSERT/UPDATE/DELETE)
Run-Check 'contacts/customers have zero INSERT/UPDATE/DELETE policies (expect 0 rows)' @"
select schemaname, tablename, policyname, cmd
  from pg_policies
 where schemaname = 'public'
   and tablename in ('contacts','customers')
   and cmd in ('INSERT','UPDATE','DELETE');
"@ -ExpectedExactRows 0

# 11) Expected SELECT policies present on contacts/customers (active + trash, 4 total)
Run-Check 'Expected SELECT policies on contacts/customers (expect 4 rows)' @"
select tablename, policyname
  from pg_policies
 where schemaname = 'public'
   and tablename in ('contacts','customers')
   and policyname in (
     'contacts_select','contacts_select_trash',
     'customers_select','customers_select_trash'
   )
 order by tablename, policyname;
"@ -ExpectedExactRows 4

# 12) authenticated/anon/public have no INSERT/UPDATE/DELETE table grants on contacts/customers
Run-Check 'No write grants on contacts/customers for anon/authenticated/public (expect 0 rows)' @"
select grantee, table_name, privilege_type
  from information_schema.role_table_grants
 where table_schema = 'public'
   and table_name in ('contacts','customers')
   and grantee in ('anon','authenticated','public','PUBLIC')
   and privilege_type in ('INSERT','UPDATE','DELETE','TRUNCATE');
"@ -ExpectedExactRows 0

Write-Host ""
Write-Host "Gate 3 verification completed successfully."
