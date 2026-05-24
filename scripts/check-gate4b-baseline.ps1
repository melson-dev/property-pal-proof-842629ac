#requires -Version 5.1
# scripts/check-gate4b-baseline.ps1
# Static + (optional) live verification of Gate 4B baseline.
#
# Phase 1 (always): static checks against repo files 0070..0076.
# Phase 2 (only when $env:DB_URL is set): read-only live DB checks.
#
# Never prints $env:DB_URL. Does NOT mutate the DB.
#
# Usage:
#   After baseline-only apply (before RPC pack):  .\check-gate4b-baseline.ps1 -ExpectNoRpc
#   After RPC pack / correctives already applied: .\check-gate4b-baseline.ps1

[CmdletBinding()]
param(
  [switch]$ExpectNoRpc
)

$ErrorActionPreference = 'Stop'

$RepoRoot = Split-Path -Parent $PSScriptRoot

# ---------- Phase 1: static file checks ----------

$Expected = @(
  'docs/gate4b-migrations/0070_gate4b_vocab_category_premigration.sql',
  'docs/gate4b-migrations/0071_gate4b_property_status_seed.sql',
  'docs/gate4b-migrations/0072_gate4b_app_events_check.sql',
  'docs/gate4b-migrations/0073_gate4b_properties.sql',
  'docs/gate4b-migrations/0074_gate4b_rls_grants.sql',
  'docs/gate4b-migrations/0075_gate4b_revoke_client_table_write_privileges.sql',
  'docs/gate4b-migrations/0076_gate4b_baseline_tests.md'
)

Write-Host '== Static: expected baseline files exist in order =='
$prev = -1
foreach ($rel in $Expected) {
  $abs = Join-Path $RepoRoot $rel
  if (-not (Test-Path -LiteralPath $abs)) {
    Write-Error "FAIL: missing $rel"; exit 1
  }
  $leaf = Split-Path -Leaf $rel
  if ($leaf -match '^(\d{4})_') {
    $n = [int]$Matches[1]
    if ($n -le $prev) {
      Write-Error "FAIL: ordering violation at $leaf (prev=$prev, this=$n)"; exit 1
    }
    $prev = $n
  }
  Write-Host "  OK $rel"
}

Write-Host ''
Write-Host '== Static: no RPC wrappers/cores/helpers leaked into baseline pack =='
foreach ($rel in $Expected) {
  if ($rel -like '*.md') { continue }
  $abs = Join-Path $RepoRoot $rel
  $txt = [System.IO.File]::ReadAllText($abs)
  $clean = [regex]::Replace($txt, '--[^\n]*', '')
  if ($clean -match '(?i)create\s+or\s+replace\s+function\s+public\.server_gate4b_') {
    Write-Error "FAIL: $rel contains a public.server_gate4b_* wrapper (must live in 0077)."; exit 1
  }
  if ($clean -match '(?i)create\s+or\s+replace\s+function\s+private\._internal_gate4b_') {
    Write-Error "FAIL: $rel contains a private._internal_gate4b_* core (must live in 0077)."; exit 1
  }
  if ($clean -match '(?i)create\s+or\s+replace\s+function\s+private\._gate4b_') {
    Write-Error "FAIL: $rel contains a private._gate4b_* helper (must live in 0077)."; exit 1
  }
}
Write-Host '  OK no RPC wrapper/core/helper definitions in baseline files'

# ---------- Phase 2: live DB checks (optional) ----------

if ([string]::IsNullOrEmpty($env:DB_URL)) {
  Write-Host ''
  Write-Host 'DB_URL not set - skipping live post-apply checks.'
  Write-Host 'Static checks passed.'
  exit 0
}

function Run-Check {
  param(
    [Parameter(Mandatory=$true)][string]$Label,
    [Parameter(Mandatory=$true)][string]$Sql,
    [int]$ExpectedExactRows = -1
  )
  Write-Host ''
  Write-Host "== $Label =="
  $out = & psql "$env:DB_URL" -X -q -A -t -F ' | ' -v ON_ERROR_STOP=1 -c $Sql
  if ($LASTEXITCODE -ne 0) { Write-Error "psql failed: $Label"; exit $LASTEXITCODE }
  $rows = @($out | Where-Object { $_ -and $_.Trim().Length -gt 0 })
  foreach ($l in $rows) { Write-Host "  $l" }
  if ($ExpectedExactRows -ge 0 -and $rows.Count -ne $ExpectedExactRows) {
    Write-Error ("FAIL: {0} - expected {1} row(s), got {2}" -f $Label, $ExpectedExactRows, $rows.Count)
    exit 1
  }
  Write-Host "OK: $Label ($($rows.Count) row(s))"
}

