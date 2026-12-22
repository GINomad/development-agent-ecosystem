[CmdletBinding(DefaultParameterSetName='repository')]
param(
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_-][A-Za-z0-9._-]*$')][string] $TaskId,
    [Parameter(Mandatory,ParameterSetName='project')][switch] $ProjectScope,
    [Parameter(Mandatory,ParameterSetName='repository')][ValidatePattern('^[a-z0-9][a-z0-9-]*$')][string] $RepositoryId,
    [Parameter(Mandatory)][string] $RunId,
    [Parameter(Mandatory)][string] $LeaseId,
    [ValidateSet('status','search','context','impact','preview')][string] $Mode = 'context',
    [ValidateLength(0,4096)][string] $Query = '',
    [ValidateRange(1,20)][int] $Limit = 8,
    [ValidateRange(1,3)][int] $Depth = 2,
    [string] $ConfigPath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'config/agents.json'),
    [string] $CodexHome
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'AgentEcosystem.psm1') -Force
$config = Get-EcosystemConfig -ConfigPath $ConfigPath -CodexHome $CodexHome
$stateRoot = Get-EcosystemStateRoot -Config $config -CodexHome $CodexHome
$taskRoot = Join-Path $stateRoot "tasks/$TaskId"
if ($Mode -in 'search','context' -and [string]::IsNullOrWhiteSpace($Query)) { throw 'Supply a symbol or a repository-relative path.' }

. (Join-Path $PSScriptRoot 'TaskCodeGraphScope.ps1')
$selection = @{ TaskId=$TaskId; ConfigPath=$ConfigPath; CodexHome=$CodexHome }
if (!$ProjectScope) { $selection.RepositoryId = $RepositoryId }
$workspaces = @(& (Join-Path $PSScriptRoot 'Resolve-TaskWorkspace.ps1') @selection)
$scope = @{Config=$config; TaskRoot=$taskRoot; Workspaces=$workspaces; RunId=$RunId; LeaseId=$LeaseId; CodexHome=$CodexHome}
$null = Assert-TaskCodeGraphScope @scope
$maps = @(foreach ($ws in $workspaces) {
    & (Join-Path $PSScriptRoot 'Update-RepositoryKnowledgeMap.ps1') -RepositoryId $ws.RepositoryId -Workspace $ws.Path -OutputRoot (Join-Path $stateRoot 'repository-maps')
})
& (Join-Path $PSScriptRoot 'Invoke-RepositoryCodeGraph.ps1') @scope -Maps $maps -ProjectScope:$ProjectScope -Mode $Mode -Query $Query -Limit $Limit -Depth $Depth
