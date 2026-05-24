#requires -Version 5.1
# scripts/check-gate4b-rpc-artifact.ps1
# Static (no DB) verification of the Gate 4B RPC pack artifact.
#
# The pack is a single SQL file that owns its own outer BEGIN/COMMIT;
# no build/concatenation step is required. We still emit a SHA-256 and a
# normalized copy under .generated/ for review traceability.

$ErrorActionPreference = 'Stop'

$RepoRoot = Split-Path -Parent $PSScriptRoot
$Source   = Join-Path $RepoRoot 'docs/gate4b-rpc-migrations/0077_gate4b_rpc_pack.sql'

if (-not (Test-Path -LiteralPath $Source)) {
  Write-Error "Missing source: $Source"; exit 1
}

# Binary-safe LF normalization so SHA is stable regardless of autocrlf.
function Strip-CR([byte[]]$src) {
  $dst = New-Object byte[] $src.Length
  $j = 0
  for ($i = 0; $i -lt $src.Length; $i++) {
    if ($src[$i] -ne 0x0D) { $dst[$j] = $src[$i]; $j++ }
  }
  $out = New-Object byte[] $j
  [Array]::Copy($dst, 0, $out, 0, $j)
  return ,$out
}

$OutDir  = Join-Path $RepoRoot '.generated'
$OutPath = Join-Path $OutDir 'gate4b_rpc_pack.sql'
if (-not (Test-Path -LiteralPath $OutDir)) {
  New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
}
$bytes = Strip-CR ([System.IO.File]::ReadAllBytes($Source))
[System.IO.File]::WriteAllBytes($OutPath, $bytes)

$sha   = (Get-FileHash -Algorithm SHA256 -LiteralPath $OutPath).Hash.ToLower()
$size  = (Get-Item $OutPath).Length
$lines = (Get-Content -LiteralPath $OutPath).Count
Write-Host "Artifact: $OutPath"
Write-Host "Size:     $size bytes  Lines: $lines"
Write-Host "SHA-256:  $sha"

$content = [System.Text.Encoding]::UTF8.GetString($bytes)

# Strip SQL line comments so doc text mentioning forbidden tokens is ignored.
$code = [regex]::Replace($content, '--[^\n]*', '')

# ---- Transaction boundaries ----
$beginCount  = ([regex]::Matches($code, '(?im)^\s*BEGIN\s*;')).Count
$commitCount = ([regex]::Matches($code, '(?im)^\s*COMMIT\s*;')).Count
$startTxn    = ([regex]::Matches($code, '(?im)^\s*START\s+TRANSACTION')).Count
$savepoints  = ([regex]::Matches($code, '(?im)^\s*(SAVEPOINT|ROLLBACK\s+TO|RELEASE\s+SAVEPOINT)\b')).Count
Write-Host "BEGIN=$beginCount COMMIT=$commitCount START_TXN=$startTxn SAVEPOINTs=$savepoints"
if ($beginCount -ne 1 -or $commitCount -ne 1 -or $startTxn -ne 0 -or $savepoints -ne 0) {
  Write-Error 'FAIL: transaction-boundary invariant violated (expect exactly one outer BEGIN/COMMIT and no SAVEPOINT/START TRANSACTION).'
  exit 2
}

