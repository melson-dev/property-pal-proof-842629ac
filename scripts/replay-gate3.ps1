# scripts/replay-gate3.ps1
# Applies Gate 3 SQL migrations in approved order against $env:DB_URL.
# Fails fast on first error. Never prints $env:DB_URL.

$ErrorActionPreference = 'Stop'

if (-not $env:DB_URL) {
  Write-Error 'DB_URL is not set. Set $env:DB_URL to your proof DB connection string and re-run.'
  exit 1
}

$files = @(
  'docs/gate3-migrations/0020_gate3_extensions_enums.sql',
  'docs/gate3-migrations/0021_gate3_contacts_table.sql',
  'docs/gate3-migrations/0022_gate3_customers_table.sql',
  'docs/gate3-migrations/0023_gate3_indexes.sql',
  'docs/gate3-migrations/0024_gate3_helpers.sql',
  'docs/gate3-migrations/0025_gate3_triggers.sql',
  'docs/gate3-migrations/0026_gate3_rls.sql',
  'docs/gate3-migrations/0027_gate3_app_events_check.sql',
  'docs/gate3-migrations/0028_gate3_rpcs.sql'
)

foreach ($f in $files) {
  if (-not (Test-Path $f)) {
    Write-Error "Missing migration file: $f"
    exit 1
  }
}

Write-Host "Gate 3 replay starting: $($files.Count) files."

foreach ($f in $files) {
  Write-Host "Applying $f ..."
  & psql "$env:DB_URL" -v ON_ERROR_STOP=1 --single-transaction -f $f
  if ($LASTEXITCODE -ne 0) {
    Write-Error "psql failed on $f (exit code $LASTEXITCODE). Stopping."
    exit $LASTEXITCODE
  }
  Write-Host "OK: $f"
}

Write-Host "Gate 3 replay completed successfully."
