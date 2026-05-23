# scripts/check-grants-global.ps1
# Read-only global audit of public-schema table grants.
#
# Uses pg_class.relacl + aclexplode so it catches grants held by the PUBLIC
# pseudo-role (which information_schema.role_table_grants does NOT report
# as a row with grantee='PUBLIC' in all PG versions). Anything held by
# anon, authenticated, or PUBLIC beyond SELECT on a public.* table is a
# finding. This explicitly covers MAINTAIN (PostgreSQL 17+) since the
# filter is "privilege_type <> SELECT" rather than an allowlist of names.
#
# Intended use: run AFTER applying 0029 and 0030 to confirm contacts/
# customers are clean AND to sweep the rest of the public schema
# (Gate 1 / Gate 2) for any similar default-privileges drift.
#
# Never prints $env:DB_URL.

$ErrorActionPreference = 'Stop'

if (-not $env:DB_URL) {
  Write-Error 'DB_URL is not set. Set $env:DB_URL to your proof DB connection string and re-run.'
  exit 1
}

# Roles considered "client" surface. PUBLIC is the pseudo-role
# (grantee oid = 0 in aclexplode); we filter on rolname IS NULL OR
# rolname IN (...). SELECT is allowed; anything else is reported.
$sql = '
with acl as (
  select
    n.nspname              as schema_name,
    c.relname              as table_name,
    (aclexplode(c.relacl)).grantor   as grantor_oid,
    (aclexplode(c.relacl)).grantee   as grantee_oid,
    (aclexplode(c.relacl)).privilege_type as privilege_type
  from pg_class c
  join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = ''public''
    and c.relkind in (''r'',''p'')
    and c.relacl is not null
)
select
  acl.schema_name,
  acl.table_name,
  coalesce(r.rolname, ''PUBLIC'') as grantee,
  acl.privilege_type
from acl
left join pg_roles r on r.oid = acl.grantee_oid
where (r.rolname in (''anon'',''authenticated'') or acl.grantee_oid = 0)
  and acl.privilege_type <> ''SELECT''
order by acl.table_name, grantee, acl.privilege_type;'

Write-Host ''
Write-Host '== Global public-schema client-grant audit (expect 0 rows) =='
$out = & psql "$env:DB_URL" -X -q -A -t -F ' | ' -v ON_ERROR_STOP=1 -c $sql
if ($LASTEXITCODE -ne 0) {
  Write-Error 'psql failed on global grant audit'
  exit $LASTEXITCODE
}
$dataLines = @($out | Where-Object { $_ -and $_.Trim().Length -gt 0 })
foreach ($l in $dataLines) { Write-Host "  $l" }
if ($dataLines.Count -ne 0) {
  Write-Error ("FAIL: global grant audit - expected 0 rows, got {0}" -f $dataLines.Count)
  exit 1
}
Write-Host 'OK: no non-SELECT client grants on any public.* table.'
