#requires -Version 5.1
# scripts/replay-gate4b-baseline.ps1
# Applies Gate 4B BASELINE SQL migrations 0070..0075 file-by-file,
# each in its own transaction via psql -v ON_ERROR_STOP=1 --single-transaction.
# Does NOT apply the Gate 4B RPC pack (0077) — that has its own replay script.
# Never prints $env:DB_URL. Stops on first error.
#
# Skipped (markdown spec/test file, not SQL):
#   - docs/gate4b-migrations/0076_gate4b_baseline_tests.md

$ErrorActionPreference = 'Stop'

if ([string]::IsNullOrEmpty($env:DB_URL)) {
  Write-Error 'DB_URL is not set. Set $env:DB_URL to your proof DB connection string and re-run.'
  exit 1
}

$files = @(
  'docs/gate4b-migrations/0070_gate4b_vocab_category_premigration.sql',
  'docs/gate4b-migrations/0071_gate4b_property_status_seed.sql',
  'docs/gate4b-migrations/0072_gate4b_app_events_check.sql',
  'docs/gate4b-migrations/0073_gate4b_properties.sql',
  'docs/gate4b-migrations/0074_gate4b_rls_grants.sql',
  'docs/gate4b-migrations/0075_gate4b_revoke_client_table_write_privileges.sql'
)

foreach ($f in $files) {
  if (-not (Test-Path $f)) {
    Write-Error "Missing migration file: $f"
    exit 1
  }
}

foreach ($f in $files) {
  Write-Host ''
  Write-Host "Applying $f ..."
  & psql "$env:DB_URL" -v ON_ERROR_STOP=1 --single-transaction -f $f
  if ($LASTEXITCODE -ne 0) {
    Write-Error "psql failed on $f (exit code $LASTEXITCODE). Stopping."
    exit $LASTEXITCODE
  }
  Write-Host "OK: $f"
}

Write-Host ''
Write-Host 'Gate 4B baseline migrations applied successfully.'
Write-Host 'Next: run scripts/check-gate4b-baseline.ps1 to verify post-apply state.'
