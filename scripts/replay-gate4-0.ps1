# scripts/replay-gate4-0.ps1
# Applies Gate 4-0 SQL migrations in exact approved order.
# Never prints $env:DB_URL. Stops on first error.
#
# Skipped (markdown spec/test files, not SQL):
#   - docs/gate4-0-migrations/0034_gate4_0_seed_manifest.md
#   - docs/gate4-0-migrations/0036_gate4_0_tests.md

$ErrorActionPreference = 'Stop'

if (-not $env:DB_URL) {
  Write-Error 'DB_URL is not set. Set $env:DB_URL to your proof DB connection string and re-run.'
  exit 1
}

$files = @(
  'docs/gate4-0-migrations/0030_gate4_0_enums.sql',
  'docs/gate4-0-migrations/0031_gate4_0_vocabulary_terms.sql',
  'docs/gate4-0-migrations/0032_gate4_0_areas.sql',
  'docs/gate4-0-migrations/0033_gate4_0_feature_tags.sql',
  'docs/gate4-0-migrations/0035_gate4_0_rls_grants.sql'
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
Write-Host 'Gate 4-0 migrations applied successfully.'
