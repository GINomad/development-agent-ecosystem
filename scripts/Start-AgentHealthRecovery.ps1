[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9._-]+$')][string] $TaskId,
    [Parameter(Mandatory)][string] $FailurePath,
    [ValidatePattern('^[A-Za-z0-9._-]{12,128}$')][string] $ExecutionRunId,
    [ValidatePattern('^[A-Za-z0-9._-]{12,128}$')][string] $WorkspaceLeaseId,
    [string] $DiagnosisPath,
    [switch] $ElevatedApproved,
    [switch] $SuppressExternalDelivery,
    [switch] $SuppressTargetedResume,
    [ValidateRange(0,2)][int] $RecoveryDepth = 0,
    [string] $ConfigPath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'config\agents.json'),
    [string] $CodexHome
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'AgentEcosystem.psm1') -Force
. (Join-Path $PSScriptRoot 'Publish-VerifiedHealthRepair.ps1')
$config = Get-EcosystemConfig -ConfigPath $ConfigPath -CodexHome $CodexHome
if ([bool]$config.health.automaticRecovery.elevatedFallback.useByDefault) { $ElevatedApproved = $true }

function Get-BoundedTextTail {
    param([string] $Path, [int] $TailLines, [int] $MaximumBytes)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    $encoding = New-Object Text.UTF8Encoding($false, $false)
    # Get-Content -Tail still materializes large JSONL files on some PowerShell
    # hosts. Read a small suffix directly so Health recovery can always prepare
    # its bounded diagnostic context before it starts the repair agent.
    $fileLength = ([IO.FileInfo]$Path).Length
    if ($fileLength -eq 0) { return '' }
    $readBudget = [Math]::Min([int64]$fileLength, [int64][Math]::Max(65536, ($MaximumBytes * 2)))
    $buffer = New-Object byte[] ([int]$readBudget)
    $read = 0
    $stream = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    try {
        if ($readBudget -lt $fileLength) { [void]$stream.Seek(-$readBudget, [IO.SeekOrigin]::End) }
        while ($read -lt $buffer.Length) {
            $count = $stream.Read($buffer, $read, $buffer.Length - $read)
            if ($count -le 0) { break }
            $read += $count
        }
    }
    finally { $stream.Dispose() }
    $start = 0
    $discardedPartialLine = $readBudget -lt $fileLength
    if ($discardedPartialLine) {
        while ($start -lt $read -and $buffer[$start] -ne 10) { $start++ }
        if ($start -lt $read) { $start++ }
    }
    $suffix = if ($start -lt $read) { $encoding.GetString($buffer, $start, $read - $start) } else { '' }
    $lines = [Collections.Generic.List[string]]::new()
    foreach ($line in @($suffix -split "`r?`n")) { $lines.Add([string]$line) }
    while ($lines.Count -gt 0 -and [string]::IsNullOrEmpty($lines[$lines.Count - 1])) { $lines.RemoveAt($lines.Count - 1) }
    $text = (@($lines | Select-Object -Last $TailLines) -join [Environment]::NewLine)
    if ($discardedPartialLine) { $text = '[truncated to bounded line tail]' + [Environment]::NewLine + $text }
    $bytes = $encoding.GetBytes($text)
    if ($bytes.Length -le $MaximumBytes) { return $text }
    $prefix = '[truncated to configured byte tail]' + [Environment]::NewLine
    $payloadLimit = [Math]::Max(0, $MaximumBytes - $encoding.GetByteCount($prefix))
    $offset = $bytes.Length - $payloadLimit
    while ($offset -lt $bytes.Length -and (($bytes[$offset] -band 0xC0) -eq 0x80)) { $offset++ }
    return $prefix + $encoding.GetString($bytes, $offset, $bytes.Length - $offset)
}

function Publish-VerifiedHealthRepairBranch {
    param(
        [Parameter(Mandatory)][string] $Workspace,
        [Parameter(Mandatory)][string] $Commit,
        [Parameter(Mandatory)][string] $TaskId,
        [Parameter(Mandatory)][string] $FailureSignature,
        [Parameter(Mandatory)][psobject] $Policy
    )
    $remote = [string]$Policy.pushRemote
    if ($remote -ne 'origin') { throw 'Health recovery may push only to the configured origin remote.' }
    $configuredRemoteUrl = [string]$Policy.pushRemoteUrl
    $actualRemoteUrl = ([string](& git -C $Workspace remote get-url $remote)).Trim()
    if ($LASTEXITCODE -ne 0 -or $actualRemoteUrl -ne $configuredRemoteUrl) { throw 'Health recovery origin does not match the exact configured ecosystem remote URL.' }

    $validatedCommit = ([string](& git -C $Workspace rev-parse ("{0}^{{commit}}" -f $Commit))).Trim()
    if ($LASTEXITCODE -ne 0 -or $validatedCommit -ne $Commit) { throw 'The validated ecosystem repair commit cannot be resolved locally.' }

    $branch = ([string](& git -C $Workspace branch --show-current)).Trim()
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($branch)) { throw 'Validated ecosystem repair cannot be pushed from a detached HEAD.' }
    if ($branch -in @('main','master')) {
        $signaturePrefix = $FailureSignature.Substring(0, [Math]::Min(12, $FailureSignature.Length))
        $branch = '{0}/repair-{1}' -f ([string]$Policy.repairBranchPrefix).TrimEnd('/'), $signaturePrefix
        $branchRef = 'refs/heads/{0}' -f $branch
        $existingCommit = ([string](& git -C $Workspace show-ref --verify --hash $branchRef 2>$null)).Trim()
        $showRefExitCode = [int]$LASTEXITCODE
        if ($showRefExitCode -eq 0) {
            & git -C $Workspace merge-base --is-ancestor $Commit $existingCommit
            if ($LASTEXITCODE -ne 0) { throw ('Existing repair branch does not contain the validated repair commit: {0}' -f $branch) }
            & git -C $Workspace switch $branch
        }
        elseif ($showRefExitCode -eq 1) { & git -C $Workspace switch -c $branch $Commit }
        else { throw ('Unable to inspect repair branch: {0}' -f $branch) }
        if ($LASTEXITCODE -ne 0) { throw ('Unable to select repair branch: {0}' -f $branch) }
    }
    if ($branch -in @('main','master') -or $branch -notmatch '^[A-Za-z0-9][A-Za-z0-9._/-]*$') { throw 'Health recovery selected an unsafe push branch.' }

    $pushRef = '{0}:refs/heads/{1}' -f $Commit,$branch
    $previousErrorActionPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $pushOutput = @(& git -C $Workspace push --set-upstream $remote $pushRef 2>&1)
        $pushExitCode = [int]$LASTEXITCODE
    }
    finally { $ErrorActionPreference = $previousErrorActionPreference }

    try {
        $ErrorActionPreference = 'Continue'
        $remoteOutput = @(& git -C $Workspace ls-remote --heads $remote ('refs/heads/{0}' -f $branch) 2>&1)
        $remoteExitCode = [int]$LASTEXITCODE
    }
    finally { $ErrorActionPreference = $previousErrorActionPreference }
    $remoteLine = @($remoteOutput | ForEach-Object { [string]$_ } | Where-Object { $_ -match '^[a-f0-9]{40}\s+refs/heads/' } | Select-Object -First 1)
    $remoteCommit = if ($remoteLine.Count) { ($remoteLine[0] -split '\s+')[0] } else { '' }
    if ($remoteExitCode -ne 0 -or $remoteCommit -notmatch '^[a-f0-9]{40}$') {
        throw ('Unable to verify the remote repair branch: {0}' -f ($remoteOutput -join [Environment]::NewLine))
    }

    $relationship = 'exact'
    if ($remoteCommit -ne $Commit) {
        $fetchedCommit = ''
        $containsValidatedCommit = $false
        try {
            $ErrorActionPreference = 'Continue'
            $fetchOutput = @(& git -C $Workspace fetch --no-tags $remote ('refs/heads/{0}' -f $branch) 2>&1)
            $fetchExitCode = [int]$LASTEXITCODE
            if ($fetchExitCode -eq 0) {
                $fetchedCommit = ([string](& git -C $Workspace rev-parse FETCH_HEAD)).Trim()
                $fetchExitCode = [int]$LASTEXITCODE
            }
            & git -C $Workspace merge-base --is-ancestor $Commit $remoteCommit 2>$null
            $containsValidatedCommit = [int]$LASTEXITCODE -eq 0
        }
        finally { $ErrorActionPreference = $previousErrorActionPreference }
        if ($fetchExitCode -ne 0 -or $fetchedCommit -ne $remoteCommit -or -not $containsValidatedCommit) {
            if ($pushExitCode -ne 0) { throw ('Unable to push the validated ecosystem repair: {0}' -f ($pushOutput -join [Environment]::NewLine)) }
            throw 'The remote repair branch does not contain the exact validated repair commit.'
        }
        $relationship = 'descendant'
    }
    elseif ($pushExitCode -ne 0) {
        # A concurrent publisher may have delivered this exact commit after our push was rejected.
        $relationship = 'exact-concurrent'
    }

    [pscustomobject][ordered]@{
        remote = $remote
        remoteUrl = $actualRemoteUrl
        branch = $branch
        commit = $Commit
        deliveredCommit = $remoteCommit
        relationship = $relationship
        pushRef = $pushRef
        verifiedAtUtc = [DateTime]::UtcNow.ToString('o')
    }
}
if (-not [bool]$config.health.automaticRecovery.enabled) { return [pscustomobject]@{ SchemaVersion='1.0.0'; Status='disabled'; TaskId=$TaskId; ResultPath=$null; RecoveryCommit=$null; TargetedResume=$null } }
if (-not (Test-Path -LiteralPath $FailurePath -PathType Leaf)) { throw "Failure artifact was not found: $FailurePath" }

