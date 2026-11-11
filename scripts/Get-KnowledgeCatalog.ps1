[CmdletBinding()]
param([string] $ProjectId, [string] $Query, [string] $Category, [string[]] $Tags=@(), [string] $Freshness, [string] $Status, [string] $Kind, [ValidateSet('catalog','history')][string] $View='catalog',
    [string] $Id, [ValidateRange(0,100000)][int] $Version=0, [ValidateRange(0,1000000)][int] $Offset=0, [ValidateRange(1,100)][int] $Limit=30,
    [string] $ConfigPath=(Join-Path (Split-Path -Parent $PSScriptRoot) 'config/agents.json'), [string] $CodexHome)
$ErrorActionPreference='Stop'
Import-Module (Join-Path $PSScriptRoot 'AgentEcosystem.psm1') -Force
. (Join-Path $PSScriptRoot 'KnowledgeCatalog.ps1')
$config=Get-EcosystemConfig -ConfigPath $ConfigPath -CodexHome $CodexHome
$enabled=@($config.projects | Where-Object enabled | ForEach-Object { [string]$_.id })
if ($ProjectId -and $ProjectId -ne 'global' -and $ProjectId -notin $enabled) { throw 'Project is not enabled or does not exist.' }
$scope=if($ProjectId){@($ProjectId,'global'|Select-Object -Unique)}else{@($enabled)+@('global')}
$catalog=Get-KnowledgeCatalog $config $CodexHome
if ($Id) {
    $entry=@($catalog.entries | Where-Object { $_.id -eq $Id -and $_.projectId -in $scope } | Select-Object -First 1)
    if (-not $entry.Count) { throw 'Knowledge entry not found in the selected project.' }
    return [pscustomobject]@{entry=$entry[0];record=(Read-KnowledgeRecord -Config $config -Entry $entry[0] -Version $Version -CodexHome $CodexHome)}
}
$scoped=@(Find-KnowledgeEntries -Catalog $catalog -ProjectIds $scope)
$matchingEntries=@(Find-KnowledgeEntries -Catalog $catalog -ProjectIds $scope -Query $Query -Category $Category -Tags $Tags -Freshness $Freshness -Status $Status -Kind $Kind -CatalogRoot (Get-KnowledgeCatalogRoot $config $CodexHome) | Sort-Object updatedAtUtc -Descending)
$items=@($matchingEntries | Select-Object -Skip $Offset -First $Limit)
$total=$matchingEntries.Count
$updates=@()
if($View -eq 'history') {
    $allUpdates=@(foreach($entry in $matchingEntries){foreach($versionItem in $entry.history){[pscustomobject]@{entryId=$entry.id;version=$versionItem}}})
    $allUpdates=@($allUpdates|Sort-Object {$_.version.updatedAtUtc} -Descending)
    $total=$allUpdates.Count
    $updates=@($allUpdates|Select-Object -Skip $Offset -First $Limit)
    $items=@($matchingEntries|Where-Object {$_.id -in @($updates|ForEach-Object entryId)})
}
$facets=@($scoped|Group-Object projectId,category|ForEach-Object{[pscustomobject]@{projectId=$_.Group[0].projectId;category=$_.Group[0].category;count=$_.Count}})
[pscustomobject]@{schemaVersion=$catalog.schemaVersion;generatedAtUtc=$catalog.generatedAtUtc;indexed=[bool]$catalog.generatedAtUtc;view=$View;total=$total;offset=$Offset;nextOffset=$(if($Offset+$Limit -lt $total){$Offset+$Limit}else{$null});items=$items;updates=$updates;categories=$catalog.categories;tags=@($scoped|ForEach-Object tags|Group-Object|Sort-Object Name|ForEach-Object{[pscustomobject]@{id=$_.Name;count=$_.Count}});tree=$facets;coverage=$catalog.coverage}
