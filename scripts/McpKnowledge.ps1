Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot 'KnowledgeCatalog.ps1')

function Assert-McpSourcePath {
    param([Parameter(Mandatory)][string] $Path)
    try { Assert-KnowledgePath -Path $Path }
    catch { if ($_.Exception.Message -match 'reparse points') { throw 'MCP sources must not traverse reparse points.' }; throw }
}

. (Join-Path $PSScriptRoot 'Read-McpBoundSnapshot.ps1')

# Shared read-only MCP provider for sessions, background curation and review packs.
# The receipt lives outside the editable vault. The authoring index is a generation
# fence only. Neither its records nor provenance paths supply fallback text.
function Get-McpVaultSnapshot {
    param([Parameter(Mandatory)]$Config,[string]$CodexHome)
    $state=Get-EcosystemStateRoot -Config $Config -CodexHome $CodexHome
    # A publisher replaces the catalog, vault and receipt in sequence. Join its
    # existing lock as a reader, without creating files in a read-only session.
    $lock=Join-Path $state 'knowledge-catalog/publication.lock'
    $reader=$null
    if([IO.File]::Exists($lock)){
        Assert-McpSourcePath $lock
        $wait=[Diagnostics.Stopwatch]::StartNew()
        while(!$reader){
            try { $reader=[IO.File]::Open($lock,'Open','Read','Read') }
            catch [IO.IOException] {
                if(($_.Exception.HResult -band 65535) -notin 32,33 -or $wait.Elapsed.TotalSeconds -ge 60){throw}
                Start-Sleep -Milliseconds 100
            }
        }
    }
    try { Read-McpPublishedIndex $Config $state }
    finally { if($reader){$reader.Dispose()} }
}

function Read-McpPublishedIndex($Config,$state) {
    $storage=Get-KnowledgeStorage $Config $state
    $vault=$storage.vault
    $receipt=Join-Path $storage.root 'metrics.json'
    $index=Join-Path $vault 'Published/.mcp-index.json'
    $catalog=Join-Path $state 'knowledge-catalog/index.json'
    foreach($path in @($receipt,$index,$catalog)){
        if(-not [IO.File]::Exists($path)){throw 'Knowledge is not published. Run Update-KnowledgeCatalog before retrying.'}
        Assert-McpSourcePath $path
    }
    $info=Read-KnowledgeJson $receipt
    if($info.status -notin @('current','published') -or (Get-KnowledgeProperty $info 'mcpIndexHash' '') -notmatch '^[a-f0-9]{64}$'){
        throw 'Knowledge publication is incomplete. Refresh the library before reading knowledge.'
    }
    $bound=Read-McpBoundSnapshot -Path $index -ExpectedSha256 $info.mcpIndexHash -Label 'Published knowledge index'
    $snapshot=$bound.Text|ConvertFrom-Json
    if($snapshot.format -ne 1 -or $snapshot.catalogHash -ne $info.catalogHash -or $snapshot.entries.Count -ne $info.catalogEntries -or $snapshot.catalogHash -ne (Get-EcosystemFileSha256 -Path $catalog)){
        throw 'Source revision changed. Publish the current knowledge library before reading knowledge.'
    }
    $snapshot|Add-Member -NotePropertyName vault -NotePropertyValue $vault
    $snapshot|Add-Member -NotePropertyName storageMode -NotePropertyValue $storage.storageMode
    $snapshot
}

function Get-McpCardPath($Snapshot,$Entry) {
    if($Entry.id -cnotmatch '^kn-[a-f0-9]{24}$' -or $Entry.noteSha256 -notmatch '^[a-f0-9]{64}$'){throw 'Invalid published knowledge binding.'}
    Join-Path $Snapshot.vault "Published/Catalog/$($Entry.id).md"
}

function Read-McpCardText {
    param([string]$Path,[string]$Sha256,[int]$Offset,[int]$Length)
    if(-not [IO.File]::Exists($Path)){throw 'Source revision changed. Published note missing.'}
    Assert-McpSourcePath $Path
    if([IO.FileInfo]::new($Path).Length -gt 4194304){throw 'Source exceeds the bounded read size; use a focused knowledge entry.'}
    $note=Read-McpBoundSnapshot -Path $Path -ExpectedSha256 $Sha256 -Label 'Source'
    $note.Text.Substring($Offset,$Length).Replace('&#33;[','![').Replace('&lt;','<').Replace('&amp;','&')
}

function Read-McpVaultRecord {
    param([Parameter(Mandatory)]$Snapshot,[Parameter(Mandatory)]$Entry)
    $path=Get-McpCardPath $Snapshot $Entry
    $text=Read-McpCardText $path $Entry.noteSha256 $Entry.contentOffset $Entry.contentLength
    $record=$Entry.PSObject.Copy()
    $record | Add-Member -NotePropertyName content -NotePropertyValue $text
    $record
}