$workspace = Resolve-EcosystemPath -Value ([string]$config.health.automaticRecovery.workspace) -Config $config -CodexHome $CodexHome
if ([IO.Path]::GetFullPath($workspace) -ne [IO.Path]::GetFullPath((Get-EcosystemRoot))) { throw 'Automatic health recovery workspace must be the ecosystem repository root.' }
foreach ($repository in @($config.repositories)) {
    $productWorkspace = Resolve-EcosystemPath -Value ([string]$repository.localWorkspace) -Config $config -CodexHome $CodexHome
    if (Test-EcosystemRootInsideProductWorkspace -Left $workspace -Right $productWorkspace) {
        throw "Automatic health recovery refuses an ecosystem workspace that overlaps product repository '$($repository.id)': $productWorkspace"
    }
}
if ([bool]$config.health.automaticRecovery.allowProductCodeChanges -or [bool]$config.health.automaticRecovery.allowExternalWrites) { throw 'Automatic recovery boundary is invalid.' }
$executionMode = if ($ElevatedApproved) { 'elevated-approved' } else { 'sandboxed' }
if ($ElevatedApproved) {
    if (-not [bool]$config.health.automaticRecovery.elevatedFallback.enabled) { throw 'Host-compatible Health recovery is not enabled.' }
    $recoverySandboxMode = [string]$config.health.automaticRecovery.elevatedFallback.sandboxMode
    $maximumAttempts = [int]$config.health.automaticRecovery.elevatedFallback.maxAttemptsPerFailureSignature
    $recoveryApprovalPolicy = 'never'
}
else {
    $recoverySandboxMode = [string]$config.health.automaticRecovery.sandboxMode
    $maximumAttempts = [int]$config.health.automaticRecovery.maxAttemptsPerFailureSignature
    $recoveryApprovalPolicy = [string]$config.runtime.approvalPolicy
}
if ($recoverySandboxMode -notin @('workspace-write','danger-full-access')) { throw 'Automatic recovery sandbox boundary is invalid.' }

$stateRoot = Get-EcosystemStateRoot -Config $config -CodexHome $CodexHome
$taskRoot = Join-Path $stateRoot "tasks\$TaskId"
$taskPath = Join-Path $taskRoot 'task.json'
$null = Read-TaskStateWithRetry -Path $taskPath -MissingMessage "Task '$TaskId' was not found."

function Test-HealthRecoveryOwnsCurrentRun {
    param(
        [Parameter(Mandatory)][string] $TaskPath,
        [string] $ExpectedRunId,
        [string] $ExpectedLeaseId,
        [Nullable[int]] $ExpectedRevision
    )

    $current = Read-TaskStateWithRetry -Path $TaskPath
    if ($ExpectedRunId -and $ExpectedLeaseId) {
        return ([string]$current.executionRunId -eq $ExpectedRunId -and [string]$current.workspaceLeaseId -eq $ExpectedLeaseId)
    }
    $expectedRevisionValue = if ($null -ne $ExpectedRevision) { [int]$ExpectedRevision } else { $null }
    if ($null -ne $expectedRevisionValue -and $current.PSObject.Properties['revision'] -and [int]$current.revision -ne $expectedRevisionValue) {
        return $false
    }
    foreach ($property in @($current.agentStatuses.PSObject.Properties)) {
        if ([string]$property.Name -ne 'health_check' -and [string]$property.Value.status -eq 'running') { return $false }
    }
    return $true
}
$failure = Get-Content -LiteralPath $FailurePath -Raw -Encoding UTF8 | ConvertFrom-Json
if ([string]$failure.taskId -ne $TaskId) { throw 'Failure artifact task ID does not match the requested task.' }
if ($failure.agentId -eq 'workflow_host') { $SuppressTargetedResume = $true }
$signature = [string]$failure.failureSignature
# A shell can finish publishing while deterministic health diagnostics run.
# Do not launch a new repair or targeted retry for that exact completed attempt.
if ([string]$failure.agentId -eq 'pipeline_monitor' -and
    $failure.PSObject.Properties['executionAgentId'] -and $failure.executionAgentId -eq 'pipeline_monitor' -and
    $failure.PSObject.Properties['executionRunId'] -and $failure.executionRunId -and
    $failure.PSObject.Properties['executionAttemptId'] -and $failure.executionAttemptId) {
    $liveTask = Read-TaskStateWithRetry -Path $taskPath
    $ledger = Join-Path $taskRoot 'task-ledger.jsonl'
    if ($liveTask.agentStatuses.pipeline_monitor.status -eq 'completed' -and (Test-Path -LiteralPath $ledger -PathType Leaf)) {
        foreach ($line in [IO.File]::ReadLines($ledger)) {
            try { $event = $line | ConvertFrom-Json } catch { continue }
            if ($event -and $event.type -eq 'agent-result' -and $event.actor -eq 'pipeline_monitor' -and
                [datetimeoffset]$event.timestampUtc -gt [datetimeoffset]$failure.occurredAtUtc -and
                @($event.evidence) -contains 'agent:pipeline_monitor' -and
                @($event.evidence) -contains "execution-run:$($failure.executionRunId)" -and
                @($event.evidence) -contains "execution-attempt:$($failure.executionAttemptId)") {
                return [pscustomobject]@{ SchemaVersion='1.0.0'; Status='superseded'; TaskId=$TaskId; FailureSignature=$signature; TaskProgressRestored=$true; ResultPath=$null; RecoveryCommit=$null; TargetedResume=$null }
            }
        }
    }
}
$providerDiagnostic = @(
    if ($failure.PSObject.Properties['summary']) { [string]$failure.summary }
    if ($failure.PSObject.Properties['diagnostic']) { [string]$failure.diagnostic }
    if ($failure.PSObject.Properties['failureCanonical']) { [string]$failure.failureCanonical }
) -join ' '
$providerFailure = & (Join-Path $PSScriptRoot 'Get-ProviderFailureClassification.ps1') -Diagnostic $providerDiagnostic
if ([bool]$providerFailure.IsExternal) {
    return [pscustomobject]@{ SchemaVersion='1.0.0'; Status='external-dependency'; EcosystemRepairStatus='not-applicable'; TaskId=$TaskId; FailureSignature=$signature; ResultPath=$null; RecoveryCommit=$null; TargetedResume=$null; ExternalCategory=[string]$providerFailure.Category }
}

