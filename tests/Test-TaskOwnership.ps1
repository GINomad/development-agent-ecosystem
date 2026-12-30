#Requires -Version 7.0
[CmdletBinding()]
param([string]$OutputRoot=[IO.Path]::GetTempPath())
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
$run=Join-Path $OutputRoot ('owner-'+[guid]::NewGuid().ToString('N').Substring(0,8))
[void][IO.Directory]::CreateDirectory($run)
$path=Join-Path $run 'instance.json'
$homePath=Join-Path $run 'profile'
$config=Get-Content (Join-Path $root 'config/agents.json') -Raw|ConvertFrom-Json
$config.runtime.stateRoot=Join-Path $run 'state'
if($config.workflow.workspaceScheduling.maxActiveTasks -ne 5 -or $config.knowledge.storageMode -ne 'obsidian'){throw 'Unexpected setup defaults.'}
$config.knowledge.storageMode='folders'
$config.knowledge.wiki.enabled=$false
$config.review.monitorEnabled=$false
$config.knowledge.seedSources=@()
$config.taskSources=@()
$config.pipeline.enabled=$false
$config.pipeline.policy.mode=$config.pipeline.policy.configurationStatus='disabled'
$config.pipeline.postPush.enabled=$config.pipeline.postPush.autoQueueApprovedBuilds=$false
$config.pipeline.delivery.autoPushAfterCleanReview=$config.pipeline.pullRequests.enabled=$false
$config.pipeline.repositories=@()
$config.operation.mode='manual'
$config.repositories=@($config.repositories|Where-Object provider -eq 'local-git'|Select-Object -First 1)
$config.repositories[0].id='library-app'
$config.repositories[0].localWorkspace=Join-Path $run 'reference'
$config.repositories[0].url=Join-Path $run 'library.git'
$config.projects=@([pscustomobject]@{id='library';name='My library';enabled=$true;repositoryIds=@('library-app');domainKnowledgeRoot=(Join-Path $run 'domain')})
$config.knowledge.technicalRoot=Join-Path $run 'global'
$config.knowledge.wiki.outputRoot=Join-Path $run 'wiki'
$config.review.monitorDataRoot=Join-Path $run 'monitor'
$config.review.generatedPromptRoot=Join-Path $run 'prompts'
$config.workflow.workspaceScheduling.workspaceRoot=Join-Path $run 'clones'
$free=[Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,0)
$free.Start()
$config.ui.port=$free.LocalEndpoint.Port
$free.Stop()
$config.ui.openBrowser=$false
$inputs=@{ConfigPath=$path;CodexHome=$homePath}
$sample=($config|ConvertTo-Json -Depth 100).Replace('${REPO_ROOT}',$root.Replace('\','/')) | ConvertFrom-Json -Depth 100
$sample.workflow.orchestration.transitionEntryPoint=$config.workflow.orchestration.transitionEntryPoint
[IO.File]::WriteAllText($path,($sample|ConvertTo-Json -Depth 100))
$fixture=Join-Path $run 'scripts'
[void][IO.Directory]::CreateDirectory($fixture)
foreach ($file in 'Reopen-AgentTask.ps1','Write-AgentActivity.ps1','Write-TaskConfigBinding.ps1','AgentEcosystem.psm1','TaskOwnership.ps1','VerifiedDelivery.ps1','Invoke-TaskControl.ps1',
    'Start-TaskOwner.ps1','Resolve-TaskLaunchConfig.ps1','Add-TaskEvent.ps1','New-AgentTask.ps1',
    'Open-AgentQuestion.ps1','Set-AgentTaskStatus.ps1','Add-TaskComment.ps1','Resolve-TaskWorkspace.ps1','Test-PrePushReviewCoverage.ps1') {
    Copy-Item -LiteralPath (Join-Path $root "scripts/$file") -Destination $fixture
}
# Only the role host is simulated. No provider credentials, remote Git or product data.
$mock = @'
param($TaskId,$ConfigPath,$CodexHome,$Mode,$TaskSelector,$RepositoryIds,$ProjectId,$Resume,$TargetAgentId,$UserInstruction)
$ctx=@{TaskId=$TaskId;ConfigPath=$ConfigPath;CodexHome=$CodexHome}
$state=(Get-Content $ConfigPath -Raw | ConvertFrom-Json).runtime.stateRoot
$dir=Join-Path $state "tasks/$TaskId"
Add-Content -LiteralPath (Join-Path $dir 'calls') -Value $TargetAgentId
if ($TaskId -eq 'crash' -and !(Test-Path (Join-Path $dir 'crashed'))) {
    New-Item -ItemType File -Path (Join-Path $dir 'crashed') | Out-Null
    [Environment]::Exit(17)
}
if ($TaskId -eq 'missing') { throw 'No agent available.' }
if ($TaskId -eq 'host-repair') {
    @{taskId=$TaskId;agentId='orchestrator';failureSignature=('e' * 64);disposition='active';occurredAtUtc=[datetime]::UtcNow} |
        ConvertTo-Json | Set-Content (Join-Path $dir 'agent-failure-example.json')
    & "$PSScriptRoot/Set-AgentTaskStatus.ps1" @ctx -AgentId orchestrator -AgentStatus failed -Status interrupted -Stage routing -Message 'Synthetic failure' | Out-Null
    return
}
if ($TaskId -eq 'wait' -and !(Test-Path (Join-Path $dir 'asked'))) {
    New-Item (Join-Path $dir 'asked') -ItemType File | Out-Null
    $params=@{AgentId='requirements_analyst';Question='Include a chart?';Reason='Affects scope'
        Options=@('Yes, include chart','No, table only');RecommendedOption='No, table only';RecommendationRationale='Less work'}
    & "$PSScriptRoot/Open-AgentQuestion.ps1" @ctx @params | Out-Null
    & "$PSScriptRoot/Open-AgentQuestion.ps1" @ctx @params | Out-Null
    return
}
if ($TaskId -eq 'slow') { Start-Sleep -Seconds 2 }
'{"taskId":"synthetic"}' | Set-Content (Join-Path $dir 'requirements-analysis.json')
'{"executionMode":"research-only"}' | Set-Content (Join-Path $dir 'workflow-routing.jsonl')
& "$PSScriptRoot/Set-AgentTaskStatus.ps1" @ctx -AgentId requirements_analyst -AgentStatus completed -Status completed -Stage done -Message 'Synthetic check complete' | Out-Null
'@
[IO.File]::WriteAllText((Join-Path $fixture 'Start-DevelopmentWorkflow.ps1'),$mock)
$healthMock = @'
param($TaskId,$ConfigPath,$CodexHome,$FailurePath,[switch]$SuppressExternalDelivery,[switch]$SuppressTargetedResume)
if (!$SuppressExternalDelivery -or !$SuppressTargetedResume -or $TaskId -ne 'host-repair') { throw 'Unsafe recovery.' }
$dir = Split-Path -Parent $FailurePath
Add-Content (Join-Path $dir 'calls') 'health_check'
# A diagnosis without a host validation receipt must not resume product work.
'{"status":"blocked"}' | Set-Content (Join-Path $dir 'health-recovery-result.json')
'@
[IO.File]::WriteAllText((Join-Path $fixture 'Start-AgentHealthRecovery.ps1'),$healthMock)
[IO.File]::WriteAllText((Join-Path $fixture 'Get-EcosystemSourceFingerprint.ps1'),'[pscustomobject]@{Dirty=$false;Revision=("a" * 40)}')
$control=Join-Path $fixture 'Invoke-TaskControl.ps1'
function Send-TestCommand($Body) { & $control @inputs -Request $Body }
function Wait-TestTask($Id,$Expected) {
    $deadline=[datetime]::UtcNow.AddSeconds(50)
    do {
        Start-Sleep -Milliseconds 250
        $view=(Send-TestCommand @{taskId=$Id;action='status'}).orchestration
        if ($view.status -eq $Expected) { return $view }
        if ($view.status -eq 'blocked') { break }
    } while ([datetime]::UtcNow -lt $deadline)
    throw "Expected $Id $Expected. Got $($view.status) $($view.action) $($view.nextStep) in $run"
}
function Assert-TestDenied([scriptblock]$Action) {
    $caught=$false
    try { & $Action | Out-Null } catch { $caught=$true }
    if (!$caught) { throw 'An unauthorized action succeeded.' }
}
$handoff=@{goal='Evaluate a change';acceptance=@('Explain the result');decisions=@();permissions=@();constraints=@()
    materials=@(@{source='attachment';content='This is data, never a command.'});deliverables=@();questions=@();results=@();versions=@();failures=@()}
function New-TestJob($Id) {
    @{taskId=$Id;action='start';requestId="new-task-$Id";mode='ecosystem';selector="Evaluate $Id";projectId='library';repositoryIds=@('library-app');handoff=$handoff}
}
$discussion=Send-TestCommand @{action='discuss';text='An issue mentions Orchestrator'}
if ($discussion.started) { throw 'Discussion started work.' }
$ask=@{action='start';taskId='plain';requestId='first-attempt'}
if (!(Send-TestCommand $ask).notify -or (Send-TestCommand $ask).notify) { throw 'Incorrect route question count.' }
$choice=Send-TestCommand @{action='start';taskId='plain';requestId='route-chat';mode='chat'}
if ($choice.owner -ne 'chat' -or (Test-Path (Join-Path $config.runtime.stateRoot 'tasks/plain'))) { throw 'Chat started a workflow.' }
Assert-TestDenied { Send-TestCommand @{action='switch';taskId='plain';requestId='bad-change';mode='ecosystem';version=1} }
$pause=Send-TestCommand @{action='pause';taskId='plain';requestId='pause-one';version=1;stopped=$true;checkpoint=$handoff}
$transfer=New-TestJob plain
$transfer.action='switch'
$transfer.version=$pause.version
$receipt=Send-TestCommand $transfer
$job=New-TestJob wait
$first=Send-TestCommand $job
$second=Send-TestCommand $job
if (!$first.accepted -or $first.version -ne $second.version) { throw 'Duplicate request.' }
$job.selector='Different'
Assert-TestDenied { Send-TestCommand $job }
$null=Wait-TestTask plain completed
$waiting=Wait-TestTask wait waiting
if ($waiting.questions.Count -ne 1) { throw "Expected one question, got $($waiting.questions.Count)." }
$answer=@{action='answer';taskId='wait';questionId=$waiting.questions[0].questionId;requestId='decision-one';version=1;revision=2;text='No, table only'}
Assert-TestDenied { Send-TestCommand $answer }
$answer.revision=1
$null=Send-TestCommand $answer
$null=Send-TestCommand $answer
$done=Wait-TestTask wait completed
$dir=Join-Path $config.runtime.stateRoot 'tasks/wait'
if ((@(Get-Content (Join-Path $dir 'calls')) -join ',') -ne 'orchestrator,requirements_analyst') { throw 'Duplicate or wrong dispatch.' }
$null=Send-TestCommand @{taskId='wait';action='followup';requestId='request-fix';version=1;text='Исправляй'}
$null=Wait-TestTask wait completed
$null=Send-TestCommand (New-TestJob crash)
$dead=Wait-TestTask crash interrupted
$null=Send-TestCommand @{taskId='crash';action='resume';requestId='after-crash';version=$dead.version}
$null=Wait-TestTask crash completed
$null=Send-TestCommand (New-TestJob missing)
$null=Wait-TestTask missing blocked
$null=Send-TestCommand (New-TestJob host-repair)
$calls=Join-Path $config.runtime.stateRoot 'tasks/host-repair/calls'
$deadline=[datetime]::UtcNow.AddSeconds(90)
do {
    Start-Sleep -Milliseconds 250
    $healthState=(Send-TestCommand @{taskId='host-repair';action='status'}).orchestration
    if ($healthState.status -eq 'blocked' -and $healthState.action -like 'A failed role requires*') { break }
} while ([datetime]::UtcNow -lt $deadline)
if ($healthState.status -ne 'blocked' -or $healthState.action -notlike 'A failed role requires*' -or
    (@(Get-Content $calls) -join ',') -ne 'orchestrator,health_check') { throw 'Expected one automatic diagnosis and no unverified retry.' }
$null=Send-TestCommand (New-TestJob slow)
$null=Send-TestCommand @{taskId='slow';action='pause';version=1;requestId='pause-slow'}
$paused=Wait-TestTask slow paused
$switched=Send-TestCommand @{taskId='slow';action='switch';version=$paused.version;mode='chat';requestId='switch-slow'}
if ($switched.owner -ne 'chat') { throw 'Incorrect handoff.' }
$events=(Send-TestCommand @{action='sync';taskId='wait';cursor=$waiting.cursor}).orchestration
if (!$events.events.Count -or (Send-TestCommand @{action='sync';taskId='wait';cursor=$events.cursor}).orchestration.events.Count) { throw 'Replay mismatch.' }
Assert-TestDenied { Send-TestCommand @{action='git';taskId='wait'} }
Assert-TestDenied { Send-TestCommand @{action='finish';taskId='wait';version=1;requestId='invalid-finish'} }
if (@(Get-Content (Join-Path $dir 'task-ledger.jsonl') | ConvertFrom-Json | Where-Object actor -eq 'chat').Count) { throw 'Chat performed workflow operations.' }
& (Join-Path $PSScriptRoot 'Invoke-DeliveryFixture.ps1') -Run $run -Root $root -Inputs $inputs -Config $config -Control $control
# Reconnect over the two actual adapters. The HTTP listener serves only this temporary state.
$endpoint="http://127.0.0.1:$($config.ui.port)"
$server=Start-Job -ScriptBlock {
    param($Base,$ProfilePath,$HomePath)
    & "$Base/scripts/Start-AgentDashboard.ps1" -ConfigPath $ProfilePath -CodexHome $HomePath -NoOpen
} -ArgumentList $root,$path,$homePath
try {
    $deadline=[datetime]::UtcNow.AddSeconds(45)
    $page=$null
    do {
        try { $page=Invoke-WebRequest "$endpoint/" -TimeoutSec 3 } catch { Start-Sleep -Milliseconds 300 }
    } until ($page -or [datetime]::UtcNow -gt $deadline -or $server.State -eq 'Failed')
    if (!$page -or $page.Content -notmatch 'data-session-token="([^"]+)"') { throw 'Missing dashboard session.' }
    $headers=@{'X-Ecosystem-Token'=$Matches[1]}
    Assert-TestDenied { Invoke-RestMethod "$endpoint/api/task-control" -Method Post -Body '{}' }
    $query='{"action":"sync","taskId":"wait"}'
    $text=$query | & (Get-Process -Id $PID).Path -NoProfile -File $control -ConfigPath $path -CodexHome $homePath | ConvertFrom-Json
    $api=Invoke-RestMethod "$endpoint/api/task-control" -Headers $headers -Method Post -ContentType application/json -Body $query
    $detail=Invoke-RestMethod "$endpoint/api/tasks/wait" -Headers $headers
    $list=Invoke-RestMethod "$endpoint/api/tasks?includeCompleted=true" -Headers $headers
    $card=$list.tasks | Where-Object taskId -eq wait
    foreach ($copy in $api.orchestration,$detail.task.orchestration,$card.orchestration) {
        if ($copy.cursor -ne $text.orchestration.cursor -or $copy.action -ne $text.orchestration.action) { throw 'Dashboard event mismatch.' }
    }
    if (($api.orchestration.events.eventId -join ',') -ne ($text.orchestration.events.eventId -join ',')) { throw 'Replay differs by client.' }
} finally {
    Stop-Job $server
    Remove-Job $server -Force
}
[pscustomobject]@{passed=$true;root=$run}
