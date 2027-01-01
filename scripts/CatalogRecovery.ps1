# A failed nested session can leave the child attempt on the task. Bind to the
# last failure event and the host's delegation, not just the current run ID.
function Get-CatalogDelegation($Folder,$Task) {
    $reason = 'Source revision changed. Publish the current knowledge library before reading knowledge.'
    $roles = $Task.agentStatuses
    if ($Task.status -ne 'interrupted' -or $Task['workflowProcessId'] -or
        $roles.orchestrator.status -ne 'failed' -or $roles.orchestrator.message -cne $reason -or
        $roles.knowledge_keeper.status -ne 'pending') { return }
    $current = Get-LatestActiveFailure $Folder $Task
    if (!$current) { return }
    $failure = $current.Failure
    if ($failure.agentId -ne 'orchestrator' -or $failure['executionAgentId'] -ne 'orchestrator' -or
        $failure.summary -cne $reason -or !$failure['executionRunId'] -or !$failure['executionAttemptId']) { return }
    $trace = $failure.diagnostic | ConvertFrom-Json -AsHashtable
    if ([IO.Path]::GetFileName($trace['scriptName']) -ne 'McpKnowledge.ps1' -or
        $trace['scriptStackTrace'] -notmatch 'Get-McpVaultSnapshot\b' -or
        $trace['scriptStackTrace'] -notmatch 'New-McpSession\.ps1\b') { return }
    foreach ($role in $roles.Keys) {
        if ($role -in 'orchestrator','health_check') { continue }
        $entry = $roles[$role]
        if ($entry.status -in 'failed','waiting') { return }
        if ($entry.status -eq 'running' -and ($role -ne $Task['workflowAttemptAgentId'] -or
            !$entry['updatedAtUtc'] -or [datetimeoffset]$entry.updatedAtUtc -gt [datetimeoffset]$failure.occurredAtUtc)) { return }
    }

    $routePath = Join-Path $Folder 'health-repair-routing.json'
    $resultPath = Join-Path $Folder 'health-recovery-result.json'
    $log = Join-Path $Folder 'health-recovery-attempts.jsonl'
    foreach ($file in $routePath,$resultPath,$log) {
        if (![IO.File]::Exists($file) -or [IO.File]::GetAttributes($file) -band [IO.FileAttributes]::ReparsePoint) { return }
    }
    $route = Read-Ownership $routePath
    $result = Read-Ownership $resultPath
    $signature = $failure.failureSignature
    if ($route.taskId -cne $Task.taskId -or $route.status -ne 'pending' -or $route.sourceAgentId -ne 'orchestrator' -or
        $route.failureSignature -cne $signature -or $route.failurePath -cne $current.Path -or
        $route.recoveryResultPath -cne $resultPath -or $route.targetAgentId -ne 'knowledge_keeper' -or
        $route.repairOwner -ne 'knowledge_keeper' -or $result.repairOwner -ne 'knowledge_keeper' -or
        $result.routeAgentId -ne 'knowledge_keeper' -or $result.failureSignature -cne $signature -or
        $result.status -ne 'blocked' -or $result.requiresUserInput -isnot [bool] -or $result.requiresUserInput) { return }

    $events = @(Read-ControlLedger $Folder | Where-Object {
        $_.type -in 'task-reopened','agent-failure','agent-result' -or
        ($_.actor -eq 'health_check' -and $_.type -eq 'workflow-status')
    } | Select-Object -Last 2)
    if ($events.Count -ne 2) { return }
    $failed,$routed = $events
    if ($failed.type -ne 'agent-failure' -or $failed.actor -ne 'orchestrator' -or
        $failed.taskId -cne $Task.taskId -or $failed.artifact -cne $current.Path -or
        "execution-run:$($failure.executionRunId)" -notin $failed.evidence -or
        "execution-attempt:$($failure.executionAttemptId)" -notin $failed.evidence -or
        $routed.type -ne 'workflow-status' -or $routed.taskId -cne $Task.taskId -or
        $routed.artifact -cne $routePath -or $routed.targetAgentId -ne 'knowledge_keeper' -or
        $current.Path -notin $routed.evidence -or $resultPath -notin $routed.evidence) { return }

    $tail = @(Get-Content -LiteralPath $log -Tail 3 | ForEach-Object { $_ | ConvertFrom-Json })
    if ($tail.Count -lt 2) { return }
    if ($Task.currentStage -eq 'health_recovery') {
        # Older hosts tried to publish task knowledge, hitting a valid delivery gate.
        if ($tail.Count -ne 3 -or $roles.health_check.status -ne 'failed' -or
            $roles.health_check.message -cne 'Independent coverage is incomplete.' -or
            $tail[-1].type -ne 'recovery-followup-failed' -or $tail[-1].error -cne $roles.health_check.message -or
            $tail[-1].ecosystemRepairStatus -ne 'blocked' -or $tail[-1].attemptId -ne $tail[-2].attemptId -or
            $tail[-1].failureSignature -ne $signature) { return }
        $start,$end = $tail[0,1]
    } elseif ($Task.currentStage -eq 'health_repair_routed' -and $roles.health_check.status -eq 'pending') {
        $start,$end = $tail[-2,-1]
    } else { return }
    if ($start.type -ne 'recovery-started' -or $end.type -ne 'recovery-completed' -or
        !$start.attemptId -or $start.attemptId -ne $end.attemptId -or $start.taskRevision -ne $Task.revision -or
        $start.failureSignature -ne $signature -or $end.failureSignature -ne $signature -or
        [datetimeoffset]$start.timestampUtc -lt [datetimeoffset]$failure.occurredAtUtc -or
        [datetimeoffset]$end.timestampUtc -lt [datetimeoffset]$start.timestampUtc -or
        $end.status -ne 'blocked' -or $end.resultPath -cne $resultPath) { return }
    @{ Path=$current.Path; Signature=$signature; Attempt=$start.attemptId }
}

