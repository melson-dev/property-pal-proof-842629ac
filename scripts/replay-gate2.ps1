#requires -Version 5.1
# Gate 2 replay — applies docs/gate2-migrations/0010..0016 in order.
# Uses $env:DB_URL (must be set in the current shell). Never prints DB_URL.
# Fails fast on first error.

$ErrorActionPreference = 'Stop'

if (-not $env:DB_URL) {
  Write-Error 'DB_URL is not set in the current shell. Set $env:DB_URL before running.'
  exit 1
}

$files = @(
  'docs/gate2-migrations/0010_gate2_storage_buckets.sql',
  'docs/gate2-migrations/0011_gate2_storage_helpers.sql',
  'docs/gate2-migrations/0012_gate2_storage_policies.sql',
  'docs/gate2-migrations/0013_gate2_app_events.sql',
  'docs/gate2-migrations/0014_gate2_storage_upload_intents.sql',
  'docs/gate2-migrations/0015_gate2_rate_limit.sql',
  'docs/gate2-migrations/0016_gate2_grants.sql'
)

foreach ($f in $files) {
  if (-not (Test-Path $f)) {
    Write-Error "Missing migration file: $f"
    exit 1
  }
}

Write-Host '=== Gate 2 replay starting ==='
foreach ($f in $files) {
  Write-Host ">>> Applying $f"
  & psql $env:DB_URL -v ON_ERROR_STOP=1 --single-transaction -f $f
  if ($LASTEXITCODE -ne 0) {
    Write-Error "psql failed on $f (exit $LASTEXITCODE). Stopping."
    exit $LASTEXITCODE
  }
  Write-Host "    OK: $f"
}
Write-Host '=== Gate 2 replay complete ==='
