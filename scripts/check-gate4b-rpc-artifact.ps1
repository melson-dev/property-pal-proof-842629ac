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

# Per-function slice validation. PS 5.1's [regex]::Matches against the
# large multi-line UTF-8 $code string returned 0 for the multi-token
# `\bsecurity\s+definer\b` pattern even though SECURITY DEFINER is present
# 20+ times in the artifact (verified by line-scan and by Python). Avoid
# the whole-file regex entirely: walk lines, build a slice per CREATE
# FUNCTION (from its header line up to but excluding the next CREATE
# FUNCTION), classify by schema + name, then assert SECURITY DEFINER /
# SET search_path = '' per slice with a simple line-by-line scan.
$rxCreate = [regex]'^\s*CREATE\s+(OR\s+REPLACE\s+)?FUNCTION\s+([A-Za-z_][A-Za-z0-9_]*)\.([A-Za-z_][A-Za-z0-9_]*)'
$rxSecDef = [regex]'(?i)\bSECURITY\s+DEFINER\b'
$rxSetSp  = [regex]"(?i)\bSET\s+SEARCH_PATH\s*=\s*''"

$slices = New-Object System.Collections.ArrayList
$current = $null
$allLines = Get-Content -LiteralPath $OutPath
for ($i = 0; $i -lt $allLines.Count; $i++) {
  $rawLine = $allLines[$i]
  $clean   = ($rawLine -replace '--.*$','')
  $m = $rxCreate.Match($clean)
  if ($m.Success) {
    if ($current) { [void]$slices.Add($current) }
    $schema = $m.Groups[2].Value.ToLower()
    $name   = $m.Groups[3].Value
    $kind   = 'other'
    if ($schema -eq 'public'  -and $name -like 'server_gate4b_*')    { $kind = 'wrapper' }
    elseif ($schema -eq 'private' -and $name -like '_internal_gate4b_*') { $kind = 'core' }
    elseif ($schema -eq 'private' -and $name -like '_gate4b_*')          { $kind = 'helper' }
    $current = [PSCustomObject]@{
      Schema = $schema
      Name   = $name
      Kind   = $kind
      Lines  = New-Object System.Collections.ArrayList
    }
  }
  if ($current) { [void]$current.Lines.Add($clean) }
}
if ($current) { [void]$slices.Add($current) }

$gateSlices = @($slices | Where-Object { $_.Kind -ne 'other' })
Write-Host ("Gate 4B function slices captured: {0}" -f $gateSlices.Count)
if ($gateSlices.Count -ne $totalFns) {
  Write-Error ("FAIL: captured {0} Gate 4B slices, expected {1}." -f $gateSlices.Count, $totalFns)
  exit 4
}

$definerCount = 0
$missingDefiner = New-Object System.Collections.ArrayList
$leakedDefiner  = New-Object System.Collections.ArrayList
$missingSp      = New-Object System.Collections.ArrayList
foreach ($s in $gateSlices) {
  $hasDef = $false
  $hasSp  = $false
  foreach ($ln in $s.Lines) {
    if (-not $hasDef -and $rxSecDef.IsMatch($ln)) { $hasDef = $true }
    if (-not $hasSp  -and $rxSetSp.IsMatch($ln))  { $hasSp  = $true }
    if ($hasDef -and $hasSp) { break }
  }
  $shouldBeDefiner = $true
  if ($s.Kind -eq 'helper' -and ($NonDefinerHelpers -contains $s.Name)) { $shouldBeDefiner = $false }
  if ($shouldBeDefiner) {
    if ($hasDef) { $definerCount++ } else { [void]$missingDefiner.Add("$($s.Schema).$($s.Name)") }
  } else {
    if ($hasDef) { [void]$leakedDefiner.Add("$($s.Schema).$($s.Name)") }
  }
  if (-not $hasSp) { [void]$missingSp.Add("$($s.Schema).$($s.Name)") }
}

Write-Host ("SECURITY DEFINER functions: {0} (expect {1})" -f $definerCount, $expectedDefiner)
Write-Host ("SET search_path = '' functions: {0} (expect {1})" -f ($gateSlices.Count - $missingSp.Count), $totalFns)

