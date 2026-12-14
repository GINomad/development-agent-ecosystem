Set-StrictMode -Version Latest
. (Join-Path $PSScriptRoot 'KnowledgeCatalog.ps1')

function Assert-McpSourcePath {
    param([Parameter(Mandatory)][string] $Path)
    try { Assert-KnowledgePath -Path $Path }
    catch { if ($_.Exception.Message -match 'reparse points') { throw 'MCP sources must not traverse reparse points.' }; throw }
}

function Get-McpKnowledgeSources {
    param([Parameter(Mandatory)] $Config, [Parameter(Mandatory)][string] $AgentId,
        [string[]] $RepositoryIds = @(), [string] $CodexHome)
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
    $roots = @([pscustomobject]@{id='global'; path=(Resolve-EcosystemPath -Value ([string]$Config.knowledge.technicalRoot) -Config $Config -CodexHome $CodexHome)})
    foreach ($project in @($Config.projects | Where-Object { $_.enabled -and @($_.repositoryIds | Where-Object { $_ -in $RepositoryIds }).Count })) {
        $roots += [pscustomobject]@{id=('project/'+[string]$project.id); path=(Resolve-EcosystemPath -Value ([string]$project.domainKnowledgeRoot) -Config $Config -CodexHome $CodexHome)}
    }
    foreach ($root in $roots) {
        if (-not (Test-Path -LiteralPath $root.path -PathType Container)) { continue }
        Assert-McpSourcePath -Path $root.path
        foreach ($file in @(Get-ChildItem -LiteralPath $root.path -Recurse -File | Where-Object { $_.Extension -in @('.md','.txt','.json','.yaml','.yml') } | Sort-Object FullName)) {
            $relative = $file.FullName.Substring($root.path.TrimEnd('\','/').Length + 1).Replace('\','/')
            # Skills are supplied only through the role/project skill allowlist below.
            if ($relative -match '(^|/)skills/') { continue }
            Add-Source ($root.id+'/'+$relative) 'knowledge' $file.FullName
        }
    }
    $catalog = Get-KnowledgeCatalog -Config $Config -CodexHome $CodexHome
    # The link is signed session metadata. Published Markdown never supplies agent input.
    $vaultPages=$null
    try {
        $state=Get-EcosystemStateRoot -Config $Config -CodexHome $CodexHome
        $enabled=Join-Path $state 'obsidian/enabled.json'
        $published=Join-Path $state 'obsidian/Agent Knowledge/Published'
        $marker=Join-Path $published '.ecosystem.json'
        $catalogIndex=Join-Path (Get-KnowledgeCatalogRoot $Config $CodexHome) 'index.json'
        if ((Test-Path -LiteralPath $enabled) -and (Test-Path -LiteralPath $marker)) {
            Assert-McpSourcePath $enabled
            Assert-McpSourcePath $marker
            $owner=Read-KnowledgeJson $marker
            if ((Read-KnowledgeJson $enabled).enabled -and $owner.owner -eq 'development-agent-ecosystem' -and $owner.format -ge 3 -and $owner.catalogHash -eq (Get-EcosystemFileSha256 -Path $catalogIndex)) {
                $vaultPages=Join-Path $published 'Catalog'
                Assert-McpSourcePath $vaultPages
            }
        }
    } catch { $vaultPages=$null }
    $scopedProjects = @('global') + @($Config.projects | Where-Object { $_.enabled -and @($_.repositoryIds | Where-Object { $_ -in $RepositoryIds }).Count } | ForEach-Object { [string]$_.id })
    foreach ($entry in @(Find-KnowledgeEntries -Catalog $catalog -ProjectIds $scopedProjects)) {
        $catalogRoot = [IO.Path]::GetFullPath((Get-KnowledgeCatalogRoot $Config $CodexHome)).TrimEnd('\','/')
        $path = [IO.Path]::GetFullPath((Join-Path $catalogRoot $entry.recordPath))
        if (-not $path.StartsWith($catalogRoot+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)) { throw 'Knowledge path escapes catalog.' }
        if (-not (Test-Path -LiteralPath $path)) { continue }
        Assert-McpSourcePath -Path $path
        $item=[ordered]@{id=('entry/'+$entry.id);kind='knowledge';path=$path;sha256=(Get-EcosystemFileSha256 -Path $path);knowledgeId=$entry.knowledgeId;projectId=$entry.projectId;title=$entry.title;description=$entry.description;category=$entry.category;tags=@($entry.tags);freshness=$entry.freshness;status=$entry.status;version=$entry.version;provenance=@($entry.provenance)}
        if ($vaultPages -and $entry.id -cmatch '^kn-[a-f0-9]{24}$') {
            $card=Join-Path $vaultPages ($entry.id+'.md')
            if ([IO.File]::Exists($card) -and -not ([IO.File]::GetAttributes($card) -band [IO.FileAttributes]::ReparsePoint)) {
                $item.obsidianUri='obsidian://open?vault=Agent%20Knowledge&file=Published%2FCatalog%2F'+$entry.id+'.md'
            }
        }
        $sources.Add($item)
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
