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
    param([Parameter(Mandatory)][string]$OutputRoot,[Parameter(Mandatory)][object[]]$Entries,[Parameter(Mandatory)][string[]]$ProjectIds,[Parameter(Mandatory)][string]$PageIdPrefix)
    $known=@{};foreach($e in $Entries){$known[[string]$e.id]=$e};$pagesRoot=Join-Path $OutputRoot 'pages';$coveragePath=Join-Path $OutputRoot 'coverage.json'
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
        if(-not $sources.Count){throw 'Wiki page has no sources.'};$citations=@([regex]::Matches([string]$page.markdown,'\[(kn-[A-Za-z0-9._-]+)\s+v([0-9]+)\]'));if(-not $citations.Count){throw 'Wiki page has no inline citation.'};foreach($c in $citations){$cid=$c.Groups[1].Value;if(-not $pageSources[$id].ContainsKey($cid) -or [int]$known[$cid].version -ne [int]$c.Groups[2].Value){throw 'Wiki inline citation is invalid.'}}
        $pages.Add([pscustomobject]@{id=$id;projectId=[string]$page.projectId;path=[string](Get-WikiProperty $page 'path' $id);title=[string]$page.title;summary=[string](Get-WikiProperty $page 'summary' '');category=[string](Get-WikiProperty $page 'category' 'Unclassified');markdown=[string]$page.markdown;sources=@($sources)})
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
Export-ModuleMember -Function New-WikiSourceBatches,Read-ValidatedWikiBatch,Test-WikiBatchCache