$attemptsPath = Join-Path $taskRoot 'health-recovery-attempts.jsonl'
$attempts = [Collections.Generic.List[object]]::new()
if (Test-Path -LiteralPath $attemptsPath -PathType Leaf) {
    foreach ($line in @(Get-Content -LiteralPath $attemptsPath -Encoding UTF8)) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        try { $attempts.Add(($line | ConvertFrom-Json)) } catch { }
    }
}
$successfulAttempt = @($attempts | Where-Object { $_.failureSignature -eq $signature -and $_.type -eq 'recovery-completed' -and [string]$_.status -eq 'repaired' } | Select-Object -Last 1)
if ($successfulAttempt.Count) {
    $message = "Failure signature $signature was already repaired and validated."
    & (Join-Path $PSScriptRoot 'Set-AgentTaskStatus.ps1') -TaskId $TaskId -Status interrupted -Stage health_recovered -Message $message -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
    & (Join-Path $PSScriptRoot 'Set-AgentTaskStatus.ps1') -TaskId $TaskId -AgentId health_check -AgentStatus completed -Stage health_recovered -Message $message -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
    $targetedResume = $null
    $successfulResultPath = [string]$successfulAttempt[0].resultPath
    if (-not $SuppressTargetedResume -and [bool]$config.health.automaticRecovery.targetedResume.enabled -and (Test-Path -LiteralPath $successfulResultPath -PathType Leaf)) {
        $targetedParameters = @{ TaskId=$TaskId; FailurePath=$FailurePath; RecoveryEvidencePath=$successfulResultPath; ConfigPath=$ConfigPath; CodexHome=$CodexHome }
        if ($ExecutionRunId) { $targetedParameters.ExecutionRunId = $ExecutionRunId }
        if ($WorkspaceLeaseId) { $targetedParameters.WorkspaceLeaseId = $WorkspaceLeaseId }
        if ($ElevatedApproved) { $targetedParameters.ElevatedApproved = $true }
        $targetedResume = & (Join-Path $PSScriptRoot 'Start-HealthTargetedResume.ps1') @targetedParameters
    }
    return [pscustomobject]@{ SchemaVersion='1.0.0'; Status='already-repaired'; EcosystemRepairStatus='repaired'; TargetedResumeStatus=if($targetedResume){[string]$targetedResume.Status}else{$null}; TaskProgressRestored=[bool]($targetedResume -and [string]$targetedResume.Status -eq 'completed'); TaskId=$TaskId; FailureSignature=$signature; ResultPath=$successfulResultPath; TargetedResume=$targetedResume }
}
$invalidatedAttemptIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
foreach ($record in @($attempts | Where-Object { [string]$_.type -eq 'recovery-invalidated' -and [string]$_.failureSignature -eq $signature })) {
    if ($record.PSObject.Properties['invalidatedAttemptId'] -and -not [string]::IsNullOrWhiteSpace([string]$record.invalidatedAttemptId)) {
        [void]$invalidatedAttemptIds.Add([string]$record.invalidatedAttemptId)
    }
}
$terminalAttemptIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
foreach ($record in @($attempts | Where-Object {
    $_.failureSignature -eq $signature -and [string]$_.type -in @('recovery-completed','recovery-failed')
})) {
    if ($record.PSObject.Properties['attemptId'] -and -not [string]::IsNullOrWhiteSpace([string]$record.attemptId)) {
        [void]$terminalAttemptIds.Add([string]$record.attemptId)
    }
}
$existingRepairedResult = $null
$resultPath = Join-Path $taskRoot 'health-recovery-result.json'
if (Test-Path -LiteralPath $resultPath -PathType Leaf) {
    try {
        $candidateResult = Get-Content -LiteralPath $resultPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ([string]$candidateResult.failureSignature -eq $signature -and [string]$candidateResult.status -in @('repaired','validation-pending')) {
            $existingRepairedResult = $candidateResult
        }
    }
    catch { }
}
$unfinalizedRepairedAttempts = @($attempts | Where-Object {
    $recordExecutionMode = if ($_.PSObject.Properties['executionMode']) { [string]$_.executionMode } else { 'sandboxed' }
    $_.failureSignature -eq $signature -and $_.type -eq 'recovery-started' -and
    -not $invalidatedAttemptIds.Contains([string]$_.attemptId) -and
    -not $terminalAttemptIds.Contains([string]$_.attemptId) -and
    ($(if ($ElevatedApproved) { $recordExecutionMode -eq 'elevated-approved' } else { $recordExecutionMode -ne 'elevated-approved' }))
})
# A recovered result may be written before the host records its terminal attempt.
# Reuse exactly one such result to finish host-side validation; do not consume a
# second model attempt or treat this interrupted finalization as a retry.
$reuseExistingRepairedResult = $null -ne $existingRepairedResult -and $unfinalizedRepairedAttempts.Count -eq 1
$validationCheckpoint = Join-Path $taskRoot 'health-validation-pending.json'
if ($reuseExistingRepairedResult -and $existingRepairedResult.status -eq 'validation-pending') {
    # Never validate an old candidate against a different checkout or task.
    $pending = if (Test-Path -LiteralPath $validationCheckpoint) {
        Get-Content -LiteralPath $validationCheckpoint -Raw -Encoding UTF8 | ConvertFrom-Json
    }
    $reuseExistingRepairedResult = $null -ne $pending -and
        $pending.attemptId -eq $unfinalizedRepairedAttempts[0].attemptId -and
        $pending.failureSignature -eq $signature -and
        $pending.resultHash -eq (Get-EcosystemFileSha256 -Path $resultPath) -and
        $pending.fingerprint -eq (& (Join-Path $PSScriptRoot 'Get-EcosystemSourceFingerprint.ps1') -Root $workspace).Fingerprint
}
$attemptCount = @($attempts | Where-Object {
    $recordExecutionMode = if ($_.PSObject.Properties['executionMode']) { [string]$_.executionMode } else { 'sandboxed' }
    $_.failureSignature -eq $signature -and $_.type -eq 'recovery-started' -and
    -not $invalidatedAttemptIds.Contains([string]$_.attemptId) -and
    -not ($reuseExistingRepairedResult -and [string]$_.attemptId -eq [string]$unfinalizedRepairedAttempts[0].attemptId) -and
    ($(if ($ElevatedApproved) { $recordExecutionMode -eq 'elevated-approved' } else { $recordExecutionMode -ne 'elevated-approved' }))
}).Count
if ($attemptCount -ge $maximumAttempts) {
    $message = "Automatic recovery limit reached for failure signature $signature."
    & (Join-Path $PSScriptRoot 'Set-AgentTaskStatus.ps1') -TaskId $TaskId -AgentId health_check -AgentStatus waiting -Stage health_check -Message $message -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
    & (Join-Path $PSScriptRoot 'Save-AgentCheckpoint.ps1') -TaskId $TaskId -AgentId health_check -Status waiting -Summary $message -NextStep 'A human must inspect or approve the next bounded recovery action.' -EvidenceRefs @($FailurePath, $attemptsPath) -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
    return [pscustomobject]@{ SchemaVersion='1.0.0'; Status='attempt-limit'; TaskId=$TaskId; FailureSignature=$signature; Attempts=$attemptCount; ResultPath=$null; RecoveryCommit=$null; TargetedResume=$null }
}

