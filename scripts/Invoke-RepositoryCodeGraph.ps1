[CmdletBinding()]
param(
    [Parameter(Mandatory)][object[]] $Workspaces,
    [Parameter(Mandatory)][object[]] $Maps,
    [string] $CodexHome,
    [Parameter(Mandatory)] $Config,
    [Parameter(Mandatory)][string] $TaskRoot,
    [Parameter(Mandatory)][string] $RunId,
    [Parameter(Mandatory)][string] $LeaseId,
    [switch] $ProjectScope,
    [ValidateSet('status','search','context','impact','preview')][string] $Mode,
    [string] $Query,
    [ValidateRange(1,20)][int] $Limit,
    [ValidateRange(1,3)][int] $Depth
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'TaskCodeGraphScope.ps1')
$scope = @{Config=$Config; TaskRoot=$TaskRoot; Workspaces=$Workspaces; RunId=$RunId; LeaseId=$LeaseId; CodexHome=$CodexHome}
$projectId = Assert-TaskCodeGraphScope @scope
$graphRoot = Join-Path $taskRoot 'code-graph'
$cacheDirectory = Join-Path $graphRoot $projectId
$inputs = @(foreach ($ws in $Workspaces) {
    $id = $ws.RepositoryId
    $map = @($Maps | Where-Object RepositoryId -CEQ $id)
    if ($map.Count -ne 1) { throw 'Code graph needs exactly one map per repository.' }
    $cachePath = Join-Path $cacheDirectory "$id.json"
    foreach ($path in @($graphRoot,$cacheDirectory,$cachePath)) {
        if ((Test-Path -LiteralPath $path) -and ((Get-Item -LiteralPath $path -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw 'Unexpected link in the project code graph cache.'
        }
    }
    [ordered]@{
        repositoryId=$id; workspace=$ws.Path; baseSha=$ws.BaseSha
        mapPath=$map[0].MapPath; sourceFingerprint=$map[0].SourceFingerprint; cache=$cachePath
    }
})
$peers = @()
if ($ProjectScope) {
    . (Join-Path $PSScriptRoot 'ProjectCodeGraphSources.ps1')
    $peers = @(Get-ProjectGraphPeers -Config $Config -ProjectId $projectId -Assigned @($Workspaces.RepositoryId) -CodexHome $CodexHome)
    foreach ($peer in $peers) {
        if (!$peer.PSObject.Properties['revision']) { continue }
        $path = Join-Path $cacheDirectory ($peer.repositoryId+'.json')
        if ((Test-Path -LiteralPath $path) -and ((Get-Item -LiteralPath $path -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Linked sibling graph cache.' }
        $peer | Add-Member -NotePropertyName cache -NotePropertyValue $path
    }
}
$inputJson = [ordered]@{
    peers=$peers
    projectId=$projectId; repositories=$inputs
    mode=$Mode.ToLowerInvariant(); query=$Query.Trim(); limit=$Limit; depth=$Depth
} | ConvertTo-Json -Compress -Depth 5
$result = & (Join-Path $PSScriptRoot 'Invoke-CodeGraphNode.ps1') -InputJson $inputJson

if ((Assert-TaskCodeGraphScope @scope) -cne $projectId -or $result.projectId -cne $projectId) { throw 'Graph scope changed during discovery.' }
foreach ($inputRepo in $inputs) {
    $after = & (Join-Path $PSScriptRoot 'Update-RepositoryKnowledgeMap.ps1') -RepositoryId $inputRepo.repositoryId -Workspace $inputRepo.workspace -OutputRoot (Split-Path -Parent $inputRepo.mapPath) -FingerprintOnly
    if ($after.SourceFingerprint -ne $inputRepo.sourceFingerprint) {
        throw 'Code graph source changed during discovery. Refresh before using it.'
    }
}
$result
