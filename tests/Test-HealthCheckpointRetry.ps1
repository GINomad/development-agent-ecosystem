[CmdletBinding()]
param([Parameter(Mandatory)][string] $OutputRoot)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$scripts = Join-Path $root 'scripts'
$fixture = Join-Path $OutputRoot ([guid]::NewGuid().ToString('N'))
$taskRoot = Join-Path $fixture 'tasks/test-checkpoint'
New-Item -ItemType Directory -Path $taskRoot -Force | Out-Null
$config = Get-Content -LiteralPath (Join-Path $root 'config/agents.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$config.runtime.stateRoot = $fixture
$policy = $config.health.automaticRecovery.targetedResume
$configPath = Join-Path $fixture 'config.json'
$config | ConvertTo-Json -Depth 100 | Set-Content -LiteralPath $configPath -Encoding UTF8
$run = [guid]::NewGuid().ToString('N')
$lease = [guid]::NewGuid().ToString('N')
$attempt = [guid]::NewGuid().ToString('N')
$task = [pscustomobject]@{
    taskId='test-checkpoint'; status='failed'; currentStage='failed'
    mode='manual'; selector='test'; repositoryIds=@('fixture')
    executionRunId=$run; workspaceLeaseId=$lease
    workflowAttemptId=$attempt; workflowAttemptAgentId='developer'
    agentStatuses=[pscustomobject]@{ developer=[pscustomobject]@{ status='failed' } }
}
$failure = [pscustomobject]@{
    taskId=$task.taskId; agentId='developer'; executionAgentId='developer'
    failureId=[guid]::NewGuid().ToString('N'); failureSignature=('a' * 64)
    executionRunId=$run; executionAttemptId=$attempt
    exitCode=0; stage='failed'; disposition='active'
    diagnostic=(@{scriptName=(Join-Path $scripts 'Assert-TargetAgentTerminalState.ps1')} | ConvertTo-Json)
    summary="Targeted agent 'developer' host run ended without a terminal agent status; current status is 'running'. No background agent remains after codex exec exits."
}
$failurePath = Join-Path $taskRoot "agent-failure-test-$($failure.failureId).json"
$ledger = Join-Path $taskRoot 'task-ledger.jsonl'
$task | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $taskRoot 'task.json') -Encoding UTF8
$failure | ConvertTo-Json | Set-Content -LiteralPath $failurePath -Encoding UTF8
$event = @{type='agent-failure';actor='developer';artifact=$failurePath;evidence=@("execution-run:$run","execution-attempt:$attempt")}
$event | ConvertTo-Json -Compress | Set-Content -LiteralPath $ledger -Encoding UTF8
$probe = @{Failure=$failure;Task=$task;Policy=$policy;TaskRoot=$taskRoot;ExecutionRunId=$run;WorkspaceLeaseId=$lease}
$check = Join-Path $scripts 'Test-MissingTerminalRetry.ps1'
if (-not (& $check @probe)) { throw 'The recorded missing developer outcome must be retryable.' }
foreach ($change in @(
    @($task,'workflowAttemptId','different'), @($task,'workspaceLeaseId','different'),
    @($task,'status','running'), @($task,'currentStage','waiting_for_input'),
    @($task.agentStatuses.developer,'status','completed'), @($failure,'exitCode',1),
    @($failure,'exitCode',$null), @($failure,'disposition','stale-superseded'),
    @($failure,'executionRunId','another-run'), @($failure,'executionAgentId','reviewer'),
    @($failure,'agentId','pipeline_monitor'), @($failure,'summary','Provider sign-in expired'),
    @($failure,'diagnostic','{}'), @($failure,'failureId','different'),
    @($policy,'retryMissingTerminalStatus',$false)
)) {
    $object,$key,$value = $change
    $old = $object.$key
    $object.$key = $value
    if (& $check @probe) { throw "Checkpoint retry admitted an unsafe $key." }
    $object.$key = $old
}
$launch = @{
    TaskId=$task.taskId; FailurePath=$failurePath; RecoveryEvidencePath=$failurePath
    RetryMissingTerminalStatus=$true; ExecutionRunId=$run; WorkspaceLeaseId=$lease
    PrepareOnly=$true; ConfigPath=$configPath
}
$launcher = Join-Path $scripts 'Start-HealthTargetedResume.ps1'
$plan = & $launcher @launch
if ($plan.TargetAgentId -ne 'developer' -or $plan.AttemptNumber -ne 1 -or $plan.Reason -notmatch 'without a final') {
    throw 'The checkpoint plan must target only the affected role and must not claim a repair.'
}
$history = Join-Path $taskRoot 'health-targeted-resume-attempts.jsonl'
if (Test-Path -LiteralPath $history) { throw 'PrepareOnly consumed a resume.' }
# Exercise the real lock and reservation twice, with a stub for the provider.
# Leave the task failed so a duplicate callback encounters the same checkpoint.
$isolated = Join-Path $fixture 'scripts'
New-Item -ItemType Directory -Path $isolated | Out-Null
foreach ($file in 'Start-HealthTargetedResume.ps1','Test-MissingTerminalRetry.ps1') {
    Copy-Item -LiteralPath (Join-Path $scripts $file) -Destination $isolated
}
foreach ($file in 'Resolve-TaskLaunchConfig.ps1','AgentEcosystem.psm1') {
    $target = (Join-Path $scripts $file).Replace("'","''")
    $wrapper = if ($file -like '*.psm1') { "Import-Module '$target' -Force -Global" } else { "& '$target' @args" }
    Set-Content -LiteralPath (Join-Path $isolated $file) -Value $wrapper -Encoding UTF8
}
foreach ($file in 'Add-TaskEvent.ps1','Write-AgentActivity.ps1') {
    Set-Content -LiteralPath (Join-Path $isolated $file) -Value '# No external activity.' -Encoding UTF8
}
@'
param($TargetAgentId,[switch]$HealthRecoveryRetry,[switch]$Resume)
if ($TargetAgentId -ne 'developer' -or -not $HealthRecoveryRetry -or -not $Resume) { throw 'Incorrect retry route.' }
Add-Content -LiteralPath (Join-Path $PSScriptRoot 'starts.txt') -Value $TargetAgentId
'@ | Set-Content -LiteralPath (Join-Path $isolated 'Start-DevelopmentWorkflow.ps1') -Encoding UTF8
$localLauncher = Join-Path $isolated 'Start-HealthTargetedResume.ps1'
$localFailure = Get-Content -LiteralPath $failurePath -Raw | ConvertFrom-Json
$localFailure.diagnostic = @{scriptName=(Join-Path $isolated 'Assert-TargetAgentTerminalState.ps1')} | ConvertTo-Json -Compress
$localFailure | ConvertTo-Json | Set-Content -LiteralPath $failurePath -Encoding UTF8
$launch.PrepareOnly = $false
$first = & $localLauncher @launch
$duplicate = & $localLauncher @launch
if ($first.ecosystemRepairStatus -ne 'not-required' -or $duplicate.Status -ne 'already-started' -or
    @(Get-Content -LiteralPath (Join-Path $isolated 'starts.txt')).Count -ne 1) { throw 'A duplicate retry was launched or a source repair was incorrectly reported.' }
