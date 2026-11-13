[CmdletBinding()]
param([string]$ProjectId,[string]$Id,[string]$ConfigPath,[string]$CodexHome)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if(-not $ConfigPath){$ConfigPath=Join-Path (Split-Path -Parent $PSScriptRoot) 'config/agents.json'}
Import-Module (Join-Path $PSScriptRoot 'AgentEcosystem.psm1') -Force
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
$pages=@($index.pages|Where-Object{[string]$_.projectId -in $allowed -and (-not $ProjectId -or [string]$_.projectId -eq $ProjectId)})
$runPath=Join-Path $root 'wiki-run.json';$run=if(Test-Path -LiteralPath $runPath){Get-Content $runPath -Raw -Encoding UTF8|ConvertFrom-Json}else{$null}
if($Id){$summary=@($pages|Where-Object{[string]$_.id -eq $Id}|Select-Object -First 1);if(-not $summary.Count){throw 'Wiki page was not found in the selected project.'};$safe=(([string]$summary[0].id -replace '[^A-Za-z0-9._-]','-').Trim('-')).ToLowerInvariant();$pagePath=Join-Path $current ('pages/'+$safe+'.json');if(-not(Test-Path -LiteralPath $pagePath)){throw 'Wiki page content is missing.'};$page=Get-Content $pagePath -Raw -Encoding UTF8|ConvertFrom-Json;return [pscustomobject]@{schemaVersion=$index.schemaVersion;generatedAtUtc=$index.generatedAtUtc;runId=$index.runId;run=$run;schedule=$index.schedule;projects=$configuredProjects;categories=@($pages|ForEach-Object category|Sort-Object -Unique);page=$page;coverage=$index.coverage}}
[pscustomobject]@{schemaVersion=$index.schemaVersion;generatedAtUtc=$index.generatedAtUtc;runId=$index.runId;run=$run;schedule=$index.schedule;projects=$configuredProjects;categories=@($pages|ForEach-Object category|Sort-Object -Unique);pages=$pages;coverage=$index.coverage}
