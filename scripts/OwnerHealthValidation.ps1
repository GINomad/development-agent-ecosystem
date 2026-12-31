# A host diagnosis has no failed product role to retry. Publication can fail
# after the tests pass if another commit reaches the remote branch first.
function Get-HostPublicationFailure {
    param($Folder, $Document, $End)
    $reason = 'The validated repair does not fast-forward the current remote base branch.'
    if (!$End.PSObject.Properties['error'] -or $End.error -cne $reason -or $Document.status -notin 'failed','interrupted' -or
        $Document.agentStatuses.health_check.message -cne $reason -or
        $Document.agentStatuses.orchestrator.status -ne 'completed' -or
        @($Document.agentStatuses.Keys | Where-Object {
            $_ -ne 'health_check' -and $Document.agentStatuses[$_].status -in 'failed','waiting','running'
        }).Count) { return }

    # Only the matching superseded wrapper may follow this exact diagnosis.
    # Do not search past newer failures or revive an unrelated role attempt.
    $files = @(Get-ChildItem -LiteralPath $Folder -File -Filter 'agent-failure-*.json' |
        Sort-Object Name -Descending | Select-Object -First 2)
    $diagnosisPath = Join-Path $Folder 'health-check-result.json'
    if ($files.Count -ne 2) { return }
    foreach ($path in $files[0].FullName, $files[1].FullName, $diagnosisPath) {
        if (!(Test-Path -LiteralPath $path -PathType Leaf) -or
            (Get-Item -LiteralPath $path).Attributes -band [IO.FileAttributes]::ReparsePoint) { return }
    }
    $wrapper = Read-Ownership $files[0].FullName
    $failure = Read-Ownership $files[1].FullName
    $diagnosis = Read-Ownership $diagnosisPath
    if ($wrapper.taskId -cne $Document.taskId -or $wrapper.agentId -ne 'health_check' -or
        $wrapper.stage -ne 'failed' -or $wrapper.disposition -ne 'stale-superseded' -or
        $wrapper.summary -cne $reason -or [datetimeoffset]$wrapper.occurredAtUtc -lt [datetimeoffset]$End.timestampUtc -or
        $failure.taskId -cne $Document.taskId -or $failure.agentId -ne 'workflow_host' -or
        $failure.stage -ne 'health_diagnosis_recovery' -or $failure.disposition -ne 'active' -or
        !$failure.executionRunId -or $failure.executionRunId -cne $wrapper.executionRunId -or
        !$failure.executionAttemptId -or $failure.executionAttemptId -cne $wrapper.executionAttemptId -or
        $diagnosis.taskId -cne $Document.taskId -or $diagnosis.status -ne 'diagnosed' -or
        $diagnosis.affectedAgent -ne 'workflow_host' -or $diagnosis.repairOwner -ne 'ecosystem_recovery' -or
        $diagnosis.requiresUserInput -ne $false -or $diagnosis.routeAgentId -or
        "health-diagnosis-sha256:$(Get-EcosystemFileSha256 -Path $diagnosisPath)" -notin $failure.evidence -or
        "health-diagnosis-signature:$($diagnosis.failureSignature)" -notin $failure.evidence) { return }
    @{Failure=$failure; Path=$files[1].FullName; ExtraEvidence=@($files[0].FullName,$diagnosisPath)}
}

# The scheduler prepares a normal command. Admission under the owner lock
# checks the task again and reserves the same attempt as a manual request.
function Get-AutomaticValidationRequest {
    param($Folder, $Document, $Owner, $Config)
    $policy = $Config.health.automaticRecovery
    if (!$Config.health.enabled -or !$policy.enabled -or !$policy.revalidateInstalledRepair -or
        !$policy.targetedResume.enabled -or !$policy.targetedResume.requireSuccessfulRepair -or
        $Document.agentStatuses.health_check.status -ne 'failed' -or
        $Document.status -notin 'failed','interrupted' -or
        (Get-OrchestrationView $Folder $Owner '').questions.Count) { return }
    $path = Join-Path $Folder 'health-validation-pending.json'
    if (!(Test-Path -LiteralPath $path -PathType Leaf) -or
        (Get-Item -LiteralPath $path).Attributes -band [IO.FileAttributes]::ReparsePoint) { return }
    $pending = Read-Ownership $path
    $id = $pending.attemptId
    if ($id -cnotmatch '^[a-f0-9]{32}$' -or $Owner['lastValidationAttempt'] -eq $id -or
        (Test-Path -LiteralPath (Join-Path $Folder "health-validation-$id.json"))) { return }
    $source = & (Join-Path $PSScriptRoot 'Get-EcosystemSourceFingerprint.ps1')
    if ($source.Dirty -or $source.Fingerprint -cne $pending['fingerprint']) { return }
    @{action='revalidate'; decision='automatic-installed-repair'; taskId=$Document.taskId
      version=$Owner.version; requestId="auto-revalidate-$id"; attemptId=$id
      taskRevision=$Document.revision; failureSignature=$pending.failureSignature; sourceRevision=$source.Revision}
}

