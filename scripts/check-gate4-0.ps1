# scripts/check-gate4-0.ps1
# Read-only Gate 4-0 post-apply verification. Never prints $env:DB_URL.
#
# NOTE: Gate 4-0 ships no SQL seed files (0034 is a markdown manifest only).
# Therefore vocabulary_terms / areas / feature_tag are expected to exist but
# may be empty. Row counts are reported informationally, not enforced.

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

# 1) Expected Gate 4-0 enums exist (4)
$sql1 = 'select t.typname
  from pg_type t
  join pg_namespace n on n.oid = t.typnamespace
 where n.nspname = ''public''
   and t.typtype = ''e''
   and t.typname in (''op_type'',''visibility'',''area_level'',''currency_code'')
 order by t.typname;'
Run-Check 'Gate 4-0 enums exist: op_type, visibility, area_level, currency_code (expect 4 rows)' $sql1 -ExpectedExactRows 4

# 2) Enum value sets are exactly as approved
$sql2 = 'select t.typname, array_agg(e.enumlabel::text order by e.enumsortorder) as labels
  from pg_type t
  join pg_enum e on e.enumtypid = t.oid
  join pg_namespace n on n.oid = t.typnamespace
 where n.nspname = ''public''
   and t.typname in (''op_type'',''visibility'',''area_level'',''currency_code'')
 group by t.typname
having (t.typname = ''op_type''       and array_agg(e.enumlabel::text order by e.enumsortorder) = ARRAY[''sale'',''rent''])
    or (t.typname = ''visibility''    and array_agg(e.enumlabel::text order by e.enumsortorder) = ARRAY[''private'',''workspace''])
    or (t.typname = ''area_level''    and array_agg(e.enumlabel::text order by e.enumsortorder) = ARRAY[''country'',''province'',''district''])
    or (t.typname = ''currency_code'' and array_agg(e.enumlabel::text order by e.enumsortorder) = ARRAY[''TRY'',''USD'',''EUR'',''GBP''])
 order by t.typname;'
Run-Check 'Gate 4-0 enum values match approved sets (expect 4 rows)' $sql2 -ExpectedExactRows 4

# 3) Forbidden ENUM types must NOT exist (these are vocabulary_terms rows, not enums)
$sql3 = 'select t.typname
  from pg_type t
  join pg_namespace n on n.oid = t.typnamespace
 where n.nspname = ''public''
   and t.typtype = ''e''
   and t.typname in (''property_type'',''room_count'',''purpose'',''building_age_bucket'',''floor_preference'');'
Run-Check 'Forbidden enums (property_type/room_count/purpose/building_age_bucket/floor_preference) do not exist (expect 0 rows)' $sql3 -ExpectedExactRows 0

# 4) Gate 4-0 tables exist with RLS enabled
$sql4 = 'select c.relname, c.relrowsecurity
  from pg_class c
  join pg_namespace n on n.oid = c.relnamespace
 where n.nspname = ''public''
   and c.relkind = ''r''
   and c.relname in (''vocabulary_terms'',''areas'',''feature_tag'')
   and c.relrowsecurity = true
 order by c.relname;'
Run-Check 'Gate 4-0 tables exist with RLS enabled: areas, feature_tag, vocabulary_terms (expect 3 rows)' $sql4 -ExpectedExactRows 3

# 5) Expected indexes exist on Gate 4-0 tables
$sql5 = 'select indexname
  from pg_indexes
 where schemaname = ''public''
   and indexname in (
     ''vocabulary_terms_category_slug_uidx'',
     ''vocabulary_terms_category_active_idx'',
     ''areas_root_level_slug_uidx'',
     ''areas_child_parent_level_slug_uidx'',
     ''areas_parent_idx'',
     ''areas_level_idx'',
     ''feature_tag_slug_uidx'',
     ''feature_tag_category_active_idx''
   )
 order by indexname;'
Run-Check 'Expected Gate 4-0 indexes exist (expect 8 rows)' $sql5 -ExpectedExactRows 8

# 6) Expected updated_at triggers + areas hierarchy trigger
$sql6 = 'select event_object_table, trigger_name
  from information_schema.triggers
 where event_object_schema = ''public''
   and trigger_name in (
     ''tg_vocabulary_terms_set_updated_at'',
     ''tg_areas_set_updated_at'',
     ''tg_feature_tag_set_updated_at'',
     ''tg_areas_enforce_hierarchy''
   )
 group by event_object_table, trigger_name
 order by event_object_table, trigger_name;'
Run-Check 'Expected Gate 4-0 triggers exist (expect 4 rows)' $sql6 -ExpectedExactRows 4

# 7) Areas hierarchy enforcement function exists
$sql7 = 'select p.proname
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = ''public''
   and p.proname = ''tg_areas_enforce_hierarchy'';'
Run-Check 'public.tg_areas_enforce_hierarchy() exists (expect 1 row)' $sql7 -ExpectedExactRows 1

