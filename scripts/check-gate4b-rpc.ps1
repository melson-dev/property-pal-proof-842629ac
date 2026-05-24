#requires -Version 5.1
# scripts/check-gate4b-rpc.ps1
# Post-apply read-only verification of the Gate 4B RPC surface.
# Requires $env:DB_URL. Never prints it. Does NOT mutate.

$ErrorActionPreference = 'Stop'

if ([string]::IsNullOrEmpty($env:DB_URL)) {
  Write-Error 'DB_URL environment variable is not set.'
  exit 1
}

function Invoke-Psql([string]$sql) {
  $out = & psql "$env:DB_URL" -v ON_ERROR_STOP=1 -At -F '|' -c $sql
  if ($LASTEXITCODE -ne 0) { throw "psql failed: $sql" }
  return $out
}

# 1) Wrapper count = 7
$wrap = [int](Invoke-Psql @"
select count(*) from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname='public' and p.proname like 'server_gate4b_%'
"@)
Write-Host "public.server_gate4b_* count: $wrap (expected 7)"
if ($wrap -ne 7) { Write-Error 'Expected 7 public wrappers.'; exit 2 }

# 2) Private core count = 7
$cores = [int](Invoke-Psql @"
select count(*) from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname='private' and p.proname like '\_internal\_gate4b\_%' escape '\'
"@)
Write-Host "private._internal_gate4b_* count: $cores (expected 7)"
if ($cores -ne 7) { Write-Error 'Expected 7 private cores.'; exit 2 }

# 3) Helper functions present
$helpers = [int](Invoke-Psql @"
select count(*) from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where n.nspname='private' and p.proname like '\_gate4b\_%' escape '\'
  and p.proname not like '\_internal\_gate4b\_%' escape '\'
"@)
Write-Host "private._gate4b_* helper count: $helpers (expected 10)"
if ($helpers -ne 10) { Write-Error 'Expected 10 private helpers.'; exit 2 }

# 4a) Empty search_path on EVERY Gate 4B fn (definer or not).
# Catalog rows store search_path setting either as "search_path=" (empty),
# "search_path=""""" (double-quoted empty), or "search_path=''" (single-quoted
# empty). Accept any of those; reject any entry that mentions public/private.
$badSP = Invoke-Psql @"
with fns as (
  select n.nspname, p.proname, coalesce(p.proconfig, '{}'::text[]) as cfg
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
  where (n.nspname='public'  and p.proname like 'server_gate4b_%')
     or (n.nspname='private' and p.proname like '\_gate4b\_%' escape '\')
)
select nspname || '.' || proname
from fns
where not exists (
  select 1 from unnest(cfg) c
  where c in ('search_path=', 'search_path=""', 'search_path=''''')
)
or exists (
  select 1 from unnest(cfg) c
  where c like 'search_path=%' and (c ilike '%public%' or c ilike '%private%')
)
"@
if ($badSP) { Write-Error "Gate 4B functions with non-empty / unsafe search_path:`n$badSP"; exit 3 }
Write-Host 'OK: every Gate 4B function has empty search_path (no public/private).'

# 4b) SECURITY DEFINER required on all wrappers, all cores, and the
# definer-intent helpers only. These 4 helpers are intentionally NOT
# SECURITY DEFINER (pure/utility) and must not be flagged:
#   _gate4b_raise, _gate4b_is_approved_status_slug,
#   _gate4b_safe_status_slug, _gate4b_validate_data
$badDef = Invoke-Psql @"
select n.nspname || '.' || p.proname
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
where (
   (n.nspname='public'  and p.proname like 'server_gate4b_%')
   or (n.nspname='private' and p.proname like '\_internal\_gate4b\_%' escape '\')
   or (n.nspname='private' and p.proname like '\_gate4b\_%' escape '\'
       and p.proname not in (
         '_gate4b_raise',
         '_gate4b_is_approved_status_slug',
         '_gate4b_safe_status_slug',
         '_gate4b_validate_data'
       )
       and p.proname not like '\_internal\_gate4b\_%' escape '\')
)
and not p.prosecdef
"@
if ($badDef) { Write-Error "Functions missing required SECURITY DEFINER:`n$badDef"; exit 3 }
Write-Host 'OK: all wrappers, cores, and definer-intent helpers are SECURITY DEFINER.'

# 4c) Confirm the 4 non-definer helpers are present and NOT definer.
$badNonDef = Invoke-Psql @"
select 'missing:' || s.name
from (values
  ('_gate4b_raise'),
  ('_gate4b_is_approved_status_slug'),
  ('_gate4b_safe_status_slug'),
  ('_gate4b_validate_data')
) s(name)
where not exists (
  select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace
  where n.nspname='private' and p.proname=s.name and not p.prosecdef
)
"@
if ($badNonDef) { Write-Error "Non-definer helper issues:`n$badNonDef"; exit 3 }
Write-Host 'OK: 4 non-definer helpers present and correctly non-definer.'

# 5) Wrapper EXECUTE: service_role only
$leak = Invoke-Psql @"
with fns as (
  select p.oid, p.proname, p.proacl
  from pg_proc p join pg_namespace n on n.oid=p.pronamespace
  where n.nspname='public' and p.proname like 'server_gate4b_%'
),
acl as (
  select f.proname, coalesce(r.rolname,'PUBLIC') as grantee, a.privilege_type
  from fns f,
       aclexplode(coalesce(f.proacl, acldefault('f', (select oid from pg_roles where rolname='postgres')))) a
  left join pg_roles r on r.oid=a.grantee
)
select proname || ' -> ' || grantee
from acl
where privilege_type='EXECUTE' and grantee in ('PUBLIC','anon','authenticated')
"@
if ($leak) { Write-Error "Wrappers leak EXECUTE to PUBLIC/anon/authenticated:`n$leak"; exit 4 }
Write-Host 'OK: no wrapper EXECUTE to PUBLIC/anon/authenticated.'

$missing = Invoke-Psql @"
with fns as (
  select p.oid, p.proname, p.proacl
  from pg_proc p join pg_namespace n on n.oid=p.pronamespace
  where n.nspname='public' and p.proname like 'server_gate4b_%'
)
select proname from fns f
where not exists (
  select 1 from aclexplode(coalesce(f.proacl, acldefault('f',(select oid from pg_roles where rolname='postgres')))) a
  join pg_roles r on r.oid=a.grantee
  where a.privilege_type='EXECUTE' and r.rolname='service_role'
)
"@
if ($missing) { Write-Error "Wrappers missing EXECUTE for service_role:`n$missing"; exit 4 }
Write-Host 'OK: all wrappers grant EXECUTE to service_role.'

# 6) Private cores/helpers ungranted to client roles
$privLeak = Invoke-Psql @"
with fns as (
  select p.oid, p.proname, p.proacl
  from pg_proc p join pg_namespace n on n.oid=p.pronamespace
  where n.nspname='private' and p.proname like '\_gate4b\_%' escape '\'
),
acl as (
  select f.proname, coalesce(r.rolname,'PUBLIC') as grantee, a.privilege_type
  from fns f,
       aclexplode(coalesce(f.proacl, acldefault('f',(select oid from pg_roles where rolname='postgres')))) a
  left join pg_roles r on r.oid=a.grantee
)
select proname || ' -> ' || grantee || ' (' || privilege_type || ')'
from acl
where grantee in ('PUBLIC','anon','authenticated')
"@
if ($privLeak) { Write-Error "Private Gate 4B fns leak grants to client roles:`n$privLeak"; exit 4 }
Write-Host 'OK: private cores/helpers ungranted to client roles.'

# 7) Forbidden tokens in function bodies (auth.uid, current_user_, app_events insert,
#    unqualified current_user_is_workspace_member)
$badBody = Invoke-Psql @"
select n.nspname || '.' || p.proname || ': ' ||
       case when p.prosrc ~* 'auth\.uid\s*\(' then 'auth.uid '
            else '' end ||
       case when p.prosrc ~* 'public\.current_user_' then 'current_user_helper '
            else '' end ||
       case when p.prosrc ~* '(^|[^._a-zA-Z0-9])current_user_is_workspace_member\s*\(' then 'unqualified_current_user_is_workspace_member '
            else '' end ||
       case when p.prosrc ~* 'insert\s+into\s+public\.app_events' then 'app_events_insert ' else '' end
from pg_proc p
join pg_namespace n on n.oid=p.pronamespace
where (
  (n.nspname='public'  and p.proname like 'server_gate4b_%') or
  (n.nspname='private' and p.proname like '\_gate4b\_%' escape '\')
)
and (
  p.prosrc ~* 'auth\.uid\s*\('
  or p.prosrc ~* 'public\.current_user_'
  or p.prosrc ~* '(^|[^._a-zA-Z0-9])current_user_is_workspace_member\s*\('
  or p.prosrc ~* 'insert\s+into\s+public\.app_events'
)
"@
if ($badBody) { Write-Error "Forbidden tokens in RPC bodies:`n$badBody"; exit 5 }
Write-Host 'OK: no auth.uid(), no current_user_* helper (qualified or unqualified), no app_events INSERTs in RPC bodies.'

# 8) default_list exists; create declares _workspace_id
$hasList = [int](Invoke-Psql @"
select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace
where n.nspname='public' and p.proname='server_gate4b_property_default_list'
"@)
if ($hasList -lt 1) { Write-Error 'Missing server_gate4b_property_default_list.'; exit 6 }
Write-Host 'OK: server_gate4b_property_default_list present.'

$createArgs = Invoke-Psql @"
select pg_get_function_arguments(p.oid)
from pg_proc p join pg_namespace n on n.oid=p.pronamespace
where n.nspname='public' and p.proname='server_gate4b_property_create'
"@
if (-not $createArgs) { Write-Error 'server_gate4b_property_create missing.'; exit 6 }
if ($createArgs -notmatch '_workspace_id') {
  Write-Error "server_gate4b_property_create signature does not declare _workspace_id: $createArgs"; exit 6
}
Write-Host "OK: server_gate4b_property_create declares _workspace_id."

# 9) active status seed exists
$activeSeed = [int](Invoke-Psql @"
select count(*) from public.vocabulary_terms
where category='property_status' and slug='active' and deprecated_at is null
"@)
if ($activeSeed -lt 1) { Write-Error 'property_status active seed missing.'; exit 7 }
Write-Host 'OK: property_status active seed present.'

# 10) properties table exists
$tbl = [int](Invoke-Psql @"
select count(*) from pg_class c join pg_namespace n on n.oid=c.relnamespace
where n.nspname='public' and c.relname='properties' and c.relkind='r'
"@)
if ($tbl -lt 1) { Write-Error 'public.properties missing.'; exit 7 }
Write-Host 'OK: public.properties present.'

# 11) No unsafe non-SELECT client grants on properties
$tblLeak = Invoke-Psql @"
with t as (
  select c.relacl from pg_class c join pg_namespace n on n.oid=c.relnamespace
  where n.nspname='public' and c.relname='properties'
)
select coalesce(r.rolname,'PUBLIC') || ':' || a.privilege_type
from t, aclexplode(coalesce(t.relacl, acldefault('r',(select oid from pg_roles where rolname='postgres')))) a
left join pg_roles r on r.oid=a.grantee
where a.privilege_type in ('INSERT','UPDATE','DELETE','TRUNCATE','REFERENCES','TRIGGER','MAINTAIN')
  and (r.rolname in ('anon','authenticated') or a.grantee=0)
"@
if ($tblLeak) { Write-Error "Unsafe direct table grants on public.properties:`n$tblLeak"; exit 8 }
Write-Host 'OK: no unsafe direct table grants on public.properties.'

# 12) app_events CHECK contains all 6 property.* canonical names
$evMissing = Invoke-Psql @"
with def as (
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
where position(quote_literal(s) in def.d)=0
"@
if ($evMissing) { Write-Error "app_events CHECK missing event names:`n$evMissing"; exit 9 }
Write-Host 'OK: app_events CHECK contains all 6 property.* canonical names.'

Write-Host ''
Write-Host 'Reminder: also run scripts/check-grants-global.ps1 for the global audit.'
Write-Host 'Gate 4B RPC post-apply checks passed.'
