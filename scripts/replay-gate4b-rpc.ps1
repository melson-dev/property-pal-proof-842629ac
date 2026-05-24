#requires -Version 5.1
# scripts/replay-gate4b-rpc.ps1
# Applies the Gate 4B RPC pack as a single atomic transaction.
# - Runs scripts/check-gate4b-rpc-artifact.ps1 first; refuses to apply
#   if static checks fail.
# - Applies docs/gate4b-rpc-migrations/0077_gate4b_rpc_pack.sql via
#   psql -v ON_ERROR_STOP=1 -f (the file owns its own outer BEGIN/COMMIT).
# - Never prints $env:DB_URL.

$ErrorActionPreference = 'Stop'

if ([string]::IsNullOrEmpty($env:DB_URL)) {
  Write-Error 'DB_URL is not set. Aborting.'
  exit 1
}

$RepoRoot = Split-Path -Parent $PSScriptRoot
$Pack     = Join-Path $RepoRoot 'docs/gate4b-rpc-migrations/0077_gate4b_rpc_pack.sql'
$Checker  = Join-Path $PSScriptRoot 'check-gate4b-rpc-artifact.ps1'

if (-not (Test-Path -LiteralPath $Pack))    { Write-Error "Missing pack: $Pack"; exit 1 }
if (-not (Test-Path -LiteralPath $Checker)) { Write-Error "Missing checker: $Checker"; exit 1 }

Write-Host 'Running static artifact checks (SHA, transaction boundaries, invariants) ...'
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $Checker
if ($LASTEXITCODE -ne 0) {
  Write-Error "Static checks failed (exit $LASTEXITCODE). Refusing to apply."
  exit $LASTEXITCODE
}

Write-Host ''
Write-Host "Applying Gate 4B RPC pack via psql -f (single outer txn owned by artifact)."
& psql "$env:DB_URL" -v ON_ERROR_STOP=1 -f $Pack
if ($LASTEXITCODE -ne 0) {
  Write-Error "psql failed with exit code $LASTEXITCODE."
  exit $LASTEXITCODE
}

Write-Host ''
Write-Host 'Gate 4B RPC pack applied successfully.'
Write-Host 'Next:'
Write-Host '  - scripts/check-gate4b-rpc.ps1     (Gate 4B RPC post-apply checks)'
Write-Host '  - scripts/check-grants-global.ps1  (global grant audit)'