function Run-Info {
  param(
    [Parameter(Mandatory=$true)][string]$Label,
    [Parameter(Mandatory=$true)][string]$Sql
  )
  Write-Host ''
  Write-Host "== $Label =="
  $out = & psql "$env:DB_URL" -X -q -A -t -F ' | ' -v ON_ERROR_STOP=1 -c $Sql
  if ($LASTEXITCODE -ne 0) { Write-Error "psql failed: $Label"; exit $LASTEXITCODE }
  $rows = @($out | Where-Object { $_ -and $_.Trim().Length -gt 0 })
  foreach ($l in $rows) { Write-Host "  $l" }
  Write-Host "INFO: $Label ($($rows.Count) row(s))"
}

# 1) vocabulary_terms_category_chk includes property_status
$sql1 = "select 1 from pg_constraint c
  join pg_class t on t.oid=c.conrelid
  join pg_namespace n on n.oid=t.relnamespace
 where n.nspname='public' and t.relname='vocabulary_terms'
   and c.conname='vocabulary_terms_category_chk' and c.contype='c'
   and position(quote_literal('property_status') in pg_get_constraintdef(c.oid))>0;"
Run-Check 'vocabulary_terms_category_chk includes property_status' $sql1 -ExpectedExactRows 1

# 2) property_status seed: 5 expected slugs active
$sql2 = "select slug from public.vocabulary_terms
 where category='property_status' and deprecated_at is null
   and slug in ('active','passive','sold','rented','archived')
 order by slug;"
Run-Check 'property_status seed has 5 expected active slugs' $sql2 -ExpectedExactRows 5

# 3) No unexpected active property_status rows
$sql3 = "select slug from public.vocabulary_terms
 where category='property_status' and deprecated_at is null
   and slug not in ('active','passive','sold','rented','archived');"
Run-Check 'No unexpected active property_status rows' $sql3 -ExpectedExactRows 0

# 4) properties table exists
$sql4 = "select 1 from pg_class c join pg_namespace n on n.oid=c.relnamespace
 where n.nspname='public' and c.relname='properties' and c.relkind='r';"
Run-Check 'public.properties exists' $sql4 -ExpectedExactRows 1

# 5) RLS enabled
$sql5 = "select 1 from pg_class c join pg_namespace n on n.oid=c.relnamespace
 where n.nspname='public' and c.relname='properties' and c.relrowsecurity=true;"
Run-Check 'RLS enabled on public.properties' $sql5 -ExpectedExactRows 1

# 6) SELECT policies present (2 expected)
$sql6 = "select policyname from pg_policies
 where schemaname='public' and tablename='properties' and cmd='SELECT'
 order by policyname;"
Run-Check 'SELECT policies on properties (expect 2)' $sql6 -ExpectedExactRows 2

# 7) Zero INSERT/UPDATE/DELETE policies
$sql7 = "select policyname from pg_policies
 where schemaname='public' and tablename='properties'
   and cmd in ('INSERT','UPDATE','DELETE');"
Run-Check 'No INSERT/UPDATE/DELETE RLS policies on properties' $sql7 -ExpectedExactRows 0

# 8) authenticated has SELECT
$sql8 = "select 1 from information_schema.role_table_grants
 where table_schema='public' and table_name='properties'
   and grantee='authenticated' and privilege_type='SELECT';"
Run-Check 'authenticated has SELECT on properties' $sql8 -ExpectedExactRows 1

# 9) No write/structural/maintenance grants to anon/authenticated/PUBLIC
$sql9 = "with acl as (
  select (aclexplode(c.relacl)).grantee as g, (aclexplode(c.relacl)).privilege_type as p
  from pg_class c join pg_namespace n on n.oid=c.relnamespace
  where n.nspname='public' and c.relname='properties' and c.relacl is not null
)
select coalesce(r.rolname,'PUBLIC')||':'||acl.p
  from acl left join pg_roles r on r.oid=acl.g
 where (r.rolname in ('anon','authenticated') or acl.g=0)
   and acl.p in ('INSERT','UPDATE','DELETE','TRUNCATE','REFERENCES','TRIGGER','MAINTAIN');"
Run-Check 'No write/structural grants on properties to anon/authenticated/PUBLIC' $sql9 -ExpectedExactRows 0

# 10) anon has no SELECT
$sql10 = "select 1 from information_schema.role_table_grants
 where table_schema='public' and table_name='properties'
   and grantee='anon' and privilege_type='SELECT';"
Run-Check 'anon has NO SELECT on properties' $sql10 -ExpectedExactRows 0