function Get-McpKnowledgeSources {
    param([Parameter(Mandatory)] $Config, [Parameter(Mandatory)][string] $AgentId,
        [string[]] $RepositoryIds = @(), [string] $CodexHome, [switch] $SkillsOnly)
    $agent = @($Config.agents | Where-Object { [string]$_.id -eq $AgentId }) | Select-Object -First 1
    if (-not $agent) { throw "Unknown MCP role '$AgentId'." }
    $sources = [Collections.Generic.List[object]]::new()
    $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    function Add-Source([string]$Id, [string]$Kind, [string]$Path) {
        $full = [IO.Path]::GetFullPath($Path)
        if (-not (Test-Path -LiteralPath $full -PathType Leaf) -or -not $seen.Add($full)) { return }
        Assert-McpSourcePath -Path $full
        $sources.Add([ordered]@{ id=$Id; kind=$Kind; path=$full; sha256=(Get-EcosystemFileSha256 -Path $full) })
    }
    if (-not $SkillsOnly) {
        $snapshot=Get-McpVaultSnapshot -Config $Config -CodexHome $CodexHome
        $scopedProjects = @('global') + @($Config.projects | Where-Object { $_.enabled -and @($_.repositoryIds | Where-Object { $_ -in $RepositoryIds }).Count } | ForEach-Object { [string]$_.id })
        foreach($entry in @(Find-KnowledgeEntries -Catalog $snapshot -ProjectIds $scopedProjects)){
            $path=Get-McpCardPath $snapshot $entry
            $item=[ordered]@{id=('entry/'+$entry.id);kind='knowledge';path=$path;sha256=$entry.noteSha256;provider=$snapshot.storageMode}
            foreach($key in @('knowledgeId','projectId','title','description','applicability','category','tags','status','freshness','version','updatedAtUtc','sourceBindings','revalidation','classificationSource','provenance','contentOffset','contentLength','chatEvidence')){
                $item[$key]=Get-KnowledgeProperty $entry $key
            }
            Set-PublishedKnowledgeLink $item $snapshot ('Catalog/'+$entry.id+'.md') -RelativeOnly
            if($entry.kind -eq 'document'){
                $prefix=if($entry.projectId -eq 'global'){'global/'}else{'project/'+$entry.projectId+'/'}
                $item.alias=$prefix+$entry.knowledgeId
            }
            $sources.Add($item)
        }
    }
    $skillPaths = @($agent.skillPaths | ForEach-Object { Resolve-EcosystemPath -Value ([string]$_) -Config $Config -CodexHome $CodexHome })
    $skillPaths += @(& (Join-Path $PSScriptRoot 'Get-ProjectSkillPaths.ps1') -Config $Config -AgentId $AgentId -RepositoryIds $RepositoryIds -CodexHome $CodexHome)
    foreach ($path in $skillPaths) {
        $name = Split-Path -Leaf (Split-Path -Parent $path)
        $index = $sources.Count
        Add-Source ('skill/'+$name+'/'+$index) 'skill' $path
    }
    @($sources)
}

# Background jobs span repositories. Their common input must contain only
# role-approved shared skills, never a union of private project instructions.
function Get-McpSharedRoleSkills {
    param($Config,[ValidateSet('wiki_curator','reviewer')][string]$AgentId,[string]$CodexHome)
    $role=@($Config.agents|Where-Object id -eq $AgentId)
    $sources=@(Get-McpKnowledgeSources -Config $Config -AgentId $AgentId -SkillsOnly -CodexHome $CodexHome)
    if($role.Count -ne 1 -or $sources.Count -ne @($role[0].skillPaths).Count){throw "Missing or duplicate shared skill for $AgentId."}
    $base=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../plugins/development-agent-ecosystem/skills'))+[IO.Path]::DirectorySeparatorChar
    foreach($source in $sources){
        # Windows PowerShell 5.1 also runs the scheduled review wrapper.
        if(-not $source.path.StartsWith($base,[StringComparison]::OrdinalIgnoreCase)){throw "Unexpected shared skill root for $AgentId."}
        $relative=$source.path.Substring($base.Length).Replace('\','/')
        if($relative -cnotmatch '^([a-z0-9-]+)/SKILL\.md$'){throw "Unexpected shared skill location for $AgentId."}
        $name=$Matches[1]
        $bound=Read-McpBoundSnapshot -Path $source.path -ExpectedSha256 $source.sha256 -Label 'Role skill'
        [pscustomobject]@{Name=$name;Path=$source.path;Sha256=$bound.Sha256;Bytes=$bound.Bytes;Text=$bound.Text}
    }
}