# Host-only validation of an installed repair. This never launches a repair model.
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
    $current = Get-CurrentHostFailure $Folder $Document
    $extra = @()
    if ($current) {
        $agent = $current.Failure.agentId
        if ($agent -notin $Policy.targetedResume.allowedAgentIds) { throw 'Failure changed.' }
    } else {
        $current = Get-HostPublicationFailure $Folder $Document $end
        if (!$current) { throw 'Failure changed.' }
        $agent = 'health_check'
        $extra = $current.ExtraEvidence
    }
    if ($current.Failure.failureSignature -cne $signature) { throw 'Failure changed.' }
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
    if ($Request['decision'] -ceq 'automatic-installed-repair' -and
        (!$policy.revalidateInstalledRepair -or $source.Fingerprint -cne $pending['fingerprint'])) {
        throw 'Automatic validation requires the exact installed repair.'
    }
    # A host upgrade can supersede an in-flight check. Keep its failure
    # intact and bind any explicit check of the new code to that receipt.
    $receiptName = "health-validation-$id.json"
    $priorRequest = $null
    if ($Request['decision'] -ceq 'validate-updated-repair') {
        $priorPath = Join-Path $Folder $receiptName
        if (!(Test-Path -LiteralPath $priorPath -PathType Leaf) -or
            (Get-Item -LiteralPath $priorPath).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Missing prior validation.' }
        $prior = Read-Ownership $priorPath
        if ($prior.status -cne 'failed' -or $prior.taskId -cne $Document.taskId -or
            $prior.taskRevision -ne $Document.revision -or $prior.agentId -cne $agent -or
            $prior.failureSignature -cne $signature -or $prior.attemptId -cne $id -or !$prior.requestId -or
            !$prior.startedAtUtc -or !$prior.completedAtUtc -or
            [datetimeoffset]$prior.startedAtUtc -lt [datetimeoffset]$end.timestampUtc -or
            [datetimeoffset]$prior.completedAtUtc -lt [datetimeoffset]$prior.startedAtUtc -or
            $prior.commit -cnotmatch '^[a-f0-9]{40}$' -or $prior.commit -cne $Request['previousRevision'] -or
            $prior.commit -eq $source.Revision -or $prior.fingerprint -cnotmatch '^[a-f0-9]{64}$' -or
            $prior.fingerprint -eq $source.Fingerprint) { throw 'Expected a failed check of a different host version.' }
        $extra += $priorPath
        $priorRequest = $prior.requestId
        $receiptName = "health-validation-$id-updated.json"
    }
    $evidence = @($log,$result,$checkpoint,$current.Path,(Join-Path $Folder 'task.json')) + $extra
    @{agent=$agent; failurePath=$current.Path; fingerprint=$source.Fingerprint;receiptName=$receiptName;priorRequest=$priorRequest
      evidenceHash=($evidence | ForEach-Object { Get-EcosystemFileSha256 -Path $_ }) -join ':'}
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
    $path = Join-Path $Folder $before.receiptName
    $receipt = [ordered]@{taskId=$state.taskId;requestId=$active.key;taskRevision=$request.taskRevision
        agentId=$before.agent;failureSignature=$request.failureSignature;attemptId=$request.attemptId
        automatic=($request['decision'] -ceq 'automatic-installed-repair')
        commit=$request.sourceRevision;fingerprint=$before.fingerprint;status='running';startedAtUtc=[datetime]::UtcNow.ToString('o')}
    if ($before.priorRequest) { $receipt['previousRevision'] = $request.previousRevision }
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