# ---- Function inventory ----
# Robust line-by-line counter. PS 5.1's [regex]::Matches on the large
# multi-line UTF-8 string was returning 0 against the actual artifact for
# the multi-token CREATE patterns, even though the same patterns match in
# .NET regex testers and in Python. Switch to a per-line scan after
# stripping line comments. Every CREATE OR REPLACE FUNCTION declaration in
# 0077 lives on a single line (schema-qualified name and the opening
# parameter paren are on the same physical line), so per-line matching is
# sufficient and unambiguous. Classify by schema + name prefix; the helper
# branch is checked LAST so that _internal_gate4b_* is not double-counted.
$wrappers = 0
$cores    = 0
$helpers  = 0
$rxCreate = [regex]'^\s*CREATE\s+(OR\s+REPLACE\s+)?FUNCTION\s+([A-Za-z_][A-Za-z0-9_]*)\.([A-Za-z_][A-Za-z0-9_]*)'
foreach ($rawLine in (Get-Content -LiteralPath $OutPath)) {
  # Strip line comments so commented-out CREATEs do not count.
  $line = ($rawLine -replace '--.*$','')
  $m = $rxCreate.Match($line)
  if (-not $m.Success) { continue }
  $schema = $m.Groups[2].Value
  $name   = $m.Groups[3].Value
  if ($schema -ieq 'public'  -and $name -like 'server_gate4b_*')    { $wrappers++; continue }
  if ($schema -ieq 'private' -and $name -like '_internal_gate4b_*') { $cores++;    continue }
  if ($schema -ieq 'private' -and $name -like '_gate4b_*')          { $helpers++;  continue }
}
Write-Host "wrappers=$wrappers (expect 7)"
Write-Host "cores=$cores (expect 7)"
Write-Host "helpers=$helpers (expect 10)"
if ($wrappers -ne 7) { Write-Error 'FAIL: expected 7 public.server_gate4b_* wrappers.'; exit 3 }
if ($cores    -ne 7) { Write-Error 'FAIL: expected 7 private._internal_gate4b_* cores.'; exit 3 }
if ($helpers  -ne 10) {
  Write-Error "FAIL: expected 10 private._gate4b_* helpers, got $helpers. If helper set legitimately changed, update this check."
  exit 3
}

# ---- SECURITY DEFINER + search_path ----
# Not every helper is SECURITY DEFINER. The following 4 helpers are
# intentionally NOT definer (pure/utility, no privileged catalog reads):
#   - private._gate4b_raise
#   - private._gate4b_is_approved_status_slug
#   - private._gate4b_safe_status_slug
#   - private._gate4b_validate_data
# All 7 wrappers, all 7 cores, and the remaining 6 helpers MUST be
# SECURITY DEFINER. Total expected definer count = 7 + 7 + 6 = 20.
# All 24 Gate 4B functions (definer or not) MUST set search_path = ''.
$NonDefinerHelpers = @(
  '_gate4b_raise',
  '_gate4b_is_approved_status_slug',
  '_gate4b_safe_status_slug',
  '_gate4b_validate_data'
)
$expectedDefiner = $wrappers + $cores + ($helpers - $NonDefinerHelpers.Count)
$totalFns        = $wrappers + $cores + $helpers

$secdef = ([regex]::Matches($code, '(?im)\bsecurity\s+definer\b')).Count
$setSP  = ([regex]::Matches($code, "(?im)\bset\s+search_path\s*=\s*''")).Count
Write-Host "SECURITY DEFINER count: $secdef (expect >= $expectedDefiner)"
Write-Host "SET search_path = '' count: $setSP (expect >= $totalFns)"
if ($secdef -lt $expectedDefiner) {
  Write-Error "FAIL: expected at least $expectedDefiner SECURITY DEFINER markers (wrappers + cores + definer helpers), got $secdef."
  exit 4
}
if ($setSP -lt $totalFns) {
  Write-Error "FAIL: SET search_path = '' occurrences ($setSP) less than total Gate 4B function count ($totalFns)."
  exit 4
}

# Spot-check: each non-definer helper appears as a CREATE OR REPLACE FUNCTION
# and is NOT followed by SECURITY DEFINER before the next CREATE/end of file.
foreach ($h in $NonDefinerHelpers) {
  $pattern = '(?is)create\s+or\s+replace\s+function\s+private\.' + [regex]::Escape($h) + '\b.*?(?=create\s+or\s+replace\s+function|\Z)'
  $m = [regex]::Match($code, $pattern)
  if (-not $m.Success) {
    Write-Error "FAIL: expected non-definer helper private.$h not found."
    exit 4
  }
  if ($m.Value -match '(?i)\bsecurity\s+definer\b') {
    Write-Error "FAIL: helper private.$h is documented as non-definer but body contains SECURITY DEFINER."
    exit 4
  }
  if ($m.Value -notmatch "(?i)\bset\s+search_path\s*=\s*''") {
    Write-Error "FAIL: non-definer helper private.$h is missing SET search_path = ''."
    exit 4
  }
}
Write-Host "OK: non-definer helpers verified ($($NonDefinerHelpers.Count))."

