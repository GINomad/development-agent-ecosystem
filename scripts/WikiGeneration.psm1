Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'

function Get-WikiSafeName([string]$Value) { (($Value -replace '[^A-Za-z0-9._-]','-').Trim('-')).ToLowerInvariant() }
function Get-WikiProperty($Object,[string]$Name,$Default=$null){if($Object -and $Object.PSObject.Properties[$Name]){$Object.$Name}else{$Default}}
function Get-WikiJson($Path){Get-Content -LiteralPath $Path -Raw -Encoding UTF8|ConvertFrom-Json}
function Assert-WikiPlainChild([string]$Path,[string]$Parent){
    $expected=[IO.Path]::GetFullPath($Parent).TrimEnd([IO.Path]::DirectorySeparatorChar)
    $absolute=[IO.Path]::GetFullPath($Path)
    if(-not [string]::Equals([IO.Path]::GetDirectoryName($absolute),$expected,[StringComparison]::OrdinalIgnoreCase)){throw 'Wiki output escaped its directory.'}
    $item=Get-Item -LiteralPath $absolute -Force -ErrorAction Stop
    if(($item.Attributes-band[IO.FileAttributes]::ReparsePoint)-ne0){throw 'Wiki output cannot contain reparse points.'}
}

function New-WikiSourceBatches {
    param([Parameter(Mandatory)][object[]]$Entries,[Parameter(Mandatory)][hashtable]$Records)
    $batches=[Collections.Generic.List[object]]::new();$current=@();$bytes=0;$number=0
    foreach($entry in @($Entries|Sort-Object { [string]$_.projectId },{ [string]$_.category },{ [string]$_.title },{ [string]$_.id })){
        if(-not $Records.ContainsKey([string]$entry.id)){throw "Missing record for Wiki entry '$($entry.id)'."}
        $size=[Text.Encoding]::UTF8.GetByteCount(($Records[[string]$entry.id]|ConvertTo-Json -Depth 80))
        $changed=$current.Count -gt 0 -and (([string]$current[0].projectId -ne [string]$entry.projectId)-or([string]$current[0].category -ne [string]$entry.category))
        if($changed -or ((($current.Count -ge 25)-or($bytes+$size -gt 250KB)) -and $current.Count)){ $number++;$batches.Add([pscustomobject]@{number=$number;prefix=('b{0:D3}-' -f $number);entries=@($current)});$current=@();$bytes=0 }
        $current+=@($entry);$bytes+=$size
    }
    if($current.Count){$number++;$batches.Add([pscustomobject]@{number=$number;prefix=('b{0:D3}-' -f $number);entries=@($current)})}
    @($batches)
}

