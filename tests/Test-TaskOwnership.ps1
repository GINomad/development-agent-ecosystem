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
if ($config.health.automaticRecovery.revalidateInstalledRepair -ne $true) { throw 'New profiles must revalidate by default.' }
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
$sample.health.automaticRecovery.workspace=$run
$sample.workflow.workspaceScheduling.coordinatorStatePath=Join-Path $run 'isolated-coordinator.json'
[IO.File]::WriteAllText($path,($sample|ConvertTo-Json -Depth 100))
$fixture=Join-Path $run 'scripts'
[void][IO.Directory]::CreateDirectory($fixture)
foreach ($file in 'Reopen-AgentTask.ps1','Write-AgentActivity.ps1','Write-TaskConfigBinding.ps1','AgentEcosystem.psm1','TaskOwnership.ps1','OwnerHealthValidation.ps1','VerifiedDelivery.ps1','Invoke-TaskControl.ps1',
    'Start-TaskOwner.ps1','Resolve-TaskLaunchConfig.ps1','Add-TaskEvent.ps1','New-AgentTask.ps1',
    'Get-AgentCommentBatch.ps1','Acknowledge-AgentCommentBatch.ps1','Set-WorkflowInputRoute.ps1','Get-AgentResumePlan.ps1',
    'Publish-AgentOutcome.ps1','Open-AgentQuestion.ps1','Set-AgentTaskStatus.ps1','Add-TaskComment.ps1','Resolve-TaskWorkspace.ps1','Test-PrePushReviewCoverage.ps1') {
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
if ($TaskId -eq 'host-publication' -and !(Test-Path (Join-Path $dir 'health-validation-pending.json'))) {
    '{"executionMode":"research-only","sourceEventId":"initial"}' | Set-Content (Join-Path $dir 'workflow-routing.jsonl')
    & "$PSScriptRoot/Set-AgentTaskStatus.ps1" @ctx -AgentId orchestrator -AgentStatus completed -Status interrupted -Stage health_recovery -Message 'Awaiting validation' | Out-Null
    return
}
if ($TaskId -in 'host-repair','host-upgrade') {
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
if ($TaskId -in 'hold-work','hold-input' -and !(Test-Path (Join-Path $dir 'release'))) {
    $deadline=[datetime]::UtcNow.AddSeconds(90)
    while (!(Test-Path (Join-Path $dir 'release'))) {
        if ([datetime]::UtcNow -gt $deadline) { throw 'Checkpoint was not released.' }
        Start-Sleep -Milliseconds 100
    }
    return
}
if ($TaskId -eq 'hold-input') {
    $incoming=& "$PSScriptRoot/Get-AgentCommentBatch.ps1" @ctx -AgentId orchestrator
    if ($incoming.count -ne 1 -or $incoming.comments[0].text -ne 'Include a summary') { throw 'Saved input was lost.' }
    & "$PSScriptRoot/Set-WorkflowInputRoute.ps1" @ctx -SourceEventId $incoming.comments[0].eventId -ExecutionMode research-only -TargetAgentIds requirements_analyst -Rationale 'Text only' | Out-Null
    & "$PSScriptRoot/Publish-AgentOutcome.ps1" @ctx -AgentId orchestrator -Summary 'Summary requested' | Out-Null
    $batch=& "$PSScriptRoot/Get-AgentCommentBatch.ps1" @ctx -AgentId requirements_analyst
    & "$PSScriptRoot/Acknowledge-AgentCommentBatch.ps1" @ctx -AgentId requirements_analyst -EventIds $batch.eventIds | Out-Null
}
if ($TaskId -eq 'slow') { Start-Sleep -Seconds 2 }
if ($TaskId -eq 'wait' -and $TargetAgentId -eq 'requirements_analyst') {
    $answers=& "$PSScriptRoot/Get-AgentCommentBatch.ps1" @ctx -AgentId requirements_analyst
    & "$PSScriptRoot/Acknowledge-AgentCommentBatch.ps1" @ctx -AgentId requirements_analyst -EventIds $answers.eventIds | Out-Null
}
if ($TaskId -eq 'wait' -and $TargetAgentId -eq 'orchestrator') {
    . "$PSScriptRoot/TaskOwnership.ps1"
    # Hold the first role until the second operator request has arrived.
    $deadline=[datetime]::UtcNow.AddSeconds(60)
    while (!(Test-Path (Join-Path $dir 'release'))) {
        if ([datetime]::UtcNow -gt $deadline) { throw 'Second input did not arrive.' }
        Start-Sleep -Milliseconds 100
    }
    $owner=Read-Ownership (Get-OwnershipPath $state $TaskId)
    $incoming=& "$PSScriptRoot/Get-AgentCommentBatch.ps1" @ctx -AgentId orchestrator
    $direct=& "$PSScriptRoot/Get-AgentCommentBatch.ps1" @ctx -AgentId requirements_analyst
    if ($direct.count) { throw 'Unexpected direct analyst work before classification.' }
    if (!$incoming.count) { throw 'The worker replayed an already handled request.' }
    $note=Get-ManagedRoleInput $owner orchestrator $incoming
    if (!$note.Contains($owner.active.inputEventId) -or !$note.Contains('Draft a reading list') -or !$note.Contains('Include authors')) { throw 'The active prompt lost a current request.' }
    try {
        & "$PSScriptRoot/Acknowledge-AgentCommentBatch.ps1" @ctx -AgentId orchestrator -EventIds $incoming.eventIds | Out-Null
        throw 'A bare acknowledgement discarded unclassified requests.'
    } catch { if ($_.Exception.Message -notlike 'Route operator input*') { throw } }
    try {
        & "$PSScriptRoot/Publish-AgentOutcome.ps1" @ctx -AgentId orchestrator -Summary 'Old handoff' | Out-Null
        throw 'Published an old handoff while the followup was unread.'
    } catch { if ($_.Exception.Message -notlike 'Pending orchestrator input*') { throw } }
    foreach ($entry in $incoming.comments) {
        & "$PSScriptRoot/Set-WorkflowInputRoute.ps1" @ctx -SourceEventId $entry.eventId -ExecutionMode research-only -TargetAgentIds requirements_analyst -Rationale 'Text only' | Out-Null
    }
    & "$PSScriptRoot/Publish-AgentOutcome.ps1" @ctx -AgentId orchestrator -Summary 'Text requested' | Out-Null
    $routed=& "$PSScriptRoot/Get-AgentCommentBatch.ps1" @ctx -AgentId requirements_analyst
    $recipient=Get-ManagedRoleInput $owner requirements_analyst $routed
    if (!$recipient.Contains('Include authors') -or $recipient.Contains($owner.handoff.goal)) { throw 'Wrong recipient input.' }
    $routed.comments.text | Set-Content (Join-Path $dir 'received')
    & "$PSScriptRoot/Acknowledge-AgentCommentBatch.ps1" @ctx -AgentId requirements_analyst -EventIds $routed.eventIds | Out-Null
    & "$PSScriptRoot/Set-AgentTaskStatus.ps1" @ctx -AgentId requirements_analyst -AgentStatus completed -Message 'Applied revision' | Out-Null
    $plan=& "$PSScriptRoot/Get-AgentResumePlan.ps1" @ctx -PreserveArtifactIndex
    if ($plan.HasWork) { throw "Unexpected work after text-only followup: $($plan.UnfinishedAgentIds)" }
}
'{"taskId":"synthetic"}' | Set-Content (Join-Path $dir 'requirements-analysis.json')
if (!(Test-Path (Join-Path $dir 'workflow-routing.jsonl'))) {
    '{"executionMode":"research-only","sourceEventId":"initial"}' | Set-Content (Join-Path $dir 'workflow-routing.jsonl')
}
& "$PSScriptRoot/Set-AgentTaskStatus.ps1" @ctx -AgentId requirements_analyst -AgentStatus completed -Status completed -Stage done -Message 'Synthetic check complete' | Out-Null
'@
[IO.File]::WriteAllText((Join-Path $fixture 'Start-DevelopmentWorkflow.ps1'),$mock)
$healthMock = @'
param($TaskId,$ConfigPath,$CodexHome,$FailurePath,[switch]$SuppressExternalDelivery,[switch]$SuppressTargetedResume)
if (!$SuppressExternalDelivery -or !$SuppressTargetedResume -or $TaskId -notin 'host-repair','host-upgrade') { throw 'Unsafe recovery.' }
$dir = Split-Path -Parent $FailurePath
Add-Content (Join-Path $dir 'calls') 'health_check'
# A diagnosis without a host validation receipt must not resume product work.
'{"status":"blocked"}' | Set-Content (Join-Path $dir 'health-recovery-result.json')
'@
[IO.File]::WriteAllText((Join-Path $fixture 'Start-AgentHealthRecovery.ps1'),$healthMock)
[IO.File]::WriteAllText((Join-Path $fixture 'Get-EcosystemSourceFingerprint.ps1'),'[pscustomobject]@{Dirty=$false;Revision=("a" * 40);Fingerprint=("c"*64)}')
$validationMock=@'
param($ConfigPath,$CodexHome)
$state=(Get-Content $ConfigPath -Raw|ConvertFrom-Json).runtime.stateRoot
$logs=Join-Path $state 'tasks/host-repair/calls'
if (Test-Path (Join-Path $state 'tasks/host-upgrade/health-validation-pending.json')) {
    $logs=Join-Path $state 'tasks/host-upgrade/calls'
    if (!(Test-Path (Join-Path $PSScriptRoot 'upgrade'))) {
        Set-Content (Join-Path $PSScriptRoot 'upgrade') 'new host'
        [IO.File]::WriteAllText((Join-Path $PSScriptRoot 'Get-EcosystemSourceFingerprint.ps1'),'[pscustomobject]@{Dirty=$false;Revision=("f" * 40);Fingerprint=("b"*64)}')
    }
}
if (Test-Path (Join-Path $state 'tasks/host-publication/health-validation-pending.json')) { $logs=Join-Path $state 'tasks/host-publication/calls' }
Add-Content $logs 'validation'
[pscustomobject]@{Passed=$true;Checks=@([pscustomobject]@{Status='passed'})}
'@
[IO.File]::WriteAllText((Join-Path $fixture 'Test-AgentEcosystem.ps1'),$validationMock)
$targetMock=@'
param($TaskId,$ConfigPath,$CodexHome,$FailurePath,$RecoveryEvidencePath)
$receipt=Get-Content -LiteralPath $RecoveryEvidencePath -Raw|ConvertFrom-Json
if ($receipt.status -ne 'repaired' -or $receipt.checksPassed -ne 1 -or $receipt.taskId -ne $TaskId) { throw 'Missing validation receipt.' }
Add-Content (Join-Path (Split-Path -Parent $FailurePath) 'calls') 'targeted'
'@
[IO.File]::WriteAllText((Join-Path $fixture 'Start-HealthTargetedResume.ps1'),$targetMock)
$control=Join-Path $fixture 'Invoke-TaskControl.ps1'
function Send-TestCommand($Body) { & $control @inputs -Request $Body }
function Wait-TestTask($Id,$Expected,$TimeoutSeconds=50) {
    $deadline=[datetime]::UtcNow.AddSeconds($TimeoutSeconds)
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
$job.handoff=$handoff.Clone()
$job.handoff.goal='Receive the archive receipt only. No further work.'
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
$null=Send-TestCommand @{taskId='wait';action='followup';requestId='request-fix';version=1;text='Draft a reading list'}
$secondInput=@{taskId='wait';action='followup';requestId='request-detail';version=1;text='Include authors'}
$null=Send-TestCommand $secondInput
$null=Send-TestCommand $secondInput
New-Item -ItemType File -Path (Join-Path $dir 'release') | Out-Null
$null=Wait-TestTask wait completed 180
if ((@(Get-Content (Join-Path $dir 'received')) -join '|') -cne 'Draft a reading list|Include authors') { throw 'Followups were lost, duplicated or reordered.' }
if ((@(Get-Content (Join-Path $dir 'calls')) -join ',') -ne 'orchestrator,requirements_analyst,orchestrator') { throw 'Batched input started another revision.' }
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
# Recheck only a previously failed host validation. Repair and resume are separate mock processes.
$failedFolder=Split-Path -Parent $calls
$failedState=Get-Content (Join-Path $failedFolder 'task.json') -Raw | ConvertFrom-Json
$check=@{taskId='host-repair';version=$healthState.version;requestId='check-after-fix';action='revalidate'
    decision='validate-installed-repair';attemptId=('b'*32);taskRevision=$failedState.revision
    failureSignature=('e'*64);sourceRevision=('a'*40)}
Assert-TestDenied { Send-TestCommand $check }
& (Join-Path $fixture 'Set-AgentTaskStatus.ps1') @inputs -TaskId 'host-repair' -AgentId health_check -AgentStatus failed -Message 'Synthetic host validation error' | Out-Null
$pending=Join-Path $failedFolder 'health-recovery-result.json'
$attempts=Join-Path $failedFolder 'health-recovery-attempts.jsonl'
$time=[datetime]::UtcNow
$base=@{failureSignature=$check.failureSignature;attemptId=$check.attemptId;taskRevision=$check.taskRevision;timestampUtc=$time}
($base + @{type='recovery-started'}),($base + @{type='recovery-failed'}) |
    ForEach-Object { $_ | ConvertTo-Json -Compress } | Set-Content $attempts
@{failureSignature=$check.failureSignature;status='validation-pending';repairOwner='ecosystem_recovery'
    requiresUserInput=$false;routeAgentId=$null;validation=@('example check')} | ConvertTo-Json | Set-Content $pending
$hash=(Get-FileHash $pending).Hash
($base + @{resultHash=$hash}) | ConvertTo-Json | Set-Content (Join-Path $failedFolder 'health-validation-pending.json')
foreach ($field in 'attemptId','decision','failureSignature','taskRevision','sourceRevision') {
    $wrong=$check.Clone()
    $wrong[$field]=if ($field -eq 'taskRevision') { 999 } else { 'different' }
    Assert-TestDenied { Send-TestCommand $wrong }
}
$nativePath=Join-Path $failedFolder 'task.json'
$stopped=Get-Content $nativePath -Raw | ConvertFrom-Json -AsHashtable
$stopped.status='running'
$stopped.currentStage='health_recovery'
$stopped.workflowProcessId=$PID
$stopped | ConvertTo-Json -Depth 40 | Set-Content $nativePath
'{"leases":[]}' | Set-Content $sample.workflow.workspaceScheduling.coordinatorStatePath
Assert-TestDenied { Send-TestCommand $check }
$stopped.workflowProcessId=[int]::MaxValue
$stopped | ConvertTo-Json -Depth 40 | Set-Content $nativePath
'{"leases":[{"taskId":"host-repair"}]}' | Set-Content $sample.workflow.workspaceScheduling.coordinatorStatePath
Assert-TestDenied { Send-TestCommand $check }
'{"leases":[]}' | Set-Content $sample.workflow.workspaceScheduling.coordinatorStatePath
$null=Send-TestCommand $check
$null=Send-TestCommand $check
$null=Wait-TestTask host-repair blocked 90
if ((@(Get-Content $calls) -join ',') -ne 'orchestrator,health_check,validation,targeted' -or
    (Get-FileHash $pending).Hash -ne $hash -or @(Get-Content $attempts).Count -ne 2) {
    throw 'Host checks failed, repeated an attempt or changed the original evidence.'
}
$check.requestId='duplicate-check'
Assert-TestDenied { Send-TestCommand $check }

# The installation changes during a full check. An explicit check can
# validate the new code once without overwriting the first receipt.
$null=Send-TestCommand (New-TestJob host-upgrade)
$until=[datetime]::UtcNow.AddSeconds(90)
do {
    Start-Sleep -Milliseconds 250
    $upgradeState=(Send-TestCommand @{taskId='host-upgrade';action='status'}).orchestration
    if ($upgradeState.status -eq 'blocked' -and $upgradeState.action -like 'A failed role requires*') { break }
} while ([datetime]::UtcNow -lt $until)
if ($upgradeState.action -notlike 'A failed role requires*') { throw 'Expected a failed diagnosis.' }
$shift=Join-Path $config.runtime.stateRoot 'tasks/host-upgrade'
$null=& (Join-Path $fixture 'Set-AgentTaskStatus.ps1') @inputs -TaskId host-upgrade -AgentId health_check -AgentStatus failed -Message 'Synthetic host validation error'
Copy-Item $pending, (Join-Path $failedFolder 'health-validation-pending.json') -Destination $shift
$pair=$base.Clone()
$pair.timestampUtc=[datetime]::UtcNow
($pair + @{type='recovery-started'}),($pair + @{type='recovery-failed'}) |
    ForEach-Object { $_ | ConvertTo-Json -Compress } | Set-Content (Join-Path $shift 'health-recovery-attempts.jsonl')
$first=$check.Clone()
$first.taskId='host-upgrade'
$first.version=$upgradeState.version
$first.requestId='check-before-upgrade'
$null=Send-TestCommand $first
$null=Wait-TestTask host-upgrade blocked 90
$oldPath=Join-Path $shift ("health-validation-"+$first.attemptId+".json")
$oldHash=(Get-FileHash $oldPath).Hash
if ((Get-Content $oldPath -Raw|ConvertFrom-Json).status -ne 'failed') { throw 'Mixed versions authorized a restart.' }
$updated=$first.Clone()
$updated.requestId='check-new-version'
$updated.sourceRevision='f'*40
Assert-TestDenied { Send-TestCommand $updated }
$updated.decision='validate-updated-repair'
$updated.previousRevision='d'*40
Assert-TestDenied { Send-TestCommand $updated }
$updated.previousRevision=$first.sourceRevision
$null=Send-TestCommand $updated
$null=Send-TestCommand $updated
$null=Wait-TestTask host-upgrade blocked 90
$newProof=Get-Content (Join-Path $shift ("health-validation-"+$first.attemptId+"-updated.json")) -Raw | ConvertFrom-Json
if ($newProof.status -ne 'repaired' -or $newProof.previousRevision -ne $first.sourceRevision -or
    $newProof.commit -ne $updated.sourceRevision -or (Get-FileHash $oldPath).Hash -ne $oldHash -or
    (@(Get-Content (Join-Path $shift 'calls')) -join ',') -ne 'orchestrator,health_check,validation,validation,targeted') {
    throw 'Updated host proof was not independently verified.'
}
$updated.requestId='duplicate-upgrade'
Assert-TestDenied { Send-TestCommand $updated }
[IO.File]::WriteAllText((Join-Path $fixture 'Get-EcosystemSourceFingerprint.ps1'),'[pscustomobject]@{Dirty=$false;Revision=("a" * 40);Fingerprint=("c"*64)}')

# The publishing host has no failed specialist. Only the matching wrapper and
# the immediately preceding, hash-bound diagnosis can authorize validation.
$null=Send-TestCommand (New-TestJob host-publication)
$blocked=Wait-TestTask host-publication blocked
$folder=Join-Path $config.runtime.stateRoot 'tasks/host-publication'
$reason='The validated repair does not fast-forward the current remote base branch.'
$null=& (Join-Path $fixture 'Set-AgentTaskStatus.ps1') @inputs -TaskId host-publication -AgentId health_check -AgentStatus failed -Message $reason
$retry=$check.Clone()
$retry.taskId='host-publication'
$retry.requestId='verify-host-fix'
$retry.version=$blocked.version
$diagnosisFile=Join-Path $folder 'health-check-result.json'
@{taskId=$retry.taskId;affectedAgent='workflow_host';repairOwner='ecosystem_recovery';status='diagnosed'
  requiresUserInput=$false;routeAgentId=$null;failureSignature=('f'*64)} | ConvertTo-Json | Set-Content $diagnosisFile
$identity=@{taskId=$retry.taskId;executionRunId='example-run';executionAttemptId='example-attempt';occurredAtUtc=$time}
$failure=$identity + @{agentId='workflow_host';stage='health_diagnosis_recovery';failureSignature=$retry.failureSignature
    disposition='active';evidence=@("health-diagnosis-sha256:$((Get-FileHash $diagnosisFile).Hash)",('health-diagnosis-signature:'+('f'*64)))}
$failure | ConvertTo-Json | Set-Content (Join-Path $folder 'agent-failure-01.json')
$wrapper=$identity + @{agentId='health_check';stage='failed';summary=$reason;disposition='stale-superseded'}
$wrapperPath=Join-Path $folder 'agent-failure-02.json'
$wrapper | ConvertTo-Json | Set-Content $wrapperPath
Copy-Item $pending, (Join-Path $failedFolder 'health-validation-pending.json') -Destination $folder
function Write-PublicationAttempts($ErrorText) {
    ($base + @{type='recovery-started'}),($base + @{type='recovery-failed';error=$ErrorText}) |
        ForEach-Object { $_ | ConvertTo-Json -Compress } | Set-Content (Join-Path $folder 'health-recovery-attempts.jsonl')
}
Write-PublicationAttempts 'Another failure'
Assert-TestDenied { Send-TestCommand $retry }
Write-PublicationAttempts $reason
foreach ($key in 'taskId','executionRunId','executionAttemptId','disposition','agentId','summary') {
    $wrong=$wrapper.Clone()
    $wrong[$key]='different'
    $wrong | ConvertTo-Json | Set-Content $wrapperPath
    Assert-TestDenied { Send-TestCommand $retry }
}
$wrapper | ConvertTo-Json | Set-Content $wrapperPath
$original=[IO.File]::ReadAllBytes($diagnosisFile)
Add-Content $diagnosisFile ' '
Assert-TestDenied { Send-TestCommand $retry }
[IO.File]::WriteAllBytes($diagnosisFile,$original)
# Exercise the same recovery entry point used by the worker and the continuation scan.
function Request-TestRevalidation {
    Import-Module (Join-Path $fixture 'AgentEcosystem.psm1') -Force
    . (Join-Path $fixture 'TaskOwnership.ps1')
    Request-HostRecovery $config.runtime.stateRoot 'host-publication' $path $homePath -ValidationOnly
}
$checkpoint=Join-Path $folder 'health-validation-pending.json'
($base + @{resultHash=$hash;fingerprint=('d'*64)}) | ConvertTo-Json | Set-Content $checkpoint
if (Request-TestRevalidation) { throw 'Automatic validation accepted a different source tree.' }
($base + @{resultHash=$hash;fingerprint=('c'*64)}) | ConvertTo-Json | Set-Content $checkpoint
$sample.health.automaticRecovery.revalidateInstalledRepair=$false
[IO.File]::WriteAllText($path,($sample|ConvertTo-Json -Depth 100))
if (Request-TestRevalidation) { throw 'Automatic validation ignored the opt-out.' }
$sample.health.automaticRecovery.PSObject.Properties.Remove('revalidateInstalledRepair')
[IO.File]::WriteAllText($path,($sample|ConvertTo-Json -Depth 100))
if (!(Request-TestRevalidation)) { throw 'Older profile did not schedule automatic validation.' }
if (Request-TestRevalidation) { throw 'Scheduler repeated an active validation.' }
$null=Wait-TestTask host-publication completed 90
$proof=Get-Content (Join-Path $folder ("health-validation-"+$retry.attemptId+".json")) -Raw | ConvertFrom-Json
if (!$proof.automatic -or $proof.status -ne 'repaired' -or $proof.checksPassed -ne 1) { throw 'Missing automatic validation receipt.' }
Assert-TestDenied { Send-TestCommand $retry }
if ((@(Get-Content (Join-Path $folder 'calls')) -join ',') -ne 'orchestrator,validation,orchestrator' -or
    (Get-FileHash (Join-Path $folder 'health-recovery-result.json')).Hash -ne $hash) {
    throw 'Host revalidation dispatched a specialist, repeated validation or replaced evidence.'
}
# Resume a stopped owner with and without a followup waiting at the role boundary.
foreach ($id in 'hold-work','hold-input') {
    $null=Send-TestCommand (New-TestJob $id)
    $folder=Join-Path $config.runtime.stateRoot "tasks/$id"
    $callsFile=Join-Path $folder 'calls'
    $deadline=[datetime]::UtcNow.AddSeconds(60)
    while (!(Test-Path $callsFile)) {
        if ([datetime]::UtcNow -gt $deadline) { throw 'Role did not reach checkpoint.' }
        Start-Sleep -Milliseconds 100
    }
    if ($id -eq 'hold-input') {
        $null=Send-TestCommand @{taskId=$id;action='followup';version=1;requestId="input-$id";text='Include a summary'}
    }
    $null=Send-TestCommand @{taskId=$id;action='pause';version=1;requestId="pause-$id"}
    New-Item -ItemType File -Path (Join-Path $folder 'release') | Out-Null
    $saved=Wait-TestTask $id paused
    $resume=@{taskId=$id;action='resume';version=$saved.version;requestId="resume-$id"}
    $receipt=Send-TestCommand $resume
    $replay=Send-TestCommand $resume
    if ($receipt.status -ne 'queued' -or $receipt.version -ne ($saved.version+1) -or $replay.version -ne $receipt.version) {
        throw 'Resume must queue the saved work once and return the same receipt on replay.'
    }
    $finished=Wait-TestTask $id completed
    if ($finished.owner -ne 'ecosystem' -or (@(Get-Content $callsFile) -join ',') -ne 'orchestrator,orchestrator') {
        throw 'Resume lost the original owner or dispatched duplicate work.'
    }
}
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