# ---- Forbidden tokens inside RPC bodies ----
# Scope: code outside the §E invariants DO-block, which legitimately MENTIONS
# the forbidden tokens as patterns it scans for.
$invIdx = $code.IndexOf('§E')
if ($invIdx -lt 0) { $invIdx = $code.IndexOf('Invariants') }
$body = if ($invIdx -gt 0) { $code.Substring(0, $invIdx) } else { $code }

$authUid  = ([regex]::Matches($body, '(?i)auth\.uid\s*\(')).Count
$appEvIns = ([regex]::Matches($body, '(?is)insert\s+into\s+public\.app_events')).Count
$curUser  = ([regex]::Matches($body, '(?i)public\.current_user_')).Count
$curMem   = ([regex]::Matches($body, '(?i)current_user_is_workspace_member')).Count
Write-Host "auth.uid() in RPC bodies: $authUid (expect 0)"
Write-Host "insert into public.app_events in RPC bodies: $appEvIns (expect 0)"
Write-Host "public.current_user_* in RPC bodies: $curUser (expect 0)"
Write-Host "current_user_is_workspace_member in RPC bodies: $curMem (expect 0)"
if ($authUid -ne 0) { Write-Error 'FAIL: auth.uid() must not appear in RPC bodies.'; exit 5 }
if ($appEvIns -ne 0) { Write-Error 'FAIL: RPC must not insert into public.app_events.'; exit 5 }
if ($curUser -ne 0) { Write-Error 'FAIL: RPC bodies must not call public.current_user_* helpers; pass _actor_user_id instead.'; exit 5 }
if ($curMem -ne 0) { Write-Error 'FAIL: RPC bodies must not call current_user_is_workspace_member; use private._internal_is_workspace_member with explicit args.'; exit 5 }

# ---- Grant posture (text-level) ----
# Every wrapper must have a REVOKE ... FROM PUBLIC, anon, authenticated AND
# a GRANT EXECUTE ... TO service_role line. Spot-check counts.
$revokeLines = ([regex]::Matches($code, '(?im)^\s*REVOKE\s+ALL\s+ON\s+FUNCTION\s+public\.server_gate4b_')).Count
$grantLines  = ([regex]::Matches($code, '(?im)^\s*GRANT\s+EXECUTE\s+ON\s+FUNCTION\s+public\.server_gate4b_.+TO\s+service_role\s*;')).Count
Write-Host "REVOKE ALL ON public.server_gate4b_* lines: $revokeLines (expect >= 7)"
Write-Host "GRANT EXECUTE ... TO service_role lines: $grantLines (expect >= 7)"
if ($revokeLines -lt 7) { Write-Error 'FAIL: missing REVOKE lines on public wrappers.'; exit 6 }
if ($grantLines  -lt 7) { Write-Error 'FAIL: missing GRANT EXECUTE TO service_role lines on public wrappers.'; exit 6 }

# Forbid any GRANT EXECUTE on public.server_gate4b_* to anon/authenticated/PUBLIC.
$leaky = ([regex]::Matches($code, '(?im)^\s*GRANT\s+EXECUTE\s+ON\s+FUNCTION\s+public\.server_gate4b_.+TO\s+(public|anon|authenticated)\b')).Count
if ($leaky -ne 0) { Write-Error 'FAIL: a wrapper GRANTs EXECUTE to PUBLIC/anon/authenticated.'; exit 6 }
Write-Host 'OK: no EXECUTE leak to PUBLIC/anon/authenticated in SQL text.'

# Forbid any GRANT EXECUTE on private._* to client roles.
$privLeak = ([regex]::Matches($code, '(?im)^\s*GRANT\s+EXECUTE\s+ON\s+FUNCTION\s+private\._.+TO\s+(public|anon|authenticated)\b')).Count
if ($privLeak -ne 0) { Write-Error 'FAIL: a private._* helper/core GRANTs EXECUTE to a client role.'; exit 6 }
Write-Host 'OK: no EXECUTE leak on private._* helpers/cores.'

# ---- Invariants section present ----
$hasInv = ([regex]::Matches($code, '(?im)^DO\s+\$invariants\$')).Count
if ($hasInv -lt 1) { Write-Error 'FAIL: invariants DO block ($invariants$) is missing.'; exit 7 }
Write-Host 'OK: invariants DO block present.'

Write-Host ''
Write-Host 'Static RPC artifact checks PASSED. Artifact is ready for apply via scripts/replay-gate4b-rpc.ps1.'
