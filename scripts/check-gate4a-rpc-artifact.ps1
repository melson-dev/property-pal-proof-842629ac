#requires -Version 5.1
# Static / dry-run check of the Gate 4A RPC consolidated artifact.
# Rebuilds the artifact, verifies SHA-256, verifies transaction boundaries,
# and runs static text checks. Does NOT touch the database.

$ErrorActionPreference = 'Stop'

$ExpectedSha = '439cd698ee4479c9a2acf9d19e8c9fc60997c8c4c4a25d52fe354d8483875f81'

$RepoRoot = Split-Path -Parent $PSScriptRoot
$Fragments = @(
  'docs/gate4a-rpc-migrations/0052_gate4a_rpc_helpers.sql',
  'docs/gate4a-rpc-migrations/0053_gate4a_rpc_core_create_update.sql',
  'docs/gate4a-rpc-migrations/0054_gate4a_rpc_core_status_visibility_trash_restore.sql',
  'docs/gate4a-rpc-migrations/0055_gate4a_rpc_core_set_prefs.sql',
  'docs/gate4a-rpc-migrations/0056_gate4a_rpc_public_wrappers.sql',
  'docs/gate4a-rpc-migrations/0057_gate4a_rpc_grants_and_invariants.sql',
  'docs/gate4a-rpc-migrations/0060_gate4a_area_weight_check.sql'
) | ForEach-Object { Join-Path $RepoRoot $_ }

foreach ($f in $Fragments) {
  if (-not (Test-Path -LiteralPath $f)) { Write-Error "Missing fragment: $f"; exit 1 }
}

$OutDir  = Join-Path $RepoRoot '.generated'
$OutPath = Join-Path $OutDir 'gate4a_rpc_consolidated.sql'
if (-not (Test-Path -LiteralPath $OutDir)) {
  New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
}

# Binary-safe LF normalization: canonical SHA was computed with LF-only
# fragments. On Windows with git autocrlf, on-disk fragments may contain
# CRLF; strip every 0x0D byte before writing so the artifact is byte-for-byte
# identical regardless of checkout line-ending policy. No other normalization.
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

$LF = [byte[]](0x0A)
$Begin  = [System.Text.Encoding]::ASCII.GetBytes("BEGIN;")
$Commit = [System.Text.Encoding]::ASCII.GetBytes("COMMIT;")

$fs = [System.IO.File]::Open($OutPath, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write)
try {
  $fs.Write($Begin, 0, $Begin.Length); $fs.Write($LF, 0, $LF.Length)
  foreach ($f in $Fragments) {
    $bytes = Strip-CR ([System.IO.File]::ReadAllBytes($f))
    $fs.Write($bytes, 0, $bytes.Length)
  }
  $fs.Write($Commit, 0, $Commit.Length); $fs.Write($LF, 0, $LF.Length)
} finally { $fs.Close() }


$ActualSha = (Get-FileHash -Algorithm SHA256 -LiteralPath $OutPath).Hash.ToLower()
$size      = (Get-Item $OutPath).Length
$lines     = (Get-Content -LiteralPath $OutPath).Count
Write-Host "Artifact: $OutPath"
Write-Host "Size:     $size bytes  Lines: $lines"
Write-Host "SHA-256:  $ActualSha"
Write-Host "Expected: $ExpectedSha"

if ($ActualSha -ne $ExpectedSha) { Write-Error "SHA-256 mismatch."; exit 2 }

$content = Get-Content -LiteralPath $OutPath -Raw
$beginCount  = ([regex]::Matches($content, '(?im)^\s*BEGIN\s*;')).Count
$commitCount = ([regex]::Matches($content, '(?im)^\s*COMMIT\s*;')).Count
$startTxn    = ([regex]::Matches($content, '(?im)^\s*START\s+TRANSACTION')).Count
$savepoints  = ([regex]::Matches($content, '(?im)^\s*(SAVEPOINT|ROLLBACK\s+TO|RELEASE\s+SAVEPOINT)\b')).Count
Write-Host "BEGIN=$beginCount COMMIT=$commitCount START_TXN=$startTxn SAVEPOINTs=$savepoints"
if ($beginCount -ne 1 -or $commitCount -ne 1 -or $startTxn -ne 0 -or $savepoints -ne 0) {
  Write-Error "Transaction-boundary invariant violated."; exit 3
}