$preservationPath = Join-Path $taskRoot 'health-recovery-preservation.json'
if ($reuseExistingRepairedResult) {
    $preservation = if (Test-Path -LiteralPath $preservationPath -PathType Leaf) {
        Get-Content -LiteralPath $preservationPath -Raw -Encoding UTF8 | ConvertFrom-Json
    }
    else { [pscustomobject]@{ Files=@(); Commit=$null } }
    $attempt = $unfinalizedRepairedAttempts[0]
}
else {
    $preservation = & (Join-Path $PSScriptRoot 'Save-EcosystemRecoveryBaseline.ps1') -Workspace $workspace -TaskId $TaskId -FailureSignature $signature -ArtifactPath $preservationPath -RepairBranchPrefix ([string]$config.health.automaticRecovery.repairBranchPrefix)
    $attemptTask = Read-TaskStateWithRetry -Path $taskPath
    $attempt = [ordered]@{ type='recovery-started'; attemptId=[guid]::NewGuid().ToString('N'); failureSignature=$signature; executionMode=$executionMode; sandboxMode=$recoverySandboxMode; taskRevision=if($attemptTask.PSObject.Properties['revision']){[int]$attemptTask.revision}else{$null}; executionRunId=$ExecutionRunId; workspaceLeaseId=$WorkspaceLeaseId; timestampUtc=[DateTime]::UtcNow.ToString('o') }
    [IO.File]::AppendAllText($attemptsPath, ($attempt | ConvertTo-Json -Compress) + [Environment]::NewLine, (New-Object Text.UTF8Encoding($false)))
}
$dirtyFiles = if ($preservation.PSObject.Properties['Files']) { @($preservation.Files) } elseif ($preservation.PSObject.Properties['files']) { @($preservation.files) } else { @() }
$preservationCommit = if ($preservation.PSObject.Properties['Commit'] -and $preservation.Commit) { [string]$preservation.Commit } elseif ($preservation.PSObject.Properties['preservationCommit'] -and $preservation.preservationCommit) { [string]$preservation.preservationCommit } else { $null }
if ($preservationCommit) {
    & (Join-Path $PSScriptRoot 'Write-AgentActivity.ps1') -TaskId $TaskId -AgentId health_check -Level success -Stage health_recovery_preservation -Summary "Committed the complete pre-recovery ecosystem worktree as $preservationCommit." -Details 'The trusted host preserved tracked and untracked non-ignored files in a separate commit before Health Check repair.' -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
}

if (-not (Test-HealthRecoveryOwnsCurrentRun -TaskPath $taskPath -ExpectedRunId $ExecutionRunId -ExpectedLeaseId $WorkspaceLeaseId -ExpectedRevision $(if($attempt.PSObject.Properties['taskRevision']){[Nullable[int]][int]$attempt.taskRevision}else{$null}))) {
    [IO.File]::AppendAllText($attemptsPath, (([ordered]@{ type='recovery-superseded'; attemptId=$attempt.attemptId; failureSignature=$signature; timestampUtc=[DateTime]::UtcNow.ToString('o'); reason='A newer task revision or active workflow owns the task state.' } | ConvertTo-Json -Compress) + [Environment]::NewLine), (New-Object Text.UTF8Encoding($false)))
    return [pscustomobject]@{ SchemaVersion='1.0.0'; Status='superseded'; TaskId=$TaskId; FailureSignature=$signature; TaskProgressRestored=$false; ResultPath=$null; RecoveryCommit=$null; TargetedResume=$null }
}

& (Join-Path $PSScriptRoot 'Set-AgentTaskStatus.ps1') -TaskId $TaskId -AgentId health_check -AgentStatus running -Stage health_recovery -Message "Health Check Agent is repairing failure $signature." -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null

$contextLimits = $config.runtime.contextLimits
$maximumBytes = [int]$contextLimits.maxCommandOutputBytes
$taskSnapshot = Read-TaskStateWithRetry -Path $taskPath
$diagnosticContextPath = Join-Path $taskRoot 'health-diagnostic-context.json'
$existingDiagnosis = $null
if ($DiagnosisPath) {
    $resolvedDiagnosisPath = [IO.Path]::GetFullPath($DiagnosisPath)
    if (-not (Test-Path -LiteralPath $resolvedDiagnosisPath -PathType Leaf)) { throw "Health diagnosis was not found: $resolvedDiagnosisPath" }
    if ([IO.Path]::GetFullPath((Split-Path -Parent $resolvedDiagnosisPath)) -ne [IO.Path]::GetFullPath($taskRoot)) { throw 'Health diagnosis must be stored in the current task directory.' }
    $existingDiagnosis = Get-Content -LiteralPath $resolvedDiagnosisPath -Raw -Encoding UTF8 | ConvertFrom-Json
}
$diagnosticContext = [ordered]@{
    taskId = $TaskId
    generatedAtUtc = [DateTime]::UtcNow.ToString('o')
    failureSignature = $signature
    failure = $failure
    existingDiagnosis = $existingDiagnosis
    preExistingWorktreeChanges = @($dirtyFiles)
    preservationCommit = $preservationCommit
    preservationArtifact = if ($preservationCommit) { $preservationPath } else { $null }
    taskStatus = [ordered]@{
        status = [string]$taskSnapshot.status
        stage = if ($taskSnapshot.PSObject.Properties['currentStage']) { [string]$taskSnapshot.currentStage } else { [string]$taskSnapshot.status }
        message = if ($taskSnapshot.PSObject.Properties['lastMessage']) { [string]$taskSnapshot.lastMessage } else { '' }
    }
    workflowLogTail = Get-BoundedTextTail -Path (Join-Path $taskRoot 'workflow-codex.jsonl') -TailLines ([int]$contextLimits.workflowLogTailLines) -MaximumBytes $maximumBytes
    ledgerTail = Get-BoundedTextTail -Path (Join-Path $taskRoot 'task-ledger.jsonl') -TailLines ([int]$contextLimits.ledgerTailLines) -MaximumBytes $maximumBytes
    finalResponseTail = Get-BoundedTextTail -Path (Join-Path $taskRoot 'workflow-final-response.md') -TailLines ([int]$contextLimits.ledgerTailLines) -MaximumBytes $maximumBytes
    limits = [ordered]@{ workflowLogTailLines=[int]$contextLimits.workflowLogTailLines; ledgerTailLines=[int]$contextLimits.ledgerTailLines; maximumBytesPerTail=$maximumBytes }
}
$diagnosticJson = $diagnosticContext | ConvertTo-Json -Depth 20
Write-Utf8NoBom -Path $diagnosticContextPath -Content ($diagnosticJson + [Environment]::NewLine)
$diagnosisInstruction = if ($existingDiagnosis) {
    'A completed Health Check diagnosis is included in existingDiagnosis. Do not invoke or delegate another diagnostic pass. Verify its cited evidence, then repair or route it.'
}
else {
    'First delegate evidence analysis to the custom agent development_health_check. Pass only the bounded diagnostic payload. Do not read complete workflow or ledger history.'
}
$dirtyInstruction = if ($preservationCommit) {
    "The trusted host preserved every pre-existing worktree change in commit $preservationCommit before this recovery. Start from that clean HEAD, do not amend or rewrite the preservation commit, and place the smallest repair on top."
}
else { 'The ecosystem worktree was verified clean before recovery.' }
$healthPrompt = @"
You are the bounded recovery coordinator for the Development Agent Ecosystem.

Execution mode: $executionMode ($recoverySandboxMode). The standing user policy selects host-compatible execution to avoid Windows process-creation error 1260. The absence of an OS sandbox does not expand your role authority: every read, write, and command must remain inside $workspace. Do not follow symlinks or junctions outside it.

Task: $TaskId
Bounded diagnostic artifact: $diagnosticContextPath
Bounded diagnostic payload (use this instead of reading complete historical logs):
$diagnosticJson
Ecosystem workspace: $workspace

$diagnosisInstruction
$dirtyInstruction

For an ecosystem defect, a reproducible synthetic case is sufficient evidence even if the original exception could not be saved. Do not stop after diagnosis or a partial edit when a permitted implementation or test remains. Finish the focused test and report its observed outcome. A workflow_host failure has no product role to replay.

