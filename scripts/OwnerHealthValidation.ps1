# Host-only validation of a failed test run. This never launches a repair model.
function Get-ValidationCandidate {
    param($Folder, $Document, $Request, $Config, $ClientHome)
    $policy = $Config.health.automaticRecovery
    $id = $Request['attemptId']
    $signature = $Request['failureSignature']
    if ($id -cnotmatch '^[a-f0-9]{32}$' -or $signature -cnotmatch '^[a-f0-9]{64}$' -or
        $Request['sourceRevision'] -cnotmatch '^[a-f0-9]{40}$' -or !$Document -or
        $Document.taskId -cne (Split-Path -Leaf $Folder) -or $Document.revision -ne $Request['taskRevision'] -or
        $Document.status -notin 'failed','interrupted','running' -or
        @($Document.agentStatuses.Values | Where-Object { $_.status -eq 'running' }).Count -or
        $Document.agentStatuses.health_check.status -ne 'failed' -or !$Policy.enabled -or
        !$Policy.targetedResume.enabled -or !$Policy.targetedResume.requireSuccessfulRepair -or
        $Policy.allowProductCodeChanges -or $Policy.allowExternalWrites) { throw 'Ineligible validation request.' }
    # The failing host can leave a running label behind. Require independent
    # evidence of a dead controller and no lease, without rewriting the task.
    $controller = [int]$Document['workflowProcessId']
    if ($Document.status -eq 'running' -and ($Document.currentStage -ne 'health_recovery' -or $controller -le 0)) {
        throw 'Unexpected running stage.'
    }
    if ($controller -gt 0) {
        try {
            $process = [Diagnostics.Process]::GetProcessById($controller)
            $process.Dispose()
            throw 'Controller still active.'
        } catch [ArgumentException] { }
    }
    $coordinatorPath = Resolve-EcosystemPath -Value $Config.workflow.workspaceScheduling.coordinatorStatePath -Config $Config -CodexHome $ClientHome
    $coordinator = Read-Ownership $coordinatorPath
    if ((!$coordinator -and $Document.status -eq 'running') -or
        ($coordinator -and @($coordinator.leases | Where-Object taskId -eq $Document.taskId).Count)) {
        throw 'Unconfirmed workspace release.'
    }
    $current = Get-CurrentHostFailure $Folder $Document
    if (!$current -or $current.Failure.failureSignature -cne $signature -or
        $current.Failure.agentId -notin $Policy.targetedResume.allowedAgentIds) { throw 'Failure changed.' }
    $log = Join-Path $Folder 'health-recovery-attempts.jsonl'
    $result = Join-Path $Folder 'health-recovery-result.json'
    $checkpoint = Join-Path $Folder 'health-validation-pending.json'
    foreach ($file in $log, $result, $checkpoint) {
        if (!(Test-Path -LiteralPath $file -PathType Leaf) -or
            (Get-Item -LiteralPath $file).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Missing or unsafe validation evidence.' }
    }
    $history = @(Get-Content -LiteralPath $log -Encoding UTF8 | Where-Object { $_ } |
        ForEach-Object { $_ | ConvertFrom-Json -ErrorAction Stop })
    if ($history.Count -lt 2) { throw 'No failed validation.' }
    $start, $end = $history[-2,-1]
    $pending = Read-Ownership $checkpoint
    $candidate = Read-Ownership $result
    if ($start.type -ne 'recovery-started' -or $end.type -ne 'recovery-failed' -or
        $start.attemptId -cne $id -or $end.attemptId -cne $id -or
        $start.failureSignature -cne $signature -or $end.failureSignature -cne $signature -or
        $start.taskRevision -ne $Document.revision -or
        [datetimeoffset]$start.timestampUtc -lt [datetimeoffset]$current.Failure.occurredAtUtc -or
        [datetimeoffset]$end.timestampUtc -lt [datetimeoffset]$start.timestampUtc -or
        $pending.attemptId -cne $id -or $pending.failureSignature -cne $signature -or
        $pending.resultHash -ne (Get-EcosystemFileSha256 -Path $result) -or
        $candidate.status -ne 'validation-pending' -or $candidate.failureSignature -cne $signature -or
        $candidate.repairOwner -ne 'ecosystem_recovery' -or $candidate.requiresUserInput -ne $false -or
        $candidate.routeAgentId -or !$candidate.validation.Count) { throw 'No matching failed host validation.' }
    $source = & (Join-Path $PSScriptRoot 'Get-EcosystemSourceFingerprint.ps1')
    if ($source.Dirty -or $source.Revision -cne $Request.sourceRevision) { throw 'Expected a clean, pinned ecosystem revision.' }
    @{agent=$current.Failure.agentId; failurePath=$current.Path; fingerprint=$source.Fingerprint
      evidenceHash=(@($log,$result,$checkpoint,$current.Path,(Join-Path $Folder 'task.json')) | ForEach-Object { Get-EcosystemFileSha256 -Path $_ }) -join ':'}
}

function Invoke-OwnerValidation {
    param($Folder, $OwnerPath, $Context)
    $state = Read-Ownership $OwnerPath
    $active = $state.active
    if ($state.owner -ne 'ecosystem' -or $state.status -ne 'running' -or $state.workerPid -ne $PID -or
        !(Test-WorkerProcess $state) -or $active.action -ne 'revalidate' -or !$state.receipts.Contains($active.key) -or
        $state.taskId -cne $Context.TaskId -or $state.pending.Count -or
        (Get-OrchestrationView $Folder $state '').questions.Count) { throw 'Expected an authorized validation worker.' }
    $request = $active.validation
    $argsForLaunch = @{TaskId=$Context.TaskId;HostConfigPath=$Context.ConfigPath;CodexHome=$Context.CodexHome}
    $bound = & (Join-Path $PSScriptRoot 'Resolve-TaskLaunchConfig.ps1') @argsForLaunch
    $config = $bound.Config
    $policy = $config.health.automaticRecovery
    $workspace = Resolve-EcosystemPath -Value $policy.workspace -Config $config -CodexHome $Context.CodexHome
    if (!$config.health.enabled -or [IO.Path]::GetFullPath($workspace) -ne [IO.Path]::GetFullPath((Get-EcosystemRoot))) {
        throw 'Expected the installed ecosystem workspace.'
    }
    foreach ($repository in $config.repositories) {
        $product = Resolve-EcosystemPath -Value $repository.localWorkspace -Config $config -CodexHome $Context.CodexHome
        if (Test-EcosystemRootInsideProductWorkspace -Left $workspace -Right $product) { throw 'Unexpected product overlap.' }
    }
    $profileHash = Get-EcosystemFileSha256 -Path $bound.ConfigPath
    $taskFile = Join-Path $Folder 'task.json'
    $snapshot = Read-TaskStateWithRetry -Path $taskFile
    $before = Get-ValidationCandidate $Folder (Read-Ownership $taskFile) $request $config $Context.CodexHome
    if ($before.agent -ne $active.target -or $before.evidenceHash -ne $request.evidenceHash) { throw 'Validation evidence changed.' }

    # Reserve once, including across worker crashes and repeated operator requests.
    $path = Join-Path $Folder ("health-validation-" + $request.attemptId + '.json')
    $receipt = [ordered]@{taskId=$state.taskId;requestId=$active.key;taskRevision=$request.taskRevision
        agentId=$before.agent;failureSignature=$request.failureSignature;attemptId=$request.attemptId
        commit=$request.sourceRevision;fingerprint=$before.fingerprint;status='running';startedAtUtc=[datetime]::UtcNow.ToString('o')}
    $stream = [IO.File]::Open($path, 'CreateNew', 'Write', 'None')
    try {
        $bytes = [Text.Encoding]::UTF8.GetBytes(($receipt | ConvertTo-Json -Compress))
        $stream.Write($bytes,0,$bytes.Length)
    } finally { $stream.Dispose() }
    try {
        $report = @(& (Join-Path $PSScriptRoot 'Test-AgentEcosystem.ps1') -ConfigPath $bound.ConfigPath -CodexHome $Context.CodexHome)
        if ($report.Count -ne 1 -or $report[0].Passed -ne $true -or !$report[0].Checks.Count -or
            @($report[0].Checks | Where-Object Status -ne 'passed').Count) { throw 'Full ecosystem validation failed.' }
        $latest = Read-Ownership $OwnerPath
        $resolved = & (Join-Path $PSScriptRoot 'Resolve-TaskLaunchConfig.ps1') @argsForLaunch
        $after = Get-ValidationCandidate $Folder (Read-Ownership $taskFile) $request $resolved.Config $Context.CodexHome
        if ($latest.workerPid -ne $PID -or $latest.status -ne 'running' -or $latest.owner -ne 'ecosystem' -or
            $latest.active.key -ne $active.key -or $latest.version -ne $state.version -or $latest.pending.Count -or
            $after.fingerprint -ne $before.fingerprint -or $after.evidenceHash -ne $before.evidenceHash -or
            $resolved.ConfigPath -ne $bound.ConfigPath -or (Get-EcosystemFileSha256 -Path $resolved.ConfigPath) -ne $profileHash -or
            (Get-OrchestrationView $Folder $latest '').questions.Count) { throw 'Validation was superseded.' }
        $receipt['checksPassed'] = $report[0].Checks.Count
        $receipt['completedAtUtc'] = [datetime]::UtcNow.ToString('o')
        $receipt.status = 'repaired'
        Save-Ownership $path $receipt
        $update = & (Join-Path $PSScriptRoot 'Set-AgentTaskStatus.ps1') -ExpectedTaskState $snapshot -TaskId $state.taskId -AgentId health_check -AgentStatus completed -Stage health_recovered -Message "Host revalidation passed all $($receipt.checksPassed) checks." -ConfigPath $bound.ConfigPath -CodexHome $Context.CodexHome
        if ($update.Status -eq 'task-changed') { throw 'Task changed during validation.' }
        @{FailurePath=$before.failurePath; RecoveryEvidencePath=$path}
    } catch {
        $receipt.status='failed'
        $receipt['completedAtUtc']=[datetime]::UtcNow.ToString('o')
        Save-Ownership $path $receipt
        throw
    }
}