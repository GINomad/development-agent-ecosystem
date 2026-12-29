#Requires -Version 7.0
param([string]$OutputRoot=[IO.Path]::GetTempPath())
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
$path=Join-Path $OutputRoot ('folders-'+[guid]::NewGuid().ToString('N')+'.local.json')
$adapter=Join-Path $PSScriptRoot 'fixtures/prepare-only.cjs'
$null=& (Join-Path $root 'scripts/New-AgentProfile.ps1') -NoProject -Provider adapter -AdapterPath $adapter -AdapterSha256 (Get-FileHash -LiteralPath $adapter).Hash -Model synthetic -Storage folders -Destination $path
$config=Get-Content $path -Raw|ConvertFrom-Json
$config.runtime.stateRoot=Join-Path $OutputRoot 'offline-library'
$config.knowledge.storageMode='folders'
[IO.File]::WriteAllText($path,($config|ConvertTo-Json -Depth 100))
try{
    $result=& (Join-Path $root 'scripts/Invoke-SetupDiagnostics.ps1') -ConfigPath $path -OutputRoot $OutputRoot
    if(-not $result.Passed -or -not $result.CleanedUp -or $result.TestEntries -lt 2 -or $result.StorageMode -ne 'folders' -or $result.Roles -lt 8 -or
       -not $result.Workflow.Temporary -or $result.Workflow.Projects.Count -ne 1 -or (Get-Content $path -Raw|ConvertFrom-Json).projects.Count){throw 'Incomplete folder-mode diagnostics.'}
}finally{[IO.File]::Delete($path)}
$result
