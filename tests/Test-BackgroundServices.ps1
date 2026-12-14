#Requires -Version 7.0
param([string]$OutputRoot=([IO.Path]::GetTempPath()))
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
$state=Join-Path $OutputRoot ('services-'+[guid]::NewGuid().ToString('N').Substring(0,8))
$health=Join-Path $state 'health'
[IO.Directory]::CreateDirectory($health)|Out-Null
function Save-Fixture($path,$value){
    [IO.Directory]::CreateDirectory((Split-Path -Parent $path))|Out-Null
    [IO.File]::WriteAllText($path,($value|ConvertTo-Json -Depth 80))
}
$config=Get-Content (Join-Path $root 'config/agents.json') -Raw|ConvertFrom-Json
$config.runtime.stateRoot=$state
$config.knowledge.wiki.outputRoot=Join-Path $state 'wiki'
$configPath=Join-Path $state 'config.json'
Save-Fixture $configPath $config
Save-Fixture "$health/daily-incident-heartbeat.json" @{checkedAtUtc=[datetime]::UtcNow.AddDays(-3).ToString('o')}
Save-Fixture "$health/scheduled-review-poll.json" @{status='failed';error=@{summary='missing cliPath'}}
Save-Fixture "$health/scheduled-review-daily.json" @{status='succeeded'}
Save-Fixture "$health/continuation-recovery-result.json" @{status='degraded';errors=@(@{message='cleanup rejected'})}
[IO.File]::WriteAllText("$health/scheduled-review-manual.json",'{')
$scan=& (Join-Path $root 'scripts/Invoke-DailyHealthIncidentScan.ps1') -ConfigPath $configPath
$data=Get-Content $scan.reportPath -Raw|ConvertFrom-Json
if($data.lookbackHours -lt 71 -or $scan.incidentCount -ne 3 -or @($data.incidents.evidence|Where-Object eventType -eq 'invalid-json').Count -ne 1 -or
    -not ($data.incidents.evidence.summary -match 'missing cliPath') -or -not ($data.incidents.evidence.summary -match 'cleanup rejected')){throw 'Scheduled results lost their diagnostic or time coverage.'}
$export=Join-Path $root 'scripts/Export-ObsidianVault.ps1'
$initial=& $export -ConfigPath $configPath
if($initial.Status -ne 'waiting-for-knowledge' -or -not (Test-Path -LiteralPath (Join-Path $initial.Vault 'Personal') -PathType Container)){throw 'Fresh vault initialization failed.'}
$note=Join-Path $initial.Vault 'Personal/keep.md'
[IO.File]::WriteAllText($note,'personal')
$id='1'*32
$dir="$state/wiki/generations/$id"
$source=@{id=('kn-'+('f'*24));projectId='sample';status='unreviewed';version=1;fingerprint=('a'*64);title='Sample'}
$page=@{id='sample';projectId='sample';title='A topic';markdown='# A topic';sources=@($source);artifacts=@(@{title='Chat';capturedAt='2026-01-01';projectId='sample';threadId='00000000-0000-0000-0000-000000000001';artifactId=('chat-'+('a'*24))});media=@()}
Save-Fixture "$dir/pages/sample.json" $page
Save-Fixture "$dir/source-checkpoint.json" @{sources=@{knowledge=@($source)};files=@(@{path='pages/sample.json';sha256=(Get-FileHash "$dir/pages/sample.json").Hash})}
Save-Fixture "$dir/index.json" @{runId=$id;pages=@($page);generatedAtUtc=[datetime]::UtcNow;sourceCheckpointSha256=(Get-FileHash "$dir/source-checkpoint.json").Hash}
Save-Fixture "$state/wiki/current.json" @{runId=$id}
$first=& $export -ConfigPath $configPath
$again=& $export -ConfigPath $configPath -IfChanged
if($first.Summary.links -ne 1 -or $again.Status -ne 'current'){throw 'Incorrect export or repeat behavior.'}
if((Get-Content (Join-Path $first.Vault 'Published/Topics/sample.md') -Raw) -notmatch 'Confirm knowledge: codex://threads/00000000-0000-0000-0000-000000000001 chat-a{24}'){throw 'Missing confirmation shortcut.'}
[IO.File]::AppendAllText("$dir/pages/sample.json",'x')
$rejected=$false
try{& $export -ConfigPath $configPath|Out-Null}catch{if($_.Exception.Message -like 'Changed Wiki file*'){$rejected=$true}else{throw}}
if(-not $rejected -or (Get-Content $note -Raw) -ne 'personal' -or -not (Test-Path (Join-Path $first.Vault 'Published/Home.md'))){throw 'Tampered Wiki generation replaced personal or published data.'}
[pscustomobject]@{Passed=$true;Checks=@('health-envelopes','lookback','empty-vault','wiki-export','repeat','corrupt-input','personal-data')}
