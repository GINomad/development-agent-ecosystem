[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9._-]+$')][string] $TaskId,
    [Parameter(Mandatory)][string] $FailurePath,
    [ValidatePattern('^[A-Za-z0-9._-]{12,128}$')][string] $ExecutionRunId,
    [ValidatePattern('^[A-Za-z0-9._-]{12,128}$')][string] $WorkspaceLeaseId,
    [Parameter(Mandatory)][string] $RecoveryEvidencePath,
    [switch] $RetryMissingTerminalStatus,
    [switch] $ElevatedApproved,
    [switch] $PrepareOnly,
    [string] $ConfigPath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'config\agents.json'),
    [string] $CodexHome
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'AgentEcosystem.psm1') -Force
$hostConfig = Get-EcosystemConfig -ConfigPath $ConfigPath -CodexHome $CodexHome
$stateRoot = Get-EcosystemStateRoot -Config $hostConfig -CodexHome $CodexHome
$taskRoot = Join-Path $stateRoot "tasks\$TaskId"
$taskPath = Join-Path $taskRoot 'task.json'
if (-not (Test-Path -LiteralPath $taskPath -PathType Leaf)) { throw "Task '$TaskId' was not found." }
$launchConfig = & (Join-Path $PSScriptRoot 'Resolve-TaskLaunchConfig.ps1') -TaskId $TaskId -HostConfigPath $ConfigPath -CodexHome $CodexHome
$ConfigPath = [string]$launchConfig.ConfigPath
$config = $launchConfig.Config
if ([bool]$config.runtime.elevatedFallback.useByDefault) { $ElevatedApproved = $true }
$targetedConfig = $config.health.automaticRecovery.targetedResume
if (-not [bool]$targetedConfig.enabled) {
    return [pscustomobject]@{ Status='disabled'; TaskId=$TaskId; TargetAgentId=$null }
}