$failure | ConvertTo-Json | Set-Content -LiteralPath $failurePath -Encoding UTF8
$launch.PrepareOnly = $true
$plan = & $launcher @launch
if ($plan.AttemptNumber -ne 2) { throw 'The second configured attempt was not available.' }
$started = @{type='targeted-resume-started';failureSignature=$failure.failureSignature;targetAgentId='developer'} | ConvertTo-Json -Compress
$started | Add-Content -LiteralPath $history -Encoding UTF8
if ((& $launcher @launch).Status -ne 'attempt-limit') { throw 'The resume budget was exceeded.' }
$evidence = Join-Path $taskRoot 'repair.json'
$launch.RetryMissingTerminalStatus = $false
$launch.RecoveryEvidencePath = $evidence
foreach ($status in 'blocked','validation-pending','needs-user-input') {
    @{status=$status; failureSignature=$failure.failureSignature} | ConvertTo-Json | Set-Content -LiteralPath $evidence -Encoding UTF8
    try { & $launcher @launch | Out-Null; throw "Unvalidated $status authorized a source-repair restart." }
    catch { if ($_.Exception.Message -notmatch 'requires matching evidence') { throw } }
}
@{type='agent-result';actor='developer'} | ConvertTo-Json -Compress | Add-Content -LiteralPath $ledger -Encoding UTF8
if (& $check @probe) { throw 'A late published outcome must supersede the failure.' }
$task.workflowAttemptAgentId = $failure.executionAgentId = $failure.agentId = $event.actor = 'knowledge_keeper'
$failure.summary = $failure.summary.Replace("'developer'","'knowledge_keeper'")
$task.agentStatuses = [pscustomobject]@{ knowledge_keeper=[pscustomobject]@{ status='failed' } }
$task | Add-Member -NotePropertyName closure -NotePropertyValue ([pscustomobject]@{status='knowledge-update-pending'})
$update = @{type='knowledge-updated';actor='knowledge_keeper';evidence=@($event.evidence)}
foreach ($name in 'knowledge-update','task-summary') {
    $file = Join-Path $taskRoot "$name.json"
    '{}' | Set-Content -LiteralPath $file
    $update.evidence += "${name}-sha256:$((Get-FileHash -LiteralPath $file).Hash)"
}
$update | ConvertTo-Json -Compress | Set-Content -LiteralPath $ledger
$event | ConvertTo-Json -Compress | Add-Content -LiteralPath $ledger
if (-not (& $check @probe)) { throw 'Validated final publication was stranded by a missing terminal outcome.' }
'changed' | Set-Content -LiteralPath $file
if (& $check @probe) { throw 'Changed publication artifacts must not be replayed.' }
'{}' | Set-Content -LiteralPath $file
@{type='knowledge-indexed';actor='knowledge_keeper'} | ConvertTo-Json -Compress | Add-Content -LiteralPath $ledger
if (& $check @probe) { throw 'Already indexed publication was replayed.' }
[pscustomobject]@{Passed=$true; OutputRoot=$fixture}
