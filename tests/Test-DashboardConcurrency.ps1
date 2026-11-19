[CmdletBinding()]
param([string] $OutputRoot = (Join-Path (Split-Path -Parent $PSScriptRoot) '.test-output/dashboard-concurrency'))
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $root 'scripts/AgentEcosystem.psm1') -Force
$fixture = Join-Path ([IO.Path]::GetFullPath($OutputRoot)) ([guid]::NewGuid().ToString('N'))
$scripts = Join-Path $fixture 'scripts'
$state = Join-Path $fixture 'state'
New-Item -ItemType Directory -Path $scripts,(Join-Path $state 'tasks/concurrency-task') -Force | Out-Null
foreach ($name in @('Start-AgentDashboard.ps1','Get-AgentActivity.ps1')) {
    Copy-Item -LiteralPath (Join-Path $root "scripts/$name") -Destination (Join-Path $scripts $name)
}
# Exercise stale-while-refresh without a 30-second test delay.
$serverPath = Join-Path $scripts 'Start-AgentDashboard.ps1'
$serverSource = [IO.File]::ReadAllText($serverPath).Replace('TotalSeconds -lt 30', 'TotalSeconds -lt 0.1')
[IO.File]::WriteAllText($serverPath, $serverSource, [Text.UTF8Encoding]::new($false))
# Keep real configuration validation and activity reading, substituting only a
# deterministic slow analytics worker in an isolated copy of the HTTP host.
$module = Get-Content -LiteralPath (Join-Path $root 'scripts/AgentEcosystem.psm1') -Raw
$module = [regex]::Replace($module, '(?s)function Get-EcosystemRoot \{.*?\r?\n\}', ('function Get-EcosystemRoot { return ''' + $root.Replace("'", "''") + "' }"), 1)
Write-Utf8NoBom -Path (Join-Path $scripts 'AgentEcosystem.psm1') -Content $module
Write-Utf8NoBom -Path (Join-Path $scripts 'Get-DashboardInsights.ps1') -Content @'
param([string]$ProjectId, [string]$Section, [string]$ConfigPath, [string]$CodexHome)
$settings = Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json
# Only the initial legacy request uses this rendezvous marker. Section workers
# are independent and must not race to overwrite the same project's file.
if (-not $Section) { [IO.File]::WriteAllText((Join-Path $settings.runtime.stateRoot ('started-' + $ProjectId)), 'started') }
if($Section-ne'overview'){Start-Sleep -Seconds 4}
if ($ProjectId -eq 'lss' -or $Section -eq 'mcp') { throw 'Synthetic analytics failure' }
# An expected optional read is handled by the worker; it is not an API failure.
Get-Item -LiteralPath (Join-Path $settings.runtime.stateRoot 'missing-optional-file') -ErrorAction SilentlyContinue | Out-Null
[pscustomobject]@{ section=$Section; projectId=$ProjectId; generatedAtUtc=[DateTime]::UtcNow.ToString('o'); workerId=[guid]::NewGuid().ToString('N'); analytics=@{summary=@{taskCount=1;totalTokens=123}} }
'@
$portProbe = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
try { $portProbe.Start(); $port = ([Net.IPEndPoint]$portProbe.LocalEndpoint).Port } finally { $portProbe.Stop() }
$settings = Get-Content -LiteralPath (Join-Path $root 'config/agents.json') -Raw | ConvertFrom-Json
$settings.runtime.stateRoot = $state
$settings.ui.port = $port
$configPath = Join-Path $fixture 'agents.json'
Write-Utf8NoBom -Path $configPath -Content ($settings | ConvertTo-Json -Depth 100)
Write-Utf8NoBom -Path (Join-Path $state 'tasks/concurrency-task/task.json') -Content (@{taskId='concurrency-task';currentStage='developer';agentStatuses=@{developer=@{status='running';message='Synthetic live entry';updatedAtUtc=[DateTime]::UtcNow.ToString('o')}}} | ConvertTo-Json -Depth 6)
$stdout = Join-Path $fixture 'server.out.log'
$stderr = Join-Path $fixture 'server.err.log'
$pwsh = (Get-Command pwsh.exe -ErrorAction Stop).Source
$process = Start-Process -FilePath $pwsh -ArgumentList @('-NoProfile','-File',(Join-Path $scripts 'Start-AgentDashboard.ps1'),'-NoOpen','-ConfigPath',$configPath) -WindowStyle Hidden -RedirectStandardOutput $stdout -RedirectStandardError $stderr -PassThru
$client = [Net.Http.HttpClient]::new()
$client.Timeout = [TimeSpan]::FromSeconds(30)
$baseUrl = "http://127.0.0.1:$port"
try {
    $deadline = [DateTime]::UtcNow.AddSeconds(20)
    $sessionToken = $null
    do {
        if (Test-Path -LiteralPath $stdout) {
            $line = Get-Content -LiteralPath $stdout -First 1
            if ($line -match '\?token=(\S+)$') { $sessionToken = $Matches[1] }
        }
        if (-not $sessionToken) { Start-Sleep -Milliseconds 100 }
    } while (-not $sessionToken -and -not $process.HasExited -and [DateTime]::UtcNow -lt $deadline)
    if (-not $sessionToken) { throw ('Fixture server did not start: ' + (Get-Content $stderr -Raw)) }
    $client.DefaultRequestHeaders.Add('X-Ecosystem-Token',$sessionToken)
    $uiConfig=$client.GetStringAsync("$baseUrl/api/config").GetAwaiter().GetResult()|ConvertFrom-Json
    if(@($uiConfig.agents).Count-ne8-or@($uiConfig.agents|Where-Object id -eq 'wiki_curator').Count){throw 'Background Wiki was exposed as a task workflow agent in dashboard configuration.'}
    $first = $client.GetAsync("$baseUrl/api/insights?projectId=planning-space")
    $deadline = [DateTime]::UtcNow.AddSeconds(10)
    while (-not (Test-Path (Join-Path $state 'started-planning-space'))) {
        if ([DateTime]::UtcNow -gt $deadline) { throw 'Analytics worker did not start.' }
        Start-Sleep -Milliseconds 50
    }
    $second = $client.GetAsync("$baseUrl/api/insights?projectId=planning-space")
    $cancelSource = [Threading.CancellationTokenSource]::new()
    $cancelled = $client.GetAsync("$baseUrl/api/insights?projectId=planning-space", $cancelSource.Token)
    Start-Sleep -Milliseconds 100
    $cancelSource.Cancel()
    try { $null = $cancelled.GetAwaiter().GetResult(); throw 'Cancelled caller unexpectedly completed.' }
    catch [OperationCanceledException] { }
    finally { $cancelSource.Dispose() }
    $failed = $client.GetAsync("$baseUrl/api/insights?projectId=lss")
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $live = $client.GetAsync("$baseUrl/api/tasks/concurrency-task/agents/developer/log").GetAwaiter().GetResult()
    $liveBody = $live.Content.ReadAsStringAsync().GetAwaiter().GetResult() | ConvertFrom-Json
    $health = $client.GetAsync("$baseUrl/health").GetAwaiter().GetResult()
    $elapsed = $timer.Elapsed.TotalSeconds
    if ([int]$live.StatusCode -ne 200 -or @($liveBody.entries).Count -eq 0 -or [int]$health.StatusCode -ne 200) { throw 'Live activity or health failed while analytics was running.' }
    if ($first.IsCompleted -or $elapsed -gt 3) { throw "Analytics blocked live activity: $elapsed seconds." }
    $bodies = @()
    foreach ($pending in @($first,$second)) {
        $response = $pending.GetAwaiter().GetResult()
        if ([int]$response.StatusCode -ne 200) { throw 'Concurrent analytics request failed.' }
        $bodies += ($response.Content.ReadAsStringAsync().GetAwaiter().GetResult() | ConvertFrom-Json)
        $response.Dispose()
    }
    if ($bodies[0].workerId -ne $bodies[1].workerId -or $bodies[0].projectId -ne 'planning-space') { throw 'Same-project requests were not coalesced or lost their project binding.' }
    Start-Sleep -Milliseconds 200
    $cacheTimer = [Diagnostics.Stopwatch]::StartNew()
    $cachedResponse = $client.GetAsync("$baseUrl/api/insights?projectId=planning-space").GetAwaiter().GetResult()
    $cachedBody = $cachedResponse.Content.ReadAsStringAsync().GetAwaiter().GetResult() | ConvertFrom-Json
    if ([int]$cachedResponse.StatusCode -ne 200 -or $cachedBody.workerId -ne $bodies[0].workerId -or $cacheTimer.Elapsed.TotalSeconds -gt 3) { throw 'Completed analytics projection was not immediately reusable.' }
    $cachedResponse.Dispose()
    $failedResponse = $failed.GetAwaiter().GetResult()
    if ([int]$failedResponse.StatusCode -ne 500) { throw 'Analytics worker failure was not returned as an API error.' }
    $failedResponse.Dispose()
    $afterFailure = $client.GetAsync("$baseUrl/api/tasks/concurrency-task/agents/developer/log").GetAwaiter().GetResult()
    if ([int]$afterFailure.StatusCode -ne 200) { throw 'Analytics failure broke live activity.' }
    $afterFailure.Dispose()
    Start-Sleep -Seconds 5
    $refreshed = $client.GetAsync("$baseUrl/api/insights?projectId=planning-space").GetAwaiter().GetResult()
    $refreshedBody = $refreshed.Content.ReadAsStringAsync().GetAwaiter().GetResult() | ConvertFrom-Json
    if ([int]$refreshed.StatusCode -ne 200 -or $refreshedBody.workerId -eq $cachedBody.workerId) { throw 'Background analytics refresh did not replace the previously visible projection.' }
    $refreshed.Dispose()

    $slowSection=$client.GetAsync("$baseUrl/api/insights?projectId=planning-space&section=knowledge")
    $sameSection=$client.GetAsync("$baseUrl/api/insights?projectId=planning-space&section=knowledge")
    $badSection=$client.GetAsync("$baseUrl/api/insights?projectId=planning-space&section=mcp")
    $sectionTimer=[Diagnostics.Stopwatch]::StartNew()
    $fastSection=$client.GetAsync("$baseUrl/api/insights?projectId=PLANNING-SPACE&section=OVERVIEW").GetAwaiter().GetResult()
    $fastBody=$fastSection.Content.ReadAsStringAsync().GetAwaiter().GetResult()|ConvertFrom-Json
    if([int]$fastSection.StatusCode-ne200-or$fastBody.section-cne'overview'-or$fastBody.projectId-cne'planning-space'-or$sectionTimer.Elapsed.TotalSeconds-gt3-or$slowSection.IsCompleted){throw 'Slow section blocked a different section, lost canonical scope, or reused the full-project cache.'}
    $caseCache=$client.GetAsync("$baseUrl/api/insights?projectId=planning-space&section=overview").GetAwaiter().GetResult()
    $caseBody=$caseCache.Content.ReadAsStringAsync().GetAwaiter().GetResult()|ConvertFrom-Json
    if($caseBody.section-cne'overview'-or$caseBody.projectId-cne'planning-space'){throw 'Section cache did not preserve canonical scope across case variants.'};$caseCache.Dispose()
    $sectionBodies=@()
    foreach($pending in @($slowSection,$sameSection)){$response=$pending.GetAwaiter().GetResult();if([int]$response.StatusCode-ne200){throw ('Section request failed: '+[int]$response.StatusCode+' '+$response.Content.ReadAsStringAsync().GetAwaiter().GetResult())};$sectionBodies+=($response.Content.ReadAsStringAsync().GetAwaiter().GetResult()|ConvertFrom-Json);$response.Dispose()}
    if($sectionBodies[0].workerId-ne$sectionBodies[1].workerId-or$sectionBodies[0].workerId-eq$fastBody.workerId-or$sectionBodies[0].section-ne'knowledge'){throw 'Sections were not independently cached and coalesced.'}
    $badResponse=$badSection.GetAwaiter().GetResult();if([int]$badResponse.StatusCode-ne500){throw 'Section failure was not isolated.'};$badResponse.Dispose();$fastSection.Dispose()
    $live.Dispose(); $health.Dispose()
    [pscustomobject]@{Passed=$true;LiveAndHealthSeconds=[Math]::Round($elapsed,3);SlowAnalyticsSeconds=4;Coalesced=$true;CancellationIsolation=$true;FailureIsolation=$true;ProjectionCache=$true;IndependentSections=$true;OutputRoot=$fixture}
}
finally {
    $client.Dispose()
    if (-not $process.HasExited) { Stop-Process -Id $process.Id -Force }
}
