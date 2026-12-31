[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9._-]+$')][string] $TaskId,
    [Parameter(Mandatory)][ValidatePattern('^[a-z][a-z0-9_]*$')][string] $CompletedAgentId,
    [ValidatePattern('^[A-Za-z0-9._-]{12,128}$')][string] $ExecutionRunId,
    [ValidatePattern('^[A-Za-z0-9._-]{12,128}$')][string] $WorkspaceLeaseId,
    [switch] $ElevatedApproved,
    [switch] $PrepareOnly,
    [switch] $OrchestratorAuthorized,
    [string] $ConfigPath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'config\agents.json'),
    [string] $CodexHome
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'AgentEcosystem.psm1') -Force
$config = Get-EcosystemConfig -ConfigPath $ConfigPath -CodexHome $CodexHome
if (-not $OrchestratorAuthorized -and -not $PrepareOnly) { throw 'Direct agent-chain continuation is forbidden. Use Invoke-OrchestratorContinuation.ps1.' }
$knownAgentIds = @($config.agents | ForEach-Object { [string]$_.id })
if ($CompletedAgentId -notin $knownAgentIds) { throw "Unknown completed agent '$CompletedAgentId'." }
$chainConfig = $config.workflow.automaticContinuation
if (-not [bool]$chainConfig.enabled) { return [pscustomobject]@{ Status='disabled'; StartedAgents=@() } }
$taskRoot = Join-Path (Get-EcosystemStateRoot -Config $config -CodexHome $CodexHome) "tasks\$TaskId"
$taskPath = Join-Path $taskRoot 'task.json'
if (-not (Test-Path -LiteralPath $taskPath -PathType Leaf)) { throw "Task '$TaskId' was not found." }
$continuationLockPath = Join-Path $taskRoot 'automatic-continuation.lock'
try {
    $continuationLock = [IO.File]::Open($continuationLockPath, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
}
catch [IO.IOException] {
    return [pscustomobject]@{ Status='busy'; Reason='Another trusted host owns automatic continuation for this task.'; StartedAgents=@() }
}

try {
$started = [Collections.Generic.List[string]]::new()
$currentAgentId = $CompletedAgentId
$transitionCounts = @{}

function Stop-AutomaticChain {
    param([Parameter(Mandatory)][string] $Reason)

    $failure = & (Join-Path $PSScriptRoot 'Write-AgentFailure.ps1') -TaskId $TaskId -AgentId orchestrator -Stage automatic_chain_guard -Summary $Reason -Diagnostic $Reason -Evidence @($taskPath) -ConfigPath $ConfigPath -CodexHome $CodexHome
    & (Join-Path $PSScriptRoot 'Set-AgentTaskStatus.ps1') -TaskId $TaskId -AgentId orchestrator -AgentStatus failed -Stage automatic_chain_guard -Message $Reason -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
    & (Join-Path $PSScriptRoot 'Set-AgentTaskStatus.ps1') -TaskId $TaskId -Status failed -Stage automatic_chain_guard -Message $Reason -ClearProcessId -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
    $recovery = $null
    try {
        $recoveryParameters = @{ TaskId = $TaskId; FailurePath = [string]$failure.FailurePath; ConfigPath = $ConfigPath; CodexHome = $CodexHome }
        if ($ElevatedApproved) { $recoveryParameters.ElevatedApproved = $true }
        $recovery = & (Join-Path $PSScriptRoot 'Start-AgentHealthRecovery.ps1') @recoveryParameters
    }
    catch {
        Write-Warning ('Automatic chain failure was persisted, but Health Check launch failed: ' + $_.Exception.Message)
    }
    return [pscustomobject]@{ Status = 'failed'; Reason = $Reason; FailurePath = [string]$failure.FailurePath; HealthRecovery = $recovery; StartedAgents = @($started) }
}

function Get-LatestDecisions {
    param(
        [Parameter(Mandatory)][string] $ReviewedRevision,
        [Parameter(Mandatory)][string] $ReviewArtifactSha256
    )
    $result = @{}
    $path = Join-Path $taskRoot 'review-decisions.json'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $result }
    $document = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($entry in @($document.decisions)) {
        if (-not $entry.PSObject.Properties['reviewedRevision'] -or -not $entry.PSObject.Properties['reviewArtifactSha256']) { continue }
        if ([string]$entry.reviewedRevision -ne $ReviewedRevision -or [string]$entry.reviewArtifactSha256 -ne $ReviewArtifactSha256) { continue }
        $result[[string]$entry.findingId] = [string]$entry.decision
    }
    return $result
}

function Add-ApprovedFindingInput {
    param(
        [Parameter(Mandatory)][string] $FindingId,
        [Parameter(Mandatory)][string] $FindingSummary,
        [Parameter(Mandatory)][ValidateSet('developer','orchestrator')][string] $TargetAgentId,
        [Parameter(Mandatory)][string] $ReviewPath,
        [Parameter(Mandatory)][string] $VerificationPath,
        [Parameter(Mandatory)][string] $ReviewArtifactSha256
    )

    $evidenceKey = 'review-finding:' + $FindingId
    $ledgerPath = Join-Path $taskRoot 'task-ledger.jsonl'
    if (Test-Path -LiteralPath $ledgerPath -PathType Leaf) {
        foreach ($line in @(Get-Content -LiteralPath $ledgerPath -Encoding UTF8)) {
            if ([string]::IsNullOrWhiteSpace($line)) { continue }
            try { $event = $line | ConvertFrom-Json } catch { continue }
            if ([string]$event.type -eq 'workflow-input-routed' -and [string]$event.targetAgentId -eq $TargetAgentId -and @($event.evidence) -contains $evidenceKey -and @($event.evidence) -contains 'decision:approved' -and @($event.evidence) -contains "review-sha256:$ReviewArtifactSha256" -and ([string]$event.summary).Contains($FindingSummary)) { return $event }
        }
    }
    $summary = 'Human-approved independently verified Reviewer finding ' + $FindingId + ': ' + $FindingSummary + ' The approval is already recorded; do not reopen the approval gate.'
    return (& (Join-Path $PSScriptRoot 'Add-TaskEvent.ps1') -TaskId $TaskId -Actor review_verifier -Type workflow-input-routed -Summary $summary -Artifact (Join-Path $taskRoot 'review-decisions.json') -Evidence @($evidenceKey, 'decision:approved', "review-sha256:$ReviewArtifactSha256", $ReviewPath, $VerificationPath, (Join-Path $taskRoot 'review-decisions.json')) -TargetAgentId $TargetAgentId -ConfigPath $ConfigPath -CodexHome $CodexHome)
}

function Get-FindingRoutingSummary {
    param([Parameter(Mandatory)] $Finding)

    foreach ($propertyName in @('correctionDirection','suggestedCorrection','summary','impact','evidence')) {
        if ($Finding.PSObject.Properties[$propertyName] -and -not [string]::IsNullOrWhiteSpace([string]$Finding.$propertyName)) {
            return [string]$Finding.$propertyName
        }
    }
    [string]$Finding.id
}

function Get-ReusableReviewChain {
    param([Parameter(Mandatory)] $Task)

    if (-not $Task.PSObject.Properties['agentStatuses'] -or
        -not $Task.agentStatuses.PSObject.Properties['reviewer'] -or
        -not $Task.agentStatuses.PSObject.Properties['review_verifier'] -or
        [string]$Task.agentStatuses.reviewer.status -ne 'completed' -or
        [string]$Task.agentStatuses.review_verifier.status -ne 'completed') {
        return $null
    }

    foreach ($agentId in @('reviewer','review_verifier')) {
        $commentBatch = & (Join-Path $PSScriptRoot 'Get-AgentCommentBatch.ps1') -TaskId $TaskId -AgentId $agentId -ConfigPath $ConfigPath -CodexHome $CodexHome
        if ([int]$commentBatch.count -gt 0) { return $null }
    }

    $implementationPath = Join-Path $taskRoot 'implementation-result.json'
    $reviewPath = Join-Path $taskRoot 'review-result.json'
    $verificationPath = Join-Path $taskRoot 'review-verification.json'
    if (-not (Test-Path -LiteralPath $implementationPath -PathType Leaf) -or
        -not (Test-Path -LiteralPath $reviewPath -PathType Leaf) -or
        -not (Test-Path -LiteralPath $verificationPath -PathType Leaf)) {
        return $null
    }

    try {
        $implementation = Get-Content -LiteralPath $implementationPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $review = Get-Content -LiteralPath $reviewPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $verification = Get-Content -LiteralPath $verificationPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $implementationArtifactSha256 = Get-EcosystemFileSha256 -Path $implementationPath
        $expectedImplementationEvidence = "artifact:implementation-result.json:$implementationArtifactSha256"
        $reviewerImplementationEvidence = $null
        $ledgerPath = Join-Path $taskRoot 'task-ledger.jsonl'
        if (Test-Path -LiteralPath $ledgerPath -PathType Leaf) {
            foreach ($line in @(Get-Content -LiteralPath $ledgerPath -Encoding UTF8 | Where-Object { $_ })) {
                try { $event = $line | ConvertFrom-Json } catch { continue }
                if ([string]$event.type -ne 'context-issued' -or [string]$event.targetAgentId -ne 'reviewer') { continue }
                $binding = @($event.evidence | Where-Object { [string]$_ -like 'artifact:implementation-result.json:*' }) | Select-Object -Last 1
                if ($binding) { $reviewerImplementationEvidence = [string]$binding }
            }
        }
        if ($reviewerImplementationEvidence -ne $expectedImplementationEvidence) { return $null }
        $implementedRevision = [string]$implementation.headCommit
        $reviewedRevision = [string]$review.reviewedRevision
        if ([string]::IsNullOrWhiteSpace($implementedRevision) -or [string]::IsNullOrWhiteSpace($reviewedRevision)) { return $null }

        $implementedCommit = if ($implementedRevision -match '^(?:git:)?([0-9a-fA-F]{40,64})(?:;|$)') { $Matches[1].ToLowerInvariant() } else { $implementedRevision.ToLowerInvariant() }
        $reviewedCommit = if ($reviewedRevision -match '^(?:git:)?([0-9a-fA-F]{40,64})(?:;|$)') { $Matches[1].ToLowerInvariant() } else { $reviewedRevision.ToLowerInvariant() }
        if ($implementedCommit -ne $reviewedCommit -or [string]$verification.verificationStatus -ne 'passed') { return $null }

        & (Join-Path $PSScriptRoot 'Test-AgentOutcomeArtifact.ps1') -TaskId $TaskId -AgentId reviewer -ArtifactName 'review-result.json' -Path $reviewPath -TaskRoot $taskRoot | Out-Null
        & (Join-Path $PSScriptRoot 'Test-AgentOutcomeArtifact.ps1') -TaskId $TaskId -AgentId review_verifier -ArtifactName 'review-verification.json' -Path $verificationPath -TaskRoot $taskRoot | Out-Null
        $reviewSha256 = Get-EcosystemFileSha256 -Path $reviewPath
        if ([string]$verification.reviewArtifactSha256 -ne $reviewSha256 -or [string]$verification.reviewedRevision -ne $reviewedRevision) { return $null }

        return [pscustomobject]@{
            ReviewedRevision = $reviewedRevision
            ImplementationArtifactSha256 = $implementationArtifactSha256
            ReviewArtifactSha256 = $reviewSha256
            VerificationArtifactSha256 = Get-EcosystemFileSha256 -Path $verificationPath
            ReviewPath = $reviewPath
            VerificationPath = $verificationPath
        }
    }
    catch {
        return $null
    }
}

function Get-ActiveExecutionPolicy {
    $currentTask = Get-Content -LiteralPath $taskPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $manualClosurePending = $currentTask.PSObject.Properties['closure'] -and
        [string]$currentTask.closure.kind -eq 'manual' -and
        [string]$currentTask.closure.status -eq 'knowledge-update-pending'
    if ($manualClosurePending) {
        $closureMode = $config.workflow.orchestration.executionModes.'knowledge-only'
        return [pscustomobject][ordered]@{
            ExecutionMode = 'knowledge-only'
            AgentSequence = @($closureMode.agentSequence | ForEach-Object { [string]$_ })
            CodeChangesAllowed = [bool]$closureMode.codeChangesAllowed
            ContinueAutomatically = $true
            HasPersistedRoute = $true
        }
    }
    $defaultMode = $config.workflow.orchestration.executionModes.'full-delivery'
    $result = [ordered]@{
        ExecutionMode = 'full-delivery'
        AgentSequence = @($defaultMode.agentSequence | ForEach-Object { [string]$_ })
        CodeChangesAllowed = [bool]$defaultMode.codeChangesAllowed
        ContinueAutomatically = [bool]$defaultMode.continueAutomatically
    }
    $routingPath = Join-Path $taskRoot ([string]$config.workflow.orchestration.routingArtifact)
    # A default policy is useful for planning, but it is not dispatch authority.
    # Only Orchestrator may select and persist a mode before another delivery
    # role is started. In particular, recovery must not infer full-delivery
    # and dispatch Requirements Analyst from an un-routed Health Check result.
    $result['HasPersistedRoute'] = $false
    if (-not (Test-Path -LiteralPath $routingPath -PathType Leaf)) { return [pscustomobject]$result }
    $routes = @(Get-Content -LiteralPath $routingPath -Encoding UTF8 | Where-Object { $_ } | ForEach-Object { try { $_ | ConvertFrom-Json } catch { } })
    $latest = @($routes | Where-Object { $_.PSObject.Properties['executionMode'] -and $_.PSObject.Properties['agentSequence'] }) | Select-Object -Last 1
    if (-not $latest) { return [pscustomobject]$result }
    $result.ExecutionMode = [string]$latest.executionMode
    $result.AgentSequence = @($latest.agentSequence | ForEach-Object { [string]$_ })
    $result.CodeChangesAllowed = [bool]$latest.codeChangesAllowed
    $result.ContinueAutomatically = [bool]$latest.continueAutomatically
    $result.HasPersistedRoute = $true
    return [pscustomobject]$result
}

function Get-NextPolicyAgent {
    param(
        [Parameter(Mandatory)][string] $AgentId,
        [Parameter(Mandatory)] $Task,
        [Parameter(Mandatory)] $ExecutionPolicy
    )
    if (-not [bool]$ExecutionPolicy.ContinueAutomatically) { return $null }
    $sequence = @($ExecutionPolicy.AgentSequence)
    $currentIndex = [Array]::IndexOf($sequence, $AgentId)
    if ($currentIndex -lt 0) { return $null }
    $nextIndex = $currentIndex + 1
    if ($nextIndex -ge $sequence.Count) { return $null }
    return [string]$sequence[$nextIndex]
}

function Get-PendingCommentOwner {
    param([Parameter(Mandatory)][string] $ExcludeAgentId, [switch] $IncludeOutOfSequence)

    $pendingOwners = @()
    foreach ($candidate in @($config.workflow.orchestration.dispatchPriority)) {
        $candidateId = [string]$candidate
        if ($candidateId -in @($ExcludeAgentId, 'orchestrator')) { continue }
        if (-not $IncludeOutOfSequence -and $candidateId -notin $agentSequence) { continue }
        $pendingInput = & (Join-Path $PSScriptRoot 'Get-AgentCommentBatch.ps1') -TaskId $TaskId -AgentId $candidateId -ConfigPath $ConfigPath -CodexHome $CodexHome
        if ([int]$pendingInput.count -gt 0) { $pendingOwners += $candidateId }
    }
    # Keep out-of-mode work as an Orchestrator handoff, but order delivery
    # roles by their persisted dependencies, including completed roles with new input.
    if ($IncludeOutOfSequence -and $pendingOwners.Count -and $pendingOwners[0] -notin $agentSequence) { return $pendingOwners[0] }
    foreach ($candidate in $agentSequence) { if ([string]$candidate -in $pendingOwners) { return [string]$candidate } }
    if ($IncludeOutOfSequence -and $pendingOwners.Count) { return $pendingOwners[0] }
    return $null
}

function Test-PendingHealthRoute {
    $path = Join-Path $taskRoot 'health-routing.jsonl'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $false }
    $pending = & (Join-Path $PSScriptRoot 'Get-AgentCommentBatch.ps1') -TaskId $TaskId -AgentId health_check -ConfigPath $ConfigPath -CodexHome $CodexHome
    if (-not $pending.count) { return $false }
    foreach ($line in Get-Content -LiteralPath $path -Encoding UTF8) {
        if (-not $line) { continue }
        $route = $line | ConvertFrom-Json
        if ($route.taskId -ne $TaskId -or $route.executionMode -ne 'ecosystem-repair' -or
            ($route.targets -join '|') -ne 'health_check' -or ($route.agentSequence -join '|') -ne 'health_check' -or
            $route.codeChangesAllowed -or $route.continueAutomatically -or $route.requiresUserInput) { continue }
        foreach ($comment in $pending.comments) {
            if ($comment.targetAgentId -ne 'health_check' -or $comment.sourceEventId -ne $route.sourceEventId) { continue }
            if ($route.preservedDirectTarget -and $comment.eventId -eq $route.sourceEventId) { return $true }
            if ($comment.eventId -in $route.routedEventIds -and $comment.author -eq 'orchestrator' -and
                $comment.evidence -contains "routing:$($route.routingId)") { return $true }
        }
    }
    return $false
}