function Confirm-CatalogRecovery($Folder,$Task,$OwnerPath,$Context,$Settings,$Revision) {
    $policy = $Settings.health.automaticRecovery
    $retry = $policy.targetedResume
    if (!$Settings.health.enabled -or !$policy.enabled -or !$retry.enabled -or !$retry.requireSuccessfulRepair -or
        $Settings.health.repairMode -ne 'safe-deterministic-only' -or $policy.allowProductCodeChanges -or $policy.allowExternalWrites -or
        'orchestrator' -notin $retry.allowedAgentIds -or 'knowledge_keeper' -notin $retry.allowedAgentIds -or
        $Revision -notmatch '^[a-f0-9]{40}$' -or $Context.TaskId -cne $Task.taskId) { return }
    $bound = Get-CatalogDelegation $Folder $Task
    if (!$bound) { return }
    . (Join-Path $PSScriptRoot 'McpKnowledge.ps1')
    $index = Get-McpVaultSnapshot -Config $Settings -CodexHome $Context.CodexHome
    if ($index.storageMode -ne $Settings.knowledge.storageMode -or $index.catalogHash -notmatch '^[a-f0-9]{64}$') { return }
    $coordinatorPath = Resolve-EcosystemPath -Value $Settings.workflow.workspaceScheduling.coordinatorStatePath -Config $Settings -CodexHome $Context.CodexHome
    $coordinator = Read-Ownership $coordinatorPath
    if (!$coordinator -or @($coordinator.leases | Where-Object taskId -eq $Task.taskId).Count) { return }
    $owner = Read-Ownership $OwnerPath
    if (!$owner -or $owner.owner -ne 'ecosystem' -or $owner.status -ne 'running' -or $owner.workerPid -ne $PID -or
        !(Test-WorkerProcess $owner) -or $owner.pending.Count -or $owner.active.action -notin 'resume','health' -or
        $owner.active.target -ne 'orchestrator' -or (Get-OrchestrationView $Folder $owner '').questions.Count) { return }
    $snapshot = Read-TaskStateWithRetry -Path (Join-Path $Folder 'task.json')
    $latest = Get-CatalogDelegation $Folder $Task
    if (!$latest -or $latest.Path -cne $bound.Path -or $latest.Attempt -ne $bound.Attempt -or
        $latest.Signature -ne $bound.Signature -or $snapshot.updatedAtUtc -ne $Task.updatedAtUtc -or
        $snapshot.revision -ne $Task.revision) { return }

    # Keep the original diagnosis and delegation intact. Only the trusted host
    # attests the live read. The usual targeted retry still owns the attempt cap.
    $receipt = Join-Path $Folder "catalog-validated-$([guid]::NewGuid().ToString('N')).json"
    Save-Ownership $receipt @{taskId=$Task.taskId;taskRevision=$Task.revision;failureSignature=$bound.Signature
        attemptId=$bound.Attempt;sourceRevision=$Revision;catalogHash=$index.catalogHash;storageMode=$index.storageMode
        status='repaired';checkedAtUtc=[datetime]::UtcNow.ToString('o')}
    $proof = @{FailurePath=$bound.Path;RecoveryEvidencePath=$receipt}
    $plan = & (Join-Path $PSScriptRoot 'Start-HealthTargetedResume.ps1') @Context @proof -PrepareOnly
    if (!$plan.PSObject.Properties['AttemptNumber'] -or $plan.TargetAgentId -ne 'orchestrator') { return }
    $message = 'Verified the published catalog against the current source and receipt. Delivery checks remain pending.'
    $update = & (Join-Path $PSScriptRoot 'Set-AgentTaskStatus.ps1') @Context -AgentId health_check -AgentStatus completed -Stage health_recovered -Message $message -ExpectedTaskState $snapshot
    if ($update.Status -eq 'task-changed') { throw 'Catalog recovery checkpoint changed.' }
    Write-ControlEvent $Context checking $message 'Resume coordination under the existing retry limit' health_check
    $proof
}
