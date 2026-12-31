param([string]$OutputRoot)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
$scripts=Join-Path $root 'scripts'
if ($OutputRoot) { $OutputRoot = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputRoot) }
if (!$OutputRoot -or $OutputRoot.TrimEnd('\','/') -eq $root -or
    $OutputRoot.StartsWith(($root+[IO.Path]::DirectorySeparatorChar),[StringComparison]::OrdinalIgnoreCase)) {
    # Focused checks also run before the host fingerprints its source tree.
    $OutputRoot = & "$scripts/New-HealthValidationOutputRoot.ps1"
}
Import-Module "$scripts/AgentEcosystem.psm1" -Force
. "$scripts/TaskOwnership.ps1"
$dir=Join-Path $OutputRoot ([guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($dir)
$config=Get-Content "$root/config/agents.json" -Raw | ConvertFrom-Json
$config.runtime.stateRoot=Join-Path $dir 'state'
$config.workflow.workspaceScheduling.coordinatorStatePath=Join-Path $dir 'coordinator.json'
$path=Join-Path $dir 'sample.json'
$config|ConvertTo-Json -Depth 80 | Set-Content -LiteralPath $path -Encoding utf8
$ctx=@{TaskId='sample-relay';ConfigPath=$path}
$task=& "$scripts/New-AgentTask.ps1" @ctx -Mode manual -TaskSelector example -RepositoryIds 'alpha-demo-editor'
$inputEvent=& "$scripts/Add-TaskComment.ps1" @ctx -Text 'Prepare a written update.'
$route="$scripts/Set-WorkflowInputRoute.ps1"
$original=& $route @ctx -SourceEventId $inputEvent.CommentId -TargetAgentIds requirements_analyst -ExecutionMode requirements-only -Rationale 'Text requested.'
$handoff=& "$scripts/Request-OrchestratorCommentRouting.ps1" @ctx -AgentId requirements_analyst -EventIds $original.Routing.routedEventIds -Reason 'Return the completed text.'
$source=$handoff.HandoffEventIds[0]
$folder=$task.TaskRoot
$note=Join-Path $folder 'summary.md'
[IO.File]::WriteAllText($note,'Sample text')
$hash=(Get-FileHash $note).Hash.ToLowerInvariant()
$inventory=Join-Path $folder 'requirements-analysis.json'
'{}' | Set-Content $inventory
& "$scripts/Set-AgentTaskStatus.ps1" @ctx -AgentId requirements_analyst -AgentStatus completed -Stage done | Out-Null
$outcome=& "$scripts/Add-TaskEvent.ps1" @ctx -Type agent-result -Actor requirements_analyst -Summary 'Ready for relay.' -Artifact $note -Evidence @("authority-handoff:$source",'agent:requirements_analyst',$note,"sha256:$hash summary.md")
$before=(Get-FileHash $original.RoutingPath).Hash
$beforeTask=(Get-FileHash $task.TaskPath).Hash
$params=@{SourceEventId=$source;RelayOutcomeEventId=$outcome.eventId;Rationale='Forward the published note.'}
function Assert-RelayDenied([scriptblock]$Block) {
    try { & $Block | Out-Null } catch { return }
    throw 'Unsafe relay was accepted.'
}
$receipt=& $route @ctx @params
$again=& $route @ctx @params
if ($receipt.Status -ne 'relayed' -or $again.Status -ne 'already-relayed' -or $receipt.DecisionEventId -ne $again.DecisionEventId -or
    $before -ne (Get-FileHash $original.RoutingPath).Hash -or $beforeTask -ne (Get-FileHash $task.TaskPath).Hash) { throw 'Relay changed task policy, status or receipt.' }
$events=Get-Content (Join-Path $folder 'task-ledger.jsonl')|ForEach-Object {$_|ConvertFrom-Json}
if (@($events|Where-Object type -eq 'workflow-input-routed').Count -ne 1 -or
    @($events|Where-Object { $_.type -eq 'user-comment-acknowledged' -and $source -in $_.evidence }).Count -ne 1) { throw 'Duplicate dispatch or missing acknowledgement.' }
Assert-RelayDenied { & $route @ctx @params -TargetAgentIds requirements_analyst }
Assert-RelayDenied { & $route @ctx @params -RequiresUserInput }
Assert-RelayDenied { & $route @ctx -SourceEventId $inputEvent.CommentId -RelayOutcomeEventId $outcome.eventId -Rationale 'Wrong input' }
Assert-RelayDenied { & $route @ctx -SourceEventId $source -RelayOutcomeEventId $inputEvent.CommentId -Rationale 'Wrong result' }
$owner=@{taskId=$ctx.TaskId;owner='ecosystem';version=1;status='blocked';workerPid=0;active=$null;pending=@();generation=1;artifacts=@()}
$ownerPath=Get-OwnershipPath $config.runtime.stateRoot $ctx.TaskId
[void][IO.Directory]::CreateDirectory((Split-Path -Parent $ownerPath))
Save-Ownership $ownerPath $owner
function Read-RelayResult { (& "$scripts/Invoke-TaskControl.ps1" -ConfigPath $path -Request @{action='result';taskId=$ctx.TaskId}).orchestration }
$view=Read-RelayResult
if ($view.status -ne 'blocked' -or $view.PSObject.Properties['artifacts'] -or $view.interimArtifacts.Count -ne 1 -or $view.interimArtifacts[0].sha256 -ne $hash) { throw 'Interim and final delivery were confused.' }
[IO.File]::WriteAllText($note,'Changed')
Assert-RelayDenied { Read-RelayResult }
[IO.File]::WriteAllText($note,'Sample text')
& "$scripts/Add-TaskEvent.ps1" @ctx -Type task-reopened -Actor orchestrator -Summary 'New revision' | Out-Null
if ((Read-RelayResult).PSObject.Properties['interimArtifacts']) { throw 'Old relay surfaced after a revision change.' }
Assert-RelayDenied { & $route @ctx @params }
'PASS: exact interim document, durable replay, integrity, revision and dispatch boundaries.'

# A failed diagnosis of an earlier incident must neither erase that incident
# nor authorize a direct agent retry. Exercise the host's queue selector.
$doc=Read-Ownership $task.TaskPath
$doc.status='interrupted'
$doc.agentStatuses.orchestrator.status='failed'
$doc.agentStatuses.health_check.status='failed'
$now=[datetimeoffset]::UtcNow
$doc.agentStatuses.health_check.updatedAtUtc=$now.AddMinutes(-2)
$failure=@{taskId=$ctx.TaskId;agentId='orchestrator';failureSignature=('a'*64);disposition='active';occurredAtUtc=$now}
Save-Ownership (Join-Path $folder 'agent-failure-sample.json') $failure
$start=@{type='recovery-started';failureSignature=('b'*64);attemptId='sample';timestampUtc=$now.AddMinutes(-4);taskRevision=$doc.revision}
$end=@{type='recovery-failed';failureSignature=('b'*64);attemptId='sample';timestampUtc=$now.AddMinutes(-3)}
$log=Join-Path $folder 'health-recovery-attempts.jsonl'
$config.health.enabled=$config.health.automaticRecovery.enabled=$true
function Write-SampleAttempts {
    @($start,$end) | ForEach-Object { $_|ConvertTo-Json -Compress } | Set-Content -LiteralPath $log
}
Write-SampleAttempts
if (Get-PendingHostRecovery $folder $doc $owner $config) { throw 'Automatic diagnosis repeated after a failure.' }
$job=Get-PendingHostRecovery $folder $doc $owner $config -OperatorResume
if (!$job -or $job.action -ne 'health' -or $job.key -ne "health-$($failure.failureSignature)") { throw 'Missing first diagnosis of the new incident.' }
$owner.lastHealthRequest=$job.key
if (Get-PendingHostRecovery $folder $doc $owner $config -OperatorResume) { throw 'Duplicate recovery.' }
$failure.stage='relay_routing'
$failure.summary='Relay-only follow-up cannot be routed without an unauthorized specialist target.'
$classifier=Join-Path $root 'scripts/Get-ProviderFailureClassification.ps1'
if ((& $classifier -Diagnostic $failure.summary).IsExternal) { throw 'Local routing was mistaken for authentication.' }
foreach ($errorText in 'Unauthorized','HTTP 401 Unauthorized','OAuth session expired','{"type":"error","error":{"code":"authentication_error","message":"unauthorized specialist target"}}') {
    if ((& $classifier -Diagnostic $errorText).Category -ne 'provider-authentication') { throw 'Lost provider authentication failure.' }
}
$failure.diagnostic='HTTP 401 Unauthorized'
$incident=Join-Path $folder 'agent-failure-sample.json'
Save-Ownership $incident $failure
if (Get-PendingHostRecovery $folder $doc $owner $config -OperatorResume) { throw 'Mixed provider error ignored.' }
$failure.diagnostic=''
Save-Ownership $incident $failure
if (Get-PendingHostRecovery $folder $doc $owner $config) { throw 'Reclassified automatically.' }
$first=Get-PendingHostRecovery $folder $doc $owner $config -OperatorResume
if (!$first -or $first.key -ne $job.key -or $first.action -ne 'health') { throw 'Skipped first diagnosis after reclassification.' }
$owner.lastReclassifiedRequest=$first.key
if (Get-PendingHostRecovery $folder $doc $owner $config -OperatorResume) { throw 'Reclassified twice.' }
$owner.lastReclassifiedRequest=''
$start.failureSignature=$end.failureSignature=$failure.failureSignature
Write-SampleAttempts
if (Get-PendingHostRecovery $folder $doc $owner $config -OperatorResume) { throw 'Reclassified a recorded attempt.' }
$start.failureSignature=$end.failureSignature=('b'*64)
Write-SampleAttempts
$owner.lastHealthRequest=''
$doc.agentStatuses.health_check.updatedAtUtc=$now.AddMinutes(1)
if (Get-PendingHostRecovery $folder $doc $owner $config -OperatorResume) { throw 'Stale failure selected.' }
$doc.agentStatuses.health_check.updatedAtUtc=$now.AddMinutes(-2)
$end.attemptId='another'
Write-SampleAttempts
if (Get-PendingHostRecovery $folder $doc $owner $config -OperatorResume) { throw 'Accepted different attempts.' }
$end.attemptId=$start.attemptId
$start.failureSignature=$end.failureSignature=$failure.failureSignature
Write-SampleAttempts
if (Get-PendingHostRecovery $folder $doc $owner $config -OperatorResume) { throw 'Repeated same incident.' }
'PASS: stale diagnosis isolation, no automatic or duplicate retry.'
