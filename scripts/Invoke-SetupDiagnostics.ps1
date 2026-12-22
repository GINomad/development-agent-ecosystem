#Requires -Version 7.0
# Prepare each selected project with private task state. Keep synthetic Git,
# storage and role tests separate from the operator's workspaces and library.
[CmdletBinding()]
param([string]$ConfigPath=(Join-Path $PSScriptRoot '../config/agents.json'),
    [string]$CodexHome,[string]$OutputRoot,[switch]$Regression)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module (Join-Path $PSScriptRoot 'AgentEcosystem.psm1') -Force
$instance=Get-EcosystemConfig -ConfigPath $ConfigPath -CodexHome $CodexHome
$root=Get-EcosystemRoot
$base=if($OutputRoot){[IO.Path]::GetFullPath($OutputRoot)}else{Join-Path ([IO.Path]::GetTempPath()) 'dae'}
$run=if($Regression){
    & (Join-Path $PSScriptRoot 'New-HealthValidationOutputRoot.ps1') -BaseRoot $base
}else{Join-Path $base ('hv-'+[guid]::NewGuid().ToString('N').Substring(0,12))}
if((Test-Path -LiteralPath $run) -or (Split-Path -Leaf $run) -notmatch '^hv-[a-f0-9]{12}$'){throw 'Expected a fresh validation directory.'}
try{
    if($Regression){
        $suite=@(& (Join-Path $PSScriptRoot 'Test-AgentEcosystem.ps1') -ConfigPath $ConfigPath -CodexHome $CodexHome -OutputRoot $run -PreparedHealthRoot)
        if($suite.Count -ne 1 -or -not $suite[0].Passed){throw 'Full validation failed.'}
        $result=$suite[0]
    }else{
        [void][IO.Directory]::CreateDirectory($run)
        $scope=& (Join-Path $PSScriptRoot 'Test-SetupProjects.ps1') -ConfigPath $ConfigPath -CodexHome $CodexHome -OutputRoot $run
        $sample=Get-Content (Join-Path $root 'config/agents.json') -Raw|ConvertFrom-Json -Depth 100
        $sample.knowledge.storageMode=$instance.knowledge.storageMode
        $sample.runtime.stateRoot=Join-Path $run 'isolated'
        $sample.knowledge.wiki.outputRoot=Join-Path $run 'sample-wiki'
        $sample.knowledge.seedSources=@()
        $sample.knowledge.wiki.chatArtifacts.enabled=$false
        $sample.knowledge.wiki.chatArtifacts.projects=@()
        $samplePath=Join-Path $run 'sample.json'
        [IO.File]::WriteAllText($samplePath,($sample|ConvertTo-Json -Depth 100))
        $library=& (Join-Path $root 'tests/Test-ObsidianCatalog.ps1') -StorageMode $sample.knowledge.storageMode -OutputRoot $run
        $roles=& (Join-Path $root 'tests/Test-McpKnowledge.ps1') -ConfigPath $samplePath -OutputRoot (Join-Path $run 'roles') -CodexHome (Join-Path $run 'home')
        if(-not $library.Passed -or $library.CatalogEntries -lt 2 -or -not $roles.Passed -or $roles.ObservedMcpCalls -lt 1){throw 'Installation self-test failed.'}
        $result=[pscustomobject]@{Passed=$scope.Passed;Workflow=$scope;StorageMode=$sample.knowledge.storageMode;TestEntries=$library.CatalogEntries;Roles=$roles.Roles;McpCalls=$roles.ObservedMcpCalls}
    }
}finally{
    if(Test-Path -LiteralPath $run){
        $dir=Get-Item -LiteralPath $run -Force
        if(-not $dir.PSIsContainer -or ($dir.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
           $dir.FullName -ne [IO.Path]::GetFullPath($run) -or $dir.Parent.FullName -ne [IO.Path]::GetFullPath($base).TrimEnd('\','/') -or
           $dir.Name -notmatch '^hv-[0-9a-f]{12}$'){throw 'Unsafe diagnostic cleanup target.'}
        Remove-Item -LiteralPath $dir.FullName -Recurse -Force -ErrorAction Stop
        if(Test-Path -LiteralPath $run){throw 'Diagnostic cleanup did not finish.'}
    }
}
$result|Add-Member -NotePropertyName CleanedUp -NotePropertyValue $true
$result