if ($missingDefiner.Count -gt 0) {
  Write-Error ("FAIL: missing SECURITY DEFINER on: " + ($missingDefiner -join ', '))
  exit 4
}
if ($leakedDefiner.Count -gt 0) {
  Write-Error ("FAIL: non-definer helpers carry SECURITY DEFINER: " + ($leakedDefiner -join ', '))
  exit 4
}
if ($missingSp.Count -gt 0) {
  Write-Error ("FAIL: missing SET search_path = '' on: " + ($missingSp -join ', '))
  exit 4
}
if ($definerCount -ne $expectedDefiner) {
  Write-Error ("FAIL: SECURITY DEFINER count {0} != expected {1}." -f $definerCount, $expectedDefiner)
  exit 4
}
Write-Host ("OK: per-function SECURITY DEFINER and search_path validated ({0} definer, {1} non-definer)." -f $definerCount, ($gateSlices.Count - $definerCount))

# ---- Forbidden tokens inside RPC bodies ----
# Scope: ONLY the captured Gate 4B function slices ($gateSlices). The
# pre-invariant SQL region also contains the install-time preflight DO
# block that legitimately references public.current_user_is_workspace_member
# as a dependency assertion (to_regprocedure + RAISE EXCEPTION). Those are
# not RPC bodies and must not be flagged. Comments inside slices were
# already stripped when slice lines were captured.
$rxAuthUid  = [regex]'(?i)auth\.uid\s*\('
$rxAppEvIns = [regex]'(?i)insert\s+into\s+public\.app_events'
$rxCurUser  = [regex]'(?i)public\.current_user_'
$rxCurMem   = [regex]'(?i)current_user_is_workspace_member'

$hitsAuthUid  = New-Object System.Collections.ArrayList
$hitsAppEvIns = New-Object System.Collections.ArrayList
$hitsCurUser  = New-Object System.Collections.ArrayList
$hitsCurMem   = New-Object System.Collections.ArrayList

foreach ($s in $gateSlices) {
  $fqn = "$($s.Schema).$($s.Name)"
  $sawAuthUid = $false; $sawAppEv = $false; $sawCurUser = $false; $sawCurMem = $false
  foreach ($ln in $s.Lines) {
    if (-not $sawAuthUid -and $rxAuthUid.IsMatch($ln))  { [void]$hitsAuthUid.Add($fqn);  $sawAuthUid = $true }
    if (-not $sawAppEv   -and $rxAppEvIns.IsMatch($ln)) { [void]$hitsAppEvIns.Add($fqn); $sawAppEv   = $true }
    if (-not $sawCurUser -and $rxCurUser.IsMatch($ln))  { [void]$hitsCurUser.Add($fqn);  $sawCurUser = $true }
    if (-not $sawCurMem  -and $rxCurMem.IsMatch($ln))   { [void]$hitsCurMem.Add($fqn);   $sawCurMem  = $true }
    if ($sawAuthUid -and $sawAppEv -and $sawCurUser -and $sawCurMem) { break }
  }
}

Write-Host ("auth.uid() in Gate 4B slices: {0} (expect 0)" -f $hitsAuthUid.Count)
Write-Host ("insert into public.app_events in Gate 4B slices: {0} (expect 0)" -f $hitsAppEvIns.Count)
Write-Host ("public.current_user_* in Gate 4B slices: {0} (expect 0)" -f $hitsCurUser.Count)
Write-Host ("current_user_is_workspace_member in Gate 4B slices: {0} (expect 0)" -f $hitsCurMem.Count)
if ($hitsAuthUid.Count -ne 0) {
  Write-Error ('FAIL: auth.uid() in: ' + ($hitsAuthUid -join ', ')); exit 5
}
if ($hitsAppEvIns.Count -ne 0) {
  Write-Error ('FAIL: insert into public.app_events in: ' + ($hitsAppEvIns -join ', ')); exit 5
}
if ($hitsCurUser.Count -ne 0) {
  Write-Error ('FAIL: public.current_user_* used in: ' + ($hitsCurUser -join ', ') + '. Pass _actor_user_id instead.'); exit 5
}
if ($hitsCurMem.Count -ne 0) {
  Write-Error ('FAIL: current_user_is_workspace_member used in: ' + ($hitsCurMem -join ', ') + '. Use private._internal_is_workspace_member with explicit args.'); exit 5
}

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
