#Requires -Version 7.0
param([string]$OutputRoot=[IO.Path]::GetTempPath())
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
$path=Join-Path $OutputRoot ('folders-'+[guid]::NewGuid().ToString('N')+'.json')
$config=Get-Content (Join-Path $root 'config/agents.json') -Raw|ConvertFrom-Json
$config.runtime.stateRoot=Join-Path $OutputRoot 'offline-library'
$config.knowledge.storageMode='folders'
[IO.File]::WriteAllText($path,($config|ConvertTo-Json -Depth 100))
try{
    $result=& (Join-Path $root 'scripts/Invoke-SetupDiagnostics.ps1') -ConfigPath $path -OutputRoot $OutputRoot
    if(-not $result.Passed -or -not $result.CleanedUp -or $result.TestEntries -lt 2 -or $result.StorageMode -ne 'folders' -or $result.Roles -lt 8){throw 'Incomplete folder-mode diagnostics.'}
}finally{[IO.File]::Delete($path)}
$result