function Read-ValidatedWikiBatch {
    param([Parameter(Mandatory)][string]$OutputRoot,[Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Entries,[Parameter(Mandatory)][string[]]$ProjectIds,[Parameter(Mandatory)][string]$PageIdPrefix,[object[]]$Artifacts=@())
    $known=@{};foreach($e in $Entries){$known[[string]$e.id]=$e};$knownArtifacts=@{};foreach($a in $Artifacts){$knownArtifacts[[string]$a.artifactId]=$a};$pagesRoot=Join-Path $OutputRoot 'pages';$coveragePath=Join-Path $OutputRoot 'coverage.json'
    if(-not(Test-Path $coveragePath) -or -not(Test-Path $pagesRoot)){throw 'Missing Wiki batch output.'}
    Assert-WikiPlainChild $OutputRoot (Split-Path -Parent ([IO.Path]::GetFullPath($OutputRoot)))
    Assert-WikiPlainChild $pagesRoot $OutputRoot
    Assert-WikiPlainChild $coveragePath $OutputRoot
    $pageIds=@{};$safeIds=@{};$pageSources=@{};$pages=[Collections.Generic.List[object]]::new()
    foreach($file in @(Get-ChildItem -LiteralPath $pagesRoot -File -Filter *.json)){
        Assert-WikiPlainChild $file.FullName $pagesRoot
        $page=Get-WikiJson $file.FullName;$id=[string]$page.id;if(-not $id.StartsWith($PageIdPrefix,[StringComparison]::Ordinal) -or $pageIds.ContainsKey($id)){throw 'Invalid or duplicate Wiki page ID.'};$safe=Get-WikiSafeName $id;if($safeIds.ContainsKey($safe)){throw 'Wiki page filename collision.'};$pageIds[$id]=$true;$safeIds[$safe]=$true
        if([string]::IsNullOrWhiteSpace([string]$page.title)-or[string]::IsNullOrWhiteSpace([string]$page.markdown)){throw 'Wiki page title and text are required.'}
        if([string]$page.projectId -notin $ProjectIds){throw 'Wiki page project is not allowed.'};$sources=@();$pageSources[$id]=@{}
        foreach($sourceId in @($page.sourceIds)){if(-not $known.ContainsKey([string]$sourceId)){throw 'Wiki page references unknown source.'};$source=$known[[string]$sourceId];if([string]$source.projectId -ne [string]$page.projectId -and [string]$source.projectId -ne 'global'){throw 'Wiki page crosses project boundary.'};$pageSources[$id][[string]$sourceId]=$true;$sources+=@($source)}
        $artifactIds=@((Get-WikiProperty $page 'artifactIds' @())|ForEach-Object{[string]$_}|Where-Object{$_}|Sort-Object -Unique);foreach($artifactId in $artifactIds){if(-not$knownArtifacts.ContainsKey($artifactId)-or[string]$knownArtifacts[$artifactId].projectId-ne[string]$page.projectId){throw 'Wiki page references unknown or cross-project chat artifact.'}}
        if(-not$sources.Count-and-not$artifactIds.Count){throw 'Wiki page has no evidence.'};$citations=@([regex]::Matches([string]$page.markdown,'\[(kn-[A-Za-z0-9._-]+)\s+v([0-9]+)\]'));if($sources.Count-and-not$citations.Count){throw 'Wiki page has no inline citation.'};foreach($c in $citations){$cid=$c.Groups[1].Value;if(-not $pageSources[$id].ContainsKey($cid) -or [int]$known[$cid].version -ne [int]$c.Groups[2].Value){throw 'Wiki inline citation is invalid.'}};Assert-WikiArtifactCitations -Markdown ([string]$page.markdown) -Artifacts @($knownArtifacts.Values) -ArtifactIds $artifactIds
        $pages.Add([pscustomobject]@{id=$id;projectId=[string]$page.projectId;path=[string](Get-WikiProperty $page 'path' $id);title=[string]$page.title;summary=[string](Get-WikiProperty $page 'summary' '');category=[string](Get-WikiProperty $page 'category' 'Unclassified');markdown=[string]$page.markdown;sources=@($sources);artifactIds=$artifactIds})
    }
    $coverage=Get-WikiJson $coveragePath;$assigned=@{};$unclassified=@()
    foreach($a in @(Get-WikiProperty $coverage 'assignments' @())){if(-not $known.ContainsKey([string]$a.id)-or -not $pageSources.ContainsKey([string]$a.pageId)-or -not $pageSources[[string]$a.pageId].ContainsKey([string]$a.id)-or $assigned.ContainsKey([string]$a.id)){throw 'Invalid Wiki coverage assignment.'};$assigned[[string]$a.id]=[string]$a.pageId}
    foreach($u in @(Get-WikiProperty $coverage 'unclassified' @())){if(-not $known.ContainsKey([string]$u.id)-or [string]::IsNullOrWhiteSpace([string]$u.reason)-or $assigned.ContainsKey([string]$u.id)){throw 'Invalid Wiki unclassified entry.'};$assigned[[string]$u.id]='unclassified';$unclassified+=@($u)}
    if(@($known.Keys|Where-Object{-not $assigned.ContainsKey($_)}).Count){throw 'Wiki coverage is incomplete.'}
    [pscustomobject]@{pages=@($pages);assignments=@(Get-WikiProperty $coverage 'assignments' @());unclassified=$unclassified}
}

function Test-WikiBatchCache {
    param([Parameter(Mandatory)][string]$CachedBatchRoot,[Parameter(Mandatory)][object[]]$Entries,[Parameter(Mandatory)][string[]]$ProjectIds,[Parameter(Mandatory)][string]$PageIdPrefix,[Parameter(Mandatory)][string]$PromptSha256,[Parameter(Mandatory)][string]$Model,[Parameter(Mandatory)][string]$ReasoningEffort,[switch]$AllowLegacy)
    try {
        $manifestPath=Join-Path $CachedBatchRoot 'input/manifest.json';if(-not(Test-Path $manifestPath)){return [pscustomobject]@{valid=$false;reason='missing-manifest';result=$null}}
        $m=Get-WikiJson $manifestPath;$expected=@($Entries|ForEach-Object{"$($_.id)|$($_.projectId)|$($_.version)|$($_.fingerprint)|$($_.status)|$($_.title)|$($_.category)"}|Sort-Object);$actual=@($m.entries|ForEach-Object{"$($_.id)|$($_.projectId)|$($_.version)|$($_.fingerprint)|$($_.status)|$($_.title)|$($_.category)"}|Sort-Object)
        if(($expected -join "`n") -ne ($actual -join "`n")){return [pscustomobject]@{valid=$false;reason='entry-mismatch';result=$null}}
        $metadataPresent=$m.PSObject.Properties['promptSha256'] -and $m.PSObject.Properties['model'] -and $m.PSObject.Properties['reasoningEffort'];if(-not $metadataPresent -and -not $AllowLegacy){return [pscustomobject]@{valid=$false;reason='missing-metadata';result=$null}};if($metadataPresent -and (([string]$m.promptSha256 -ne $PromptSha256)-or([string]$m.model -ne $Model)-or([string]$m.reasoningEffort -ne $ReasoningEffort))){return [pscustomobject]@{valid=$false;reason='metadata-mismatch';result=$null}}
        [pscustomobject]@{valid=$true;reason='valid';result=(Read-ValidatedWikiBatch -OutputRoot (Join-Path $CachedBatchRoot 'output') -Entries $Entries -ProjectIds $ProjectIds -PageIdPrefix $PageIdPrefix)}
    } catch {[pscustomobject]@{valid=$false;reason=$_.Exception.Message;result=$null}}
}

function Get-WikiFeatureDependencySha256 {
    # A chat-only feature has no Knowledge Keeper sources.  It is still
    # evidence-bound through its immutable chat artifacts.
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Sources,[object[]]$Artifacts=@(),[string]$ContractSha256='')
    $lines=@($Sources|ForEach-Object{'kn|{0}|{1}|{2}' -f $_.id,$_.version,$_.fingerprint})+@($Artifacts|ForEach-Object{'chat|{0}|{1}' -f $_.artifactId,$_.sha256})+@('contract|'+$ContractSha256)
    $bytes=[Text.Encoding]::UTF8.GetBytes((@($lines|Sort-Object)-join "`n"));$sha=[Security.Cryptography.SHA256]::Create();try{([BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-','').ToLowerInvariant()}finally{$sha.Dispose()}
}
function Get-WikiFeatureSourceIds {
    param([object[]]$Values=@())
    @($Values|ForEach-Object{if($_ -and $_.PSObject.Properties['id']){[string]$_.id}else{[string]$_}}|Where-Object{$_}|Sort-Object -Unique)
}
function Assert-WikiArtifactCitations {
    param([Parameter(Mandatory)][string]$Markdown,[object[]]$Artifacts=@(),[string[]]$ArtifactIds=@())
    $known=@{};foreach($artifact in $Artifacts){$known[[string]$artifact.artifactId]=$artifact}
    $declared=@{};foreach($id in $ArtifactIds){$declared[[string]$id]=$true}
    foreach($citation in @([regex]::Matches($Markdown,'\[(chat-[a-f0-9]{24})\s+sha256:([a-f0-9]{12,64})\]'))){
        $id=$citation.Groups[1].Value;$prefix=$citation.Groups[2].Value
        if(-not $declared.ContainsKey($id) -or -not $known.ContainsKey($id)){throw 'Wiki chat citation is not declared by the page.'}
        if(-not ([string]$known[$id].sha256).StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase)){throw 'Wiki chat citation hash is invalid.'}
    }
    $mentioned=@([regex]::Matches($Markdown,'\[chat-[^\]\s]+\s+sha256:[^\]]+\]'))
    if($mentioned.Count -ne @([regex]::Matches($Markdown,'\[(chat-[a-f0-9]{24})\s+sha256:([a-f0-9]{12,64})\]')).Count){throw 'Wiki chat citation format is invalid.'}
    foreach($id in $declared.Keys){
        if(-not [regex]::IsMatch($Markdown,('\['+[regex]::Escape([string]$id)+'\s+sha256:[a-f0-9]{12,64}\]'))){throw 'Declared chat artifact lacks a visible immutable citation.'}
    }
}
function Resolve-WikiPageLocation {
    param([string]$Path,[string]$Category,[Parameter(Mandatory)][string]$Title,[string]$ProjectId,[switch]$RequireCanonical)
    $parts=@($Path.Split('/')|ForEach-Object{$_.Trim()}|Where-Object{$_})
    $categories=@($Category.Split('/')|ForEach-Object{$_.Trim()}|Where-Object{$_})
    foreach($part in @($parts)+@($categories)){
        if($part-in@('.','..')-or$part-match'[\x00-\x1f\\]'){throw 'Wiki taxonomy contains an invalid segment.'}
    }
    if([string]::IsNullOrWhiteSpace($Title)){throw 'Wiki taxonomy needs a document title.'}
    if($RequireCanonical){
        if($parts.Count-lt2-or$parts[0]-cnotin@('Business','Tech')){throw 'Feature plan needs a canonical Business/ or Tech/ path.'}
        $folders=@($parts|Select-Object -SkipLast 1)
    }else{
        if($parts.Count-and$ProjectId-and($parts[0]-replace'[\s_-]','')-eq($ProjectId-replace'[\s_-]','')){$parts=@($parts|Select-Object -Skip 1)}
        if($categories.Count-and$categories[0]-ieq'architecture'){$categories=@('Tech','Architecture')}
        elseif($categories.Count-and$categories[0]-ieq'engineering'){$categories=@('Tech','Architecture')}
        elseif($categories.Count-and$categories[0]-ieq'business'){$categories[0]='Business'}
        elseif($categories.Count-and$categories[0]-ieq'tech'){$categories[0]='Tech'}
        else{$categories=@()}
        if(-not$categories.Count){
            if($parts.Count-and$parts[0]-iin@('Business','Tech')){$categories=@($parts|Select-Object -SkipLast 1);if($categories.Count){$categories[0]=if($categories[0]-ieq'Tech'){'Tech'}else{'Business'}}}
            elseif($parts.Count-and$parts[0]-iin@('Architecture','Engineering')){$categories=@('Tech','Architecture')}
            else{$categories=@('Business')}
        }
        $tail=@($parts)
        $prefixMatches=$tail.Count-ge$categories.Count
        for($i=0;$prefixMatches-and$i-lt$categories.Count;$i++){if($tail[$i]-ine$categories[$i]){$prefixMatches=$false}}
        if($prefixMatches){$tail=@($tail|Select-Object -Skip $categories.Count)}else{
            if($tail.Count-and$tail[0]-iin@('Business','Tech','Architecture','Engineering')){$tail=@($tail|Select-Object -Skip 1)}
            if($tail.Count-and$categories.Count-gt1-and$tail[0]-ieq$categories[-1]){$tail=@($tail|Select-Object -Skip 1)}
        }
        $folders=@($categories)+@($tail|Select-Object -SkipLast 1)
    }
    if(-not$folders.Count){throw 'Wiki taxonomy has no category.'}
    [pscustomobject]@{path=(@($folders)+@($Title.Trim()))-join'/';category=$folders-join'/'}
}
function Read-ValidatedWikiFeaturePlan {
    param([Parameter(Mandatory)]$Plan,[Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Entries,[object[]]$Artifacts=@(),[Parameter(Mandatory)][string[]]$ProjectIds,[object[]]$PreviousFeatures=@(),[string]$ContractSha256='')
    if($Plan -is [string]){$Plan=Get-WikiJson $Plan}
    if(-not $Plan.PSObject.Properties['features'] -or -not $Plan.PSObject.Properties['coverage']){throw 'Feature plan requires features and coverage.'}
    $known=@{};foreach($entry in $Entries){$known[[string]$entry.id]=$entry}
    $knownArtifacts=@{};foreach($artifact in $Artifacts){$id=[string]$artifact.artifactId;if($id-notmatch'^chat-[a-f0-9]{24}$' -or [string]$artifact.sha256-notmatch'^[a-f0-9]{64}$'){throw 'Invalid chat artifact contract.'};$knownArtifacts[$id]=$artifact}
    $priorById=@{};foreach($prior in $PreviousFeatures){$priorById[[string]$prior.featureId]=$prior}
    $ids=@{};$locations=@{};$normalized=[Collections.Generic.List[object]]::new()
    foreach($feature in @($Plan.features)){
        $id=[string]$feature.featureId;$project=[string]$feature.projectId
        if($id-notmatch'^feat-[a-z0-9][a-z0-9-]{0,74}$' -or $ids.ContainsKey($id)){throw 'Feature plan has an invalid or duplicate feature ID.'}
        if(-not$id.StartsWith(('feat-'+(Get-WikiSafeName $project)+'-'),[StringComparison]::Ordinal)){throw 'Feature ID must include its project namespace.'}
        if($project-notin$ProjectIds -or [string]::IsNullOrWhiteSpace([string]$feature.title) -or [string]::IsNullOrWhiteSpace([string]$feature.path)){throw 'Feature plan feature metadata is invalid.'}
        $location=Resolve-WikiPageLocation -Path ([string]$feature.path) -Title ([string]$feature.title) -RequireCanonical
        $locationKey=$project+'|'+$location.path.Normalize().ToLowerInvariant()
        if($locations.ContainsKey($locationKey)){throw 'Feature plan repeats a canonical documentation path.'};$locations[$locationKey]=$true
        $sourceIds=@(Get-WikiFeatureSourceIds @($feature.sourceIds))
        foreach($sourceId in $sourceIds){if(-not $known.ContainsKey($sourceId)){throw 'Feature plan references an unknown source.'};if(([string]$known[$sourceId].projectId -ne $project)-and([string]$known[$sourceId].projectId-ne'global')){throw 'Feature plan crosses a project boundary.'}}
        $artifactIds=@((Get-WikiProperty $feature 'artifactIds' @())|ForEach-Object{[string]$_}|Where-Object{$_}|Sort-Object -Unique)
        foreach($artifactId in $artifactIds){if(-not $knownArtifacts.ContainsKey($artifactId)){throw 'Feature plan references an unknown chat artifact.'};if([string]$knownArtifacts[$artifactId].projectId-ne$project){throw 'Feature plan chat artifact crosses a project boundary.'}}
        if(-not $sourceIds.Count-and-not$artifactIds.Count){throw 'Feature plan feature has no evidence.'}
        $boundArtifacts=@($artifactIds|ForEach-Object{$knownArtifacts[$_]});$sources=@($sourceIds|ForEach-Object{$known[$_]})
        $identityMatches=@($PreviousFeatures|Where-Object{
            if([string]$_.projectId-ne$project){return $false}
            $oldSources=Get-WikiFeatureSourceIds @($_.sourceIds);$oldArtifacts=@((Get-WikiProperty $_ 'artifactIds' @())|Sort-Object -Unique)
            (($oldSources-join'|')-eq($sourceIds-join'|'))-and(($oldArtifacts-join'|')-eq($artifactIds-join'|'))
        })
        if($identityMatches.Count-eq1-and[string]$identityMatches[0].featureId-ne$id){throw 'Unchanged feature evidence must retain its stable feature ID.'}
        $dependency=Get-WikiFeatureDependencySha256 -Sources $sources -Artifacts $boundArtifacts -ContractSha256 $ContractSha256
        if($feature.PSObject.Properties['dependencySha256'] -and [string]$feature.dependencySha256-ne$dependency){throw 'Feature plan dependency hash does not match its immutable inputs.'}
        if($priorById.ContainsKey($id)){$oldIds=@(Get-WikiFeatureSourceIds @($priorById[$id].sourceIds));$oldArtifacts=@((Get-WikiProperty $priorById[$id] 'artifactIds' @())|Sort-Object -Unique);if(($oldIds.Count -and -not @($oldIds|Where-Object{$_ -in $sourceIds}).Count)-or($oldArtifacts.Count -and -not @($oldArtifacts|Where-Object{$_ -in $artifactIds}).Count)){throw 'Feature plan reused an unrelated stable feature ID.'}}
        $ids[$id]=$true;$normalized.Add([pscustomobject]@{featureId=$id;projectId=$project;title=[string]$feature.title;path=$location.path;category=$location.category;aliases=@((Get-WikiProperty $feature 'aliases' @())|ForEach-Object{[string]$_}|Where-Object{$_}|Sort-Object -Unique);sourceIds=$sourceIds;artifactIds=$artifactIds;dependencySha256=$dependency})
    }
    $primary=@{};$unclassified=[Collections.Generic.List[object]]::new()
    foreach($assignment in @($Plan.coverage.assignments)){ $sourceId=[string]$assignment.id;$featureId=[string]$assignment.featureId;if(-not $known.ContainsKey($sourceId) -or -not $ids.ContainsKey($featureId) -or $primary.ContainsKey($sourceId)){throw 'Feature plan has an invalid primary assignment.'};$feature=$normalized|Where-Object featureId -eq $featureId|Select-Object -First 1;if($sourceId-notin$feature.sourceIds){throw 'Feature primary assignment is not a feature source.'};$primary[$sourceId]=$featureId }
    foreach($item in @($Plan.coverage.unclassified)){ $sourceId=[string]$item.id;if(-not $known.ContainsKey($sourceId) -or $primary.ContainsKey($sourceId) -or [string]::IsNullOrWhiteSpace([string]$item.reason)){throw 'Feature plan has an invalid unclassified source.'};$primary[$sourceId]='unclassified';$unclassified.Add([pscustomobject]@{id=$sourceId;projectId=[string]$known[$sourceId].projectId;version=$known[$sourceId].version;fingerprint=[string]$known[$sourceId].fingerprint;reason=[string]$item.reason}) }
    if(@($known.Keys|Where-Object{-not $primary.ContainsKey($_)}).Count){throw 'Feature plan coverage is incomplete.'}
    [pscustomobject]@{schemaVersion='2.0';features=@($normalized|Sort-Object projectId,featureId);coverage=[pscustomobject]@{assignments=@($Plan.coverage.assignments);unclassified=@($unclassified)}}
}
function New-WikiFeaturePlan {
    param([Parameter(Mandatory)][object[]]$Entries,[object[]]$Artifacts=@(),[object[]]$PreviousFeatures=@(),[string]$ContractSha256='')
    # Candidate grouping is deterministic only; the curator planner must replace it with evidence-backed semantic membership before publication.
    $features=[Collections.Generic.List[object]]::new()
    foreach($group in @($Entries|Group-Object projectId,category)){
        $items=@($group.Group|Sort-Object title,id);$project=[string]$items[0].projectId;$slug=(Get-WikiSafeName ([string]$items[0].title));if(-not$slug){$slug='uncategorized'}
        $previous=@($PreviousFeatures|Where-Object{[string]$_.projectId-eq$project-and @($_.sourceIds|ForEach-Object{[string]$_})-contains [string]$items[0].id}|Select-Object -First 1)
        $featureId=if($previous.Count){[string]$previous[0].featureId}else{'feat-'+(Get-WikiSafeName $project)+'-'+$slug}
        $itemIds=@($items|ForEach-Object{[string]$_.id})
        $boundArtifacts=@($Artifacts|Where-Object{([string]$_.projectId-eq$project)-and @((Get-WikiFeatureSourceIds @($_.sourceIds))|Where-Object{$_ -in $itemIds}).Count})
        $features.Add([pscustomobject]@{featureId=$featureId;projectId=$project;title=[string]$items[0].title;path=('Features/'+$slug);aliases=@();sourceIds=@($items|ForEach-Object{[string]$_.id});artifactIds=@($boundArtifacts|ForEach-Object{[string]$_.artifactId});dependencySha256=(Get-WikiFeatureDependencySha256 -Sources $items -Artifacts $boundArtifacts -ContractSha256 $ContractSha256)})
    }
    [pscustomobject]@{schemaVersion='2.0';features=@($features|Sort-Object projectId,featureId);unclassified=@()}
}
function Split-WikiFeatureSources {
    param([Parameter(Mandatory)][object[]]$Sources,[Parameter(Mandatory)][hashtable]$Records,[int]$MaximumBytes=250KB)
    $shards=[Collections.Generic.List[object]]::new();$current=@();$bytes=0;$number=0
    foreach($source in @($Sources|Sort-Object id)){if(-not $Records.ContainsKey([string]$source.id)){throw 'Missing feature source record.'};$size=[Text.Encoding]::UTF8.GetByteCount(($Records[[string]$source.id]|ConvertTo-Json -Depth 80));if(($current.Count -gt 0) -and (($bytes+$size) -gt $MaximumBytes)){$number++;$shards.Add([pscustomobject]@{number=$number;sources=@($current)});$current=@();$bytes=0};$current+=@($source);$bytes+=$size};if($current.Count){$number++;$shards.Add([pscustomobject]@{number=$number;sources=@($current)})};@($shards)
}
function New-WikiFeaturePlanningShards {
    param([Parameter(Mandatory)][object[]]$Entries,[Parameter(Mandatory)][hashtable]$Records,[int]$MaximumRecords=25,[int]$MaximumBytes=250KB)
    $shards=[Collections.Generic.List[object]]::new();$current=@();$bytes=0;$number=0
    foreach($entry in @($Entries|Sort-Object projectId,title,id)){
        if(-not $Records.ContainsKey([string]$entry.id)){throw "Missing record for feature-planning entry '$($entry.id)'."}
        $size=[Text.Encoding]::UTF8.GetByteCount(($Records[[string]$entry.id]|ConvertTo-Json -Depth 80))
        if($current.Count -and (($current.Count-ge$MaximumRecords)-or(($bytes+$size)-gt$MaximumBytes))){$number++;$shards.Add([pscustomobject]@{number=$number;entries=@($current)});$current=@();$bytes=0}
        $current+=@($entry);$bytes+=$size
    }
    if($current.Count){$number++;$shards.Add([pscustomobject]@{number=$number;entries=@($current)})}
    @($shards)
}
Export-ModuleMember -Function New-WikiSourceBatches,Read-ValidatedWikiBatch,Test-WikiBatchCache,Get-WikiFeatureDependencySha256,New-WikiFeaturePlan,Read-ValidatedWikiFeaturePlan,Split-WikiFeatureSources,New-WikiFeaturePlanningShards,Assert-WikiArtifactCitations,Resolve-WikiPageLocation
