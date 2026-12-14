#Requires -Version 7.0
[CmdletBinding()]
param(
    [string]$ConfigPath=(Join-Path $PSScriptRoot '../config/agents.json'),
    [string]$CodexHome,
    [switch]$IfChanged
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module (Join-Path $PSScriptRoot 'AgentEcosystem.psm1') -Force
. (Join-Path $PSScriptRoot 'KnowledgeCatalog.ps1')
$config=Get-EcosystemConfig -ConfigPath $ConfigPath -CodexHome $CodexHome
$state=Get-EcosystemStateRoot -Config $config -CodexHome $CodexHome
$wiki=Resolve-EcosystemPath -Value $config.knowledge.wiki.outputRoot -Config $config -CodexHome $CodexHome
$homeRoot=Join-Path $state 'obsidian'
$vault=Join-Path $homeRoot 'Agent Knowledge'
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
function Save-Note([string]$Path,[string]$Text) {
    # Published text is evidence. Do not fetch remote images or render active HTML.
    $safe=$Text -replace '!\[([^\]]*)\]\((?!\.\./Media/)[^)]+\)','$1' -replace '<','&lt;'
    [IO.File]::WriteAllText($Path,$safe,[Text.UTF8Encoding]::new($false))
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
$lock=[IO.File]::Open((Join-Path $homeRoot 'export.lock'),'OpenOrCreate','ReadWrite','None')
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
    $catalogCardsCurrent=(Test-Path -LiteralPath (Join-Path $target 'Catalog.md') -PathType Leaf) -and (Test-Path -LiteralPath $metricsPath -PathType Leaf)
    if($catalogCardsCurrent -and (Test-Path -LiteralPath $target)){
        foreach($entry in $catalog.Values){
            $id=[string]$entry.id
            if($id -notmatch '^kn-[a-f0-9]{24}$' -or -not (Test-Path -LiteralPath (Join-Path $target "Catalog/$id.md") -PathType Leaf)){$catalogCardsCurrent=$false;break}
        }
    }
    if(Test-Path -LiteralPath $target){
        Assert-PlainDirectory $target
        if(-not (Test-Path -LiteralPath $marker)){throw 'Published already exists without the ecosystem marker. Move personal notes to Personal first.'}
        $previous=Read-Document $marker
        if($previous.owner -ne 'development-agent-ecosystem'){throw 'Unmanaged vault folder.'}
        if(($previous.catalogHash -and -not $catalogHash) -or ($previous.run -and $catalogOnly)){throw 'A previously published source is unavailable. Preserving the vault.'}
        if($IfChanged -and $previous.PSObject.Properties['format'] -and $previous.format -eq 3 -and $previous.run -eq $run -and $previous.catalogHash -eq $catalogHash -and $catalogCardsCurrent -and (Test-Path -LiteralPath (Join-Path $target 'Home.md'))){
            Save-CheckMetrics -Status 'current'
            return [pscustomobject]@{Status='current';Vault=$vault;Run=$run}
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
        $live=$catalog[$id]
        $same=$live -and $live.fingerprint -eq $source.fingerprint
        $freshness=if($same){$live.freshness}else{'snapshot-differs'}
        $title=Label $source.title
        $body=@('---',"project: $(Quote-Property $source.projectId)","status: $(Quote-Property $source.status)","freshness: $(Quote-Property $freshness)","version: $([int]$source.version)","aliases: [$(Quote-Property $title)]",'---',"# $title",'',"Source ID · $id", "Fingerprint · $($source.fingerprint)",'',"Review · $($source.status) / $freshness")
        if($same){
            if($live.PSObject.Properties['chatEvidence'] -and $live.chatEvidence){
                $evidence=$live.chatEvidence
                $artifactRef=if($evidence.PSObject.Properties['artifactId']){[string]$evidence.artifactId}else{[string]$evidence.confirmationEvidenceId}
                $body=@($body[0..5]) + @("artifact_id: $(Quote-Property $artifactRef)","confirmed_by: $(Quote-Property $evidence.confirmedBy)","confirmed_at: $(Quote-Property $evidence.confirmedAtUtc)","confirmation_type: $(Quote-Property $evidence.confirmationType)") + @($body[6..($body.Count-1)])
            }
            $body+=@('',[string]$live.description)
            if($live.PSObject.Properties['chatEvidence'] -and $live.chatEvidence){
                $uri=[string]$live.chatEvidence.sourceUrl
                if($uri -match '^(https|codex)://[^\s()<>]+$'){$body+=@('',"[Confirmation]($uri)")}
            }
        }
        if($source.status -ne 'verified' -or $freshness -in @('source-missing','metadata-missing','snapshot-differs')){
            $attention.Add("- [$title](Sources/$id.md) · $($source.status) / $freshness")
        }
        Save-Note (Join-Path $stage "Sources/$id.md") ($body -join [Environment]::NewLine)
    }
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
        if($sources.ContainsKey($id)){$body+=@("[Published Wiki source](../Sources/$id.md)",'')}
        if($entry.PSObject.Properties['chatEvidence'] -and $entry.chatEvidence){
            $uri=Get-PropertyValue $entry.chatEvidence 'sourceUrl'
            if($uri -match '^(https|codex)://[^\s()<>]+$'){$body+=@("[Confirmation]($uri)",'')}
        }
        $body+=@('## Summary',(Get-PropertyValue $record 'description' (Get-PropertyValue $entry 'description')),'','## Knowledge',(Get-KnowledgeText $record $entry),'','## Applicability',(Get-PropertyValue $record 'applicability' (Get-PropertyValue $entry 'applicability')),'','## Evidence')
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
        if($tags.Count){$body+=@('','## Tags',($tags|ForEach-Object {"- $_"}))}
        Save-Note (Join-Path $stage "Catalog/$id.md") ($body -join [Environment]::NewLine)
        $catalogNotes++
        if($entry.status -eq 'verified'){$catalogVerified++}
    }
    $toc=@('# Agent Knowledge','',"Published · $($index.generatedAtUtc)",'','The published Wiki and full current knowledge catalog are available here. Catalog notes show their validation status and source links. Keep personal notes in Personal.','', '[Catalog summary](Catalog.md)','[Review queue](Review.md)','')
    $lastProject=''
    $links=0
    foreach($page in @($index.pages | Sort-Object projectId,title)){
        $name=[string]$page.id
        if($name -notmatch '^[a-z0-9_-]+$' -or -not $known.ContainsKey("pages/$name.json")){throw "Unknown page $name"}
        $file=Join-Path $gen "pages/$name.json"
        $doc=Read-Document $file
        if($doc.id -ne $name -or $doc.projectId -ne $page.projectId){throw 'Wiki index and page disagree.'}
        if($page.projectId -ne $lastProject){$lastProject=$page.projectId;$toc+=@('',"## $(Label $lastProject)",'')}
        $toc+="- [$(Label $doc.title)](Topics/$name.md)"
        $note=@('---',"project: $(Quote-Property $doc.projectId)","aliases: [$(Quote-Property $doc.title)]","generation: $(Quote-Property $run)",'---',$doc.markdown,'','## Evidence','')
        foreach($ref in $doc.sources){
            $record=$sources[$ref.id]
            if(-not $record -or $record.fingerprint -ne $ref.fingerprint){throw 'Wiki evidence mismatch.'}
            $note+="- [$(Label $record.title)](../Sources/$($record.id).md) · $($record.status)"
            $links++
        }
        if(-not @($doc.sources).Count){$note+='Chat evidence only. Check the original discussion before reuse.'}
        foreach($chat in @($doc.artifacts | Group-Object threadId)){
            if($chat.Name -match '^[a-f0-9-]{36}$'){$note+="- [Codex thread $($chat.Name)](codex://threads/$($chat.Name)) · $($chat.Count) artifacts"}
        }
        if(@($doc.artifacts).Count){
            $note+=@('', '> [!info]- Confirm a specific source in a task comment', '> Read the source before confirming. Copy only the matching line.')
            foreach($artifact in $doc.artifacts){
                if($artifact.artifactId -notmatch '^chat-[a-f0-9]{24}$' -or $artifact.threadId -notmatch '^[a-f0-9-]{36}$' -or $artifact.projectId -ne $doc.projectId){continue}
                $label=(Label $artifact.title) -replace '[`*#]',' '
                $note+=@('>',"> **$label** · $($artifact.capturedAt)",("> "+[char]96+"Confirm knowledge: codex://threads/$($artifact.threadId) $($artifact.artifactId)"+[char]96))
            }
        }
        foreach($media in $doc.media){
            if($media.relativePath -notmatch '^media/([a-f0-9]{64}\.(png|jpe?g))$'){throw 'Invalid media path.'}
            $filename=$Matches[1]
            $sourceFile=Join-Path $gen $media.relativePath
            if((Get-FileHash -LiteralPath $sourceFile).Hash -ne $media.sha256){throw 'Wiki media checksum mismatch.'}
            Copy-Item -LiteralPath $sourceFile -Destination (Join-Path $stage "Media/$filename")
            $note+=@('',"![Screenshot](../Media/$filename)")
        }
        Save-Note (Join-Path $stage "Topics/$name.md") ($note -join [Environment]::NewLine)
    }
    $pending=@($catalog.Keys | Where-Object { -not $sources.ContainsKey($_) -or $sources[$_].fingerprint -ne $catalog[$_].fingerprint })
    $catalogToc=@('# Knowledge Catalog','',"Entries · $catalogNotes", "Verified · $catalogVerified", "Source links · $catalogSourceLinks", "Pending Wiki refresh · $($pending.Count)",'','Every current catalog entry is represented here. The status and freshness fields describe whether the entry may be used as verified knowledge.','')
    $catalogProject=''
    foreach($entry in @($catalog.Values | Sort-Object projectId,title,id)){
        if($entry.projectId -ne $catalogProject){$catalogProject=$entry.projectId;$catalogToc+=@('',"## $(Label ([string]$catalogProject))",'')}
        $catalogToc+="- [$(Label ([string]$entry.title))](Catalog/$([string]$entry.id).md) · $($entry.status) / $($entry.freshness)"
    }
    Save-Note (Join-Path $stage 'Home.md') ($toc -join [Environment]::NewLine)
    Save-Note (Join-Path $stage 'Catalog.md') ($catalogToc -join [Environment]::NewLine)
    Save-Note (Join-Path $stage 'Review.md') ((@('# Review queue','',"Changes pending Wiki refresh · $($pending.Count)") + @($pending | Sort-Object | ForEach-Object {"- $(Label $catalog[$_].title)"}) + @('','## Review or source check required','') + $attention.ToArray()) -join [Environment]::NewLine)
    $duration=[int]([DateTime]::UtcNow-$startedAtUtc).TotalMilliseconds
    $result=[ordered]@{format=3;owner='development-agent-ecosystem';run=$run;catalogHash=$catalogHash;pages=$index.pages.Count;sources=$sources.Count;links=$links;catalogEntries=$catalogNotes;catalogVerified=$catalogVerified;catalogSourceLinks=$catalogSourceLinks;pending=$pending.Count}
    if((-not $catalogOnly -and (-not $index.pages.Count -or (Read-Document $pointer).runId -ne $run))){throw 'Wiki publication changed during export.'}
    if($catalogHash -and (Get-FileHash -LiteralPath $catalogPath).Hash -ne $catalogHash){throw 'Knowledge catalog changed during export.'}
    [IO.File]::WriteAllText((Join-Path $stage '.ecosystem.json'),($result|ConvertTo-Json))
    $backup=Join-Path $homeRoot "previous-$batch"
    if(Test-Path -LiteralPath $target){[IO.Directory]::Move($target,$backup)}
    try{[IO.Directory]::Move($stage,$target)}
    catch{if(Test-Path -LiteralPath $backup){[IO.Directory]::Move($backup,$target)};throw}
    $completedAtUtc=[DateTime]::UtcNow.ToString('o')
    Save-Metrics ([ordered]@{format=1;status='published';checkedAtUtc=$completedAtUtc;publishedAtUtc=$completedAtUtc;durationMilliseconds=$duration;vault=$vault;wikiRun=$run;wikiGeneratedAtUtc=$index.generatedAtUtc;wikiPages=$index.pages.Count;wikiSources=$sources.Count;wikiLinks=$links;catalogEntries=$catalogNotes;catalogVerified=$catalogVerified;catalogSourceLinks=$catalogSourceLinks;pendingWikiRefresh=$pending.Count;catalogHash=$catalogHash;catalogGeneratedAtUtc=$catalogTimestamp;freshness='current';successfulRuns=(Get-PreviousSuccessfulRuns)+1;errors=@()})
    [pscustomobject]@{Status='published';Vault=$vault;Summary=$result}
} catch {
    try { Save-CheckMetrics -Status 'failed' -Errors @([string]$_.Exception.Message) } catch { }
    throw
} finally { $lock.Dispose() }
