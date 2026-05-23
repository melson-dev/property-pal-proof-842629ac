# scripts/replay-gate4a-baseline.ps1
# Applies Gate 4A BASELINE SQL migrations (schema + seed + app_events CHECK).
# Does NOT include Gate 4A RPC artifacts (0052-0060). Those remain paused
# until Gate 4A baseline is green.
# Never prints $env:DB_URL. Stops on first error.
#
# Skipped (markdown spec/test files, not SQL):
#   - docs/gate4a-migrations/0044_gate4a_seed_manifest.md
#   - docs/gate4a-migrations/0045_gate4a_app_events.md
#   - docs/gate4a-migrations/0046_gate4a_rpc_contracts.md
#   - docs/gate4a-migrations/0047_gate4a_tests.md
#   - docs/gate4a-seed-migrations/0049_gate4a_seed_tests.md
#   - docs/gate4a-app-events-migrations/0051_gate4a_app_events_tests.md

$ErrorActionPreference = 'Stop'

if (-not $env:DB_URL) {
  Write-Error 'DB_URL is not set. Set $env:DB_URL to your proof DB connection string and re-run.'
  exit 1
}

$files = @(
  'docs/gate4a-migrations/0040_gate4a_vocab_category_premigration.sql',
  'docs/gate4a-migrations/0041_gate4a_customer_requests.sql',
  'docs/gate4a-migrations/0042_gate4a_customer_request_joins.sql',
  'docs/gate4a-migrations/0043_gate4a_rls_grants.sql',
  'docs/gate4a-seed-migrations/0048_gate4a_customer_request_status_seed.sql',
  'docs/gate4a-app-events-migrations/0050_gate4a_app_events_check.sql'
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
Write-Host 'Gate 4A baseline migrations applied successfully.'
