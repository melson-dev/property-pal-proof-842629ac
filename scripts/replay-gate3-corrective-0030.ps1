# scripts/replay-gate3-corrective-0030.ps1
# Applies only the Gate 3 corrective MAINTAIN-revoke migration (0030).
# Never prints $env:DB_URL. Stops on first error.

$ErrorActionPreference = 'Stop'

if (-not $env:DB_URL) {
  Write-Error 'DB_URL is not set. Set $env:DB_URL to your proof DB connection string and re-run.'
  exit 1
}

$file = 'docs/gate3-migrations/0030_gate3_revoke_client_table_maintain_privileges.sql'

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
Write-Host "Gate 3 corrective 0030 applied successfully."
