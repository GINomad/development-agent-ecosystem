#Requires -Version 7.0
param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Schema)
$ErrorActionPreference = 'Stop'
if (-not (Test-Json -Json (Get-Content -LiteralPath $Path -Raw -Encoding UTF8) -SchemaFile $Schema)) {
    throw 'JSON schema validation failed.'
}
