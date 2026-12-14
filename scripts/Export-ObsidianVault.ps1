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
$config=Get-EcosystemConfig -ConfigPath $ConfigPath -CodexHome $CodexHome
$state=Get-EcosystemStateRoot -Config $config -CodexHome $CodexHome
$wiki=Resolve-EcosystemPath -Value $config.knowledge.wiki.outputRoot -Config $config -CodexHome $CodexHome
$homeRoot=Join-Path $state 'obsidian'
$vault=Join-Path $homeRoot 'Agent Knowledge'
$target=Join-Path $vault 'Published'
$marker=Join-Path $target '.ecosystem.json'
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
Assert-PlainDirectory $homeRoot
Assert-PlainDirectory $vault
Assert-PlainDirectory (Join-Path $vault 'Personal')
$lock=[IO.File]::Open((Join-Path $homeRoot 'export.lock'),'OpenOrCreate','ReadWrite','None')
try {
    $pointer=Join-Path $wiki 'current.json'
    if(-not (Test-Path -LiteralPath $pointer)){
        return [pscustomobject]@{Status='waiting-for-wiki';Vault=$vault}
    }
    $run=[string](Read-Document $pointer).runId
    if($run -notmatch '^[a-f0-9]{32}$'){throw 'Invalid published Wiki generation.'}
    $gen=Join-Path $wiki "generations/$run"
    $index=Read-Document (Join-Path $gen 'index.json')
    $checkpoint=Join-Path $gen 'source-checkpoint.json'
    if($index.runId -ne $run -or (Get-FileHash -LiteralPath $checkpoint).Hash -ne $index.sourceCheckpointSha256){throw 'Wiki checkpoint mismatch.'}
    $catalogPath=Join-Path $state 'knowledge-catalog/index.json'
    $catalogHash=if(Test-Path -LiteralPath $catalogPath){(Get-FileHash -LiteralPath $catalogPath).Hash}else{''}
    if(Test-Path -LiteralPath $target){
        Assert-PlainDirectory $target
        if(-not (Test-Path -LiteralPath $marker)){throw 'Published already exists without the ecosystem marker. Move personal notes to Personal first.'}
        $previous=Read-Document $marker
        if($previous.owner -ne 'development-agent-ecosystem'){throw 'Unmanaged vault folder.'}
        if($IfChanged -and $previous.PSObject.Properties['format'] -and $previous.format -eq 2 -and $previous.run -eq $run -and $previous.catalogHash -eq $catalogHash -and (Test-Path -LiteralPath (Join-Path $target 'Home.md'))){
            return [pscustomobject]@{Status='current';Vault=$vault;Run=$run}
        }
    }
    $snapshot=Read-Document $checkpoint
    $known=@{}
    foreach($file in $snapshot.files){
        $relative=[string]$file.path
        if($relative -notmatch '^(pages/[a-zA-Z0-9_./-]+\.json|feature-plan\.json)$' -or $relative.Contains('..')){throw 'Unexpected file in Wiki checkpoint.'}
        if((Get-FileHash -LiteralPath (Join-Path $gen $relative)).Hash -ne $file.sha256){throw "Changed Wiki file $relative"}
        $known[$relative]=$file.sha256
    }
    $catalog=@{}
    if($catalogHash){foreach($entry in (Read-Document $catalogPath).entries){$catalog[$entry.id]=$entry}}
    $batch=[guid]::NewGuid().ToString('N')
    $stage=Join-Path $homeRoot "staging-$batch"
    foreach($folder in @('Topics','Sources','Media')){Assert-PlainDirectory (Join-Path $stage $folder)}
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
    $toc=@('# Agent Knowledge','',"Published · $($index.generatedAtUtc)",'','Generated from the published Wiki. Keep personal notes in Personal. Use backlinks to see related features.','', '[Review queue](Review.md)','')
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
    Save-Note (Join-Path $stage 'Home.md') ($toc -join [Environment]::NewLine)
    Save-Note (Join-Path $stage 'Review.md') ((@('# Review queue','',"Changes pending Wiki refresh · $($pending.Count)") + @($pending | Sort-Object | ForEach-Object {"- $(Label $catalog[$_].title)"}) + @('','## Review or source check required','') + $attention.ToArray()) -join [Environment]::NewLine)
    $result=[ordered]@{format=2;owner='development-agent-ecosystem';run=$run;catalogHash=$catalogHash;pages=$index.pages.Count;sources=$sources.Count;links=$links;pending=$pending.Count}
    if(-not $index.pages.Count -or (Read-Document $pointer).runId -ne $run){throw 'Wiki publication changed during export.'}
    [IO.File]::WriteAllText((Join-Path $stage '.ecosystem.json'),($result|ConvertTo-Json))
    $backup=Join-Path $homeRoot "previous-$batch"
    if(Test-Path -LiteralPath $target){[IO.Directory]::Move($target,$backup)}
    try{[IO.Directory]::Move($stage,$target)}
    catch{if(Test-Path -LiteralPath $backup){[IO.Directory]::Move($backup,$target)};throw}
    [pscustomobject]@{Status='published';Vault=$vault;Summary=$result}
} finally { $lock.Dispose() }
