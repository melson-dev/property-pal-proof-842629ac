#requires -Version 5.1
# scripts/replay-gate4b-baseline.ps1
# Applies Gate 4B BASELINE SQL migrations 0070..0075 file-by-file using
# absolute paths and psql -v ON_ERROR_STOP=1 -f. Each file owns its own
# transaction boundary (or runs in psql's implicit single-statement
# autocommit when no BEGIN/COMMIT is present in the file). We do NOT pass
# --single-transaction, so files that already contain BEGIN/COMMIT do not
# get double-wrapped.
# Does NOT apply 0076 (markdown spec) or the Gate 4B RPC pack (0077).
# Never prints $env:DB_URL. Stops on first error.

$ErrorActionPreference = 'Stop'

if ([string]::IsNullOrEmpty($env:DB_URL)) {
  Write-Error 'DB_URL is not set. Set $env:DB_URL to your proof DB connection string and re-run.'
  exit 1
}

$RepoRoot = Split-Path -Parent $PSScriptRoot

$relFiles = @(
  'docs/gate4b-migrations/0070_gate4b_vocab_category_premigration.sql',
  'docs/gate4b-migrations/0071_gate4b_property_status_seed.sql',
  'docs/gate4b-migrations/0072_gate4b_app_events_check.sql',
  'docs/gate4b-migrations/0073_gate4b_properties.sql',
  'docs/gate4b-migrations/0074_gate4b_rls_grants.sql',
  'docs/gate4b-migrations/0075_gate4b_revoke_client_table_write_privileges.sql'
)

$files = @()
foreach ($rel in $relFiles) {
  $abs = Join-Path $RepoRoot $rel
  if (-not (Test-Path -LiteralPath $abs)) {
    Write-Error "Missing migration file: $abs"
    exit 1
  }
  $files += $abs
}

foreach ($abs in $files) {
  Write-Host ''
  Write-Host "Applying $abs ..."
  & psql "$env:DB_URL" -v ON_ERROR_STOP=1 -f $abs
  if ($LASTEXITCODE -ne 0) {
    Write-Error "psql failed on $abs (exit code $LASTEXITCODE). Stopping."
    exit $LASTEXITCODE
  }
  Write-Host "OK: $abs"
}

Write-Host ''
Write-Host 'Gate 4B baseline migrations applied successfully.'
Write-Host 'Next: run scripts/check-gate4b-baseline.ps1 to verify post-apply state.'
