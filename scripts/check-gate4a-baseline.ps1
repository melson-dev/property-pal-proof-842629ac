# scripts/check-gate4a-baseline.ps1
# Read-only Gate 4A baseline post-apply verification.
# Covers schema + seed + app_events CHECK only. Does NOT verify any
# Gate 4A RPC artifact - those remain paused until baseline is green.
# Never prints $env:DB_URL.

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
    [object]$ExpectedExactRows = $null
  )
  Write-Host ''
  Write-Host "== $Label =="
  $out = & psql "$env:DB_URL" -X -q -A -t -F ' | ' -v ON_ERROR_STOP=1 -c $Sql
  if ($LASTEXITCODE -ne 0) {
    Write-Error "psql failed on check: $Label"
    exit $LASTEXITCODE
  }
  $dataLines = @($out | Where-Object { $_ -and $_.Trim().Length -gt 0 })
  $rowCount = $dataLines.Count
  foreach ($l in $dataLines) { Write-Host "  $l" }
  if ($null -ne $ExpectedExactRows) {
    if ($rowCount -ne [int]$ExpectedExactRows) {
      Write-Error ("FAIL: {0} - expected exactly {1} row(s), got {2}" -f $Label, $ExpectedExactRows, $rowCount)
      exit 1
    }
  } elseif ($rowCount -lt $ExpectedMinRows) {
    Write-Error ("FAIL: {0} - expected at least {1} row(s), got {2}" -f $Label, $ExpectedMinRows, $rowCount)
    exit 1
  }
  Write-Host "OK: $Label ($rowCount row(s))"
}

# The 10 Gate 4A tables, as a SQL IN list fragment.
$g4aTables = "('customer_requests','customer_request_areas_preferred','customer_request_areas_excluded','customer_request_property_types','customer_request_room_counts','customer_request_purposes','customer_request_building_age_prefs','customer_request_floor_prefs','customer_request_features_required','customer_request_features_excluded')"

# 1) All 10 Gate 4A tables exist
$sql1 = "select c.relname
  from pg_class c
  join pg_namespace n on n.oid = c.relnamespace
 where n.nspname = 'public'
   and c.relkind = 'r'
   and c.relname in $g4aTables
 order by c.relname;"
Run-Check 'Gate 4A tables exist (expect 10 rows)' $sql1 -ExpectedExactRows 10

# 2) RLS enabled on all 10 Gate 4A tables
$sql2 = "select c.relname
  from pg_class c
  join pg_namespace n on n.oid = c.relnamespace
 where n.nspname = 'public'
   and c.relkind = 'r'
   and c.relname in $g4aTables
   and c.relrowsecurity = true
 order by c.relname;"
Run-Check 'RLS enabled on Gate 4A tables (expect 10 rows)' $sql2 -ExpectedExactRows 10

# 3) Expected indexes exist on Gate 4A tables (6 on customer_requests, 4 on join tables)
$sql3 = "select indexname
  from pg_indexes
 where schemaname = 'public'
   and indexname in (
     'idx_cr_workspace','idx_cr_owner','idx_cr_customer','idx_cr_status_term','idx_cr_visibility','idx_cr_purge_after',
     'idx_crap_area','idx_crae_area','idx_crfr_tag','idx_crfe_tag'
   )
 order by indexname;"
Run-Check 'Expected Gate 4A indexes exist (expect 10 rows)' $sql3 -ExpectedExactRows 10

# 4) Expected Gate 4A trigger functions exist in public
$sql4 = "select p.proname
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public'
   and p.proname in (
     'tg_customer_requests_validate_status',
     'tg_cr_join_validate_vocab',
     'tg_cr_join_validate_area',
     'tg_cr_join_validate_feature_tag',
     'tg_cr_areas_overlap_guard',
     'tg_cr_features_overlap_guard'
   )
 order by p.proname;"
Run-Check 'Expected Gate 4A validation functions exist (expect 6 rows)' $sql4 -ExpectedExactRows 6

