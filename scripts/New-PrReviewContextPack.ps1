[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[a-z0-9][a-z0-9-]*$')][string] $RepositoryId,
    [Parameter(Mandatory)][ValidateRange(1, [int]::MaxValue)][int] $PullRequestId,
    [Parameter(Mandatory)][ValidatePattern('^[0-9a-fA-F]{7,64}$')][string] $SourceCommit,
    [string[]] $KnowledgeId = @(),
    [string[]] $KnowledgePath = @(),
    [switch] $AutoSelectVerified,
    [string[]] $ChangedFiles = @(),
    [string] $RelationNote,
    [string] $OutputPath,
    [string] $ConfigPath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'config\agents.json'),
    [string] $CodexHome
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'PrReviewKnowledge.ps1')
if (-not $PSBoundParameters.ContainsKey('ConfigPath')) {
    $localConfig=Join-Path (Split-Path -Parent $PSScriptRoot) 'config/agents.local.json'
    if (Test-Path -LiteralPath $localConfig -PathType Leaf) { $ConfigPath=$localConfig }
}
$config = Get-EcosystemConfig -ConfigPath $ConfigPath -CodexHome $CodexHome
if ($KnowledgePath.Count) { throw 'Direct knowledge paths are disabled. Select MCP entry IDs using -KnowledgeId.' }
if ($AutoSelectVerified -and $KnowledgeId.Count) { throw 'AutoSelectVerified cannot be combined with KnowledgeId.' }
$selection = Get-PrReviewKnowledge -Config $config -RepositoryId $RepositoryId -CodexHome $CodexHome -ChangedFiles $ChangedFiles
$repository = $selection.Repository
$project = $selection.Project
$stateRoot = Get-EcosystemStateRoot -Config $config -CodexHome $CodexHome
$ids = if ($AutoSelectVerified) { $selection.OrderedIds } else { $KnowledgeId | Select-Object -Unique }
if ($AutoSelectVerified -and -not $ids) {
    return [pscustomobject]@{ Path=$null; SourceCount=0; SourceBytes=0; Status='no-applicable-knowledge' }
}
$items = [Collections.Generic.List[object]]::new()
$totalBytes = 0
foreach ($id in $ids) {
    $item = Read-PrReviewKnowledge -Selection $selection -Id $id
    $size = [Text.Encoding]::UTF8.GetByteCount($item.Content) + [int]($items.Count -gt 0)
    if ($size + $totalBytes -gt 240KB) {
        if ($AutoSelectVerified) { continue }
        throw 'Selected verified context exceeds the 240 KiB limit.'
    }
    $items.Add($item)
    $totalBytes += $size
}
if (-not $items.Count) { throw "No verified managed knowledge is available for project '$($project.id)'." }
$key = "$($repository.provider)/$RepositoryId/$PullRequestId"
# Persist only MCP references. Rehydrate evidence from the authenticated vault at use time.
$contextContent = Format-PrReviewKnowledge -Items $items.ToArray() -RelationNote $RelationNote
$context = [ordered]@{
    version = 2
    generatedAtUtc = [DateTime]::UtcNow.ToString('o')
    pullRequests = @([ordered]@{
        key = $key
        repositoryId = $RepositoryId
        projectId = [string]$project.id
        repositoryUrl = [string]$repository.url
        pullRequestId = [string]$PullRequestId
        sourceCommit = $SourceCommit.ToLowerInvariant()
        sources = @($items | ForEach-Object { $_.Source })
        relationNote = $RelationNote
        content = $contextContent
    })
}
$serialized = (($context | ConvertTo-Json -Depth 12) | ConvertFrom-Json) | ConvertTo-Json -Depth 12
$context.pullRequests[0].digest = ([BitConverter]::ToString(([Security.Cryptography.SHA256]::Create()).ComputeHash([Text.Encoding]::UTF8.GetBytes($serialized)))).Replace('-', '').ToLowerInvariant()
if (-not $OutputPath) {
    $outputRoot = Join-Path $stateRoot 'review-context-packs'
    $OutputPath = Join-Path $outputRoot ("$RepositoryId-pr-$PullRequestId-$($SourceCommit.Substring(0,7)).json")
}
New-Item -ItemType Directory -Force -Path (Split-Path -Parent $OutputPath) | Out-Null
Write-Utf8NoBom -Path $OutputPath -Content (($context | ConvertTo-Json -Depth 12) + [Environment]::NewLine)
[pscustomobject]@{ Path=[IO.Path]::GetFullPath($OutputPath); Key=$key; Digest=[string]$context.pullRequests[0].digest; SourceCount=$items.Count; SourceBytes=$totalBytes }
