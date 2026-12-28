[CmdletBinding()]
param([string] $ConfigPath=(Join-Path (Split-Path -Parent $PSScriptRoot) 'config/agents.json'), [string] $CodexHome,
    [ValidatePattern('^[A-Za-z0-9._-]+$')][string] $PublicationTaskId, [ValidatePattern('^[a-f0-9]{64}$')][string] $PublicationSha256,
    [switch] $AsJson)
$ErrorActionPreference='Stop'
# Windows PowerShell hosts must run the same publisher as the scheduled
# PowerShell 7 job. Skipping the vault on older hosts would lose updates.
if ($PSVersionTable.PSVersion.Major -lt 7) {
    $arguments = @('-NoProfile','-NonInteractive','-File',$PSCommandPath,'-AsJson','-ConfigPath',$ConfigPath)
    if ($CodexHome) { $arguments += @('-CodexHome',$CodexHome) }
    if ($PublicationTaskId) { $arguments += @('-PublicationTaskId',$PublicationTaskId) }
    if ($PublicationSha256) { $arguments += @('-PublicationSha256',$PublicationSha256) }
    $json = & (Get-Command pwsh.exe -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source @arguments
    if ($LASTEXITCODE -ne 0) { throw 'Knowledge catalog and Obsidian publication failed in PowerShell 7.' }
    if ($AsJson) { return $json }
    return ($json | ConvertFrom-Json)
}
Import-Module (Join-Path $PSScriptRoot 'AgentEcosystem.psm1') -Force
. (Join-Path $PSScriptRoot 'KnowledgeCatalog.ps1')
$config=Get-EcosystemConfig -ConfigPath $ConfigPath -CodexHome $CodexHome
if ([bool]$PublicationTaskId -ne [bool]$PublicationSha256) { throw 'PublicationTaskId and PublicationSha256 must be supplied together.' }
# Serialize the full index + vault transaction. Releasing the inner index
# lock before export otherwise allows another task to replace the revision
# that this publisher must verify. Always recheck the inputs after waiting.
$catalogRoot=Get-KnowledgeCatalogRoot $config $CodexHome
[IO.Directory]::CreateDirectory($catalogRoot) | Out-Null
Assert-KnowledgePath $catalogRoot
Invoke-EcosystemFileLock -LockPath (Join-Path $catalogRoot 'publication.lock') -TimeoutSeconds 900 -Action {
    $publicationPath=$null
    if($PublicationTaskId){
        $publicationPath=Join-Path (Get-EcosystemStateRoot -Config $config -CodexHome $CodexHome) "tasks/$PublicationTaskId/knowledge-update.json"
        if((Get-EcosystemFileSha256 -Path $publicationPath) -ne $PublicationSha256){throw 'Published knowledge revision changed before indexing.'}
    }
    $catalogHash=$null
    $catalog=Update-KnowledgeCatalog -Config $config -CodexHome $CodexHome -IndexHash ([ref]$catalogHash)
    if($PublicationTaskId){
        $indexedSources=@($catalog.entries | Where-Object freshness -ne 'source-missing' | ForEach-Object provenance |
            Where-Object { $_.path -eq $publicationPath -and $_.sha256 -eq $PublicationSha256 -and $_.published })
        if(-not $indexedSources.Count){throw 'The exact published knowledge artifact was not indexed; final closure remains blocked.'}
    }
    # Keep the committed index on failure for a safe retry. The caller cannot
    # announce completion until the vault contains this exact catalog revision.
    $vault = & (Join-Path $PSScriptRoot 'Export-ObsidianVault.ps1') -Config $config -CodexHome $CodexHome -IfChanged
    if ($vault.Status -notin @('published','current') -or -not $catalogHash -or $vault.CatalogHash -ne $catalogHash) {
        throw 'Obsidian did not publish the indexed knowledge revision. Retry publication.'
    }
    if ($PublicationTaskId -and (Get-EcosystemFileSha256 -Path $publicationPath) -ne $PublicationSha256) {
        throw 'Published knowledge revision changed during Obsidian synchronization.'
    }
    $receipt = [pscustomobject]@{
        schemaVersion=$catalog.schemaVersion; generatedAtUtc=$catalog.generatedAtUtc; coverage=$catalog.coverage
        categoryCount=$catalog.categories.Count; tagCount=$catalog.tags.Count; indexedPublicationSha256=$PublicationSha256
        obsidianStatus=$vault.Status; obsidianCatalogHash=$catalogHash
        indexedMapHashes=@($catalog.entries | Where-Object { $_.kind -eq 'project-map' -and $_.freshness -ne 'source-missing' } | ForEach-Object provenance | ForEach-Object sha256)
    }
    if ($AsJson) { return ($receipt | ConvertTo-Json -Depth 12 -Compress) }
    $receipt
}
