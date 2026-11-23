Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'

function Get-WikiIncrementalProperty($Object,[string]$Name,$Default=$null){
    if($Object-is[Collections.IDictionary]){if($Object.Contains($Name)){return $Object[$Name]};return $Default}
    if($null-ne$Object-and$Object.PSObject.Properties[$Name]){$Object.$Name}else{$Default}
}
function Get-WikiIncrementalHash($Value){
    $h=[Security.Cryptography.SHA256]::Create()
    try{[BitConverter]::ToString($h.ComputeHash([Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $Value -Depth 80 -Compress)))).Replace('-','').ToLowerInvariant()}finally{$h.Dispose()}
}
function Read-WikiIncrementalJson([string]$Path){
    $raw=[IO.File]::ReadAllText($Path)
    if((Get-Command ConvertFrom-Json).Parameters.ContainsKey('DateKind')){ConvertFrom-Json -InputObject $raw -DateKind String}else{ConvertFrom-Json -InputObject $raw}
}
function Get-WikiIncrementalInstant($Value){
    if($Value-is[DateTime]){return $Value.ToUniversalTime().ToString('o')}
    if($Value-is[DateTimeOffset]){return $Value.UtcDateTime.ToString('o')}
    $parsed=[DateTimeOffset]::MinValue
    if([DateTimeOffset]::TryParse([string]$Value,[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::AssumeUniversal,[ref]$parsed)){return $parsed.UtcDateTime.ToString('o')}
    [string]$Value
}
function New-WikiSourceCheckpoint {
    param([object[]]$Entries=@(),[object[]]$Artifacts=@())
    # Exclude export timestamps, local paths and serialization noise. Version,
    # content fingerprint and material metadata define the evidence revision.
    $knowledge=@(foreach($e in @($Entries|Sort-Object id)){
        [pscustomobject][ordered]@{id=[string]$e.id;projectId=[string]$e.projectId;version=[int]$e.version;fingerprint=[string]$e.fingerprint;title=[string]$e.title;status=[string]$e.status;category=[string]$e.category}
    })
    $chat=@(foreach($a in @($Artifacts|Sort-Object artifactId)){
        $references=@(foreach($reference in @($a.sourceIds)){
            $id=if($reference-is[string]){[string]$reference}else{[string](Get-WikiIncrementalProperty $reference 'id' '')}
            [pscustomobject][ordered]@{id=$id;version=[int](Get-WikiIncrementalProperty $reference 'version' 0);fingerprint=[string](Get-WikiIncrementalProperty $reference 'fingerprint' '')}
        })
        [pscustomobject][ordered]@{artifactId=[string]$a.artifactId;projectId=[string]$a.projectId;sha256=[string]$a.sha256;title=[string]$a.title;threadId=[string]$a.threadId;capturedAt=(Get-WikiIncrementalInstant $a.capturedAt);sourceIds=@($references|Sort-Object id,version,fingerprint -Unique);projectBinding=[ordered]@{kind=[string](Get-WikiIncrementalProperty $a.projectBinding 'kind' '');workspace=[string](Get-WikiIncrementalProperty $a.projectBinding 'workspace' '');threadId=[string](Get-WikiIncrementalProperty $a.projectBinding 'threadId' '')};media=@($a.media|Sort-Object sha256|Select-Object sha256,mimeType,bytes,relativePath,caption)}
    })
    [pscustomobject]@{schemaVersion='1.0';knowledge=$knowledge;artifacts=$chat}
}
function Compare-WikiSourceCheckpoint {
    param([Parameter(Mandatory)]$Previous,[Parameter(Mandatory)]$Current)
    $result=[ordered]@{}
    foreach($pair in @(@{kind='knowledge';key='id'},@{kind='artifacts';key='artifactId'})){
        $before=@{};$after=@{};$added=@();$changed=@();$removed=@()
        foreach($item in @($Previous.($pair.kind))){$id=[string]$item.($pair.key);if($before.ContainsKey($id)){throw 'Duplicate source checkpoint identity.'};$before[$id]=$item}
        foreach($item in @($Current.($pair.kind))){$id=[string]$item.($pair.key);if($after.ContainsKey($id)){throw 'Duplicate source checkpoint identity.'};$after[$id]=$item;if(-not$before.ContainsKey($id)){$added+=@($id)}elseif((Get-WikiIncrementalHash $before[$id])-ne(Get-WikiIncrementalHash $item)){$changed+=@($id)}}
        $removed=@($before.Keys|Where-Object{-not$after.ContainsKey($_)}|Sort-Object)
        $result[$pair.kind]=[pscustomobject]@{added=@($added);changed=@($changed);removed=$removed;dirty=@($added)+@($changed)+@($removed)}
    }
    [pscustomobject]$result
}
function Assert-WikiBaselineFiles {
    param([Parameter(Mandatory)]$Baseline,[Parameter(Mandatory)][string]$Root)
    $pointer=Read-WikiIncrementalJson (Join-Path $Root 'current.json')
    if([string]$pointer.runId-ne[string]$Baseline.runId-or[string]$pointer.generation-ne('generations/'+[string]$Baseline.runId)){throw 'Wiki incremental baseline advanced; start a fresh scan.'}
    foreach($binding in @($Baseline.files)){
        $relative=[string]$binding.path
        if($relative-notmatch'^(index\.json|feature-plan\.json|source-checkpoint\.json|pages/[a-z0-9._-]+\.json)$'){throw 'Invalid Wiki baseline file binding.'}
        $p=Join-Path $Root ('generations/'+[string]$Baseline.runId+'/'+$relative)
        $item=Get-Item -LiteralPath $p -Force
        if(($item.Attributes-band[IO.FileAttributes]::ReparsePoint)-or(Get-FileHash -LiteralPath $p).Hash-ne[string]$binding.sha256){throw 'Wiki incremental baseline file hash mismatch.'}
    }
}
function Get-WikiIncrementalBaseline {
    param([Parameter(Mandatory)][string]$Root)
    $pointerPath=Join-Path $Root 'current.json';if(-not(Test-Path -LiteralPath $pointerPath)){return $null}
    $pointer=Read-WikiIncrementalJson $pointerPath
    if([string]$pointer.runId-notmatch'^[a-f0-9]{32}$'-or[string]$pointer.generation-ne('generations/'+[string]$pointer.runId)){throw 'Invalid Wiki publication pointer.'}
    $generation=Join-Path $Root ([string]$pointer.generation)
    $index=Read-WikiIncrementalJson (Join-Path $generation 'index.json');$plan=Read-WikiIncrementalJson (Join-Path $generation 'feature-plan.json')
    $checkpointPath=Join-Path $generation 'source-checkpoint.json';$files=[Collections.Generic.List[object]]::new()
    if(Test-Path -LiteralPath $checkpointPath){
        if((Get-FileHash -LiteralPath $checkpointPath).Hash-ne[string]$index.sourceCheckpointSha256){throw 'Wiki source checkpoint hash mismatch.'}
        $saved=Read-WikiIncrementalJson $checkpointPath;$checkpoint=$saved.sources
        if([string]$saved.schemaVersion-ne'1.0'){throw 'Unsupported Wiki source checkpoint.'}
        foreach($f in @($saved.files)){$files.Add($f)}
        $files.Add([pscustomobject]@{path='source-checkpoint.json';sha256=(Get-FileHash -LiteralPath $checkpointPath).Hash})
    }else{
        # One-time migration of existing publications; never ask the model to
        # rediscover the entire corpus just because the code was upgraded.
        $input=Join-Path $Root ('.staging-'+[string]$pointer.runId+'/input')
        $manifest=Read-WikiIncrementalJson (Join-Path $input 'manifest.json')
        $chatPath=Join-Path $input 'chat-artifacts.json'
        if((Get-FileHash -LiteralPath $chatPath).Hash-ne[string]$manifest.chatArtifactsSha256){throw 'Legacy Wiki chat checkpoint hash mismatch; explicit full rebuild required.'}
        $checkpoint=New-WikiSourceCheckpoint @($manifest.entries) @(Read-WikiIncrementalJson $chatPath)
        foreach($relative in @('feature-plan.json')+@($index.pages|ForEach-Object{'pages/'+[string]$_.id+'.json'})){$files.Add([pscustomobject]@{path=$relative;sha256=(Get-FileHash -LiteralPath (Join-Path $generation $relative)).Hash})}
    }
    $files.Add([pscustomobject]@{path='index.json';sha256=(Get-FileHash -LiteralPath (Join-Path $generation 'index.json')).Hash})
    Assert-WikiBaselineFiles ([pscustomobject]@{runId=[string]$pointer.runId;files=@($files)}) $Root
    $pages=@(foreach($summary in @($index.pages)){
        $page=Read-WikiIncrementalJson (Join-Path $generation ('pages/'+[string]$summary.id+'.json'))
        $location=Resolve-WikiPageLocation -Path $page.path -Category $page.category -Title $page.title -ProjectId $page.projectId
        [pscustomobject]@{id=$page.id;featureId=$page.featureId;projectId=$page.projectId;title=$page.title;path=$location.path;category=$location.category;summary=$page.summary;markdown=$page.markdown;sourceIds=@($page.sources|ForEach-Object id);artifactIds=@($page.artifacts|ForEach-Object artifactId)}
    })
    $features=@(foreach($feature in @($plan.features)){
        $page=@($pages|Where-Object featureId -eq $feature.featureId)
        if($page.Count-ne1){throw 'Wiki incremental feature/page binding is invalid.'}
        [pscustomobject]@{featureId=$feature.featureId;projectId=$feature.projectId;title=$page[0].title;path=$page[0].path;category=$page[0].category;aliases=@(Get-WikiIncrementalProperty $feature 'aliases' @());sourceIds=@($feature.sourceIds);artifactIds=@($feature.artifactIds)}
    })
    $artifactAssignments=@(Get-WikiIncrementalProperty $plan 'artifactAssignments' @())
    if(-not$plan.PSObject.Properties['artifactAssignments']){
        # Legacy format retained all supporting links but no primary chat
        # ownership. Choose one existing support deterministically, without
        # changing semantic membership or discarding any other supporting link.
        $artifactAssignments=@(foreach($a in @($checkpoint.artifacts)){$support=@($features|Where-Object{[string]$a.artifactId-in$_.artifactIds}|Sort-Object featureId|Select-Object -First 1);if($support.Count){[pscustomobject]@{artifactId=$a.artifactId;featureId=$support[0].featureId}}})
    }
    $baseline=[pscustomobject]@{runId=[string]$pointer.runId;sources=$checkpoint;features=$features;pages=$pages;assignments=@($plan.assignments);unclassified=@($index.coverage.unclassifiedEntries);artifactAssignments=$artifactAssignments;artifactUnclassified=@($index.coverage.unclassifiedArtifacts);files=@($files)}
    Assert-WikiBaselineFiles $baseline $Root
    $baseline
}
function Merge-WikiIncrementalPlan {
    param([Parameter(Mandatory)]$Baseline,[Parameter(Mandatory)]$Delta,[object[]]$Patches=@(),[Parameter(Mandatory)][object[]]$Entries,[object[]]$Artifacts=@(),[string[]]$ProjectIds,[string]$Contract='')
    $features=@{};$old=@{};foreach($f in @($Baseline.features)){$old[[string]$f.featureId]=$f;$features[[string]$f.featureId]=[pscustomobject]@{featureId=$f.featureId;projectId=$f.projectId;title=$f.title;path=$f.path;category=$f.category;aliases=@($f.aliases);sourceIds=@($f.sourceIds|Where-Object{$_-notin$Delta.knowledge.dirty});artifactIds=@($f.artifactIds|Where-Object{$_-notin$Delta.artifacts.dirty})}}
    $assignments=@($Baseline.assignments|Where-Object{[string]$_.id-notin$Delta.knowledge.dirty});$unclassified=@($Baseline.unclassified|Where-Object{[string]$_.id-notin$Delta.knowledge.dirty})
    $aa=@($Baseline.artifactAssignments|Where-Object{[string]$_.artifactId-notin$Delta.artifacts.dirty});$au=@($Baseline.artifactUnclassified|Where-Object{[string]$_.artifactId-notin$Delta.artifacts.dirty})
    foreach($patch in $Patches){
        foreach($f in @($patch.features)){
            $id=[string]$f.featureId
            if($old.ContainsKey($id)){
                $prior=$old[$id];if([string]$f.projectId-ne[string]$prior.projectId-or[string]$f.path-ne[string]$prior.path-or[string]$f.title-ne[string]$prior.title){throw 'Incremental plan cannot relocate an existing feature.'}
            }elseif(-not$features.ContainsKey($id)){$features[$id]=[pscustomobject]@{featureId=$id;projectId=$f.projectId;title=$f.title;path=$f.path;aliases=@(Get-WikiIncrementalProperty $f 'aliases' @());sourceIds=@();artifactIds=@()}}
            $target=$features[$id];$target.sourceIds=@(@($target.sourceIds)+@($f.sourceIds)|Sort-Object -Unique);$target.artifactIds=@(@($target.artifactIds)+@(Get-WikiIncrementalProperty $f 'artifactIds' @())|Sort-Object -Unique)
        }
        $assignments+=@($patch.coverage.assignments);$unclassified+=@($patch.coverage.unclassified);$aa+=@($patch.artifactCoverage.assignments);$au+=@($patch.artifactCoverage.unclassified)
    }
    $features=@($features.Values|Where-Object{@($_.sourceIds).Count-or@($_.artifactIds).Count}|Sort-Object projectId,featureId)
    $raw=[pscustomobject]@{features=$features;coverage=[pscustomobject]@{assignments=$assignments;unclassified=$unclassified};artifactCoverage=[pscustomobject]@{assignments=$aa;unclassified=$au}}
    $plan=Read-ValidatedWikiFeaturePlan -Plan $raw -Entries $Entries -Artifacts $Artifacts -ProjectIds $ProjectIds -ContractSha256 $Contract
    # Explicit patch IDs select existing identities; complete merged membership
    # and current-source coverage are then checked by the normal plan validator.
    $plan|Add-Member -NotePropertyName artifactCoverage -NotePropertyValue $raw.artifactCoverage
    $affected=@(foreach($f in @($plan.features)){
        $id=[string]$f.featureId
        if(-not$old.ContainsKey($id)-or@($old[$id].sourceIds|Where-Object{$_-in$Delta.knowledge.dirty}).Count-or@($old[$id].artifactIds|Where-Object{$_-in$Delta.artifacts.dirty}).Count-or(@($old[$id].sourceIds|Sort-Object)-join'|')-ne(@($f.sourceIds|Sort-Object)-join'|')-or(@($old[$id].artifactIds|Sort-Object)-join'|')-ne(@($f.artifactIds|Sort-Object)-join'|')){$id}
    })
    [pscustomobject]@{plan=$plan;affectedFeatureIds=$affected;retiredFeatureIds=@($old.Keys|Where-Object{$_-notin@($plan.features|ForEach-Object featureId)})}
}
Export-ModuleMember -Function New-WikiSourceCheckpoint,Compare-WikiSourceCheckpoint,Get-WikiIncrementalBaseline,Assert-WikiBaselineFiles,Merge-WikiIncrementalPlan