$ownerFile = Join-Path (Get-EcosystemStateRoot -Config $config -CodexHome $CodexHome) "operator/ownership/$TaskId.json"
for ($step = 1; $step -le [int]$chainConfig.maxChainSteps; $step++) {
    $managed = Test-Path -LiteralPath $ownerFile
    if ($managed) {
        $owner = Get-Content -LiteralPath $ownerFile -Raw | ConvertFrom-Json
        if ($owner.status -eq 'pausing' -or $owner.workerPid -ne $PID) {
            return [pscustomobject]@{Status='paused';StartedAgents=@($started)}
        }
    }
    $task = Get-Content -LiteralPath $taskPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $executionPolicy = Get-ActiveExecutionPolicy
    $agentSequence = @($executionPolicy.AgentSequence)
    $currentAgentStatus = [string]$task.agentStatuses.$currentAgentId.status
    if ($currentAgentStatus -ne 'completed') {
        if ($currentAgentStatus -eq 'waiting') { return [pscustomobject]@{ Status='waiting'; Reason=('Agent ' + $currentAgentId + ' reached an explicit input or approval gate.'); StartedAgents=@($started) } }
        if ($currentAgentStatus -eq 'failed') { return [pscustomobject]@{ Status='failed'; Reason=('Agent ' + $currentAgentId + ' failed and handed evidence to Health Check.'); StartedAgents=@($started) } }
        return [pscustomobject]@{ Status='stopped'; Reason=('Agent ' + $currentAgentId + ' ended with non-continuable status ' + $currentAgentStatus + '.'); StartedAgents=@($started) }
    }

    $nextAgentId = $null
    $authorityHandoffPending = $false
    $reuseVerifiedReviewGate = $false
    if ($currentAgentId -ne 'orchestrator' -and [bool]$config.workflow.orchestration.forwardOutOfScopeComments -and [bool]$config.workflow.orchestration.autoDispatchForwardedComments) {
        $orchestratorBatch = & (Join-Path $PSScriptRoot 'Get-AgentCommentBatch.ps1') -TaskId $TaskId -AgentId orchestrator -ConfigPath $ConfigPath -CodexHome $CodexHome
        $authorityHandoffPending = @($orchestratorBatch.comments | Where-Object { [string]$_.eventType -in @('agent-routing-request','workflow-input-routed') }).Count -gt 0
        if ($authorityHandoffPending) { $nextAgentId = 'orchestrator' }
    }
    # A successful Developer outcome intentionally leaves the task in
    # review_pending. That gate means run Reviewer next, not wait for a human
    # decision; human review decisions are evaluated only after independent
    # verification of the exact Reviewer artifact.
    $reevaluateDeveloperGate = $currentAgentId -eq 'developer' -and [string]$task.status -eq 'review_pending'
    $reevaluateReviewerGate = $currentAgentId -eq 'reviewer' -and [string]$task.status -eq 'review_pending'
    $reevaluateVerifierGate = $currentAgentId -eq 'review_verifier' -and [string]$task.status -eq 'review_pending'
    $reevaluatePipelineGate = $currentAgentId -eq 'pipeline_monitor' -and [string]$task.status -in @('waiting_for_input','held')
    $reevaluateOrchestratorGate = $currentAgentId -eq 'orchestrator'
    if (-not $authorityHandoffPending -and [string]$task.status -in @($chainConfig.stopStatuses) -and -not $reevaluateDeveloperGate -and -not $reevaluateReviewerGate -and -not $reevaluateVerifierGate -and -not $reevaluatePipelineGate -and -not $reevaluateOrchestratorGate) {
        return [pscustomobject]@{ Status='waiting'; Reason="Task gate '$([string]$task.status)' is active."; StartedAgents=@($started) }
    }
    # Health Check recovery is a control-plane transition. It must be able to
    # dispatch the first routed role even for intentionally single-role modes
    # such as requirements-only, which do not auto-continue after that role.
    if (-not $authorityHandoffPending -and ($currentAgentId -in @('orchestrator','health_check') -or [bool]$executionPolicy.ContinueAutomatically)) {
    switch ($currentAgentId) {
        'orchestrator' {
            if ($config.health.enabled -and (Test-PendingHealthRoute)) {
                $nextAgentId = 'health_check'
                break
            }
            $nextAgentId = Get-PendingCommentOwner -ExcludeAgentId 'health_check'
            if (-not $nextAgentId -and [bool]$executionPolicy.ContinueAutomatically -and [string]$task.status -notin @($chainConfig.stopStatuses)) {
                foreach ($candidate in $agentSequence) {
                    if ([string]$candidate -in @('orchestrator','health_check')) { continue }
                    $candidateStatus = if ($task.agentStatuses.PSObject.Properties[[string]$candidate]) { [string]$task.agentStatuses.([string]$candidate).status } else { 'pending' }
                    if ($candidateStatus -in @('pending','skipped')) { $nextAgentId = [string]$candidate; break }
                }
            }
        }
        'requirements_analyst' { $nextAgentId = Get-NextPolicyAgent -AgentId $currentAgentId -Task $task -ExecutionPolicy $executionPolicy }
        'developer' {
            $reusableReviewChain = if (!$managed) { Get-ReusableReviewChain -Task $task }
            if ($reusableReviewChain) {
                $reuseVerifiedReviewGate = $true
                if (-not $PrepareOnly) {
                    & (Join-Path $PSScriptRoot 'Add-TaskEvent.ps1') -TaskId $TaskId -Actor orchestrator -Type review-chain-reused -Summary "Reused the already completed Reviewer and Review Verifier artifacts for unchanged revision '$([string]$reusableReviewChain.ReviewedRevision)' and re-evaluated the normal post-verification decision gate without another model run." -Artifact ([string]$reusableReviewChain.VerificationPath) -Evidence @("implementation-result-sha256:$([string]$reusableReviewChain.ImplementationArtifactSha256)", "review-sha256:$([string]$reusableReviewChain.ReviewArtifactSha256)", "verification-sha256:$([string]$reusableReviewChain.VerificationArtifactSha256)", "reviewed-revision:$([string]$reusableReviewChain.ReviewedRevision)") -TargetAgentId review_verifier -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
                }
            }
            else {
                $nextAgentId = Get-NextPolicyAgent -AgentId $currentAgentId -Task $task -ExecutionPolicy $executionPolicy
            }
        }
        'reviewer' {
            $reviewPath = Join-Path $taskRoot 'review-result.json'
            if (-not (Test-Path -LiteralPath $reviewPath -PathType Leaf)) { throw 'Reviewer completed without review-result.json.' }
            $nextAgentId = Get-NextPolicyAgent -AgentId $currentAgentId -Task $task -ExecutionPolicy $executionPolicy
        }
        'review_verifier' {
            $reviewPath = Join-Path $taskRoot 'review-result.json'
            $verificationPath = Join-Path $taskRoot 'review-verification.json'
            if (-not (Test-Path -LiteralPath $reviewPath -PathType Leaf) -or -not (Test-Path -LiteralPath $verificationPath -PathType Leaf)) { throw 'Review Verifier completed without review-result.json and review-verification.json.' }
            $review = Get-Content -LiteralPath $reviewPath -Raw -Encoding UTF8 | ConvertFrom-Json
            $verification = Get-Content -LiteralPath $verificationPath -Raw -Encoding UTF8 | ConvertFrom-Json
            & (Join-Path $PSScriptRoot 'Test-AgentOutcomeArtifact.ps1') -TaskId $TaskId -AgentId review_verifier -ArtifactName 'review-verification.json' -Path $verificationPath -TaskRoot $taskRoot
            if ([string]$verification.verificationStatus -eq 'review-rework-required') {
                & (Join-Path $PSScriptRoot 'Set-AgentTaskStatus.ps1') -TaskId $TaskId -AgentId reviewer -AgentStatus pending -Stage review_verification_rework -Message 'Reviewer must correct rejected reviewCoverage or finding lifecycle claims.' -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
                & (Join-Path $PSScriptRoot 'Set-AgentTaskStatus.ps1') -TaskId $TaskId -AgentId review_verifier -AgentStatus pending -Stage verify_corrected_review -Message 'Review Verifier must independently verify the corrected Reviewer artifact.' -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
                $nextAgentId = 'reviewer'
                break
            }
            $coverageRepositoryId = & (Join-Path $PSScriptRoot 'Resolve-ReviewedDeliveryRepository.ps1') -Task $task -Review $review -Config $config -ConfigPath $ConfigPath -CodexHome $CodexHome
            $coverageGate = if ($coverageRepositoryId) { & (Join-Path $PSScriptRoot 'Test-PrePushReviewCoverage.ps1') -Review $review -Verification $verification -RepositoryId $coverageRepositoryId } else { [pscustomobject]@{ Allowed=$false; BlockingReasons=@('review scope is not a single delivery repository') } }
            $reviewSha256 = Get-EcosystemFileSha256 -Path $reviewPath
            $verificationById = @{}
            foreach ($entry in @($verification.findingVerifications)) { $verificationById[[string]$entry.findingId] = [string]$entry.verdict }
            $productFindings = @($review.findings | Where-Object { $verificationById[[string]$_.id] -in @('confirmed','needs-human') })
            $processFindings = @($review.agentProcessFindings | Where-Object { $verificationById[[string]$_.id] -in @('confirmed','needs-human') })
            $decisions = Get-LatestDecisions -ReviewedRevision ([string]$review.reviewedRevision) -ReviewArtifactSha256 $reviewSha256
            $techDebtPath = Join-Path $taskRoot 'tech-debt-items.json'
            $techDebtItems = if (Test-Path -LiteralPath $techDebtPath -PathType Leaf) { @((Get-Content -LiteralPath $techDebtPath -Raw -Encoding UTF8 | ConvertFrom-Json).items) } else { @() }
            $approvedProcess = @($processFindings | Where-Object { $decisions[[string]$_.id] -eq 'approved' })
            foreach ($finding in $approvedProcess) {
                $findingSummary = Get-FindingRoutingSummary -Finding $finding
                $null = Add-ApprovedFindingInput -FindingId ([string]$finding.id) -FindingSummary $findingSummary -TargetAgentId orchestrator -ReviewPath $reviewPath -VerificationPath $verificationPath -ReviewArtifactSha256 $reviewSha256
            }
            if ($productFindings.Count) {
                $undecided = @($productFindings | Where-Object { -not $decisions.ContainsKey([string]$_.id) })
                $deferred = @($productFindings | Where-Object { $decisions[[string]$_.id] -eq 'deferred' })
                $invalidBypasses = @($productFindings | Where-Object {
                    $findingId = [string]$_.id
                    $decisions[$findingId] -eq 'bypassed' -and -not @($techDebtItems | Where-Object { [string]$_.sourceFindingId -eq $findingId -and [string]$_.status -eq 'open' -and $_.PSObject.Properties['reviewArtifactSha256'] -and [string]$_.reviewArtifactSha256 -eq $reviewSha256 }).Count
                })
                $blocked = @($undecided) + @($deferred) + @($invalidBypasses)
                if ($blocked.Count) {
                    $message = "Review Verifier confirmed or escalated $($blocked.Count) product finding(s) that are undecided, deferred, or missing an open bypass tech-debt item."
                    & (Join-Path $PSScriptRoot 'Set-AgentTaskStatus.ps1') -TaskId $TaskId -Status review_pending -Stage review_decision_required -Message $message -ClearProcessId -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
                    return [pscustomobject]@{ Status='review-pending'; Reason=$message; StartedAgents=@($started) }
                }
                $approvedProduct = @($productFindings | Where-Object { $decisions[[string]$_.id] -eq 'approved' })
                if ($approvedProduct.Count) {
                    foreach ($finding in $approvedProduct) {
                        $findingSummary = Get-FindingRoutingSummary -Finding $finding
                        $null = Add-ApprovedFindingInput -FindingId ([string]$finding.id) -FindingSummary $findingSummary -TargetAgentId developer -ReviewPath $reviewPath -VerificationPath $verificationPath -ReviewArtifactSha256 $reviewSha256
                    }
                    & (Join-Path $PSScriptRoot 'Set-AgentTaskStatus.ps1') -TaskId $TaskId -AgentId developer -AgentStatus pending -Stage approved_review_rework -Message 'Approved Reviewer findings require Developer rework.' -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
                    & (Join-Path $PSScriptRoot 'Set-AgentTaskStatus.ps1') -TaskId $TaskId -AgentId reviewer -AgentStatus pending -Stage review_after_rework -Message 'Reviewer must validate the approved rework.' -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
                    & (Join-Path $PSScriptRoot 'Set-AgentTaskStatus.ps1') -TaskId $TaskId -AgentId review_verifier -AgentStatus pending -Stage verify_after_rework -Message 'Review Verifier must independently validate the rework review.' -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
                    if ('developer' -notin $agentSequence -or -not [bool]$executionPolicy.CodeChangesAllowed) {
                        return [pscustomobject]@{ Status='review-pending'; Reason="Approved findings require Developer, but execution mode '$([string]$executionPolicy.ExecutionMode)' forbids that continuation."; StartedAgents=@($started) }
                    }
                    $nextAgentId = 'developer'
                }
                else { $nextAgentId = Get-NextPolicyAgent -AgentId $currentAgentId -Task $task -ExecutionPolicy $executionPolicy }
            }
            else { $nextAgentId = Get-NextPolicyAgent -AgentId $currentAgentId -Task $task -ExecutionPolicy $executionPolicy }
            # Coverage restricts delivery, not independently verified local
            # remediation.  Evaluate it only after exact-review decisions have
            # selected the next role, so approved product findings can return
            # to Developer without treating a multi-repository review as a
            # delivery request.
            if ($nextAgentId -eq 'pipeline_monitor' -and -not [bool]$coverageGate.Allowed) {
                $message = "Independent verification confirmed blocking review coverage: $(@($coverageGate.BlockingReasons) -join ', '). Supply the missing evidence and rerun Reviewer."
                & (Join-Path $PSScriptRoot 'Set-AgentTaskStatus.ps1') -TaskId $TaskId -Status review_pending -Stage review_coverage_blocked -Message $message -ClearProcessId -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
                return [pscustomobject]@{ Status='review-pending'; Reason=$message; StartedAgents=@($started) }
            }
        }
        'pipeline_monitor' {
            $pipelinePath = Join-Path $taskRoot 'pipeline-result.json'
            if (-not (Test-Path -LiteralPath $pipelinePath -PathType Leaf)) {
                return [pscustomobject]@{ Status='waiting'; Reason='Pipeline Monitor completed without an exact-commit pipeline result.'; StartedAgents=@($started) }
            }
            $pipeline = Get-Content -LiteralPath $pipelinePath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ([string]$pipeline.overallResult -eq 'succeeded') {
                $prPath = Join-Path $taskRoot 'pull-request-status.json'
                if (-not (Test-Path -LiteralPath $prPath -PathType Leaf)) { return [pscustomobject]@{ Status='waiting'; Reason='Build succeeded; waiting for the first task PR status synchronization.'; StartedAgents=@($started) } }
                $prStatus = [string](Get-Content -LiteralPath $prPath -Raw -Encoding UTF8 | ConvertFrom-Json).status
                if ($prStatus -in @($config.pipeline.pullRequests.completedStatuses)) { $nextAgentId = 'orchestrator' }
                elseif ($prStatus -in @($config.pipeline.pullRequests.abandonedStatuses)) { return [pscustomobject]@{ Status='waiting'; Reason='The task PR was abandoned and requires human input.'; StartedAgents=@($started) } }
                else { return [pscustomobject]@{ Status='waiting'; Reason="Build succeeded; PR status is '$prStatus'."; StartedAgents=@($started) } }
            }
            elseif ($pipeline.PSObject.Properties['remediation'] -and [string]$pipeline.remediation.targetAgentId -eq 'developer' -and [string]$pipeline.remediation.status -eq 'pending') {
                & (Join-Path $PSScriptRoot 'Set-AgentTaskStatus.ps1') -TaskId $TaskId -AgentId reviewer -AgentStatus pending -Stage review_after_pipeline_fix -Message 'Reviewer must validate the pipeline remediation.' -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
                & (Join-Path $PSScriptRoot 'Set-AgentTaskStatus.ps1') -TaskId $TaskId -AgentId review_verifier -AgentStatus pending -Stage verify_after_pipeline_fix -Message 'Review Verifier must independently validate the remediated review.' -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
                & (Join-Path $PSScriptRoot 'Set-AgentTaskStatus.ps1') -TaskId $TaskId -AgentId pipeline_monitor -AgentStatus pending -Stage pipeline_after_remediation_review -Message 'Pipeline Monitor must validate the remediated exact commit after reviewed delivery.' -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
                $nextAgentId = 'developer'
            }
            else {
                $failureSignature = if ($pipeline.PSObject.Properties['remediation']) { [string]$pipeline.remediation.failureSignature } else { '' }
                $evidenceKey = if ([string]::IsNullOrWhiteSpace($failureSignature)) { "pipeline-result:$([string]$pipeline.overallResult)" } else { "pipeline-failure-signature:$failureSignature" }
                $existingHandoff = $false
                $ledgerPath = Join-Path $taskRoot 'task-ledger.jsonl'
                if (Test-Path -LiteralPath $ledgerPath -PathType Leaf) {
                    foreach ($line in @(Get-Content -LiteralPath $ledgerPath -Encoding UTF8)) {
                        if ([string]::IsNullOrWhiteSpace($line)) { continue }
                        try { $event = $line | ConvertFrom-Json } catch { continue }
                        if ([string]$event.type -eq 'agent-routing-request' -and [string]$event.targetAgentId -eq 'orchestrator' -and @($event.evidence) -contains $evidenceKey) {
                            $existingHandoff = $true
                            break
                        }
                    }
                }
                if ($existingHandoff) {
                    return [pscustomobject]@{ Status='waiting'; Reason="Pipeline result '$([string]$pipeline.overallResult)' already has an Orchestrator handoff."; StartedAgents=@($started) }
                }
                $reason = "Pipeline result '$([string]$pipeline.overallResult)' was not eligible for deterministic Developer remediation. Orchestrator must assign the remaining infrastructure, credential, Health Check, or human-input decision without asking the user to restart an agent."
                & (Join-Path $PSScriptRoot 'Add-TaskEvent.ps1') -TaskId $TaskId -Actor pipeline_monitor -Type agent-routing-request -Summary $reason -Artifact $pipelinePath -Evidence @($evidenceKey, $pipelinePath) -TargetAgentId orchestrator -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
                & (Join-Path $PSScriptRoot 'Set-AgentTaskStatus.ps1') -TaskId $TaskId -Status interrupted -AgentId orchestrator -AgentStatus pending -Stage pipeline_authority_handoff -Message $reason -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
                $nextAgentId = 'orchestrator'
            }
        }
        'health_check' {
            if (-not [bool]$executionPolicy.HasPersistedRoute) {
                $nextAgentId = 'orchestrator'
                break
            }
            $pendingCommentOwner = Get-PendingCommentOwner -ExcludeAgentId 'health_check' -IncludeOutOfSequence
            if ($pendingCommentOwner) {
                # An explicit manual closure is an already-authorized terminal
                # knowledge-only transition. Other out-of-mode input still
                # returns to Orchestrator for a fresh authority decision.
                $nextAgentId = if ($pendingCommentOwner -in $agentSequence) { $pendingCommentOwner } else { 'orchestrator' }
            }
            else {
                foreach ($candidate in $agentSequence) {
                    if ([string]$candidate -in @('orchestrator','health_check')) { continue }
                    $candidateStatus = if ($task.agentStatuses.PSObject.Properties[[string]$candidate]) { [string]$task.agentStatuses.([string]$candidate).status } else { 'pending' }
                    if ($candidateStatus -in @('pending','skipped')) {
                        $nextAgentId = [string]$candidate
                        break
                    }
                }
            }
        }
        'knowledge_keeper' {
            foreach ($candidate in $agentSequence) {
                if ($candidate -eq 'knowledge_keeper') { continue }
                if ([string]$task.agentStatuses.$candidate.status -ne 'completed') { $nextAgentId = $candidate; break }
            }
        }
    }
    }
    if ($reuseVerifiedReviewGate) {
        $currentAgentId = 'review_verifier'
        continue
    }
    if (-not $nextAgentId) { return [pscustomobject]@{ Status='completed'; StartedAgents=@($started) } }
    $transitionKey = $currentAgentId + '->' + $nextAgentId
    $transitionCounts[$transitionKey] = if ($transitionCounts.ContainsKey($transitionKey)) { [int]$transitionCounts[$transitionKey] + 1 } else { 1 }
    if ([int]$transitionCounts[$transitionKey] -gt [int]$chainConfig.maxTransitionRepeats) {
        return (Stop-AutomaticChain -Reason ('Automatic continuation stopped before transition ' + $transitionKey + ' because its maximum of ' + [int]$chainConfig.maxTransitionRepeats + ' repetitions was reached.'))
    }
    $nextAgentStatus = if ($task.agentStatuses.PSObject.Properties[$nextAgentId]) { [string]$task.agentStatuses.$nextAgentId.status } else { 'pending' }
    if ($nextAgentStatus -eq 'failed') {
        return [pscustomobject]@{
            Status = 'failed'
            Reason = "Target agent '$nextAgentId' is already failed and has handed evidence to Health Check."
            NextAgentId = $nextAgentId
            StartedAgents = @($started)
        }
    }
    if ($PrepareOnly) {
        return [pscustomobject]@{ Status='prepared'; NextAgentId=$nextAgentId; StartedAgents=@($started) }
    }

    $decision = & (Join-Path $PSScriptRoot 'Add-TaskEvent.ps1') -TaskId $TaskId -Actor orchestrator -Type routing-decision -Summary "Orchestrator selected '$nextAgentId' from the successful '$currentAgentId' outcome." -Evidence @("completed-agent:$currentAgentId", "transition:$transitionKey") -TargetAgentId $nextAgentId -ConfigPath $ConfigPath -CodexHome $CodexHome
    & (Join-Path $PSScriptRoot 'Add-TaskEvent.ps1') -TaskId $TaskId -Actor orchestrator -Type workflow-status -Summary "Orchestrator continuation scheduled '$nextAgentId' after '$currentAgentId'." -Evidence @("orchestrator-decision:$([string]$decision.eventId)") -TargetAgentId $nextAgentId -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
    $repositoryIds = if ($task.PSObject.Properties['repositoryIds']) { @($task.repositoryIds) } elseif ($task.PSObject.Properties['repositoryId'] -and $task.repositoryId) { @([string]$task.repositoryId) } else { @() }
    if (-not @($repositoryIds).Count) { throw "Task '$TaskId' has no repository scope for automatic continuation." }
    $workflowParameters = @{
        Mode=[string]$task.mode; TaskSelector=[string]$task.selector; TaskId=$TaskId
        RepositoryIds=@($repositoryIds); UserInstruction="Automatic continuation after '$currentAgentId'. Run only '$nextAgentId' and stop at every human-input or approval gate."
        Resume=$true; TargetAgentId=$nextAgentId; SkipChainContinuation=$true; ConfigPath=$ConfigPath; CodexHome=$CodexHome
    }
    if ($ExecutionRunId) { $workflowParameters.ExecutionRunId = $ExecutionRunId }
    if ($WorkspaceLeaseId) { $workflowParameters.WorkspaceLeaseId = $WorkspaceLeaseId }
    if ($ElevatedApproved -or [bool]$chainConfig.useElevatedExecution) { $workflowParameters.ElevatedApproved = $true }
    $started.Add($nextAgentId)
    & (Join-Path $PSScriptRoot 'Start-DevelopmentWorkflow.ps1') @workflowParameters | Out-Null
    $currentAgentId = $nextAgentId
}

Stop-AutomaticChain -Reason ('Automatic continuation reached its configured limit of ' + [int]$chainConfig.maxChainSteps + ' steps before reaching a terminal gate.')
}
finally {
    $continuationLock.Dispose()
}
