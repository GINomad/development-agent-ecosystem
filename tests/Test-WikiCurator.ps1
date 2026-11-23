[CmdletBinding()]
param([string]$ConfigPath,[string]$CodexHome)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if(-not $ConfigPath){$ConfigPath=Join-Path (Split-Path -Parent $PSScriptRoot) 'config/agents.json'}
$root=Split-Path -Parent $PSScriptRoot
$fixture=Join-Path ([IO.Path]::GetTempPath()) ('ecosystem-wiki-'+[guid]::NewGuid().ToString('N'))
try {
    New-Item -ItemType Directory -Path $fixture -Force|Out-Null
    $cfg=Get-Content $ConfigPath -Raw -Encoding UTF8|ConvertFrom-Json;$cfg.runtime.stateRoot=(Join-Path $fixture 'state');$testConfig=Join-Path $fixture 'agents.json';[IO.File]::WriteAllText($testConfig,(($cfg|ConvertTo-Json -Depth 80)+[Environment]::NewLine),(New-Object Text.UTF8Encoding($false)))
    $current=Join-Path $cfg.runtime.stateRoot 'wiki/current';New-Item -ItemType Directory -Path (Join-Path $current 'pages') -Force|Out-Null
    $index=[ordered]@{schemaVersion='1.0';generatedAtUtc='2026-11-13T16:00:00Z';runId='run';schedule=[ordered]@{dayOfWeek='Friday';localTime='18:00';timeZone='Europe/Kyiv'};projects=@([ordered]@{id='planning-space';name='PlanningSpace'},[ordered]@{id='global';name='Shared engineering'});pages=@([ordered]@{id='planning-business-reportdesigner';projectId='planning-space';path='Business/ReportDesigner';title='ReportDesigner';summary='Source-bound';category='Business';sourceCount=1},[ordered]@{id='global-standards';projectId='global';path='Tech/Standards';title='Standards';summary='Source-bound';category='Tech / Standards';sourceCount=1});coverage=[ordered]@{catalogEntries=2;covered=2;unclassified=0}}
    [IO.File]::WriteAllText((Join-Path $current 'index.json'),(($index|ConvertTo-Json -Depth 20)+[Environment]::NewLine),(New-Object Text.UTF8Encoding($false)))
    $page=[ordered]@{id='planning-business-reportdesigner';projectId='planning-space';path='Business/ReportDesigner';title='ReportDesigner';summary='Source-bound';category='Business';markdown='# ReportDesigner';sources=@([ordered]@{id='kn-1';version=2;fingerprint='abc';title='Meeting';projectId='planning-space';status='unreviewed'})}
    [IO.File]::WriteAllText((Join-Path $current 'pages/planning-business-reportdesigner.json'),(($page|ConvertTo-Json -Depth 20)+[Environment]::NewLine),(New-Object Text.UTF8Encoding($false)))
    $list=& (Join-Path $root 'scripts/Get-Wiki.ps1') -ConfigPath $testConfig -CodexHome $CodexHome;if(@($list.pages).Count -ne 2 -or $list.coverage.covered -ne 2){throw 'Wiki index contract is invalid.'}
    $scoped=& (Join-Path $root 'scripts/Get-Wiki.ps1') -ConfigPath $testConfig -CodexHome $CodexHome -ProjectId planning-space;if(@($scoped.pages).Count -ne 1 -or $scoped.pages[0].id -ne 'planning-business-reportdesigner'){throw 'Wiki project scoping is invalid.'}
    $detail=& (Join-Path $root 'scripts/Get-Wiki.ps1') -ConfigPath $testConfig -CodexHome $CodexHome -ProjectId planning-space -Id planning-business-reportdesigner;if($detail.page.sources[0].version -ne 2 -or $detail.page.sources[0].fingerprint -ne 'abc'){throw 'Wiki page does not retain immutable source references.'}
    [IO.File]::WriteAllText((Join-Path $cfg.runtime.stateRoot 'wiki/wiki-run.json'),'{"status":"running","currentBatch":2,"batchCount":4}',(New-Object Text.UTF8Encoding($false)))
    Remove-Item -LiteralPath (Join-Path $current 'index.json') -Force
    $firstRun=& (Join-Path $root 'scripts/Get-Wiki.ps1') -ConfigPath $testConfig -CodexHome $CodexHome;if($firstRun.run.status -ne 'running' -or @($firstRun.projects).Count -lt 2){throw 'Wiki first-run state does not expose progress and configured projects.'}
    [IO.File]::WriteAllText((Join-Path $cfg.runtime.stateRoot 'wiki/current.json'),'{"generation":"../../outside"}',(New-Object Text.UTF8Encoding($false)))
    $rejected=$false;try{& (Join-Path $root 'scripts/Get-Wiki.ps1') -ConfigPath $testConfig -CodexHome $CodexHome|Out-Null}catch{$rejected=$true};if(-not $rejected){throw 'Wiki rejected an escaping current-generation pointer incompletely.'}
    Remove-Item -LiteralPath (Join-Path $cfg.runtime.stateRoot 'wiki/current.json') -Force
    $zone=try{[TimeZoneInfo]::FindSystemTimeZoneById('Europe/Kyiv')}catch{[TimeZoneInfo]::FindSystemTimeZoneById('FLE Standard Time')};$now=[TimeZoneInfo]::ConvertTime([DateTimeOffset]::UtcNow,$zone);$target=[Enum]::Parse([DayOfWeek],'Friday',$true);$period=$now.Date.AddDays(-((([int]$now.DayOfWeek-[int]$target+7)%7)));$due=[DateTime]::ParseExact(($period.ToString('yyyy-MM-dd')+' 18:00'),'yyyy-MM-dd HH:mm',[Globalization.CultureInfo]::InvariantCulture);if($now.DateTime -lt $due){$period=$period.AddDays(-7)}
    [IO.File]::WriteAllText((Join-Path $cfg.runtime.stateRoot 'wiki/last-scheduled-run.json'),('{"periodDate":"'+$period.ToString('yyyy-MM-dd')+'"}'),(New-Object Text.UTF8Encoding($false)))
    $dueOnly=& (Join-Path $root 'scripts/Invoke-WikiCurator.ps1') -DueOnly -ConfigPath $testConfig -CodexHome $CodexHome;if($dueOnly.status -ne 'already-ran' -or $dueOnly.periodDate -ne $period.ToString('yyyy-MM-dd')){throw 'Wiki due-only execution did not honor the weekly receipt.'}
    Remove-Item -LiteralPath (Join-Path $cfg.runtime.stateRoot 'wiki/last-scheduled-run.json') -Force
    foreach($status in @('failed','running','interrupted')){
        [IO.File]::WriteAllText((Join-Path $cfg.runtime.stateRoot 'wiki/wiki-run.json'),(@{status=$status;runId=('a'*32);periodDate=$period.ToString('yyyy-MM-dd');error='interrupted fixture'}|ConvertTo-Json),(New-Object Text.UTF8Encoding($false)))
        $held=& (Join-Path $root 'scripts/Invoke-WikiCurator.ps1') -DueOnly -ConfigPath $testConfig -CodexHome $CodexHome
        if($held.status-ne'needs-attention'-or$held.resumeFromRunId-ne('a'*32)){throw 'Scheduled Wiki retried a failed or interrupted weekly run.'}
    }
    $cfg.knowledge.wiki.enabled=$false
    [IO.File]::WriteAllText($testConfig,($cfg|ConvertTo-Json -Depth 80),(New-Object Text.UTF8Encoding($false)))
    $disabled=& (Join-Path $root 'scripts/Get-Wiki.ps1') -ConfigPath $testConfig -CodexHome $CodexHome
    if($disabled.enabled){throw 'Wiki cannot be disabled through configuration.'}
    $cfg.knowledge.PSObject.Properties.Remove('wiki')
    $cfg.agents=@($cfg.agents|Where-Object {$_.id -ne 'wiki_curator'})
    $cfg.modelRouting.rolePolicies=@($cfg.modelRouting.rolePolicies|Where-Object {$_.agentId -ne 'wiki_curator'})
    [IO.File]::WriteAllText($testConfig,($cfg|ConvertTo-Json -Depth 80),(New-Object Text.UTF8Encoding($false)))
    $legacy=& (Join-Path $root 'scripts/Get-Wiki.ps1') -ConfigPath $testConfig -CodexHome $CodexHome
    if($legacy.enabled){throw 'Legacy task configuration unexpectedly enabled Wiki.'}
    $runnerAst=[Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'scripts/Invoke-WikiCurator.ps1'),[ref]$null,[ref]$null)
    $shellFunction=$runnerAst.Find({param($node)$node-is[Management.Automation.Language.FunctionDefinitionAst]-and$node.Name-eq'Resolve-WikiSandboxShellDirectory'},$true)
    . ([scriptblock]::Create($shellFunction.Extent.Text))
    if($null-ne(Resolve-WikiSandboxShellDirectory '')){throw 'An unset sandbox shell changed the default.'}
    $compatible=Join-Path $fixture 'WindowsApps/OpenAI.CodexPrimaryRuntime.test/dependencies/native/powershell/pwsh.exe';New-Item -ItemType Directory -Path (Split-Path -Parent $compatible) -Force|Out-Null;[IO.File]::WriteAllText($compatible,'synthetic executable fixture')
    if((Resolve-WikiSandboxShellDirectory $compatible)-ne(Split-Path -Parent $compatible)){throw 'Codex-bundled PowerShell was incorrectly rejected.'}
    foreach($relative in @('WindowsApps/Microsoft.PowerShell_8wekyb3d8bbwe/pwsh.exe','WindowsApps/pwsh.exe')){
        $store=Join-Path $fixture $relative;New-Item -ItemType Directory -Path (Split-Path -Parent $store) -Force|Out-Null;[IO.File]::WriteAllText($store,'synthetic Store alias fixture');$rejected=$false
        try{Resolve-WikiSandboxShellDirectory $store|Out-Null}catch{$rejected=$_.Exception.Message-like'*Store PowerShell*'}
        if(-not$rejected){throw 'Wiki accepted an incompatible Store PowerShell path.'}
    }
    $manifestEntries=@([ordered]@{projectId='p';category='B';title='a';id='1'},[ordered]@{projectId='p';category='A';title='b';id='2'},[ordered]@{projectId='p';category='B';title='c';id='3'})
    Import-Module (Join-Path $root 'scripts/WikiGeneration.psm1') -Force
    $recordFixture=@{'1'=@{content='one'};'2'=@{content='two'};'3'=@{content='three'}}
    $sourceBatches=@(New-WikiSourceBatches -Entries $manifestEntries -Records $recordFixture)
    $grouped=@($sourceBatches|ForEach-Object entries)
    if((@($grouped|ForEach-Object category)-join ',') -ne 'A,B,B'){throw 'Wiki ordered source dictionaries were not grouped by category.'}
    $periodFunction=$runnerAst.Find({param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Get-WikiPeriodDate'},$true)
    . ([scriptblock]::Create($periodFunction.Extent.Text))
    foreach($sample in @(@('2026-11-13T15:59:00Z','2026-11-06'),@('2026-11-13T16:00:00Z','2026-11-13'),@('2026-11-14T10:00:00Z','2026-11-13'),@('2026-07-10T14:59:00Z','2026-07-03'),@('2026-07-10T15:00:00Z','2026-07-10'))){
        $period=Get-WikiPeriodDate ([DateTimeOffset]::Parse($sample[0])) $zone 'Friday' '18:00'
        if($period.ToString('yyyy-MM-dd') -ne $sample[1]){throw 'Wiki weekly period does not respect Kyiv DST and Friday cutoff.'}
    }
    [pscustomobject]@{Passed=$true;Checks=@('sandbox-compatible shell validation','index','project scope','page detail','source version and fingerprint','first-run progress','pointer boundary','due-only weekly receipt','disabled subsystem','legacy task configuration','ordered source grouping','Kyiv cutoff and DST')}
} finally {if(Test-Path -LiteralPath $fixture){$target=[IO.Path]::GetFullPath($fixture);$parent=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd([IO.Path]::DirectorySeparatorChar);if([IO.Path]::GetDirectoryName($target)-ne$parent-or[IO.Path]::GetFileName($target)-notlike'ecosystem-wiki-*'){throw 'Unsafe Wiki fixture cleanup.'};Remove-Item -LiteralPath $target -Recurse -Force}}
