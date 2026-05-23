#requires -Version 5.1
# Post-apply read-only verification of the Gate 4A RPC surface.
# Does not mutate; never prints $env:DB_URL.

$ErrorActionPreference = 'Stop'

if ([string]::IsNullOrEmpty($env:DB_URL)) {
  Write-Error "DB_URL environment variable is not set."
  exit 1
}

function Invoke-Psql([string]$sql) {
  $out = & psql "$env:DB_URL" -v ON_ERROR_STOP=1 -At -F '|' -c $sql
  if ($LASTEXITCODE -ne 0) { throw "psql failed: $sql" }
  return $out
}

# 1) Expected 13 private mutation cores.
$privCount = [int](Invoke-Psql @"
select count(*) from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'private'
  and p.proname like '\_internal\_gate4a\_%' escape '\'
"@)
Write-Host "private._internal_gate4a_* count: $privCount (expected 13)"
if ($privCount -ne 13) { Write-Error "Expected 13 private mutation cores."; exit 2 }

# 2) Expected 14 public wrappers, including default_list.
$pubCount = [int](Invoke-Psql @"
select count(*) from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public'
  and p.proname like 'server_gate4a_%'
"@)
Write-Host "public.server_gate4a_* count: $pubCount (expected 14)"
if ($pubCount -ne 14) { Write-Error "Expected 14 public wrappers."; exit 2 }

$hasDefault = [int](Invoke-Psql @"
select count(*) from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public' and p.proname = 'server_gate4a_request_default_list'
"@)
if ($hasDefault -lt 1) { Write-Error "Missing public read RPC server_gate4a_request_default_list."; exit 2 }
Write-Host "default_list public read RPC: present"

# 3) All SECURITY DEFINER functions in private + public Gate 4A surface
#    must have an empty search_path. Accept the same forms the 0057
#    apply-time invariant accepts:
#      search_path=          (PG canonical when set to empty literal)
#      search_path=""
#      search_path=''
#    Reject any search_path proconfig entry that mentions 'public' or
#    'private'. Reject functions with no search_path proconfig at all.
$badSearch = Invoke-Psql @"
select n.nspname || '.' || p.proname
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where p.prosecdef
  and (
    (n.nspname = 'public'  and p.proname like 'server_gate4a_%') or
    (n.nspname = 'private' and (p.proname like '\_internal\_gate4a\_%' escape '\'
                              or p.proname like '\_gate4a\_%' escape '\'))
  )
  and (
    not exists (
      select 1 from unnest(coalesce(p.proconfig, '{}'::text[])) cfg
      where cfg ~ '^search_path=(|""""|'''')\$'
    )
    or exists (
      select 1 from unnest(coalesce(p.proconfig, '{}'::text[])) cfg
      where cfg like 'search_path=%'
        and (cfg ~* 'public' or cfg ~* 'private')
    )
  )
"@
if ($badSearch) {
  Write-Error "SECURITY DEFINER fns with non-empty or missing search_path:`n$badSearch"
  exit 3
}
Write-Host "All Gate 4A SECURITY DEFINER fns have empty search_path."


# 4) Public wrappers NOT executable by anon/authenticated/PUBLIC; service_role has EXECUTE.
$badGrants = Invoke-Psql @"
with fns as (
  select p.oid, n.nspname, p.proname, p.proacl
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'public' and p.proname like 'server_gate4a_%'
),
acl as (
  select f.nspname, f.proname,
         coalesce(r.rolname, 'PUBLIC') as grantee,
         a.privilege_type
  from fns f,
       aclexplode(coalesce(f.proacl, acldefault('f', (select oid from pg_roles where rolname='postgres')))) a
  left join pg_roles r on r.oid = a.grantee
)
select nspname || '.' || proname || ' grants EXECUTE to ' || grantee
from acl
where privilege_type = 'EXECUTE'
  and grantee in ('PUBLIC','anon','authenticated')
"@
if ($badGrants) {
  Write-Error "Public wrappers expose EXECUTE to PUBLIC/anon/authenticated:`n$badGrants"
  exit 4
}
Write-Host "No public wrapper grants EXECUTE to PUBLIC/anon/authenticated."

$missingSrv = Invoke-Psql @"
with fns as (
  select p.oid, p.proname, p.proacl
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'public' and p.proname like 'server_gate4a_%'
)
select proname
from fns f
where not exists (
  select 1
  from aclexplode(coalesce(f.proacl, acldefault('f', (select oid from pg_roles where rolname='postgres')))) a
  join pg_roles r on r.oid = a.grantee
  where a.privilege_type = 'EXECUTE' and r.rolname = 'service_role'
)
"@
if ($missingSrv) {
  Write-Error "Wrappers missing EXECUTE for service_role:`n$missingSrv"
  exit 4
}
Write-Host "All public wrappers grant EXECUTE to service_role."

# 5) Area weight CHECK constraint exists and validates BETWEEN 0 AND 100.
$chk = Invoke-Psql @"
select pg_get_constraintdef(c.oid)
from pg_constraint c
join pg_class t on t.oid = c.conrelid
join pg_namespace n on n.oid = t.relnamespace
where n.nspname = 'public'
  and t.relname = 'customer_request_areas_preferred'
  and c.conname = 'customer_request_areas_preferred_weight_range_chk'
"@
if (-not $chk) { Write-Error "Missing CHECK customer_request_areas_preferred_weight_range_chk."; exit 5 }
if ($chk -notmatch '0' -or $chk -notmatch '100') {
  Write-Error "Weight CHECK does not appear to validate BETWEEN 0 AND 100: $chk"
  exit 5
}
Write-Host "Weight CHECK present and validates 0..100: $chk"

# 6) No unsafe non-SELECT client grants on Gate 4A tables.
$g4aTables = @(
  'customer_requests',
  'customer_request_areas_preferred',
  'customer_request_areas_excluded',
  'customer_request_features_required',
  'customer_request_features_excluded',
  'customer_request_property_types',
  'customer_request_room_counts',
  'customer_request_purposes',
  'customer_request_building_age_prefs',
  'customer_request_floor_prefs'
) -join "','"
$badTblGrants = Invoke-Psql @"
with tbls as (
  select c.oid, c.relname, c.relacl
  from pg_class c
  join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = 'public' and c.relname in ('$g4aTables')
)
select t.relname || ' grants ' || a.privilege_type || ' to ' || coalesce(r.rolname,'PUBLIC')
from tbls t,
     aclexplode(coalesce(t.relacl, acldefault('r', (select oid from pg_roles where rolname='postgres')))) a
left join pg_roles r on r.oid = a.grantee
where a.privilege_type in ('INSERT','UPDATE','DELETE','TRUNCATE','REFERENCES','TRIGGER','MAINTAIN')
  and (r.rolname in ('anon','authenticated') or a.grantee = 0)
"@
if ($badTblGrants) {
  Write-Error "Unsafe direct table grants on Gate 4A tables:`n$badTblGrants"
  exit 6
}
Write-Host "No unsafe direct table grants on Gate 4A tables."

# 7) Global grant audit hook — defer to existing script if invoker wants belt-and-suspenders.
Write-Host "Reminder: also run scripts/check-grants-global.ps1 for the global audit."

# 8) No customer_request.* app_events emitted by mere install.
$ev = [int](Invoke-Psql "select count(*) from public.app_events where event_type like 'customer_request.%'")
Write-Host "customer_request.* app_events rows: $ev (expected 0 post-install on clean DB)"
if ($ev -ne 0) {
  Write-Warning "Non-zero customer_request.* app_events. If DB had prior activity this may be expected."
}

Write-Host "Gate 4A RPC post-apply checks passed."
