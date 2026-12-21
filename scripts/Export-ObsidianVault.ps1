#Requires -Version 7.0
[CmdletBinding()]
param(
    [string]$ConfigPath=(Join-Path $PSScriptRoot '../config/agents.json'),
    [string]$CodexHome,
    [object]$Config,
    [switch]$IfChanged
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module (Join-Path $PSScriptRoot 'AgentEcosystem.psm1') -Force
. (Join-Path $PSScriptRoot 'KnowledgeCatalog.ps1')
if (-not $Config) { $config=Get-EcosystemConfig -ConfigPath $ConfigPath -CodexHome $CodexHome }
$state=Get-EcosystemStateRoot -Config $config -CodexHome $CodexHome
$wiki=Resolve-EcosystemPath -Value $config.knowledge.wiki.outputRoot -Config $config -CodexHome $CodexHome
$storage=Get-KnowledgeStorage $config $state
$homeRoot=$storage.root
$vault=$storage.vault
$target=Join-Path $vault 'Published'
$marker=Join-Path $target '.ecosystem.json'
$metricsPath=Join-Path $homeRoot 'metrics.json'
function Read-Document([string]$Path) { Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json -Depth 100 }
function Assert-PlainDirectory([string]$Path) {
    $directory=[IO.Directory]::CreateDirectory($Path)
    if($directory.Attributes -band [IO.FileAttributes]::ReparsePoint){throw "Unexpected link at $Path"}
}
function Label([string]$Value) { ($Value -replace '[\r\n\[\]<>|]',' ').Trim() }
function Quote-Property([string]$Value) { ConvertTo-Json -InputObject $Value -Compress }
function ConvertTo-SafeNote([string]$Text) {
    # Published text is evidence. Do not fetch remote images or render active HTML.
    $safe=$Text -replace '!\[([^\]]*)\]\((?!\.\./Media/)[^)]+\)','$1' -replace '<','&lt;'
    return $safe
}
function Save-Note([string]$Path,[string]$Text) {
    [IO.File]::WriteAllText($Path,(ConvertTo-SafeNote $Text),[Text.UTF8Encoding]::new($false))
}
function Get-PropertyValue($Object,[string]$Name,[string]$Default='') {
    if($null -ne $Object -and $Object.PSObject.Properties[$Name] -and $null -ne $Object.$Name){return [string]$Object.$Name}
    return $Default
}
function Save-Metrics([hashtable]$Metrics) {
    $temporary="$metricsPath.$([guid]::NewGuid().ToString('N')).tmp"
    try {
        [IO.File]::WriteAllText($temporary,($Metrics|ConvertTo-Json -Depth 12),[Text.UTF8Encoding]::new($false))
        [IO.File]::Move($temporary,$metricsPath,$true)
    } finally {
        if(Test-Path -LiteralPath $temporary){Remove-Item -LiteralPath $temporary -Force}
    }
}
function Read-PreviousMetrics {
    if(-not (Test-Path -LiteralPath $metricsPath -PathType Leaf)){return [ordered]@{format=1;successfulRuns=0}}
    try { return Read-Document $metricsPath } catch { return [ordered]@{format=1;successfulRuns=0} }
}
function Save-CheckMetrics([string]$Status,[string[]]$Errors=@()) {
    $previous=Read-PreviousMetrics
    $metrics=[ordered]@{}
    foreach($property in $previous.PSObject.Properties){$metrics[$property.Name]=$property.Value}
    if(-not $metrics.Contains('successfulRuns')){$metrics.successfulRuns=0}
    $metrics.format=1
    $metrics.status=$Status
    $metrics.checkedAtUtc=[DateTime]::UtcNow.ToString('o')
    $metrics.errors=@($Errors)
    if($Errors.Count){$metrics.lastErrorAtUtc=$metrics.checkedAtUtc}
    Save-Metrics $metrics
}
function Get-PreviousSuccessfulRuns {
    $previous=Read-PreviousMetrics
    if($previous.PSObject.Properties['successfulRuns']){return [int]$previous.successfulRuns}
    return 0
}
function Get-KnowledgeText($Record,$Entry) {
    foreach($name in @('content','statement','markdown','body','text')){
        $value=Get-PropertyValue $Record $name
        if(-not [string]::IsNullOrWhiteSpace($value)){return $value}
    }
    foreach($name in @('description','title')){
        $value=Get-PropertyValue $Entry $name
        if(-not [string]::IsNullOrWhiteSpace($value)){return $value}
    }
    return "No textual knowledge field was supplied. Preserved record:`n`n````json`n$($Record|ConvertTo-Json -Depth 30)`n````"
}
Assert-PlainDirectory $homeRoot
Assert-PlainDirectory $vault
Assert-PlainDirectory (Join-Path $vault 'Personal')
$lock=$null
$timer=[Diagnostics.Stopwatch]::StartNew()
while(-not $lock){
    try {$lock=[IO.File]::Open((Join-Path $homeRoot 'export.lock'),'OpenOrCreate','ReadWrite','None')}
    catch [IO.IOException] {if($timer.Elapsed.TotalSeconds -ge 60){throw}; Start-Sleep -Milliseconds 100}
}
try {
    $startedAtUtc=[DateTime]::UtcNow
    $catalogPath=Join-Path $state 'knowledge-catalog/index.json'
    $catalogHash=if(Test-Path -LiteralPath $catalogPath){Assert-KnowledgePath $catalogPath; (Get-FileHash -LiteralPath $catalogPath).Hash}else{''}
    $catalogRoot=[IO.Path]::GetFullPath((Join-Path $state 'knowledge-catalog')).TrimEnd('\','/')
    if($catalogHash){Assert-KnowledgePath $catalogRoot}
    $catalog=@{}
    $catalogTimestamp=$null
    if($catalogHash){
        $catalogDocument=Read-Document $catalogPath
        $catalogTimestamp=$catalogDocument.generatedAtUtc
        foreach($entry in $catalogDocument.entries){
            if ($catalog.ContainsKey($entry.id)){throw 'Duplicate catalog entry.'}
            $catalog[$entry.id]=$entry
        }
    }
    $pointer=Join-Path $wiki 'current.json'
    $catalogOnly=-not (Test-Path -LiteralPath $pointer)
    if($catalogOnly -and -not $catalogHash){
        return [pscustomobject]@{Status='waiting-for-knowledge';Vault=$vault}
    }
    if($catalogOnly){
        $run=''
        $index=[pscustomobject]@{runId='';generatedAtUtc='';pages=@()}
        $snapshot=[pscustomobject]@{files=@();sources=[pscustomobject]@{knowledge=@()}}
    } else {
        $run=[string](Read-Document $pointer).runId
        if($run -notmatch '^[a-f0-9]{32}$'){throw 'Invalid published Wiki generation.'}
        $gen=Join-Path $wiki "generations/$run"
        $index=Read-Document (Join-Path $gen 'index.json')
        $checkpoint=Join-Path $gen 'source-checkpoint.json'
        if($index.runId -ne $run -or (Get-FileHash -LiteralPath $checkpoint).Hash -ne $index.sourceCheckpointSha256){throw 'Wiki checkpoint mismatch.'}
        $snapshot=Read-Document $checkpoint
    }
    . (Join-Path $PSScriptRoot 'WikiGuides.ps1')
    $guides=$null
    $edition=''
    $planFile=Join-Path $wiki 'reading-plan.json'
    $displayNames=@{}
    if(-not $catalogOnly -and (Test-Path -LiteralPath $planFile -PathType Leaf)){
        $build=& node (Join-Path $PSScriptRoot 'Build-WikiGuides.cjs') $wiki $planFile
        if($LASTEXITCODE -ne 0){throw 'Wiki guide compilation failed.'}
        $guides=Get-WikiGuides $wiki $index
        if(-not $guides){throw 'No matching guide edition.'}
        $edition=$guides.edition
        $index.pages=$guides.pages
        foreach($project in $guides.projects){
            $displayNames[$project.id]=$project.name
            foreach($alias in $project.aliases){$displayNames[$alias]=$project.name}
        }
    }
    function Display-Project([string]$Id){
        if($displayNames.ContainsKey($Id)){return $displayNames[$Id]}
        return $Id
    }
    function Test-CurrentPublication {
        try {
            $info=Read-PreviousMetrics
            $manifest=Join-Path $target '.mcp-index.json'
            Assert-KnowledgePath $manifest
            if(-not $info.mcpIndexHash -or (Get-FileHash -LiteralPath $manifest).Hash -ne $info.mcpIndexHash){return $false}
            $previousIndex=Read-Document $manifest
            if($previousIndex.catalogHash -ne $catalogHash -or $previousIndex.entries.Count -ne $catalog.Count){return $false}
            foreach($binding in $previousIndex.files){
                $file=Join-Path $target $binding.path
                Assert-KnowledgePath $file
                if((Get-EcosystemFileSha256 -Path $file) -ne $binding.sha256){return $false}
            }
            return $true
        } catch {return $false}
    }
    if(Test-Path -LiteralPath $target){
        Assert-PlainDirectory $target
        if(-not (Test-Path -LiteralPath $marker)){throw 'Published already exists without the ecosystem marker. Move personal notes to Personal first.'}
        $previous=Read-Document $marker
        if($previous.owner -ne 'development-agent-ecosystem'){throw 'Unmanaged vault folder.'}
        if(($previous.catalogHash -and -not $catalogHash) -or ($previous.run -and $catalogOnly)){throw 'A previously published source is unavailable. Preserving the vault.'}
        if($IfChanged -and $previous.PSObject.Properties['format'] -and $previous.format -eq 6 -and $previous.edition -eq $edition -and $previous.run -eq $run -and $previous.catalogHash -eq $catalogHash -and (Test-CurrentPublication) -and (Test-Path -LiteralPath (Join-Path $target 'Home.md'))){
            Save-CheckMetrics -Status 'current'
            return [pscustomobject]@{Status='current';Vault=$vault;Run=$run;CatalogHash=$catalogHash}
        }
    }
    $known=@{}
    foreach($file in $snapshot.files){
        $relative=[string]$file.path
        if($relative -notmatch '^(pages/[a-zA-Z0-9_./-]+\.json|feature-plan\.json)$' -or $relative.Contains('..')){throw 'Unexpected file in Wiki checkpoint.'}
        if((Get-FileHash -LiteralPath (Join-Path $gen $relative)).Hash -ne $file.sha256){throw "Changed Wiki file $relative"}
        $known[$relative]=$file.sha256
    }
    $batch=[guid]::NewGuid().ToString('N')
    $stage=Join-Path $homeRoot "staging-$batch"
    foreach($folder in @('Topics','Sources','Catalog','Media')){Assert-PlainDirectory (Join-Path $stage $folder)}
    $sources=@{}
    $attention=[Collections.Generic.List[string]]::new()
    foreach($source in $snapshot.sources.knowledge){
        $id=[string]$source.id
        if($id -notmatch '^kn-[a-f0-9]{24}$' -or $sources.ContainsKey($id)){throw 'Invalid or duplicate Wiki source.'}
        $sources[$id]=$source
        if(-not $catalog.ContainsKey($id)){
            Save-Note (Join-Path $stage "Sources/$id.md") "# Archived reference · $id"
        }
    }
    $publishedEntries=[Collections.Generic.List[object]]::new()
    $catalogNotes=0
    $catalogVerified=0
    $catalogSourceLinks=0
    foreach($entry in @($catalog.Values | Sort-Object projectId,title,id)){
        $id=[string]$entry.id
        if($id -notmatch '^kn-[a-f0-9]{24}$'){throw 'Invalid catalog ID.'}
        $recordPath=[IO.Path]::GetFullPath((Join-Path $catalogRoot ([string]$entry.recordPath)))
        if(-not $recordPath.StartsWith($catalogRoot+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)){throw "Catalog record path escapes the catalog: $id"}
        Assert-KnowledgePath $recordPath
        if(-not (Test-Path -LiteralPath $recordPath -PathType Leaf)){throw "Missing catalog record $id"}
        $record=Read-Document $recordPath
        if($record.id -ne $id -or $record.fingerprint -ne $entry.fingerprint){throw "Catalog record mismatch $id"}
        $title=Label ([string]$entry.title)
        $body=@('---',"project: $(Quote-Property ([string]$entry.projectId))","status: $(Quote-Property ([string]$entry.status))","freshness: $(Quote-Property ([string]$entry.freshness))","kind: $(Quote-Property (Get-PropertyValue $entry 'kind'))","version: $([int]$entry.version)","source_id: $(Quote-Property $id)",'---',"# $title",'',"Status · $($entry.status) / $($entry.freshness)","Fingerprint · $($entry.fingerprint)","Updated · $($entry.updatedAtUtc)",'')
        # Old Wiki bookmarks remain usable without maintaining a second copy of each fact.
        Save-Note (Join-Path $stage "Sources/$id.md") "# [$title](../Catalog/$id.md)"
        if($entry.status -ne 'verified' -or $entry.freshness -ne 'current'){
            $attention.Add("- [$title](Catalog/$id.md) · $($entry.status) / $($entry.freshness)")
        }
        if($entry.PSObject.Properties['chatEvidence'] -and $entry.chatEvidence){
            $uri=Get-PropertyValue $entry.chatEvidence 'sourceUrl'
            if($uri -match '^(https|codex)://[^\s()<>]+$'){$body+=@("[Confirmation]($uri)",'')}
        }
        # Preserve the exact input including newlines and literal Markdown while disabling HTML and embeds.
        $knowledge=(Get-KnowledgeText $record $entry).Replace('&','&amp;').Replace('<','&lt;').Replace('![','&#33;[')
        $body+=@('## Summary',(Get-PropertyValue $record 'description' (Get-PropertyValue $entry 'description')),'','## Knowledge')
        $prefix=(ConvertTo-SafeNote ($body -join [Environment]::NewLine))+[Environment]::NewLine
        $body=@('','## Applicability',(Get-PropertyValue $record 'applicability' (Get-PropertyValue $entry 'applicability')),'','## Evidence')
        $bindings=@($record.sourceBindings)+@($entry.provenance)
        $bindingKeys=@{}
        foreach($binding in $bindings){
            $path=Get-PropertyValue $binding 'path'
            $revision=Get-PropertyValue $binding 'revision'
            $key="$path|$revision"
            if($path -and -not $bindingKeys.ContainsKey($key)){
                $bindingKeys[$key]=$true
                $label=Label $path
                $body+="- $label · $revision"
                $catalogSourceLinks++
            }
        }
        if(-not $bindingKeys.Count){$body+='- No linked source is recorded. Treat this entry as unverified until provenance is added.'}
        $tags=@($entry.tags | ForEach-Object { Label ([string]$_) })
        if($tags.Count){
            $body+=@('','## Tags')
            foreach($tag in $tags){$body+="- $tag"}
        }
        $card=Join-Path $stage "Catalog/$id.md"
        $suffix=ConvertTo-SafeNote ($body -join [Environment]::NewLine)
        [IO.File]::WriteAllText($card,($prefix+$knowledge+[Environment]::NewLine+$suffix),[Text.UTF8Encoding]::new($false))
        $metadata=[ordered]@{}
        foreach($property in $entry.PSObject.Properties){
            if($property.Name -notin @('recordPath','history')){$metadata[$property.Name]=$property.Value}
        }
        foreach($field in @('owner','evidence','revalidation','supersedes','sourceObservedAtUtc')){
            if($record.PSObject.Properties[$field]){$metadata[$field]=$record.$field}
        }
        $metadata.noteSha256=Get-EcosystemFileSha256 -Path $card
        $metadata.contentOffset=$prefix.Length
        $metadata.contentLength=$knowledge.Length
        $publishedEntries.Add($metadata)
        $catalogNotes++
        if($entry.status -eq 'verified'){$catalogVerified++}
    }
    $toc=@('# Agent Knowledge','',"Published · $($index.generatedAtUtc)",'','The published Wiki and full current knowledge catalog are available here. Catalog notes show their validation status and source links. Keep personal notes in Personal.','', '[Catalog summary](Catalog.md)','[Review queue](Review.md)','')
    $lastProject=''
    $links=0
    $lastCategory=''
    foreach($page in @($index.pages | Sort-Object projectId,category,title)){
        $name=[string]$page.id
        if($name -notmatch '^[a-z0-9_-]+$' -or (-not $guides -and -not $known.ContainsKey("pages/$name.json"))){throw "Unknown page $name"}
        $file=Join-Path $gen "pages/$name.json"
        $doc=if($guides){Read-WikiGuide $guides $page}else{Read-Document $file}
        if($doc.id -ne $name -or $doc.projectId -ne $page.projectId){throw 'Wiki index and page disagree.'}
        if($page.projectId -ne $lastProject){$lastProject=$page.projectId;$toc+=@('',"## $(Label (Display-Project $lastProject))",'');$lastCategory=''}
        if($guides -and $lastCategory -ne $page.category){$lastCategory=$page.category;$toc+=@('',"### $(Label $lastCategory)",'')}
        $toc+="- [$(Label $doc.title)](Topics/$name.md)"
        $note=@('---',"project: $(Quote-Property $doc.projectId)","aliases: [$(Quote-Property $doc.title)]","generation: $(Quote-Property $run)",'---',$doc.markdown,'','## Evidence','')
        if($guides){
            $names=@($doc.title)+@($doc.aliases)
            $note[2]='aliases: '+(ConvertTo-Json -InputObject $names -Compress)
            $note[3]+=[Environment]::NewLine+'tags: '+(ConvertTo-Json -InputObject @($doc.tags | ForEach-Object { $_ -replace '[^a-zA-Z0-9_-]','-' }) -Compress)
            $note=$note[0..5]
            if($doc.related.Count){$note+=@('','## Related guides','')}
            foreach($other in $doc.related){$note+="- [$(Label $other.title)]($($other.id).md)"}
            $chapterStart=$note.Count
            foreach($chapter in $doc.chapters){
                $note+=@('',"## $(Label $chapter.title)",'','> [!info]- Details and evidence')
                $note+=($chapter.detail -replace '(?m)^','> ')
            }
            $note+=@('','## Evidence','')
        }
        $outdated=$false
        $introCurrent=$guides -and $doc.curated
        $evidenceStart=$note.Count
        foreach($ref in $doc.sources){
            $record=$sources[$ref.id]
            if(-not $record -or $record.fingerprint -ne $ref.fingerprint){throw 'Wiki evidence mismatch.'}
            $live=$catalog[$ref.id]
            if(-not $live -or $live.fingerprint -ne $ref.fingerprint -or $live.freshness -eq 'source-missing'){
                $outdated=$true
                if($introCurrent -and $doc.markdown.Contains("[$($ref.id) v")){$introCurrent=$false}
            }
            if($live){$note+="- [$(Label $live.title)](../Catalog/$($live.id).md) · $($live.status) / $($live.freshness)"}
            else{$note+="- Archived source · $($ref.id)"}
            $links++
        }
        if($outdated){
            if($guides){
                $note=@($note[0..($chapterStart-1)])+@('','## Evidence','')+@($note[$evidenceStart..($note.Count-1)])
            }
            $notice='> [!warning] Pending Wiki refresh. Use the current catalog links below.'
            $note[5]=if($introCurrent){$notice+[Environment]::NewLine+[Environment]::NewLine+$doc.markdown}else{"# $(Label $doc.title)"+[Environment]::NewLine+$notice}
        }
        if($guides){
            # Only link to a heading if its chapter survived the freshness check.
            foreach($old in $page.oldIds){
                if($old -cnotmatch '^[a-z0-9_-]+$'){throw 'Invalid old Wiki bookmark.'}
                $section=@($doc.chapters|Where-Object id -eq $old)
                $anchor=if(-not $outdated -and $section.Count){'#'+[uri]::EscapeDataString((Label $section[0].title))}else{''}
                Save-Note (Join-Path $stage "Topics/$old.md") "[Open $(Label $doc.title)]($name.md$anchor)"
            }
        }
        if(-not @($doc.sources).Count){$note+='Chat evidence only. Check the original discussion before reuse.'}
        foreach($chat in @($doc.artifacts | Group-Object threadId)){
            if($chat.Name -match '^[a-f0-9-]{36}$'){$note+="- [Codex thread $($chat.Name)](codex://threads/$($chat.Name)) · $($chat.Count) artifacts"}
        }
        if(@($doc.artifacts).Count){
            $note+=@('', '> [!info]- Confirm a specific source in a task comment', '> Read the source before confirming. Copy only the matching line.')
            foreach($artifact in $doc.artifacts){
                if($artifact.artifactId -notmatch '^chat-[a-f0-9]{24}$' -or $artifact.threadId -notmatch '^[a-f0-9-]{36}$' -or ($artifact.projectId -ne $doc.projectId -and (-not $guides -or $artifact.projectId -notin $page.sourceProjects))){continue}
                $label=(Label $artifact.title) -replace '[`*#]',' '
                $note+=@('>',"> **$label** · $($artifact.capturedAt)",("> "+[char]96+"Confirm knowledge: codex://threads/$($artifact.threadId) $($artifact.artifactId)"+[char]96))
            }
        }
        foreach($media in $doc.media){
            if($media.relativePath -notmatch '^media/([a-f0-9]{64}\.(png|jpe?g|webp))$'){throw 'Invalid media path.'}
            $filename=$Matches[1]
            $sourceFile=Join-Path $gen $media.relativePath
            if((Get-FileHash -LiteralPath $sourceFile).Hash -ne $media.sha256){throw 'Wiki media checksum mismatch.'}
            Copy-Item -LiteralPath $sourceFile -Destination (Join-Path $stage "Media/$filename")
            $caption=Label (Get-PropertyValue $media 'caption' 'Screenshot')
            $note+=@('',"![Screenshot](../Media/$filename)",$caption)
        }
        Save-Note (Join-Path $stage "Topics/$name.md") ($note -join [Environment]::NewLine)
    }
    $pending=@($catalog.Keys | Where-Object { -not $sources.ContainsKey($_) -or $sources[$_].fingerprint -ne $catalog[$_].fingerprint })
    $catalogToc=@('# Knowledge Catalog','',"Entries · $catalogNotes", "Verified · $catalogVerified", "Source links · $catalogSourceLinks", "Pending Wiki refresh · $($pending.Count)",'','Every current catalog entry is represented here. The status and freshness fields describe whether the entry may be used as verified knowledge.','')
    $catalogProject=''
    foreach($entry in @($catalog.Values | Sort-Object @{Expression={Display-Project $_.projectId}},title)){
        $name=Display-Project $entry.projectId
        if($name -ne $catalogProject){$catalogProject=$name;$catalogToc+=@('',"## $(Label ([string]$catalogProject))",'')}
        $catalogToc+="- [$(Label ([string]$entry.title))](Catalog/$([string]$entry.id).md) · $($entry.status) / $($entry.freshness)"
    }
    Save-Note (Join-Path $stage 'Home.md') ($toc -join [Environment]::NewLine)
    Save-Note (Join-Path $stage 'Catalog.md') ($catalogToc -join [Environment]::NewLine)
    Save-Note (Join-Path $stage 'Review.md') ((@('# Review queue','',"Changes pending Wiki refresh · $($pending.Count)") + @($pending | Sort-Object | ForEach-Object {"- $(Label $catalog[$_].title)"}) + @('','## Review or source check required','') + $attention.ToArray()) -join [Environment]::NewLine)
    $duration=[int]([DateTime]::UtcNow-$startedAtUtc).TotalMilliseconds
    $result=[ordered]@{format=6;edition=$edition;owner='development-agent-ecosystem';run=$run;catalogHash=$catalogHash;pages=$index.pages.Count;sources=$sources.Count;links=$links;catalogEntries=$catalogNotes;catalogVerified=$catalogVerified;catalogSourceLinks=$catalogSourceLinks;pending=$pending.Count}
    if((-not $catalogOnly -and (-not $index.pages.Count -or (Read-Document $pointer).runId -ne $run))){throw 'Wiki publication changed during export.'}
    if($catalogHash -and (Get-FileHash -LiteralPath $catalogPath).Hash -ne $catalogHash){throw 'Knowledge catalog changed during export.'}
    [IO.File]::WriteAllText((Join-Path $stage '.ecosystem.json'),($result|ConvertTo-Json))
    $bindings=@(foreach($file in Get-ChildItem -LiteralPath $stage -Recurse -File -Force){
        [ordered]@{path=$file.FullName.Substring($stage.Length+1).Replace('\','/');sha256=(Get-EcosystemFileSha256 -Path $file.FullName)}
    })
    $manifest=Join-Path $stage '.mcp-index.json'
    $publishedIndex=[ordered]@{format=1;catalogHash=$catalogHash;generatedAtUtc=$catalogTimestamp;entries=$publishedEntries.ToArray();files=$bindings}
    # Bind navigation to the very same receipt as the notes. No chat transcripts,
    # file-system paths or task artifacts are needed to discover a topic.
    $publishedIndex.projects=@(if($guides){$guides.projects})
    $publishedIndex.topics=@(foreach($p in $index.pages){
        $item=[ordered]@{id=$p.id;projectId=$p.projectId;title=$p.title;category=(Get-PropertyValue $p 'category');tags=@();aliases=@();sourceProjects=@($p.projectId)}
        if($guides){
            $item.tags=@($p.tags)
            $item.aliases=@($p.aliases)
            $item.sourceProjects=@($p.sourceProjects)
        }
        $item
    })
    [IO.File]::WriteAllText($manifest,($publishedIndex|ConvertTo-Json -Depth 32 -Compress),[Text.UTF8Encoding]::new($false))
    $mcpIndexHash=Get-EcosystemFileSha256 -Path $manifest
    if($catalogHash -and (Get-FileHash -LiteralPath $catalogPath).Hash -ne $catalogHash){throw 'Knowledge catalog changed during export.'}
    $backup=Join-Path $homeRoot "previous-$batch"
    if(Test-Path -LiteralPath $target){[IO.Directory]::Move($target,$backup)}
    try{[IO.Directory]::Move($stage,$target)}
    catch{if(Test-Path -LiteralPath $backup){[IO.Directory]::Move($backup,$target)};throw}
    $completedAtUtc=[DateTime]::UtcNow.ToString('o')
    Save-Metrics ([ordered]@{format=1;status='published';mcpIndexHash=$mcpIndexHash;projectMaps=@($catalog.Values|Where-Object kind -eq 'project-map').Count;checkedAtUtc=$completedAtUtc;publishedAtUtc=$completedAtUtc;durationMilliseconds=$duration;vault=$vault;edition=$edition;wikiRun=$run;wikiGeneratedAtUtc=$index.generatedAtUtc;wikiPages=$index.pages.Count;wikiSources=$sources.Count;wikiLinks=$links;catalogEntries=$catalogNotes;catalogVerified=$catalogVerified;catalogSourceLinks=$catalogSourceLinks;pendingWikiRefresh=$pending.Count;catalogHash=$catalogHash;catalogGeneratedAtUtc=$catalogTimestamp;freshness='current';successfulRuns=(Get-PreviousSuccessfulRuns)+1;errors=@()})
    [pscustomobject]@{Status='published';Vault=$vault;Summary=$result;CatalogHash=$catalogHash}
} catch {
    try { Save-CheckMetrics -Status 'failed' -Errors @([string]$_.Exception.Message) } catch { }
    throw
} finally { $lock.Dispose() }