# 8) Expected SELECT policies for authenticated on Gate 4-0 tables
$sql8 = 'select tablename, policyname, cmd, roles::text
  from pg_policies
 where schemaname = ''public''
   and tablename in (''areas'',''vocabulary_terms'',''feature_tag'')
   and policyname in (
     ''areas_read_authenticated'',
     ''vocabulary_terms_read_authenticated'',
     ''feature_tag_read_authenticated''
   )
   and cmd = ''SELECT''
 order by tablename, policyname;'
Run-Check 'Expected SELECT policies for authenticated on Gate 4-0 tables (expect 3 rows)' $sql8 -ExpectedExactRows 3

# 9) No INSERT/UPDATE/DELETE policies on Gate 4-0 tables
$sql9 = 'select tablename, policyname, cmd
  from pg_policies
 where schemaname = ''public''
   and tablename in (''areas'',''vocabulary_terms'',''feature_tag'')
   and cmd in (''INSERT'',''UPDATE'',''DELETE'');'
Run-Check 'No INSERT/UPDATE/DELETE policies on Gate 4-0 tables (expect 0 rows)' $sql9 -ExpectedExactRows 0

# 10) anon has zero policies on Gate 4-0 tables (deny-by-default)
$sql10 = 'select tablename, policyname, roles::text
  from pg_policies
 where schemaname = ''public''
   and tablename in (''areas'',''vocabulary_terms'',''feature_tag'')
   and ''anon'' = ANY(roles);'
Run-Check 'anon has zero RLS policies on Gate 4-0 tables (expect 0 rows)' $sql10 -ExpectedExactRows 0

# 11) No write/structural/maintenance grants on Gate 4-0 tables for anon/authenticated/public
$sql11 = 'select grantee, table_name, privilege_type
  from information_schema.role_table_grants
 where table_schema = ''public''
   and table_name in (''areas'',''vocabulary_terms'',''feature_tag'')
   and grantee in (''anon'',''authenticated'',''public'',''PUBLIC'')
   and privilege_type in (''INSERT'',''UPDATE'',''DELETE'',''TRUNCATE'',''REFERENCES'',''TRIGGER'',''MAINTAIN'');'
Run-Check 'No write/structural/maintenance grants on Gate 4-0 tables (expect 0 rows)' $sql11 -ExpectedExactRows 0

# 12) anon has no table grants at all on Gate 4-0 tables (deny-by-default)
$sql12 = 'select grantee, table_name, privilege_type
  from information_schema.role_table_grants
 where table_schema = ''public''
   and table_name in (''areas'',''vocabulary_terms'',''feature_tag'')
   and grantee = ''anon'';'
Run-Check 'anon has no table grants on Gate 4-0 tables (expect 0 rows)' $sql12 -ExpectedExactRows 0

# 13) authenticated has SELECT grant on Gate 4-0 tables
$sql13 = 'select grantee, table_name, privilege_type
  from information_schema.role_table_grants
 where table_schema = ''public''
   and table_name in (''areas'',''vocabulary_terms'',''feature_tag'')
   and grantee = ''authenticated''
   and privilege_type = ''SELECT''
 order by table_name;'
Run-Check 'authenticated has SELECT on areas/vocabulary_terms/feature_tag (expect 3 rows)' $sql13 -ExpectedExactRows 3

# 14) Global grant audit: no non-SELECT client grants on any public.* table (PUBLIC-aware via aclexplode)
$sql14 = 'with acl as (
  select
    n.nspname as schema_name,
    c.relname as table_name,
    (aclexplode(c.relacl)).grantee as grantee_oid,
    (aclexplode(c.relacl)).privilege_type as privilege_type
  from pg_class c
  join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = ''public''
    and c.relkind in (''r'',''p'')
    and c.relacl is not null
)
select acl.table_name, coalesce(r.rolname, ''PUBLIC'') as grantee, acl.privilege_type
  from acl
  left join pg_roles r on r.oid = acl.grantee_oid
 where (r.rolname in (''anon'',''authenticated'') or acl.grantee_oid = 0)
   and acl.privilege_type <> ''SELECT''
 order by acl.table_name, grantee, acl.privilege_type;'
Run-Check 'Global public.* client-grant audit still clean (expect 0 rows)' $sql14 -ExpectedExactRows 0

# 15) Informational: Gate 4-0 seed-row counts (Gate 4-0 ships NO SQL seeds; counts may be 0)
Write-Host ''
Write-Host '== Informational: Gate 4-0 table row counts =='
$infoSql = 'select ''areas''            as table_name, count(*)::text as rows from public.areas
  union all
 select ''vocabulary_terms'', count(*)::text from public.vocabulary_terms
  union all
 select ''feature_tag'',      count(*)::text from public.feature_tag
 order by table_name;'
$infoOut = & psql "$env:DB_URL" -X -q -A -t -F ' | ' -v ON_ERROR_STOP=1 -c $infoSql
if ($LASTEXITCODE -ne 0) {
  Write-Error 'psql failed on informational row-count query'
  exit $LASTEXITCODE
}
foreach ($l in @($infoOut | Where-Object { $_ -and $_.Trim().Length -gt 0 })) {
  Write-Host "  $l"
}
Write-Host 'OK: row-count snapshot recorded (Gate 4-0 has no SQL seeds; counts are informational).'

Write-Host ''
Write-Host 'Gate 4-0 verification completed successfully.'
