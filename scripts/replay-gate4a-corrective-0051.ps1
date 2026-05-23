# scripts/replay-gate4a-corrective-0051.ps1
# Applies only the Gate 4A baseline corrective grant migration (0051).
# Never prints $env:DB_URL. Stops on first error.

$ErrorActionPreference = 'Stop'

if (-not $env:DB_URL) {
  Write-Error 'DB_URL is not set. Set $env:DB_URL to your proof DB connection string and re-run.'
  exit 1
}

$file = 'docs/gate4a-migrations/0051_gate4a_revoke_client_table_write_privileges.sql'

if (-not (Test-Path $file)) {
  Write-Error "Missing migration file: $file"
  exit 1
}

Write-Host "Applying $file ..."
& psql "$env:DB_URL" -v ON_ERROR_STOP=1 --single-transaction -f $file
if ($LASTEXITCODE -ne 0) {
  Write-Error "psql failed on $file (exit code $LASTEXITCODE). Stopping."
  exit $LASTEXITCODE
}

Write-Host "OK: $file"
Write-Host "Gate 4A corrective 0051 applied successfully."