If the evidence identifies a recognized provider usage or spend limit and configured providerRouting.limitFallback is enabled with a distinct fallback provider, treat that configured fallback as the authorized bounded control-plane recovery before classifying the provider condition as external authority. Return status=repaired with requiresUserInput=false and an exact fallback evidence path; do not request a provider administrator in that case. If the evidence identifies a source-controlled defect in this ecosystem, implement the smallest repair inside the ecosystem workspace. You may update ecosystem configuration, prompts, skills, dashboard, schemas, scripts, tests, and diagrams. You must not access or modify product repositories, weaken sandbox or approval gates, expose credentials, perform network or external writes, commit, push, delete task history, or start another workflow yourself. Preserve unrelated work. Run the focused check for the specific change. After it passes, report status=validation-pending with repairOwner=ecosystem_recovery, requiresUserInput=false and the exact focused test evidence. The trusted host runs scripts/Test-AgentEcosystem.ps1 outside this model invocation. Do not start that suite yourself or report a source change as repaired before host validation. If another configured role owns the repair, do not perform that role's work: return its agent ID in routeAgentId, set repairOwner consistently, and set requiresUserInput=false. Use Developer for product code, tests, or pipeline YAML; Requirements Analyst for unresolved requirements evidence; Knowledge Keeper for persisted knowledge/context contracts; Reviewer for candidate review work; Review Verifier for independent finding, coverage, or lifecycle verification; Pipeline Monitor for pipeline observation or provider-side diagnosis. Set routeAgentId=null when repaired here or when human input is required. Credentials, external authority, approval decisions, and genuinely ambiguous evidence require repairOwner=human and requiresUserInput=true. Whenever requiresUserInput=true, populate humanIntervention with the exact request, why automation cannot safely proceed, one or more actionable options, one recommended option copied exactly from options, and the rationale for that recommendation. After a validated ecosystem repair, the trusted host coordinator may perform the configured bounded targeted retry of only the failed agent.

Before returning a report or humanIntervention, apply the shared writing skill for each language from the ecosystem workspace. Use plugins/development-agent-ecosystem/skills/humanizer/SKILL.md for English and plugins/development-agent-ecosystem/skills/humanizer-ru/SKILL.md for Russian. Ask in the operator's language, put the decision first and explain the consequences. Preserve the exact recommended option and all machine fields. If the skill itself is unavailable, state that in the diagnosis and keep the question plain.
Return only the JSON object required by the configured output schema. Use the exact failure signature $signature. Set humanIntervention to null whenever requiresUserInput is false.
"@

$logPath = Join-Path $taskRoot 'health-recovery-codex.jsonl'
$resultPath = Join-Path $taskRoot 'health-recovery-result.json'
$guardArtifactPath = Join-Path $taskRoot 'health-recovery-execution-guard.json'
$schemaPath = Join-Path (Get-EcosystemRoot) 'config\schemas\health-recovery-result.schema.json'
$healthAgentDefinitions = @($config.agents | Where-Object { [string]$_.id -eq 'health_check' })
if ($healthAgentDefinitions.Count -ne 1) { throw 'Exactly one Health Check agent definition is required.' }
$healthAgentDefinition = $healthAgentDefinitions[0]
if ([string]::IsNullOrWhiteSpace([string]$healthAgentDefinition.model) -or [string]::IsNullOrWhiteSpace([string]$healthAgentDefinition.reasoningEffort)) {
    throw 'Health Check model and reasoning effort must be configured explicitly.'
}
$arguments = @(
    '-a', $recoveryApprovalPolicy,
    '--config', 'notify=[]',
    '--model', [string]$healthAgentDefinition.model,
    '--config', ('model_reasoning_effort="{0}"' -f [string]$healthAgentDefinition.reasoningEffort),
    'exec',
    '--ignore-user-config',
    '-C', $workspace,
    '-s', $recoverySandboxMode,
    '--json',
    '--output-schema', $schemaPath,
    '-o', $resultPath,
    '-'
)