# 11) app_events CHECK contains all 6 canonical property.* names
$sql11 = "with def as (
  select pg_get_constraintdef(c.oid) as d
  from pg_constraint c join pg_class t on t.oid=c.conrelid
  join pg_namespace n on n.oid=t.relnamespace
  where n.nspname='public' and t.relname='app_events'
    and c.conname='app_events_event_type_check' and c.contype='c'
)
select s from def, unnest(ARRAY[
  'property.created','property.updated','property.status_changed',
  'property.trashed','property.restored','property.visibility_changed'
]) s
 where position(quote_literal(s) in def.d)>0
 order by s;"
Run-Check 'app_events CHECK has 6 canonical property.* event names' $sql11 -ExpectedExactRows 6

# 12) Stale present-tense property verbs absent
$sql12 = "with def as (
  select pg_get_constraintdef(c.oid) as d
  from pg_constraint c join pg_class t on t.oid=c.conrelid
  join pg_namespace n on n.oid=t.relnamespace
  where n.nspname='public' and t.relname='app_events'
    and c.conname='app_events_event_type_check' and c.contype='c'
)
select s from def, unnest(ARRAY[
  'property.create','property.update','property.change_visibility',
  'property.trash','property.restore'
]) s
 where position(quote_literal(s) in def.d)>0;"
Run-Check 'No stale present-tense property verbs in app_events CHECK' $sql12 -ExpectedExactRows 0

# 13) Expected indexes on properties
$sql13 = "select indexname from pg_indexes
 where schemaname='public' and tablename='properties'
   and indexname in (
     'properties_workspace_active_created_idx',
     'properties_workspace_status_active_idx',
     'properties_workspace_owner_active_idx',
     'properties_workspace_area_active_idx',
     'properties_owner_contact_active_idx',
     'properties_workspace_trash_idx',
     'properties_purge_after_trashed_idx'
   )
 order by indexname;"
Run-Check 'Expected properties indexes exist (7)' $sql13 -ExpectedExactRows 7

# 14) Expected CHECK constraints
$sql14 = "select conname from pg_constraint c
  join pg_class t on t.oid=c.conrelid
  join pg_namespace n on n.oid=t.relnamespace
 where n.nspname='public' and t.relname='properties' and c.contype='c'
   and conname in (
     'properties_title_len_chk',
     'properties_price_nonneg_chk',
     'properties_gross_sqm_nonneg_chk',
     'properties_net_sqm_nonneg_chk',
     'properties_net_le_gross_chk',
     'properties_total_floors_nonneg_chk',
     'properties_floor_le_total_chk',
     'properties_floor_label_len_chk',
     'properties_address_text_len_chk'
   )
 order by conname;"
Run-Check 'Expected properties CHECK constraints exist (9)' $sql14 -ExpectedExactRows 9

# 15) Expected triggers
$sql15 = "select trigger_name from information_schema.triggers
 where event_object_schema='public' and event_object_table='properties'
   and trigger_name in (
     'tg_properties_set_updated_at',
     'tg_properties_normalize_text_biu',
     'tg_properties_validate_terms_biu'
   )
 group by trigger_name order by trigger_name;"
Run-Check 'Expected properties triggers exist (3)' $sql15 -ExpectedExactRows 3

# 16) Gate 4B RPC wrappers presence
$sql16 = "select p.proname from pg_proc p
  join pg_namespace n on n.oid=p.pronamespace
 where n.nspname='public' and p.proname like 'server_gate4b_%';"
if ($ExpectNoRpc) {
  Run-Check 'No Gate 4B RPC wrappers present (baseline only)' $sql16 -ExpectedExactRows 0
} else {
  Run-Info 'Gate 4B RPC wrappers presence' $sql16
}

# 17) Gate 4B private cores presence
$sql17 = "select p.proname from pg_proc p
  join pg_namespace n on n.oid=p.pronamespace
 where n.nspname='private' and p.proname ~ '^_internal_gate4b_';"
if ($ExpectNoRpc) {
  Run-Check 'No Gate 4B private cores present (baseline only)' $sql17 -ExpectedExactRows 0
} else {
  Run-Info 'Gate 4B private cores presence' $sql17
}

# 18) Gate 4B private helpers presence
# Match _gate4b_* helpers but exclude _internal_gate4b_* cores (already counted in #17)
$sql18 = "select p.proname from pg_proc p
  join pg_namespace n on n.oid=p.pronamespace
 where n.nspname='private' and p.proname ~ '^_gate4b_';"
if ($ExpectNoRpc) {
  Run-Check 'No Gate 4B private helpers present (baseline only)' $sql18 -ExpectedExactRows 0
} else {
  Run-Info 'Gate 4B private helpers presence' $sql18
}

Write-Host ''
Write-Host 'Gate 4B baseline verification completed successfully.'
