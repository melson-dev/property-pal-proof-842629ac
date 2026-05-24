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
$wrappers = ([regex]::Matches($code, '(?im)create\s+or\s+replace\s+function\s+public\.server_gate4b_')).Count
$cores    = ([regex]::Matches($code, '(?im)create\s+or\s+replace\s+function\s+private\._internal_gate4b_')).Count
$helpers  = ([regex]::Matches($code, '(?im)create\s+or\s+replace\s+function\s+private\._gate4b_')).Count
Write-Host "wrappers=$wrappers (expect 7)"
Write-Host "cores=$cores (expect 7)"
Write-Host "helpers=$helpers (verified against actual SQL; expect 10 with area helper)"
if ($wrappers -ne 7) { Write-Error 'FAIL: expected 7 public.server_gate4b_* wrappers.'; exit 3 }
if ($cores    -ne 7) { Write-Error 'FAIL: expected 7 private._internal_gate4b_* cores.'; exit 3 }
if ($helpers  -ne 10) {
  Write-Error "FAIL: expected 10 private._gate4b_* helpers, got $helpers. If helper set legitimately changed, update this check."
  exit 3
}

# ---- SECURITY DEFINER + search_path ----
$secdef = ([regex]::Matches($code, '(?im)\bsecurity\s+definer\b')).Count
$setSP  = ([regex]::Matches($code, "(?im)\bset\s+search_path\s*=\s*''")).Count
Write-Host "SECURITY DEFINER count: $secdef"
Write-Host "SET search_path = '' count: $setSP"
if ($secdef -lt ($wrappers + $cores + $helpers)) {
  Write-Error "FAIL: expected SECURITY DEFINER on every function (>= $($wrappers+$cores+$helpers)), got $secdef."
  exit 4
}
if ($setSP -lt $secdef) {
  Write-Error "FAIL: SET search_path = '' occurrences ($setSP) less than SECURITY DEFINER count ($secdef)."
  exit 4
}

# ---- Forbidden tokens inside RPC bodies ----
# Scope: code outside the §E invariants DO-block, which legitimately MENTIONS
# the forbidden tokens as patterns it scans for.
$invIdx = $code.IndexOf('§E')
if ($invIdx -lt 0) { $invIdx = $code.IndexOf('Invariants') }
$body = if ($invIdx -gt 0) { $code.Substring(0, $invIdx) } else { $code }

$authUid  = ([regex]::Matches($body, '(?i)auth\.uid\s*\(')).Count
$appEvIns = ([regex]::Matches($body, '(?is)insert\s+into\s+public\.app_events')).Count
Write-Host "auth.uid() in RPC bodies: $authUid (expect 0)"
Write-Host "insert into public.app_events in RPC bodies: $appEvIns (expect 0)"
if ($authUid -ne 0) { Write-Error 'FAIL: auth.uid() must not appear in RPC bodies.'; exit 5 }
if ($appEvIns -ne 0) { Write-Error 'FAIL: RPC must not insert into public.app_events.'; exit 5 }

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
