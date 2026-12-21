[CmdletBinding()]
param(
    [string] $ConfigPath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'config\agents.json'),
    [string] $CodexHome
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'AgentEcosystem.psm1') -Force
$config = Get-EcosystemConfig -ConfigPath $ConfigPath -CodexHome $CodexHome
$dataRoot = Resolve-EcosystemPath -Value ([string]$config.review.monitorDataRoot) -Config $config -CodexHome $CodexHome
$promptRoot = Resolve-EcosystemPath -Value ([string]$config.review.generatedPromptRoot) -Config $config -CodexHome $CodexHome
. (Join-Path $PSScriptRoot 'McpKnowledge.ps1')
$reviewSkills=@(Get-McpSharedRoleSkills -Config $config -AgentId reviewer -CodexHome $CodexHome)
if('review-against-requirements' -notin $reviewSkills.Name){throw 'Missing PR review skill.'}
New-Item -ItemType Directory -Path $dataRoot -Force | Out-Null
New-Item -ItemType Directory -Path $promptRoot -Force | Out-Null

function Get-OptionalRepositoryValue {
    param([Parameter(Mandatory)] $Repository, [Parameter(Mandatory)][string] $Name)
    $property = $Repository.PSObject.Properties[$Name]
    if ($null -eq $property) { return '' }
    return [string]$property.Value
}

$repositories = foreach ($repository in @($config.repositories | Where-Object { [string]$_.provider -ne 'local-git' })) {
    [pscustomobject][ordered]@{
        id = [string]$repository.id
        enabled = [bool]$repository.enabled
        provider = [string]$repository.provider
        url = [string]$repository.url
        reviewApiUrl = Get-OptionalRepositoryValue -Repository $repository -Name 'reviewApiUrl'
        organizationUrl = Get-OptionalRepositoryValue -Repository $repository -Name 'organizationUrl'
        project = Get-OptionalRepositoryValue -Repository $repository -Name 'project'
        repository = [string]$repository.repository
        reviewer = if ($repository.provider -eq 'github' -and [string]$repository.reviewer -eq 'local-review') { '@me' } else { [string]$repository.reviewer }
        credentialProfile = [string]$repository.credentialProfile
        includeAuthors = @($repository.includeAuthors)
        excludeAuthors = @($repository.excludeAuthors)
    }
}
$reviewer = @($config.agents | Where-Object id -eq 'reviewer')[0]
$reviewModel = if ($reviewer.provider -eq 'codex') { [string]$reviewer.model } else {
    [string](@($config.modelRouting.tiers | Where-Object id -eq 'standard')[0].model)
}
$derived = [pscustomobject][ordered]@{
    version = 2
    schedule = [pscustomobject][ordered]@{
        pollIntervalMinutes = [int]$config.operation.automate.pollIntervalMinutes
        dailyTime = [string]$config.operation.automate.dailyTime
    }
    review = [pscustomobject][ordered]@{
        codexModel = if($reviewer.provider -eq 'codex'){$reviewModel}else{$null}
        excludeSelfAuthored = [bool]$config.review.excludeSelfAuthored
        maxFilesPerReview = [int]$config.review.maxFilesPerReview
        maxDiffCharacters = [int]$config.review.maxDiffCharacters
        skillPaths = @($reviewSkills.Path)
        promptPaths = @($promptRoot)
        mcp = [pscustomobject][ordered]@{
            mode = [string]$config.review.mcp.mode
            allowedServers = @($config.review.mcp.allowedServers)
        }
    }
    credentialProfiles = @($config.credentialProfiles)
    repositories = @($repositories)
}
if($reviewer.provider -ne 'codex'){$derived.review.PSObject.Properties.Remove('codexModel')}
$path = Join-Path $dataRoot 'config.json'
$temporary = "$path.tmp"
Write-Utf8NoBom -Path $temporary -Content (($derived | ConvertTo-Json -Depth 12) + [Environment]::NewLine)
Move-Item -LiteralPath $temporary -Destination $path -Force
[pscustomobject]@{ DataRoot = $dataRoot; ConfigPath = $path; PromptRoot = $promptRoot }
