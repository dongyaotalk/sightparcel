param([Alias("bootstrap-schema")][switch]$BootstrapSchema)
$ErrorActionPreference = 'Stop'
Push-Location (Join-Path $PSScriptRoot '..')
try {
    $options = @()
    if ($BootstrapSchema) { $options += '--bootstrap-schema' }
    python (Join-Path $PSScriptRoot 'ci_plan.py') check @options
    if ($LASTEXITCODE -ne 0) { throw "Checks failed ($LASTEXITCODE)" }
} finally {
    Pop-Location
}