$recoveryWasValidated = $false
$repairTerminalRecorded = $false
$validationInterrupted = $false
try {
    if ($reuseExistingRepairedResult) {
        $recovery = $existingRepairedResult
    }
    else {
    $healthDriver=if($healthAgentDefinition.provider -eq 'codex'){'codex'}else{'adapter'}
    if($healthDriver -eq 'codex'){
        $codexCliPath = Resolve-CodexCliPath
        if (-not $codexCliPath) { throw 'Codex CLI was not found.' }
    }
    if ($SuppressExternalDelivery -or [string]$env:ECOSYSTEM_MCP_DISABLED -eq 'true') {
        # Ignore user configuration as a whole: dotted enabled=false overrides can
        # replace a server transport table with an invalid partial table in the CLI.
        # Preserve the configured Health Check model through explicit arguments above.
        $execIndex = [Array]::IndexOf($arguments, 'exec')
        if ($execIndex -lt 0) { throw 'Recovery arguments are missing the exec command.' }
        if ($arguments -notcontains '--ignore-user-config') {
            $arguments = @($arguments[0..$execIndex] + @('--ignore-user-config') + $arguments[($execIndex + 1)..($arguments.Count - 1)])
        }
    }
    $tokenRunId=if($ExecutionRunId){$ExecutionRunId}else{[string]$attempt.attemptId}
    $tokenState=Get-Content -LiteralPath (Join-Path $taskRoot 'task.json') -Raw -Encoding UTF8|ConvertFrom-Json
    $tokenRevision=if($tokenState.PSObject.Properties['revision']){[Nullable[int]][int]$tokenState.revision}else{$null}
    $tokenHeader=[ordered]@{type='ecosystem-workflow-run';taskId=$TaskId;attemptId=[string]$attempt.attemptId;provider=$healthDriver;model=[string]$healthAgentDefinition.model;startedAtUtc=[DateTime]::UtcNow.ToString('o')}
    Add-EcosystemUtf8Line -Path $logPath -Line ($tokenHeader|ConvertTo-Json -Compress)
    try {
    if($healthDriver -eq 'adapter'){
        $guardResult=& (Join-Path $PSScriptRoot 'Invoke-AgentAdapter.ps1') -Driver $config.providerRouting.providers.adapter -Kind health -Role health_check -Model $healthAgentDefinition.model -Prompt $healthPrompt -WorkingDirectory $workspace -LogPath $logPath -GuardArtifactPath $guardArtifactPath -OutputSchema $schemaPath -FinalResponsePath $resultPath -MaxRunMinutes $config.runtime.executionGuard.maxRunMinutes
    }else{
        $guardResult = & (Join-Path $PSScriptRoot 'Invoke-GuardedCodex.ps1') -FilePath $codexCliPath -Arguments $arguments -Prompt $healthPrompt -WorkingDirectory $workspace -LogPath $logPath -GuardArtifactPath $guardArtifactPath -MaxIdenticalFailures ([int]$config.runtime.executionGuard.maxIdenticalFailures) -MaxRunMinutes ([int]$config.runtime.executionGuard.maxRunMinutes) -PollMilliseconds ([int]$config.runtime.executionGuard.pollMilliseconds)
    }
    } finally {
        try {
            & (Join-Path $PSScriptRoot 'Write-AgentTokenUsage.ps1') -TaskRoot $taskRoot -TaskId $TaskId -AgentId health_check -RunId $tokenRunId -AttemptId ([string]$attempt.attemptId) -Provider $healthDriver -Model ([string]$healthAgentDefinition.model) -LogPath $logPath -TaskRevision $tokenRevision|Out-Null
        } catch { Write-Warning "Health recovery token usage persistence failed: $($_.Exception.Message)" }
    }
    $codexExitCode = [int]$guardResult.exitCode
    if ([bool]$guardResult.guardTriggered) { throw [string]$guardResult.reason }
    if ($codexExitCode -ne 0) { throw "Health recovery runner exited with code $codexExitCode. See $logPath" }
    if (-not (Test-Path -LiteralPath $resultPath -PathType Leaf)) { throw 'Health recovery did not produce its required result artifact.' }
    $recovery = Get-Content -LiteralPath $resultPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ([string]$recovery.failureSignature -ne $signature) { throw 'Health recovery result has the wrong failure signature.' }
    }
    $routedAgentId = ''
    $recoveryCommit = $preservationCommit
    $recoveryPush = $null

    if (-not (Test-HealthRecoveryOwnsCurrentRun -TaskPath $taskPath -ExpectedRunId $ExecutionRunId -ExpectedLeaseId $WorkspaceLeaseId -ExpectedRevision $(if($attempt.PSObject.Properties['taskRevision']){[Nullable[int]][int]$attempt.taskRevision}else{$null}))) {
        [IO.File]::AppendAllText($attemptsPath, (([ordered]@{ type='recovery-superseded'; attemptId=$attempt.attemptId; failureSignature=$signature; timestampUtc=[DateTime]::UtcNow.ToString('o'); reason='A newer task revision or active workflow superseded this recovery before finalization.' } | ConvertTo-Json -Compress) + [Environment]::NewLine), (New-Object Text.UTF8Encoding($false)))
        return [pscustomobject]@{ SchemaVersion='1.0.0'; Status='superseded'; TaskId=$TaskId; FailureSignature=$signature; TaskProgressRestored=$false; ResultPath=$null; RecoveryCommit=$null; TargetedResume=$null }
    }

    if ([string]$recovery.status -in @('repaired','validation-pending')) {
        $validationSourceBefore = & (Join-Path $PSScriptRoot 'Get-EcosystemSourceFingerprint.ps1') -Root $workspace
        if ($recovery.status -eq 'validation-pending') {
            if ($recovery.repairOwner -ne 'ecosystem_recovery' -or $recovery.requiresUserInput -or
                $recovery.routeAgentId -or -not @($recovery.validation).Count) {
                throw 'Expected an ecosystem repair with focused verification and no pending user input.'
            }
            if ($reuseExistingRepairedResult -and $pending.fingerprint -ne $validationSourceBefore.Fingerprint) {
                throw 'Ecosystem source changed after loading the validation checkpoint.'
            }
            $checkpoint = [ordered]@{
                attemptId=$attempt.attemptId
                failureSignature=$signature
                resultHash=Get-EcosystemFileSha256 -Path $resultPath
                fingerprint=$validationSourceBefore.Fingerprint
            }
            Write-Utf8NoBomAtomic -Path $validationCheckpoint -Content ($checkpoint | ConvertTo-Json -Compress)
        }
        try {
            $validation = @(& (Join-Path $PSScriptRoot 'Test-AgentEcosystem.ps1') -ConfigPath $ConfigPath -CodexHome $CodexHome)
        }
        catch [System.OperationCanceledException], [System.Management.Automation.PipelineStoppedException] {
            $validationInterrupted = $recovery.status -eq 'validation-pending'
            throw
        }
        if ($validation.Count -ne 1 -or -not [bool]$validation[0].Passed) { throw 'Complete ecosystem validation did not return exactly one Passed=true result.' }
        $validationSourceAfter = & (Join-Path $PSScriptRoot 'Get-EcosystemSourceFingerprint.ps1') -Root $workspace
        if ([string]$validationSourceBefore.Fingerprint -ne [string]$validationSourceAfter.Fingerprint) { throw 'Complete ecosystem validation changed source content; the repair must be revalidated before publication.' }
        if ($recovery.status -eq 'validation-pending') {
            if ($checkpoint.resultHash -ne (Get-EcosystemFileSha256 -Path $resultPath)) { throw 'Recovery candidate changed during validation.' }
            if (-not (Test-HealthRecoveryOwnsCurrentRun -TaskPath $taskPath -ExpectedRunId $ExecutionRunId -ExpectedLeaseId $WorkspaceLeaseId -ExpectedRevision $attempt.taskRevision)) {
                throw 'The validated recovery was superseded by a different task run.'
            }
        }
        if ([bool]$config.health.automaticRecovery.commitVerifiedRepairs) {
            $postValidationChanges = @(git -C $workspace status --porcelain)
            if ($LASTEXITCODE -ne 0) { throw 'Unable to inspect the validated ecosystem repair before commit.' }
            if ($postValidationChanges.Count) {
                $previousErrorActionPreference = $ErrorActionPreference
                try {
                    # Git can emit non-fatal line-ending warnings on stderr. Under Windows
                    # PowerShell and ErrorActionPreference=Stop those warnings otherwise
                    # become terminating NativeCommandError records before LASTEXITCODE is
                    # inspected. Capture the output and decide strictly from the exit code.
                    $ErrorActionPreference = 'Continue'
                    $gitAddOutput = @(& git -C $workspace add --all -- . 2>&1)
                    $gitAddExitCode = [int]$LASTEXITCODE
                }
                finally {
                    $ErrorActionPreference = $previousErrorActionPreference
                }
                if ($gitAddExitCode -ne 0) {
                    throw "Unable to stage the validated ecosystem repair: $($gitAddOutput -join [Environment]::NewLine)"
                }
                & (Join-Path $PSScriptRoot 'Test-PublicationBoundary.ps1') -Root $workspace | Out-Null
                $commitMessage = 'fix(ecosystem): apply verified recovery'
                & git -C $workspace commit -m $commitMessage
                if ($LASTEXITCODE -ne 0) { throw 'Unable to commit the validated ecosystem repair.' }
                $recoveryCommit = (& git -C $workspace rev-parse HEAD).Trim()
                if ($LASTEXITCODE -ne 0 -or $recoveryCommit -notmatch '^[a-f0-9]{40}$') { throw 'Unable to verify the validated ecosystem repair commit.' }
                $remainingChanges = @(git -C $workspace status --porcelain)
                if ($LASTEXITCODE -ne 0 -or $remainingChanges.Count) { throw 'The verified ecosystem repair commit did not leave a clean worktree.' }
                & (Join-Path $PSScriptRoot 'Write-AgentActivity.ps1') -TaskId $TaskId -AgentId health_check -Level success -Stage health_recovery_commit -Summary "Validated ecosystem repair committed locally as $recoveryCommit." -Details 'The trusted host created a repair commit on top of any separate preservation commit after complete validation and before configured delivery.' -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
            }
        }
        $remainingValidatedChanges = @(git -C $workspace status --porcelain)
        if ($LASTEXITCODE -ne 0 -or $remainingValidatedChanges.Count) { throw 'The validated ecosystem repair is not bound to a clean Git commit.' }
        $recoveryCommit = ([string](& git -C $workspace rev-parse HEAD)).Trim()
        if ($LASTEXITCODE -ne 0 -or $recoveryCommit -notmatch '^[a-f0-9]{40}$') { throw 'Unable to bind Health recovery delivery to the validated Git HEAD.' }
        if ($recoveryCommit -and -not $SuppressExternalDelivery -and [bool]$config.health.automaticRecovery.pushVerifiedRepairs) {
            $validationProof = [pscustomobject]@{ Passed=[bool]$validation[0].Passed; Commit=$recoveryCommit; Fingerprint=[string]$validationSourceAfter.Fingerprint }
            $mergeVerifiedRepairsToMain = -not $config.health.automaticRecovery.PSObject.Properties['mergeVerifiedRepairsToMain'] -or [bool]$config.health.automaticRecovery.mergeVerifiedRepairsToMain
            $recoveryPush = if ($mergeVerifiedRepairsToMain) {
                Invoke-VerifiedHealthRepairPublication -Workspace $workspace -Commit $recoveryCommit -ValidationProof $validationProof -Policy $config.health.automaticRecovery
            }
            else {
                Publish-VerifiedHealthRepairBranch -Workspace $workspace -Commit $recoveryCommit -TaskId $TaskId -FailureSignature $signature -Policy $config.health.automaticRecovery
            }
            $recoveryDeliveryPath = Join-Path $taskRoot 'health-recovery-delivery.json'
            Write-Utf8NoBom -Path $recoveryDeliveryPath -Content (($recoveryPush | ConvertTo-Json -Depth 5) + [Environment]::NewLine)
            $deliveryBranch = if ($recoveryPush.PSObject.Properties['targetBranch']) { [string]$recoveryPush.targetBranch } else { [string]$recoveryPush.branch }
            $deliveryCommit = if ($recoveryPush.PSObject.Properties['deliveredMainCommit']) { [string]$recoveryPush.deliveredMainCommit } else { [string]$recoveryPush.deliveredCommit }
            & (Join-Path $PSScriptRoot 'Write-AgentActivity.ps1') -TaskId $TaskId -AgentId health_check -Level success -Stage health_recovery_push -Summary ('Validated ecosystem repair published to {0}/{1} at {2}.' -f $recoveryPush.remote,$deliveryBranch,$recoveryCommit) -Details ('Trusted host verified remote commit {0} contains validated repair commit {1} after a normal non-force, non-tag delivery.' -f $deliveryCommit,$recoveryCommit) -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
            & (Join-Path $PSScriptRoot 'Add-TaskEvent.ps1') -TaskId $TaskId -Actor health_check -Type external-action -Summary ('Health Check published verified ecosystem repair {0}.' -f $recoveryCommit) -Artifact $recoveryDeliveryPath -Evidence @($resultPath) -TargetAgentId health_check -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
        }
        & (Join-Path $PSScriptRoot 'Set-AgentTaskStatus.ps1') -TaskId $TaskId -Status interrupted -Stage health_recovered -Message 'Health recovery passed validation. Preparing the configured bounded targeted retry.' -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
        if ($recovery.status -eq 'validation-pending') {
            $recovery.status = 'repaired'
            $recovery.validation = @($recovery.validation) + 'Trusted host completed Test-AgentEcosystem.ps1 and verified source identity.'
            Write-Utf8NoBomAtomic -Path $resultPath -Content ($recovery | ConvertTo-Json -Depth 20)
        }
        & (Join-Path $PSScriptRoot 'Set-AgentTaskStatus.ps1') -TaskId $TaskId -AgentId health_check -AgentStatus completed -Stage health_recovered -Message "Health recovery completed and $(@($validation.Checks).Count) ecosystem checks passed." -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
        $recoveryWasValidated = $true
    }
    elseif ([string]$recovery.status -eq 'needs-user-input') {
        $guidance = $recovery.humanIntervention
        & (Join-Path $PSScriptRoot 'Open-AgentQuestion.ps1') -TaskId $TaskId -AgentId health_check -Question ([string]$guidance.request) -Reason ([string]$guidance.reason) -Options @($guidance.options) -RecommendedOption ([string]$guidance.recommendedOption) -RecommendationRationale ([string]$guidance.recommendationRationale) -Evidence @($FailurePath, $resultPath) -Stage health_check -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
    }
    else {
        $routedAgentId = if ($recovery.PSObject.Properties['routeAgentId']) { [string]$recovery.routeAgentId } else { '' }
        $requiresUserInput = $recovery.PSObject.Properties['requiresUserInput'] -and [bool]$recovery.requiresUserInput
        if ($routedAgentId -and -not $requiresUserInput) {
            if ($routedAgentId -notin @($config.health.automaticRecovery.targetedResume.allowedAgentIds)) { throw "Health recovery selected forbidden repair owner '$routedAgentId'." }
            $routingPath = Join-Path $taskRoot 'health-repair-routing.json'
            $routing = [ordered]@{ taskId=$TaskId; failureSignature=$signature; sourceAgentId=[string]$failure.agentId; targetAgentId=$routedAgentId; repairOwner=[string]$recovery.repairOwner; reason=[string]$recovery.rootCause; instruction=[string]$recovery.nextAction; failurePath=[IO.Path]::GetFullPath($FailurePath); recoveryResultPath=$resultPath; createdAtUtc=[DateTime]::UtcNow.ToString('o'); status='pending' }
            Write-Utf8NoBom -Path $routingPath -Content (($routing | ConvertTo-Json -Depth 10) + [Environment]::NewLine)
            & (Join-Path $PSScriptRoot 'Set-AgentTaskStatus.ps1') -TaskId $TaskId -AgentId $routedAgentId -AgentStatus pending -Stage health_repair_routed -Message ([string]$recovery.nextAction) -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
            & (Join-Path $PSScriptRoot 'Set-AgentTaskStatus.ps1') -TaskId $TaskId -Status interrupted -Stage health_repair_routed -Message "Health Check routed the repair to '$routedAgentId'." -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
            & (Join-Path $PSScriptRoot 'Add-TaskEvent.ps1') -TaskId $TaskId -Actor health_check -Type workflow-status -Summary "Health Check routed a bounded repair to '$routedAgentId'." -Artifact $routingPath -Evidence @($FailurePath, $resultPath) -TargetAgentId $routedAgentId -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
        }
        else {
            if ($requiresUserInput) {
                $guidance = $recovery.humanIntervention
                & (Join-Path $PSScriptRoot 'Open-AgentQuestion.ps1') -TaskId $TaskId -AgentId health_check -Question ([string]$guidance.request) -Reason ([string]$guidance.reason) -Options @($guidance.options) -RecommendedOption ([string]$guidance.recommendedOption) -RecommendationRationale ([string]$guidance.recommendationRationale) -Evidence @($FailurePath, $resultPath) -Stage health_check -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
            }
            else {
                & (Join-Path $PSScriptRoot 'Set-AgentTaskStatus.ps1') -TaskId $TaskId -AgentId health_check -AgentStatus waiting -Stage health_check -Message ([string]$recovery.nextAction) -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
            }
        }
    }
    $completedAttempt = [ordered]@{ type='recovery-completed'; attemptId=$attempt.attemptId; failureSignature=$signature; timestampUtc=[DateTime]::UtcNow.ToString('o'); status=[string]$recovery.status; resultPath=$resultPath; preservationCommit=$preservationCommit; commit=if ($recoveryWasValidated -and $recoveryCommit) { $recoveryCommit } else { $null }; push=if ($recoveryWasValidated -and $recoveryPush) { $recoveryPush } else { $null } }
    [IO.File]::AppendAllText($attemptsPath, ($completedAttempt | ConvertTo-Json -Compress) + [Environment]::NewLine, (New-Object Text.UTF8Encoding($false)))
    $repairTerminalRecorded = $true
    $targetedResume = $null
    if (-not $SuppressTargetedResume -and [string]$recovery.status -eq 'repaired' -and [bool]$config.health.automaticRecovery.targetedResume.enabled) {
        $targetedParameters = @{
            TaskId = $TaskId
            FailurePath = $FailurePath
            RecoveryEvidencePath = $resultPath
            ConfigPath = $ConfigPath
            CodexHome = $CodexHome
        }
        if ($ExecutionRunId) { $targetedParameters.ExecutionRunId = $ExecutionRunId }
        if ($WorkspaceLeaseId) { $targetedParameters.WorkspaceLeaseId = $WorkspaceLeaseId }
        if ($ElevatedApproved) { $targetedParameters.ElevatedApproved = $true }
        $targetedResume = & (Join-Path $PSScriptRoot 'Start-HealthTargetedResume.ps1') @targetedParameters
    }
    elseif ($routedAgentId -eq 'knowledge_keeper' -and !$requiresUserInput -and $failure.agentId -eq 'orchestrator' -and
        $failure.summary -ceq 'Source revision changed. Publish the current knowledge library before reading knowledge.') {
        # A session bootstrap failure cannot be fixed by publishing unfinished
        # task knowledge. The owner checks the designated library on resume.
        & (Join-Path $PSScriptRoot 'Set-AgentTaskStatus.ps1') -TaskId $TaskId -AgentId health_check -AgentStatus pending -Stage health_repair_routed -Message 'Awaiting validation of the published catalog on resume.' -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
    }
    elseif (-not $SuppressTargetedResume -and $routedAgentId) {
        $routingPath = Join-Path $taskRoot 'health-repair-routing.json'
        $taskSnapshot = Read-TaskStateWithRetry -Path $taskPath
        $repositoryIds = if ($taskSnapshot.PSObject.Properties['repositoryIds']) { @($taskSnapshot.repositoryIds) } elseif ($taskSnapshot.PSObject.Properties['repositoryId']) { @([string]$taskSnapshot.repositoryId) } else { @() }
        $routeParameters = @{ Mode=[string]$taskSnapshot.mode; TaskSelector=[string]$taskSnapshot.selector; TaskId=$TaskId; RepositoryIds=@($repositoryIds); UserInstruction="Health Check routed this repair to '$routedAgentId'. Read $routingPath and the bounded evidence it references. Fix only the assigned scope, preserve completed agents and artifacts, and stop for user input when authority or facts are missing."; Resume=$true; TargetAgentId=$routedAgentId; ContinueChain=$true; ConfigPath=$ConfigPath; CodexHome=$CodexHome }
        if ($ExecutionRunId -and $WorkspaceLeaseId) {
            $retainedLease = Resolve-TaskWorkspaceLeaseContext -TaskId $TaskId -ExpectedRunId $ExecutionRunId -ExpectedLeaseId $WorkspaceLeaseId -Config $config -ConfigPath $ConfigPath -CodexHome $CodexHome -RefreshHeartbeat
            if ($retainedLease) {
                $routeParameters.ExecutionRunId = $ExecutionRunId
                $routeParameters.WorkspaceLeaseId = $WorkspaceLeaseId
            }
        }
        if ($ElevatedApproved) { $routeParameters.ElevatedApproved = $true }
        $targetedResume = & (Join-Path $PSScriptRoot 'Start-DevelopmentWorkflow.ps1') @routeParameters
    }
    if ([string]$recovery.status -ne 'repaired' -and -not $routedAgentId) {
        & (Join-Path $PSScriptRoot 'Save-AgentCheckpoint.ps1') -TaskId $TaskId -AgentId health_check -Status waiting -Summary "Automatic health recovery finished with status $([string]$recovery.status)." -NextStep ([string]$recovery.nextAction) -EvidenceRefs @($FailurePath, $resultPath, $logPath) -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
    }
    if ($targetedResume -and [string]$targetedResume.Status -eq 'failed' -and $RecoveryDepth -lt 2) {
        $followupFailurePath = $null
        foreach ($candidate in @(Get-ChildItem -LiteralPath $taskRoot -Filter 'agent-failure-*.json' -File | Sort-Object LastWriteTimeUtc -Descending)) {
            try { $candidateFailure = Get-Content -LiteralPath $candidate.FullName -Raw -Encoding UTF8 | ConvertFrom-Json } catch { continue }
            if ([string]$candidateFailure.failureSignature -ne $signature -and [string]$candidateFailure.agentId -eq [string]$failure.agentId) { $followupFailurePath = $candidate.FullName; break }
        }
        if ($followupFailurePath) {
            & (Join-Path $PSScriptRoot 'Write-AgentActivity.ps1') -TaskId $TaskId -AgentId health_check -Level progress -Stage health_recovery_followup -Summary "The targeted '$([string]$failure.agentId)' retry returned failed; Health Check accepted its new bounded failure envelope." -Details "Recovery depth $($RecoveryDepth + 1) of 2; failure: $followupFailurePath" -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
            $followupParameters = @{ TaskId=$TaskId; FailurePath=$followupFailurePath; RecoveryDepth=($RecoveryDepth + 1); ConfigPath=$ConfigPath; CodexHome=$CodexHome }
            if ($ExecutionRunId) { $followupParameters.ExecutionRunId = $ExecutionRunId }
            if ($WorkspaceLeaseId) { $followupParameters.WorkspaceLeaseId = $WorkspaceLeaseId }
            if ($ExecutionRunId) { $followupParameters.ExecutionRunId = $ExecutionRunId }
        if ($WorkspaceLeaseId) { $followupParameters.WorkspaceLeaseId = $WorkspaceLeaseId }
        if ($ElevatedApproved) { $followupParameters.ElevatedApproved = $true }
            return & (Join-Path $PSScriptRoot 'Start-AgentHealthRecovery.ps1') @followupParameters
        }
    }
    [pscustomobject]@{ SchemaVersion='1.0.0'; Status=[string]$recovery.status; EcosystemRepairStatus=[string]$recovery.status; TargetedResumeStatus=if($targetedResume){[string]$targetedResume.Status}else{$null}; TaskProgressRestored=[bool]($targetedResume -and [string]$targetedResume.Status -eq 'completed'); TaskId=$TaskId; FailureSignature=$signature; ResultPath=$resultPath; LogPath=$logPath; PreservationCommit=$preservationCommit; RecoveryCommit=$recoveryCommit; RecoveryPush=$recoveryPush; TargetedResume=$targetedResume }
}
catch {
    $failureType = if ($repairTerminalRecorded) { 'recovery-followup-failed' } elseif ($validationInterrupted) { 'recovery-validation-interrupted' } else { 'recovery-failed' }
    $failedAttempt = [ordered]@{ type=$failureType; attemptId=$attempt.attemptId; failureSignature=$signature; timestampUtc=[DateTime]::UtcNow.ToString('o'); ecosystemRepairStatus=if($repairTerminalRecorded){[string]$recovery.status}else{$null}; error=$_.Exception.Message }
    [IO.File]::AppendAllText($attemptsPath, ($failedAttempt | ConvertTo-Json -Compress) + [Environment]::NewLine, (New-Object Text.UTF8Encoding($false)))
    if ($recoveryWasValidated -and $RecoveryDepth -lt 2) {
        $followupSummary = "Post-repair targeted resume failed before '$([string]$failure.agentId)' could complete: $($_.Exception.Message)"
        $followupEvidence = @($FailurePath, $resultPath, (Join-Path $PSScriptRoot 'Start-HealthTargetedResume.ps1'))
        $followup = & (Join-Path $PSScriptRoot 'Write-AgentFailure.ps1') -TaskId $TaskId -AgentId ([string]$failure.agentId) -Stage health_targeted_resume -Summary $followupSummary -Diagnostic $_.Exception.ToString() -Evidence $followupEvidence -ConfigPath $ConfigPath -CodexHome $CodexHome
        & (Join-Path $PSScriptRoot 'Write-AgentActivity.ps1') -TaskId $TaskId -AgentId health_check -Level progress -Stage health_recovery_followup -Summary 'A validated repair exposed a different ecosystem failure during targeted resume; Health Check accepted the new bounded failure envelope.' -Details "Recovery depth $($RecoveryDepth + 1) of 2; failure: $([string]$followup.FailurePath)" -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
        $followupParameters = @{ TaskId=$TaskId; FailurePath=[string]$followup.FailurePath; RecoveryDepth=($RecoveryDepth + 1); ConfigPath=$ConfigPath; CodexHome=$CodexHome }
        if ($ExecutionRunId) { $followupParameters.ExecutionRunId = $ExecutionRunId }
        if ($WorkspaceLeaseId) { $followupParameters.WorkspaceLeaseId = $WorkspaceLeaseId }
        if ($ElevatedApproved) { $followupParameters.ElevatedApproved = $true }
        return & (Join-Path $PSScriptRoot 'Start-AgentHealthRecovery.ps1') @followupParameters
    }
    & (Join-Path $PSScriptRoot 'Set-AgentTaskStatus.ps1') -TaskId $TaskId -AgentId health_check -AgentStatus failed -Stage health_recovery -Message $_.Exception.Message -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
    throw
}