# 5) Expected Gate 4A triggers exist on Gate 4A tables (15 triggers)
$sql5 = "select event_object_table, trigger_name
  from information_schema.triggers
 where event_object_schema = 'public'
   and trigger_name in (
     'tg_customer_requests_set_updated_at',
     'tg_customer_requests_validate_status_biu',
     'tg_crap_validate_area','tg_crap_overlap',
     'tg_crae_validate_area','tg_crae_overlap',
     'tg_crpt_validate_vocab',
     'tg_crrc_validate_vocab',
     'tg_crpu_validate_vocab',
     'tg_crba_validate_vocab',
     'tg_crfl_validate_vocab',
     'tg_crfr_validate_tag','tg_crfr_overlap',
     'tg_crfe_validate_tag','tg_crfe_overlap'
   )
 group by event_object_table, trigger_name
 order by event_object_table, trigger_name;"
Run-Check 'Expected Gate 4A triggers exist (expect 15 rows)' $sql5 -ExpectedExactRows 15

# 6) Expected SELECT RLS policies on Gate 4A tables for authenticated
# customer_requests has 2 SELECT policies; each of 9 join tables has 1 SELECT mirror.
$sql6 = "select tablename, policyname, cmd
  from pg_policies
 where schemaname = 'public'
   and tablename in $g4aTables
   and cmd = 'SELECT'
 order by tablename, policyname;"
Run-Check 'Expected SELECT RLS policies on Gate 4A tables (expect 11 rows)' $sql6 -ExpectedExactRows 11

# 7) Zero INSERT/UPDATE/DELETE policies on Gate 4A tables (mutations only via service-role RPCs)
$sql7 = "select tablename, policyname, cmd
  from pg_policies
 where schemaname = 'public'
   and tablename in $g4aTables
   and cmd in ('INSERT','UPDATE','DELETE');"
Run-Check 'No INSERT/UPDATE/DELETE RLS policies on Gate 4A tables (expect 0 rows)' $sql7 -ExpectedExactRows 0

# 8) anon has zero RLS policies on Gate 4A tables
$sql8 = "select tablename, policyname, roles::text
  from pg_policies
 where schemaname = 'public'
   and tablename in $g4aTables
   and 'anon' = ANY(roles);"
Run-Check 'anon has zero RLS policies on Gate 4A tables (expect 0 rows)' $sql8 -ExpectedExactRows 0

# 9) authenticated has SELECT grant on all 10 Gate 4A tables
$sql9 = "select grantee, table_name, privilege_type
  from information_schema.role_table_grants
 where table_schema = 'public'
   and table_name in $g4aTables
   and grantee = 'authenticated'
   and privilege_type = 'SELECT'
 order by table_name;"
Run-Check 'authenticated has SELECT on all Gate 4A tables (expect 10 rows)' $sql9 -ExpectedExactRows 10

# 10) No write/structural/maintenance grants on Gate 4A tables for anon/authenticated/PUBLIC
#     Uses pg_class.relacl + aclexplode so PUBLIC (grantee oid 0) and MAINTAIN
#     are caught (information_schema.role_table_grants misses both).
$sql10 = "with acl as (
  select
    c.relname as table_name,
    (aclexplode(c.relacl)).grantee       as grantee_oid,
    (aclexplode(c.relacl)).privilege_type as privilege_type
  from pg_class c
  join pg_namespace n on n.oid = c.relnamespace
 where n.nspname = 'public'
   and c.relkind in ('r','p')
   and c.relname in $g4aTables
   and c.relacl is not null
)
select acl.table_name, coalesce(r.rolname, 'PUBLIC') as grantee, acl.privilege_type
  from acl
  left join pg_roles r on r.oid = acl.grantee_oid
 where (r.rolname in ('anon','authenticated') or acl.grantee_oid = 0)
   and acl.privilege_type in ('INSERT','UPDATE','DELETE','TRUNCATE','REFERENCES','TRIGGER','MAINTAIN')
 order by acl.table_name, grantee, acl.privilege_type;"
Run-Check 'No write/structural/maintenance grants on Gate 4A tables (expect 0 rows)' $sql10 -ExpectedExactRows 0

# 11) anon has zero table grants on Gate 4A tables (deny-by-default)
$sql11 = "select grantee, table_name, privilege_type
  from information_schema.role_table_grants
 where table_schema = 'public'
   and table_name in $g4aTables
   and grantee = 'anon';"
Run-Check 'anon has no table grants on Gate 4A tables (expect 0 rows)' $sql11 -ExpectedExactRows 0

# 12) customer_request_status seed: exactly 4 active rows with expected slugs
$sql12 = "select slug, label_key, sort_order
  from public.vocabulary_terms
 where category = 'customer_request_status'
   and deprecated_at is null
   and slug in ('open','paused','fulfilled','cancelled')
   and label_key = 'customer_request_status.' || slug
   and sort_order in (10,20,30,40)
 order by sort_order;"
