[CmdletBinding()]
param([string] $ConfigPath=(Join-Path (Split-Path -Parent $PSScriptRoot) 'config/agents.json'), [string] $CodexHome,
    [ValidatePattern('^[A-Za-z0-9._-]+$')][string] $PublicationTaskId, [ValidatePattern('^[a-f0-9]{64}$')][string] $PublicationSha256)
$ErrorActionPreference='Stop'
Import-Module (Join-Path $PSScriptRoot 'AgentEcosystem.psm1') -Force
. (Join-Path $PSScriptRoot 'KnowledgeCatalog.ps1')
$config=Get-EcosystemConfig -ConfigPath $ConfigPath -CodexHome $CodexHome
if ([bool]$PublicationTaskId -ne [bool]$PublicationSha256) { throw 'PublicationTaskId and PublicationSha256 must be supplied together.' }
$publicationPath=$null
if($PublicationTaskId){
    $publicationPath=Join-Path (Get-EcosystemStateRoot -Config $config -CodexHome $CodexHome) "tasks/$PublicationTaskId/knowledge-update.json"
    if((Get-EcosystemFileSha256 -Path $publicationPath) -ne $PublicationSha256){throw 'Published knowledge revision changed before indexing.'}
}
$catalog=Update-KnowledgeCatalog -Config $config -CodexHome $CodexHome
if($PublicationTaskId){
    $indexedSources=@($catalog.entries|ForEach-Object provenance|Where-Object{$_.path -eq $publicationPath -and $_.sha256 -eq $PublicationSha256})
    if(-not $indexedSources.Count){throw 'The exact published knowledge artifact was not indexed; final closure remains blocked.'}
}
[pscustomobject]@{schemaVersion=$catalog.schemaVersion;generatedAtUtc=$catalog.generatedAtUtc;coverage=$catalog.coverage;categoryCount=$catalog.categories.Count;tagCount=$catalog.tags.Count;indexedPublicationSha256=$PublicationSha256}