function Resolve-TaskArtifactPath {
    param([Parameter(Mandatory)][string] $Path)
    $resolved = [IO.Path]::GetFullPath($Path)
    $rootPrefix = [IO.Path]::GetFullPath($taskRoot).TrimEnd('\') + '\'
    if (-not $resolved.StartsWith($rootPrefix, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Recovery input must stay inside the task artifact root: $resolved"
    }
    if (-not (Test-Path -LiteralPath $resolved -PathType Leaf)) { throw "Recovery input was not found: $resolved" }
    return $resolved
}

$resolvedFailurePath = Resolve-TaskArtifactPath -Path $FailurePath
$resolvedRecoveryEvidencePath = Resolve-TaskArtifactPath -Path $RecoveryEvidencePath
$failure = Get-Content -LiteralPath $resolvedFailurePath -Raw -Encoding UTF8 | ConvertFrom-Json
if ([string]$failure.taskId -ne $TaskId) { throw 'Failure artifact task ID does not match the requested task.' }
$targetAgentId = [string]$failure.agentId
$allowedAgentIds = @($targetedConfig.allowedAgentIds | ForEach-Object { [string]$_ })
if ($targetAgentId -notin $allowedAgentIds) {
    return [pscustomobject]@{ Status='not-eligible'; TaskId=$TaskId; TargetAgentId=$targetAgentId; FailureSignature=[string]$failure.failureSignature }
}

$resumeReason = 'validated repair'
if ($RetryMissingTerminalStatus) {
    $retryTest = Join-Path $PSScriptRoot 'Test-MissingTerminalRetry.ps1'
    $currentTask = Get-Content -LiteralPath $taskPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($resolvedRecoveryEvidencePath -ne $resolvedFailurePath -or
        -not $config.health.enabled -or -not $config.health.automaticRecovery.enabled -or
        -not (& $retryTest -Failure $failure -Task $currentTask -Policy $targetedConfig -TaskRoot $taskRoot -ExecutionRunId $ExecutionRunId -WorkspaceLeaseId $WorkspaceLeaseId)) {
        return [pscustomobject]@{ Status='not-eligible'; TaskId=$TaskId; TargetAgentId=$targetAgentId }
    }
    $resumeReason = 'a provider exit without a final role status'
    $recoveryEvidence = [pscustomobject]@{ status='not-required' }
}
else {
    $recoveryEvidence = Get-Content -LiteralPath $resolvedRecoveryEvidencePath -Raw -Encoding UTF8 | ConvertFrom-Json
}
$failureSignature = [string]$failure.failureSignature
$confirmedModelRepair = $recoveryEvidence.PSObject.Properties['failureSignature'] -and
    [string]$recoveryEvidence.failureSignature -eq $failureSignature -and
    [string]$recoveryEvidence.status -eq 'repaired'
$diagnosticText = @([string]$failure.summary, [string]$failure.diagnostic) -join [Environment]::NewLine
$requiresHostCompatibleProfile = $diagnosticText -match 'CreateProcessWithLogonW|Windows sandbox|error\s*1260'
$confirmedCompatibilityRepair = $false
if ($requiresHostCompatibleProfile -and $recoveryEvidence.PSObject.Properties['checks']) {
    $confirmedCompatibilityRepair = @($recoveryEvidence.checks | Where-Object {
        [string]$_.id -eq 'os-policy-compatibility' -and [string]$_.status -eq 'repaired'
    }).Count -gt 0
}
if (-not $RetryMissingTerminalStatus -and -not ($confirmedModelRepair -or $confirmedCompatibilityRepair)) {
    throw 'Targeted resume requires matching evidence of a successfully validated repair.'
}

$resultPath = Join-Path $taskRoot 'health-targeted-resume.json'
$attemptsPath = Join-Path $taskRoot 'health-targeted-resume-attempts.jsonl'
function Write-TargetedResult {
    param(
        [Parameter(Mandatory)][string] $Status,
        [Parameter(Mandatory)][string] $Message,
        [int] $AttemptCount = 0,
        [string] $FinalAgentStatus = '',
        [bool] $LeaseRenewed = $false
    )
    $result = [ordered]@{
        taskId = $TaskId
        failureSignature = $failureSignature
        targetAgentId = $targetAgentId
        status = $Status
        executionMode = if ($ElevatedApproved) { 'elevated-approved' } else { 'sandboxed' }
        attemptCount = $AttemptCount
        finalAgentStatus = if ($FinalAgentStatus) { $FinalAgentStatus } else { $null }
        ecosystemRepairStatus = [string]$recoveryEvidence.status
        leaseRenewed = $LeaseRenewed
        recoveryEvidencePath = $resolvedRecoveryEvidencePath
        updatedAtUtc = [DateTime]::UtcNow.ToString('o')
        message = $Message
    }
    Write-Utf8NoBom -Path $resultPath -Content (($result | ConvertTo-Json -Depth 8) + [Environment]::NewLine)
    return [pscustomobject]$result
}

if ($requiresHostCompatibleProfile -and -not $ElevatedApproved) {
    $message = "Health Check prepared host-compatible profiles, but standing host-compatible execution is unavailable for '$targetAgentId'."
    & (Join-Path $PSScriptRoot 'Write-AgentActivity.ps1') -TaskId $TaskId -AgentId health_check -Level waiting -Stage health_targeted_resume -Summary $message -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
    return Write-TargetedResult -Status 'approval-required' -Message $message
}
if ($ElevatedApproved) {
    if (-not [bool]$config.runtime.elevatedFallback.enabled) {
        throw 'Host-compatible targeted resume is not enabled.'
    }
}

function Get-ResumeStarts {
    if (Test-Path -LiteralPath $attemptsPath -PathType Leaf) {
        foreach ($line in [IO.File]::ReadLines($attemptsPath)) {
            if (-not $line.Trim()) { continue }
            $entry = $line | ConvertFrom-Json
            if ($entry.type -eq 'targeted-resume-started' -and
                $entry.failureSignature -eq $failureSignature -and $entry.targetAgentId -eq $targetAgentId) {
                $entry
            }
        }
    }
}
$attemptCount = @(Get-ResumeStarts).Count
$maximumAttempts = [int]$targetedConfig.maxAttemptsPerFailureSignature
if ($attemptCount -ge $maximumAttempts) {
    if ($PrepareOnly) { return [pscustomobject]@{ Status='attempt-limit'; AttemptCount=$attemptCount } }
    $message = "Automatic targeted resume limit reached for '$targetAgentId' and failure signature $failureSignature."
    & (Join-Path $PSScriptRoot 'Set-AgentTaskStatus.ps1') -TaskId $TaskId -AgentId health_check -AgentStatus waiting -Stage health_targeted_resume_limit -Message $message -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
    return Write-TargetedResult -Status 'attempt-limit' -Message $message -AttemptCount $attemptCount
}

$task = Get-Content -LiteralPath $taskPath -Raw -Encoding UTF8 | ConvertFrom-Json
$taskConfigPath = $ConfigPath
$taskConfig = $config
if ([string]$task.status -eq 'running' -and $task.PSObject.Properties['workflowProcessId']) {
    $activeProcess = Get-Process -Id ([int]$task.workflowProcessId) -ErrorAction SilentlyContinue
    if ($activeProcess) {
        return Write-TargetedResult -Status 'busy' -Message "Task '$TaskId' already has a live workflow process." -AttemptCount $attemptCount
    }
}
$activeExecutionRunId = $ExecutionRunId
$activeWorkspaceLeaseId = $WorkspaceLeaseId
$activeRecoveryLease = if ($activeExecutionRunId -and $activeWorkspaceLeaseId) { Resolve-TaskWorkspaceLeaseContext -TaskId $TaskId -ExpectedRunId $activeExecutionRunId -ExpectedLeaseId $activeWorkspaceLeaseId -Config $taskConfig -ConfigPath $taskConfigPath -CodexHome $CodexHome } else { $null }
if (-not $activeRecoveryLease) {
    $activeExecutionRunId = $null
    $activeWorkspaceLeaseId = $null
}
$repositoryIds = @(if ($task.PSObject.Properties['repositoryIds']) {
    @($task.repositoryIds | ForEach-Object { [string]$_ })
}
elseif ($task.PSObject.Properties['repositoryId'] -and $task.repositoryId) {
    @([string]$task.repositoryId)
}
else { @() })
if (-not $repositoryIds.Count) { throw "Task '$TaskId' does not persist a repository scope." }

$launchPlan = [pscustomobject][ordered]@{
    TaskId = $TaskId
    TargetAgentId = $targetAgentId
    FailureSignature = $failureSignature
    Mode = [string]$task.mode
    TaskSelector = [string]$task.selector
    RepositoryIds = @($repositoryIds)
    ElevatedApproved = [bool]$ElevatedApproved
    AttemptNumber = $attemptCount + 1
    Reason = $resumeReason
}
if ($PrepareOnly) { return $launchPlan }

$attempt = [ordered]@{
    type = 'targeted-resume-started'
    attemptId = [guid]::NewGuid().ToString('N')
    failureId = if ($failure.PSObject.Properties['failureId']) { $failure.failureId } else { $null }
    reason = $resumeReason
    failureSignature = $failureSignature
    targetAgentId = $targetAgentId
    executionMode = if ($ElevatedApproved) { 'elevated-approved' } else { 'sandboxed' }
    timestampUtc = [DateTime]::UtcNow.ToString('o')
}
# Reserve under a short lock. Concurrent callbacks must not launch the same
# checkpoint twice or spend the last available attempt twice.
$reservation = Invoke-EcosystemFileLock -LockPath "$attemptsPath.lock" -Action {
    $prior = @(Get-ResumeStarts)
    if ($prior.Count -ge $maximumAttempts) { return 'attempt-limit' }
    if ($RetryMissingTerminalStatus) {
        if (@($prior | Where-Object { $_.PSObject.Properties['failureId'] -and $_.failureId -eq $failure.failureId }).Count) {
            return 'already-started'
        }
        $latest = Get-Content -LiteralPath $taskPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if (-not (& $retryTest -Failure $failure -Task $latest -Policy $targetedConfig -TaskRoot $taskRoot -ExecutionRunId $ExecutionRunId -WorkspaceLeaseId $WorkspaceLeaseId)) { return 'superseded' }
    }
    [IO.File]::AppendAllText($attemptsPath, ($attempt | ConvertTo-Json -Compress) + [Environment]::NewLine, (New-Object Text.UTF8Encoding($false)))
    return 'reserved'
}
if ($reservation -ne 'reserved') { return [pscustomobject]@{ Status=$reservation; TaskId=$TaskId; TargetAgentId=$targetAgentId } }
& (Join-Path $PSScriptRoot 'Write-AgentActivity.ps1') -TaskId $TaskId -AgentId health_check -Level progress -Stage health_targeted_resume -Summary "Restarting only '$targetAgentId' after $resumeReason." -Details "Failure signature $failureSignature. Attempt $($attemptCount + 1) of $maximumAttempts. Other agents remain unchanged." -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
& (Join-Path $PSScriptRoot 'Add-TaskEvent.ps1') -TaskId $TaskId -Actor health_check -Type workflow-status -Summary "Health Check scheduled a targeted resume for '$targetAgentId' after $resumeReason." -Artifact $resolvedRecoveryEvidencePath -Evidence @($resolvedFailurePath, $resolvedRecoveryEvidencePath) -TargetAgentId $targetAgentId -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null

$workflowParameters = @{
    Mode = [string]$task.mode
    TaskSelector = [string]$task.selector
    TaskId = $TaskId
    RepositoryIds = @($repositoryIds)
    UserInstruction = "Resume only '$targetAgentId' after $resumeReason ($failureSignature). Check existing commits and artifacts before repeating work. Preserve every other role and publish the required terminal outcome."
    Resume = $true
    TargetAgentId = $targetAgentId
    HealthRecoveryRetry = $true
    ContinueChain = $true
    ConfigPath = $taskConfigPath
    CodexHome = $CodexHome
}
if ($activeExecutionRunId) { $workflowParameters.ExecutionRunId = $activeExecutionRunId }
if ($activeWorkspaceLeaseId) { $workflowParameters.WorkspaceLeaseId = $activeWorkspaceLeaseId }
if ($ElevatedApproved) { $workflowParameters.ElevatedApproved = $true }
$leaseRenewed = $false

try {
    if ($activeExecutionRunId -and $activeWorkspaceLeaseId) {
        $refreshedLease = Resolve-TaskWorkspaceLeaseContext -TaskId $TaskId -ExpectedRunId $activeExecutionRunId -ExpectedLeaseId $activeWorkspaceLeaseId -Config $taskConfig -ConfigPath $taskConfigPath -CodexHome $CodexHome -RefreshHeartbeat
        if (-not $refreshedLease) {
            $workflowParameters.Remove('ExecutionRunId')
            $workflowParameters.Remove('WorkspaceLeaseId')
        }
    }
    try {
        & (Join-Path $PSScriptRoot 'Start-DevelopmentWorkflow.ps1') @workflowParameters | Out-Null
    }
    catch {
        $staleLease = $workflowParameters.ContainsKey('ExecutionRunId') -and $_.Exception.Message -match "Expected lease '.+' for task '.+' is no longer active"
        if (-not $staleLease) { throw }
        $workflowParameters.Remove('ExecutionRunId')
        $workflowParameters.Remove('WorkspaceLeaseId')
        $leaseRenewed = $true
        & (Join-Path $PSScriptRoot 'Start-DevelopmentWorkflow.ps1') @workflowParameters | Out-Null
    }
    $finalTask = Get-Content -LiteralPath $taskPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $finalAgentStatus = [string]$finalTask.agentStatuses.$targetAgentId.status
    $resumeStatus = if ($finalAgentStatus -eq 'completed') { 'completed' } elseif ($finalAgentStatus -eq 'waiting') { 'waiting' } elseif ($finalAgentStatus -eq 'failed') { 'failed' } else { 'interrupted' }
    $message = "Automatic targeted resume finished for '$targetAgentId' with status '$finalAgentStatus'."
    $completed = [ordered]@{
        type = 'targeted-resume-completed'
        attemptId = $attempt.attemptId
        failureSignature = $failureSignature
        targetAgentId = $targetAgentId
        status = $resumeStatus
        finalAgentStatus = $finalAgentStatus
        ecosystemRepairStatus = [string]$recoveryEvidence.status
        leaseRenewed = $leaseRenewed
        timestampUtc = [DateTime]::UtcNow.ToString('o')
    }
    [IO.File]::AppendAllText($attemptsPath, ($completed | ConvertTo-Json -Compress) + [Environment]::NewLine, (New-Object Text.UTF8Encoding($false)))
    & (Join-Path $PSScriptRoot 'Write-AgentActivity.ps1') -TaskId $TaskId -AgentId health_check -Level $(if ($resumeStatus -eq 'completed') { 'success' } elseif ($resumeStatus -eq 'failed') { 'error' } else { 'waiting' }) -Stage health_targeted_resume -Summary $message -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
    return Write-TargetedResult -Status $resumeStatus -Message $message -AttemptCount ($attemptCount + 1) -FinalAgentStatus $finalAgentStatus -LeaseRenewed:$leaseRenewed
}
catch {
    $message = "Automatic targeted resume failed for '$targetAgentId': $($_.Exception.Message)"
    $failed = [ordered]@{
        type = 'targeted-resume-failed'
        attemptId = $attempt.attemptId
        failureSignature = $failureSignature
        targetAgentId = $targetAgentId
        status = 'failed'
        error = $_.Exception.Message
        ecosystemRepairStatus = [string]$recoveryEvidence.status
        leaseRenewed = $leaseRenewed
        timestampUtc = [DateTime]::UtcNow.ToString('o')
    }
    [IO.File]::AppendAllText($attemptsPath, ($failed | ConvertTo-Json -Compress) + [Environment]::NewLine, (New-Object Text.UTF8Encoding($false)))
    & (Join-Path $PSScriptRoot 'Set-AgentTaskStatus.ps1') -TaskId $TaskId -AgentId health_check -AgentStatus waiting -Stage health_targeted_resume_failed -Message $message -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
    return Write-TargetedResult -Status 'failed' -Message $message -AttemptCount ($attemptCount + 1) -FinalAgentStatus 'failed' -LeaseRenewed:$leaseRenewed
}
