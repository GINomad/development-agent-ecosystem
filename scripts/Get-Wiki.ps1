[CmdletBinding()]
param([string]$ProjectId,[string]$Id,[ValidatePattern('^[a-f0-9]{64}\.(png|jpg|webp)$')][string]$MediaId,[string]$ConfigPath,[string]$CodexHome)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if(-not $ConfigPath){$ConfigPath=Join-Path (Split-Path -Parent $PSScriptRoot) 'config/agents.json'}
Import-Module (Join-Path $PSScriptRoot 'AgentEcosystem.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'WikiGeneration.psm1') -Force
$config=Get-EcosystemConfig -ConfigPath $ConfigPath -CodexHome $CodexHome
$policy=$config.knowledge.wiki;if(-not $policy -or -not [bool]$policy.enabled){return [pscustomobject]@{enabled=$false;pages=@()}}
$root=Resolve-EcosystemPath -Value ([string]$policy.outputRoot) -Config $config -CodexHome $CodexHome
$current=Join-Path $root 'current';$pointerPath=Join-Path $root 'current.json'
if(Test-Path -LiteralPath $pointerPath){$pointer=Get-Content $pointerPath -Raw -Encoding UTF8|ConvertFrom-Json;$generation=[string]$pointer.generation;if($generation -notmatch '^generations/[A-Za-z0-9]+$'){throw 'Wiki current pointer is invalid.'};$candidate=[IO.Path]::GetFullPath((Join-Path $root ($generation -replace '/', [IO.Path]::DirectorySeparatorChar)));$rootPrefix=[IO.Path]::GetFullPath($root).TrimEnd([IO.Path]::DirectorySeparatorChar)+[IO.Path]::DirectorySeparatorChar;if(-not $candidate.StartsWith($rootPrefix,[StringComparison]::OrdinalIgnoreCase)){throw 'Wiki current pointer escapes its runtime root.'};$current=$candidate}
$indexPath=Join-Path $current 'index.json'
$configuredProjects=@($config.projects|Where-Object enabled|ForEach-Object{[pscustomobject]@{id=[string]$_.id;name=[string]$_.name}})+@([pscustomobject]@{id='global';name='Shared engineering'})
$earlyRunPath=Join-Path $root 'wiki-run.json';$earlyRun=if(Test-Path -LiteralPath $earlyRunPath){Get-Content $earlyRunPath -Raw -Encoding UTF8|ConvertFrom-Json}else{$null}
if(-not(Test-Path -LiteralPath $indexPath)){return [pscustomobject]@{enabled=$true;generatedAtUtc=$null;run=$earlyRun;projects=$configuredProjects;pages=@();coverage=$null;schedule=[pscustomobject]@{dayOfWeek=$policy.dayOfWeek;localTime=$policy.localTime;timeZone=$policy.timeZone}}}
$index=Get-Content $indexPath -Raw -Encoding UTF8|ConvertFrom-Json
$allowed=@($config.projects|Where-Object enabled|ForEach-Object{[string]$_.id})+@('global')
if($ProjectId -and $ProjectId -notin $allowed){throw 'Project is not enabled or does not exist.'}
. (Join-Path $PSScriptRoot 'WikiGuides.ps1')
$guides=Get-WikiGuides $root $index
if($guides -and -not $MediaId){
    $configuredProjects=@($guides.projects | Where-Object { $_.id -in $allowed })
    foreach($project in $configuredProjects){
        $project.aliases=@($project.aliases | Where-Object { $_ -in $allowed })
        if($ProjectId -in $project.aliases){$ProjectId=$project.id}
    }
    $index.pages=@($guides.pages | Where-Object { @($_.sourceProjects | Where-Object { $_ -notin $allowed }).Count -eq 0 })
}
$pages=@($index.pages|Where-Object{[string]$_.projectId -in $allowed -and (-not $ProjectId -or [string]$_.projectId -eq $ProjectId)})
if($guides -and -not $MediaId){
    $editionPages=@($index.pages | Where-Object { $_.projectId -in $allowed })
    if($Id){
        $match=@($pages|Where-Object{$_.id -ceq $Id -or $Id -cin $_.oldIds})
        if($match.Count -ne 1){throw 'Wiki page was not found in the selected project.'}
        $selected=$match[0]
    }
}
if(-not $guides -and -not$MediaId){foreach($summary in $pages){
    $location=Resolve-WikiPageLocation -Path ([string]$summary.path) -Category ([string]$summary.category) -Title ([string]$summary.title) -ProjectId ([string]$summary.projectId)
    $summary.path=$location.path;$summary.category=$location.category
}}
if($MediaId){
    $relative='media/'+$MediaId;$declared=$null
    foreach($summary in $pages){$safe=(([string]$summary.id-replace'[^A-Za-z0-9._-]','-').Trim('-')).ToLowerInvariant();$document=Get-Content -LiteralPath (Join-Path $current ('pages/'+$safe+'.json')) -Raw -Encoding UTF8|ConvertFrom-Json
        if($document.PSObject.Properties['media']){$declared=@($document.media|Where-Object{[string]$_.relativePath-eq$relative}|Select-Object -First 1);if($declared.Count){$declared=$declared[0];break}}
    }
    if(-not$declared){throw 'Wiki media is not referenced by published documentation.'}
    $mediaPath=Join-Path $current $relative;$absolute=[IO.Path]::GetFullPath($mediaPath)
    if([IO.Path]::GetDirectoryName($absolute)-ne[IO.Path]::GetFullPath((Join-Path $current 'media'))){throw 'Invalid Wiki media location.'}
    $check=Get-Item -LiteralPath $absolute -Force
    while($check){if($check.Attributes-band[IO.FileAttributes]::ReparsePoint){throw 'Wiki media cannot contain reparse points.'};$parent=Split-Path -Parent $check.FullName;if(-not$parent-or$parent-eq$check.FullName){break};$check=Get-Item -LiteralPath $parent -Force}
    $info=Get-Item -LiteralPath $absolute;if($info.Length-gt8388608-or$info.Length-ne[long]$declared.bytes){throw 'Wiki media size mismatch.'}
    if((Get-FileHash -LiteralPath $absolute -Algorithm SHA256).Hash.ToLowerInvariant()-ne[string]$declared.sha256-or-not$MediaId.StartsWith([string]$declared.sha256+'.')){throw 'Wiki media hash mismatch.'}
    $data=[IO.File]::ReadAllBytes($absolute);$mime=[string]$declared.mimeType
    $valid=($MediaId.EndsWith('.png')-and$mime-eq'image/png'-and$data.Length-ge8-and[BitConverter]::ToString($data[0..7])-eq'89-50-4E-47-0D-0A-1A-0A')-or($MediaId.EndsWith('.jpg')-and$mime-eq'image/jpeg'-and$data.Length-ge3-and$data[0]-eq255-and$data[1]-eq216-and$data[2]-eq255)-or($MediaId.EndsWith('.webp')-and$mime-eq'image/webp'-and$data.Length-ge12-and[Text.Encoding]::ASCII.GetString($data,0,4)-eq'RIFF'-and[Text.Encoding]::ASCII.GetString($data,8,4)-eq'WEBP')
    if(-not$valid){throw 'Wiki media signature mismatch.'}
    return [pscustomobject]@{Bytes=$data;ContentType=$mime}
}
$runPath=Join-Path $root 'wiki-run.json';$run=if(Test-Path -LiteralPath $runPath){Get-Content $runPath -Raw -Encoding UTF8|ConvertFrom-Json}else{$null}
# A topic link is available only for the same published generation. A missing
# optional desktop mirror must never prevent reading the web documentation.
function Test-PublishedTopic([string]$Name, [string]$RunId) {
    if($config.knowledge.storageMode -eq 'folders'){return $false}
    if (-not $RunId -or $Name -cnotmatch '^[a-z0-9_-]+$') { return $false }
    try {
        $mirror=Join-Path (Get-EcosystemStateRoot -Config $config -CodexHome $CodexHome) 'obsidian'
        $settings=Get-Content -LiteralPath (Join-Path $mirror 'enabled.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        if (-not $settings.enabled) { return $false }
        $info=Get-Content -LiteralPath (Join-Path $mirror 'metrics.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        return ($info.wikiRun -ceq $RunId -and (-not $guides -or ($info.PSObject.Properties['edition'] -and $info.edition -ceq $guides.edition)) -and $info.status -ne 'failed' -and
            (Test-Path -LiteralPath (Join-Path $mirror "Agent Knowledge/Published/Topics/$Name.md") -PathType Leaf))
    } catch { return $false }
}
if($guides -and $Id){
    $page=Read-WikiGuide $guides $selected
    $page.related=@($page.related | Where-Object { $_.id -in $editionPages.id })
    return [pscustomobject]@{schemaVersion=$index.schemaVersion;generatedAtUtc=$index.generatedAtUtc;runId=$index.runId;edition=$guides.edition;run=$run;schedule=$index.schedule;projects=$configuredProjects;categories=@($pages|ForEach-Object category|Sort-Object -Unique);obsidianAvailable=(Test-PublishedTopic $page.id $index.runId);page=$page;coverage=$index.coverage}
}
if($Id){$summary=@($pages|Where-Object{[string]$_.id -eq $Id}|Select-Object -First 1);if(-not $summary.Count){throw 'Wiki page was not found in the selected project.'};$safe=(([string]$summary[0].id -replace '[^A-Za-z0-9._-]','-').Trim('-')).ToLowerInvariant();$pagePath=Join-Path $current ('pages/'+$safe+'.json');if(-not(Test-Path -LiteralPath $pagePath)){throw 'Wiki page content is missing.'};$page=Get-Content $pagePath -Raw -Encoding UTF8|ConvertFrom-Json;$page.path=$summary[0].path;$page.category=$summary[0].category;return [pscustomobject]@{schemaVersion=$index.schemaVersion;generatedAtUtc=$index.generatedAtUtc;runId=$index.runId;run=$run;schedule=$index.schedule;projects=$configuredProjects;categories=@($pages|ForEach-Object category|Sort-Object -Unique);obsidianAvailable=(Test-PublishedTopic $safe $index.runId);page=$page;coverage=$index.coverage}}
[pscustomobject]@{edition=$(if($guides){$guides.edition});schemaVersion=$index.schemaVersion;generatedAtUtc=$index.generatedAtUtc;runId=$index.runId;run=$run;schedule=$index.schedule;projects=$configuredProjects;categories=@($pages|ForEach-Object category|Sort-Object -Unique);pages=$pages;coverage=$index.coverage}
