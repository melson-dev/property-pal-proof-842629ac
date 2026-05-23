#requires -Version 5.1
# Gate 4A RPC consolidated apply.
# - Rebuilds .generated/gate4a_rpc_consolidated.sql (repo-local) from the 7
#   source fragments via strict literal concatenation (BEGIN;\n + fragments
#   + COMMIT;\n) in BINARY mode, normalizing on-disk CRLF→LF so the artifact
#   matches the canonical LF-only SHA on any platform.
# - Refuses to apply unless SHA-256 matches the canonical re-baselined value.
# - Verifies transaction boundaries.
# - Applies via psql -f (artifact owns its own outer transaction; do NOT pass
#   --single-transaction).
# - Never prints $env:DB_URL.


$ErrorActionPreference = 'Stop'

if ([string]::IsNullOrEmpty($env:DB_URL)) {
  Write-Error "DB_URL environment variable is not set. Aborting."
  exit 1
}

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
  if (-not (Test-Path -LiteralPath $f)) {
    Write-Error "Missing fragment: $f"
    exit 1
  }
}

$OutDir  = Join-Path $RepoRoot '.generated'
$OutPath = Join-Path $OutDir 'gate4a_rpc_consolidated.sql'
if (-not (Test-Path -LiteralPath $OutDir)) {
  New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
}

# Binary-safe LF normalization: canonical SHA was computed against LF-only
# fragments. Strip every 0x0D byte from on-disk fragment bytes so the
# artifact is byte-for-byte identical regardless of git autocrlf policy.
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

# Strict literal concatenation in binary mode, LF wrappers.
$LF = [byte[]](0x0A)
$Begin  = [System.Text.Encoding]::ASCII.GetBytes("BEGIN;")
$Commit = [System.Text.Encoding]::ASCII.GetBytes("COMMIT;")

$fs = [System.IO.File]::Open($OutPath, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write)
try {
  $fs.Write($Begin, 0, $Begin.Length)
  $fs.Write($LF,    0, $LF.Length)
  foreach ($f in $Fragments) {
    $bytes = Strip-CR ([System.IO.File]::ReadAllBytes($f))
    $fs.Write($bytes, 0, $bytes.Length)
  }
  $fs.Write($Commit, 0, $Commit.Length)
  $fs.Write($LF,     0, $LF.Length)
} finally {
  $fs.Close()
}

$ActualSha = (Get-FileHash -Algorithm SHA256 -LiteralPath $OutPath).Hash.ToLower()

Write-Host "Artifact: $OutPath"
Write-Host "Size:     $((Get-Item $OutPath).Length) bytes"
Write-Host "SHA-256:  $ActualSha"

if ($ActualSha -ne $ExpectedSha) {
  Write-Error "SHA-256 mismatch. Expected $ExpectedSha. Refusing to apply."
  exit 2
}

# Transaction-boundary checks.
$content = Get-Content -LiteralPath $OutPath -Raw
$beginCount  = ([regex]::Matches($content, '(?im)^\s*BEGIN\s*;')).Count
$commitCount = ([regex]::Matches($content, '(?im)^\s*COMMIT\s*;')).Count
$startTxn    = ([regex]::Matches($content, '(?im)^\s*START\s+TRANSACTION')).Count
$savepoints  = ([regex]::Matches($content, '(?im)^\s*(SAVEPOINT|ROLLBACK\s+TO|RELEASE\s+SAVEPOINT)\b')).Count

Write-Host "BEGIN count: $beginCount  COMMIT count: $commitCount  START TXN: $startTxn  SAVEPOINTs: $savepoints"

if ($beginCount -ne 1 -or $commitCount -ne 1 -or $startTxn -ne 0 -or $savepoints -ne 0) {
  Write-Error "Transaction-boundary invariant violated. Refusing to apply."
  exit 3
}

Write-Host "Applying Gate 4A RPC consolidated artifact via psql -f (single outer txn owned by artifact)."
& psql "$env:DB_URL" -v ON_ERROR_STOP=1 -f $OutPath
if ($LASTEXITCODE -ne 0) {
  Write-Error "psql failed with exit code $LASTEXITCODE."
  exit $LASTEXITCODE
}

Write-Host "Gate 4A RPC consolidated artifact applied successfully."