Run-Check 'customer_request_status seed has 4 expected active rows (expect 4 rows)' $sql12 -ExpectedExactRows 4

# 13) No unexpected active rows under customer_request_status
$sql13 = "select slug
  from public.vocabulary_terms
 where category = 'customer_request_status'
   and deprecated_at is null
   and slug not in ('open','paused','fulfilled','cancelled');"
Run-Check 'No unexpected active customer_request_status rows (expect 0 rows)' $sql13 -ExpectedExactRows 0

# 14) vocabulary_terms_category_chk includes customer_request_status
$sql14 = "select 1
  from pg_constraint c
  join pg_class    t on t.oid = c.conrelid
  join pg_namespace n on n.oid = t.relnamespace
 where n.nspname = 'public'
   and t.relname = 'vocabulary_terms'
   and c.conname = 'vocabulary_terms_category_chk'
   and c.contype = 'c'
   and position(quote_literal('customer_request_status') in pg_get_constraintdef(c.oid)) > 0;"
Run-Check 'vocabulary_terms_category_chk includes customer_request_status (expect 1 row)' $sql14 -ExpectedExactRows 1

# 15) app_events CHECK includes all 9 customer_request.* event types
$sql15 = "with def as (
  select pg_get_constraintdef(c.oid) as d
    from pg_constraint c
    join pg_class    t on t.oid = c.conrelid
    join pg_namespace n on n.oid = t.relnamespace
   where n.nspname = 'public'
     and t.relname = 'app_events'
     and c.conname = 'app_events_event_type_check'
     and c.contype = 'c'
)
select s
  from def, unnest(ARRAY[
    'customer_request.created',
    'customer_request.updated',
    'customer_request.visibility_changed',
    'customer_request.status_changed',
    'customer_request.trashed',
    'customer_request.restored',
    'customer_request.areas_set',
    'customer_request.features_set',
    'customer_request.vocab_set'
  ]) as s
 where position(quote_literal(s) in def.d) > 0
 order by s;"
Run-Check 'app_events CHECK includes 9 customer_request.* event types (expect 9 rows)' $sql15 -ExpectedExactRows 9

# 16) app_events CHECK total distinct event types is exactly 24 (15 baseline + 9 new)
$sql16 = "with def as (
  select pg_get_constraintdef(c.oid) as d
    from pg_constraint c
    join pg_class    t on t.oid = c.conrelid
    join pg_namespace n on n.oid = t.relnamespace
   where n.nspname = 'public'
     and t.relname = 'app_events'
     and c.conname = 'app_events_event_type_check'
     and c.contype = 'c'
)
select count(distinct m[1])::text
  from def, regexp_matches(def.d, '''([^'']+)''', 'g') as m
having count(distinct m[1]) = 24;"
Run-Check 'app_events CHECK has exactly 24 distinct event types (expect 1 row)' $sql16 -ExpectedExactRows 1

# 17) No Gate 4A RPC wrappers exist yet (RPC remains paused)
$sql17 = "select p.proname
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public'
   and p.proname like 'customer_request_%';"
Run-Check 'No Gate 4A RPC wrappers exist yet (expect 0 rows)' $sql17 -ExpectedExactRows 0

# 18) Global public.* client-grant audit still clean (PUBLIC-aware via aclexplode)
$sql18 = "with acl as (
  select
    n.nspname as schema_name,
    c.relname as table_name,
    (aclexplode(c.relacl)).grantee as grantee_oid,
    (aclexplode(c.relacl)).privilege_type as privilege_type
  from pg_class c
  join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = 'public'
    and c.relkind in ('r','p')
    and c.relacl is not null
)
select acl.table_name, coalesce(r.rolname, 'PUBLIC') as grantee, acl.privilege_type
  from acl
  left join pg_roles r on r.oid = acl.grantee_oid
 where (r.rolname in ('anon','authenticated') or acl.grantee_oid = 0)
   and acl.privilege_type <> 'SELECT'
 order by acl.table_name, grantee, acl.privilege_type;"
Run-Check 'Global public.* client-grant audit still clean (expect 0 rows)' $sql18 -ExpectedExactRows 0

Write-Host ''
Write-Host 'Gate 4A baseline verification completed successfully.'