# Static text checks.
$wrappers = ([regex]::Matches($content, '(?im)create\s+or\s+replace\s+function\s+public\.server_gate4a_')).Count
$privCores = ([regex]::Matches($content, '(?im)create\s+or\s+replace\s+function\s+private\._internal_gate4a_')).Count
$defOnly  = ([regex]::Matches($content, '(?im)security\s+definer')).Count

Write-Host "public.server_gate4a_* CREATE OR REPLACE occurrences: $wrappers"
Write-Host "private._internal_gate4a_* CREATE OR REPLACE occurrences: $privCores"
Write-Host "SECURITY DEFINER occurrences: $defOnly"

# Forbidden-symbol scan, scoped to the wrapper/core definition fragments
# ONLY (0052..0056). 0057 is intentionally excluded: its DO-block invariants
# literally mention `auth.uid(` and `public.current_user_` as forbidden
# patterns, which would otherwise produce false positives. 0060 is a CHECK
# constraint and contains neither symbol. Apply-time enforcement of the
# same rule lives inside 0057 itself and runs against pg_proc.prosrc.
$BodyFragments = @(
  'docs/gate4a-rpc-migrations/0052_gate4a_rpc_helpers.sql',
  'docs/gate4a-rpc-migrations/0053_gate4a_rpc_core_create_update.sql',
  'docs/gate4a-rpc-migrations/0054_gate4a_rpc_core_status_visibility_trash_restore.sql',
  'docs/gate4a-rpc-migrations/0055_gate4a_rpc_core_set_prefs.sql',
  'docs/gate4a-rpc-migrations/0056_gate4a_rpc_public_wrappers.sql'
) | ForEach-Object { Join-Path $RepoRoot $_ }

$bodyText = ''
foreach ($bf in $BodyFragments) {
  $bb = Strip-CR ([System.IO.File]::ReadAllBytes($bf))
  $bodyText += [System.Text.Encoding]::UTF8.GetString($bb)
}

# Strip SQL line comments (`-- ...` to end-of-line) so doc comments that
# legitimately MENTION the forbidden symbols (e.g. "does NOT reference
# auth.uid()") do not register as actual function-body references.
$bodyCode = [regex]::Replace($bodyText, '--[^\n]*', '')


$authUid  = ([regex]::Matches($bodyCode, '(?i)auth\.uid\s*\(')).Count
$currUser = ([regex]::Matches($bodyCode, '(?i)public\.current_user_')).Count


Write-Host "auth.uid() occurrences in wrapper/core bodies (0052..0056): $authUid"
Write-Host "public.current_user_ occurrences in wrapper/core bodies (0052..0056): $currUser"

# Informational only: counts inside the full artifact (includes 0057
# invariant-guard text that legitimately mentions these symbols).
$authUidFull  = ([regex]::Matches($content, '(?i)auth\.uid\s*\(')).Count
$currUserFull = ([regex]::Matches($content, '(?i)public\.current_user_')).Count
Write-Host "  (info) full-artifact mentions — auth.uid(): $authUidFull, public.current_user_: $currUserFull (0057 invariants expected to mention these as forbidden patterns)"

if ($authUid -ne 0) { Write-Error "auth.uid() must not appear in 0052..0056 wrapper/core bodies."; exit 4 }
if ($currUser -ne 0) { Write-Error "public.current_user_ must not appear in 0052..0056 wrapper/core bodies."; exit 4 }

Write-Host "Static checks passed. Artifact is ready for apply via scripts/replay-gate4a-rpc.ps1."

