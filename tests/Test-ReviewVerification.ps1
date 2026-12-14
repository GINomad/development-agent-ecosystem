[CmdletBinding()]
param(
    [string] $ConfigPath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'config\agents.json'),
    [string] $OutputRoot = (Join-Path (Split-Path -Parent $PSScriptRoot) '.test-output\review-verification')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts\AgentEcosystem.psm1') -Force

$root = Get-EcosystemRoot
$taskId = 'rv-' + [guid]::NewGuid().ToString('N').Substring(0, 16)
$runRoot = Join-Path $OutputRoot $taskId
$stateRoot = Join-Path $runRoot 'state'
$testConfigPath = Join-Path $runRoot 'agents.json'
$taskRoot = Join-Path $stateRoot "tasks\$taskId"
$reviewPath = Join-Path $taskRoot 'review-result.json'
$verificationPath = Join-Path $taskRoot 'review-verification.json'
$dimensions = @('requirements','correctness','security','regression','testing','maintainability','performance','concurrency','configuration-deployment','documentation','dependency-injection','data-access','type-layout','disposable-ownership')

function Write-JsonFile {
    param([Parameter(Mandatory)][string] $Path, [Parameter(Mandatory)] $Value)
    $parent = Split-Path -Parent $Path
    if ($parent) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    Write-Utf8NoBom -Path $Path -Content (($Value | ConvertTo-Json -Depth 30) + [Environment]::NewLine)
}

function Assert-Throws {
    param([Parameter(Mandatory)][scriptblock] $Action, [Parameter(Mandatory)][string] $Pattern)
    try {
        & $Action
    }
    catch {
        if ($_.Exception.Message -notmatch $Pattern) {
            throw "Expected error matching '$Pattern', received: $($_.Exception.Message)"
        }
        return
    }
    throw "Expected action to fail with '$Pattern'."
}

function New-CoverageMatrix {
    @($dimensions | ForEach-Object {
        [ordered]@{
            dimension = $_
            status = 'covered'
            evidence = @("direct evidence for $_")
            falsificationAttempts = @("attempted to disprove $_ coverage")
            notes = "Reviewed $_ against the current revision."
        }
    })
}

function New-Finding {
    [ordered]@{
        id = 'REV-101'
        severity = 'high'
        category = 'correctness'
        location = 'src/example.ps1:17'
        evidence = 'The current branch reproduces the incorrect transition.'
        impact = 'A valid task can skip its required gate.'
        correctionDirection = 'Preserve the gate until independent verification succeeds.'
        decisionStatus = 'proposed'
    }
}

function New-Review {
    param(
        [Parameter(Mandatory)][string] $Revision,
        [Parameter(Mandatory)][ValidateSet('new','unchanged','resolved','regressed')][string] $LifecycleStatus
    )
    $active = $LifecycleStatus -ne 'resolved'
    [object[]] $currentFindings = @()
    if ($active) { $currentFindings = @((New-Finding)) }
    $lifecycle = [ordered]@{
        findingId = 'REV-101'
        status = $LifecycleStatus
        firstSeenRevision = 'rev-1'
        lastObservedRevision = if ($active) { $Revision } else { 'rev-2' }
        evidence = "Lifecycle $LifecycleStatus was checked at $Revision."
    }
    if ($LifecycleStatus -eq 'resolved') { $lifecycle.resolvedRevision = $Revision }
    if ($LifecycleStatus -eq 'regressed') { $lifecycle.previousResolutionRevision = 'rev-3' }
    [ordered]@{
        taskId = $taskId
        reviewedRevision = $Revision
        requirementsRevision = 'requirements-v1'
        reviewScope = [ordered]@{ mode='full-task-diff'; repositories=@([ordered]@{ repositoryId='synthetic'; baseRevision='base-rev'; targetRevision=$Revision; changedFiles=@('src/example.ps1') }); notes='Synthetic cumulative review boundary.' }
        requirementTraceability = @([ordered]@{
            requirementId = 'REQ-1'
            requirementText = 'Review must use an independent verifier.'
            implementationStatus = 'verified'
            codeReferences = @([ordered]@{
                repositoryId = 'synthetic'
                filePath = 'src/example.ps1'
                startLine = 17
                evidence = 'The gate is represented at this line.'
            })
            testEvidence = @('Targeted review verification test')
            scenarioResults = @()
            notes = 'Synthetic contract fixture.'
        })
        reviewCoverage = @(New-CoverageMatrix)
        findings = $currentFindings
        heldScopeViolations = @()
        agentProcessFindings = @()
        findingLifecycle = @($lifecycle)
        summary = "Review at $Revision with lifecycle $LifecycleStatus."
    }
}

function New-Verification {
    param(
        [Parameter(Mandatory)] $Review,
        [ValidateSet('confirmed','rejected')][string] $FindingVerdict = 'confirmed',
        [ValidateSet('confirmed','rejected')][string] $LifecycleVerdict = 'confirmed',
        [ValidateSet('passed','review-rework-required')][string] $Status = 'passed'
    )
    $reviewSha256 = Get-EcosystemFileSha256 -Path $reviewPath
    [object[]] $findingVerifications = @()
    if (@($Review.findings).Count) {
        $findingVerifications = @([ordered]@{
            findingId = 'REV-101'
            findingKind = 'product'
            verdict = $FindingVerdict
            evidence = @('Independent reproduction evidence.')
            falsificationAttempts = @('Tested the inverse transition and nearby boundary.')
            notes = 'Independent finding verdict.'
        })
    }
    [ordered]@{
        taskId = $taskId
        reviewedRevision = [string]$Review.reviewedRevision
        reviewArtifactSha256 = $reviewSha256
        verificationStatus = $Status
        scopeVerification = [ordered]@{ verdict='confirmed'; evidence=@('Reconstructed the synthetic cumulative diff.'); falsificationAttempts=@('Compared repository, base, target, and changed file list.'); notes='Scope claim survived independent verification.' }
        coverageVerification = @($Review.reviewCoverage | ForEach-Object {
            [ordered]@{
                dimension = [string]$_.dimension
                claimedStatus = [string]$_.status
                verdict = 'confirmed'
                evidence = @("independent evidence for $([string]$_.dimension)")
                falsificationAttempts = @("attempted to disprove $([string]$_.dimension) coverage")
                notes = 'The claim survived the independent check.'
            }
        })
        findingVerifications = [object[]]@($findingVerifications)
        lifecycleVerifications = @($Review.findingLifecycle | ForEach-Object {
            [ordered]@{
                findingId = [string]$_.findingId
                claimedStatus = [string]$_.status
                verdict = $LifecycleVerdict
                evidence = @('Compared current evidence with immutable prior snapshots.')
                notes = 'Independent lifecycle verdict.'
            }
        })
        summary = 'Independent verification completed.'
    }
}

$scenarioTaskId = 'rv-scenario-' + [guid]::NewGuid().ToString('N').Substring(0, 12)
$scenarioTaskRoot = Join-Path $runRoot $scenarioTaskId
$scenarioReviewPath = Join-Path $scenarioTaskRoot 'review-result.json'
$scenarioCommit = '1111111111111111111111111111111111111111'
$scenarioRequirements = [ordered]@{
    taskId = $scenarioTaskId
    requirements = @(
        [ordered]@{ id='REQ-A'; acceptanceScenarioIds=@('SCN-SHARED','SCN-A') },
        [ordered]@{ id='REQ-B'; acceptanceScenarioIds=@('SCN-SHARED') }
    )
    verificationScenarios = @(
        [ordered]@{ id='SCN-SHARED'; requirementIds=@('REQ-A','REQ-B') },
        [ordered]@{ id='SCN-A'; requirementIds=@('REQ-A') }
    )
}
$scenarioReview = New-Review -Revision $scenarioCommit -LifecycleStatus resolved
$scenarioReview.taskId = $scenarioTaskId
$scenarioReview.findingLifecycle = @()
$scenarioReview.requirementTraceability = @(
    [ordered]@{
        requirementId='REQ-A'; requirementText='Requirement A'; implementationStatus='verified'; codeReferences=@(); testEvidence=@('Synthetic shared-scenario regression fixture.')
        scenarioResults=@(
            [ordered]@{ scenarioId='SCN-SHARED'; verdict='verified'; evidence=@('Shared scenario verified for requirement A.'); commit=$scenarioCommit },
            [ordered]@{ scenarioId='SCN-A'; verdict='verified'; evidence=@('Scenario A verified.'); commit=$scenarioCommit }
        )
        notes='Requirement A links the shared and A-only scenarios.'
    },
    [ordered]@{
        requirementId='REQ-B'; requirementText='Requirement B'; implementationStatus='verified'; codeReferences=@(); testEvidence=@('Synthetic shared-scenario regression fixture.')
        scenarioResults=@(
            [ordered]@{ scenarioId='SCN-SHARED'; verdict='verified'; evidence=@('Shared scenario independently verified for requirement B.'); commit=$scenarioCommit }
        )
        notes='Requirement B links the same shared scenario.'
    }
)
Write-JsonFile -Path (Join-Path $scenarioTaskRoot 'requirements-analysis.json') -Value $scenarioRequirements
Write-JsonFile -Path $scenarioReviewPath -Value $scenarioReview
& (Join-Path $root 'scripts\Test-AgentOutcomeArtifact.ps1') -TaskId $scenarioTaskId -AgentId reviewer -ArtifactName 'review-result.json' -Path $scenarioReviewPath -TaskRoot $scenarioTaskRoot

$missingLinkedScenarioReview = $scenarioReview | ConvertTo-Json -Depth 30 | ConvertFrom-Json
$missingLinkedScenarioReview.requirementTraceability[1].scenarioResults = @()
Write-JsonFile -Path $scenarioReviewPath -Value $missingLinkedScenarioReview
Assert-Throws -Pattern "Requirement trace 'REQ-B' must verify each linked acceptance scenario exactly once" -Action {
    & (Join-Path $root 'scripts\Test-AgentOutcomeArtifact.ps1') -TaskId $scenarioTaskId -AgentId reviewer -ArtifactName 'review-result.json' -Path $scenarioReviewPath -TaskRoot $scenarioTaskRoot
}

$duplicateLinkedScenarioReview = $scenarioReview | ConvertTo-Json -Depth 30 | ConvertFrom-Json
$duplicateLinkedScenarioReview.requirementTraceability[1].scenarioResults = @($duplicateLinkedScenarioReview.requirementTraceability[1].scenarioResults) + @($duplicateLinkedScenarioReview.requirementTraceability[1].scenarioResults[0])
Write-JsonFile -Path $scenarioReviewPath -Value $duplicateLinkedScenarioReview
Assert-Throws -Pattern "Requirement trace 'REQ-B' must verify each linked acceptance scenario exactly once" -Action {
    & (Join-Path $root 'scripts\Test-AgentOutcomeArtifact.ps1') -TaskId $scenarioTaskId -AgentId reviewer -ArtifactName 'review-result.json' -Path $scenarioReviewPath -TaskRoot $scenarioTaskRoot
}
Write-JsonFile -Path $scenarioReviewPath -Value $scenarioReview

New-Item -ItemType Directory -Path $runRoot -Force | Out-Null
$testConfig = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
$testConfig.runtime.stateRoot = $stateRoot
Write-JsonFile -Path $testConfigPath -Value $testConfig
& (Join-Path $root 'scripts\New-AgentTask.ps1') -TaskId $taskId -TaskSelector 'synthetic-review-verification' -Mode manual -RepositoryIds azure-planningspace-ps-excel-agent -ConfigPath $testConfigPath | Out-Null

$reviewOne = New-Review -Revision 'rev-1' -LifecycleStatus new
$firstIncrementalReview = $reviewOne | ConvertTo-Json -Depth 30 | ConvertFrom-Json
$firstIncrementalReview.reviewScope = [pscustomobject][ordered]@{ mode='incremental'; priorReviewArtifactSha256=('0' * 64); repositories=@($firstIncrementalReview.reviewScope.repositories); notes='Synthetic invalid first incremental boundary.' }
Write-JsonFile -Path $reviewPath -Value $firstIncrementalReview
Assert-Throws -Pattern 'first persisted review must use full-task-diff' -Action {
    & (Join-Path $root 'scripts\Test-AgentOutcomeArtifact.ps1') -TaskId $taskId -AgentId reviewer -ArtifactName 'review-result.json' -Path $reviewPath -TaskRoot $taskRoot
}
Write-JsonFile -Path $reviewPath -Value $reviewOne
& (Join-Path $root 'scripts\Publish-AgentOutcome.ps1') -TaskId $taskId -AgentId reviewer -Summary 'Synthetic first review published.' -ArtifactNames 'review-result.json' -ConfigPath $testConfigPath | Out-Null
$snapshotOne = & (Join-Path $root 'scripts\Save-ReviewArtifactSnapshot.ps1') -TaskId $taskId -ConfigPath $testConfigPath
$snapshotOneRepeat = & (Join-Path $root 'scripts\Save-ReviewArtifactSnapshot.ps1') -TaskId $taskId -ConfigPath $testConfigPath
$historyOne = Get-Content -LiteralPath $snapshotOne.IndexPath -Raw -Encoding UTF8 | ConvertFrom-Json
if (@($historyOne.snapshots).Count -ne 1 -or [string]$snapshotOne.ReviewSha256 -ne [string]$snapshotOneRepeat.ReviewSha256) {
    throw 'Review snapshots must be immutable and idempotent for the same artifact hash.'
}
$verifiedReviewOne = New-Verification -Review $reviewOne
Write-JsonFile -Path $verificationPath -Value $verifiedReviewOne
& (Join-Path $root 'scripts\Test-AgentOutcomeArtifact.ps1') -TaskId $taskId -AgentId review_verifier -ArtifactName 'review-verification.json' -Path $verificationPath -TaskRoot $taskRoot

$invalidCoverageVerification = $verifiedReviewOne | ConvertTo-Json -Depth 30 | ConvertFrom-Json
$invalidCoverageVerification.coverageVerification = @($invalidCoverageVerification.coverageVerification | Select-Object -First 10)
Write-JsonFile -Path $verificationPath -Value $invalidCoverageVerification
Assert-Throws -Pattern 'verify every reviewCoverage dimension exactly once' -Action {
    & (Join-Path $root 'scripts\Test-AgentOutcomeArtifact.ps1') -TaskId $taskId -AgentId review_verifier -ArtifactName 'review-verification.json' -Path $verificationPath -TaskRoot $taskRoot
}
Write-JsonFile -Path $verificationPath -Value $verifiedReviewOne
& (Join-Path $root 'scripts\Test-AgentOutcomeArtifact.ps1') -TaskId $taskId -AgentId review_verifier -ArtifactName 'review-verification.json' -Path $verificationPath -TaskRoot $taskRoot

$reviewTwo = New-Review -Revision 'rev-2' -LifecycleStatus unchanged
$reviewTwo.reviewScope = [ordered]@{ mode='incremental'; priorReviewArtifactSha256=[string]$snapshotOne.ReviewSha256; repositories=@([ordered]@{ repositoryId='synthetic'; baseRevision='base-rev'; targetRevision='rev-2'; changedFiles=@('src/example.ps1') }); notes='Synthetic exact-SHA-bound incremental review boundary.' }
Write-JsonFile -Path $reviewPath -Value $reviewTwo
& (Join-Path $root 'scripts\Test-AgentOutcomeArtifact.ps1') -TaskId $taskId -AgentId reviewer -ArtifactName 'review-result.json' -Path $reviewPath -TaskRoot $taskRoot
$snapshotTwo = & (Join-Path $root 'scripts\Save-ReviewArtifactSnapshot.ps1') -TaskId $taskId -ConfigPath $testConfigPath

$reviewThree = New-Review -Revision 'rev-3' -LifecycleStatus resolved
$reviewThree.reviewScope = [ordered]@{ mode='incremental'; priorReviewArtifactSha256=[string]$snapshotTwo.ReviewSha256; repositories=@([ordered]@{ repositoryId='synthetic'; baseRevision='base-rev'; targetRevision='rev-3'; changedFiles=@('src/example.ps1') }); notes='Synthetic consecutive exact-SHA-bound incremental review boundary.' }
$skippedIncrementalReview = $reviewThree | ConvertTo-Json -Depth 30 | ConvertFrom-Json
$skippedIncrementalReview.reviewScope.priorReviewArtifactSha256 = [string]$snapshotOne.ReviewSha256
Write-JsonFile -Path $reviewPath -Value $skippedIncrementalReview
Assert-Throws -Pattern 'exact immediately preceding review artifact' -Action {
    & (Join-Path $root 'scripts\Test-AgentOutcomeArtifact.ps1') -TaskId $taskId -AgentId reviewer -ArtifactName 'review-result.json' -Path $reviewPath -TaskRoot $taskRoot
}
Write-JsonFile -Path $reviewPath -Value $reviewThree
$staleAnchorVerification = $verifiedReviewOne | ConvertTo-Json -Depth 30 | ConvertFrom-Json
Write-JsonFile -Path $verificationPath -Value $staleAnchorVerification
Assert-Throws -Pattern 'immediately prior review bound to the exact preceding artifact' -Action {
    & (Join-Path $root 'scripts\Test-AgentOutcomeArtifact.ps1') -TaskId $taskId -AgentId reviewer -ArtifactName 'review-result.json' -Path $reviewPath -TaskRoot $taskRoot
}
Write-JsonFile -Path $reviewPath -Value $reviewTwo
$verifiedReviewTwo = New-Verification -Review $reviewTwo
Write-JsonFile -Path $verificationPath -Value $verifiedReviewTwo
& (Join-Path $root 'scripts\Test-AgentOutcomeArtifact.ps1') -TaskId $taskId -AgentId review_verifier -ArtifactName 'review-verification.json' -Path $verificationPath -TaskRoot $taskRoot
Write-JsonFile -Path $reviewPath -Value $reviewThree
& (Join-Path $root 'scripts\Test-AgentOutcomeArtifact.ps1') -TaskId $taskId -AgentId reviewer -ArtifactName 'review-result.json' -Path $reviewPath -TaskRoot $taskRoot
& (Join-Path $root 'scripts\Save-ReviewArtifactSnapshot.ps1') -TaskId $taskId -ConfigPath $testConfigPath | Out-Null

$reviewFour = New-Review -Revision 'rev-4' -LifecycleStatus regressed
Write-JsonFile -Path $reviewPath -Value $reviewFour
& (Join-Path $root 'scripts\Test-AgentOutcomeArtifact.ps1') -TaskId $taskId -AgentId reviewer -ArtifactName 'review-result.json' -Path $reviewPath -TaskRoot $taskRoot

$invalidLifecycle = $reviewFour | ConvertTo-Json -Depth 30 | ConvertFrom-Json
$invalidLifecycle.findingLifecycle[0].firstSeenRevision = 'rev-4'
Write-JsonFile -Path $reviewPath -Value $invalidLifecycle
Assert-Throws -Pattern 'original first-seen' -Action {
    & (Join-Path $root 'scripts\Test-AgentOutcomeArtifact.ps1') -TaskId $taskId -AgentId reviewer -ArtifactName 'review-result.json' -Path $reviewPath -TaskRoot $taskRoot
}
Write-JsonFile -Path $reviewPath -Value $reviewFour
& (Join-Path $root 'scripts\Save-ReviewArtifactSnapshot.ps1') -TaskId $taskId -ConfigPath $testConfigPath | Out-Null

& (Join-Path $root 'scripts\Set-AgentTaskStatus.ps1') -TaskId $taskId -Status review_pending -AgentId reviewer -AgentStatus completed -Stage review_completed -Message 'Synthetic Reviewer outcome is ready for independent verification.' -ConfigPath $testConfigPath | Out-Null
$reviewContinuation = & (Join-Path $root 'scripts\Continue-AgentChain.ps1') -TaskId $taskId -CompletedAgentId reviewer -PrepareOnly -ConfigPath $testConfigPath
if ([string]$reviewContinuation.Status -ne 'prepared' -or [string]$reviewContinuation.NextAgentId -ne 'review_verifier') {
    throw 'Reviewer completion must route to the independent Review Verifier.'
}

$verification = New-Verification -Review $reviewFour
Write-JsonFile -Path $verificationPath -Value $verification
& (Join-Path $root 'scripts\Test-AgentOutcomeArtifact.ps1') -TaskId $taskId -AgentId review_verifier -ArtifactName 'review-verification.json' -Path $verificationPath -TaskRoot $taskRoot

$emptyFalsificationVerification = $verification | ConvertTo-Json -Depth 30 | ConvertFrom-Json
$emptyFalsificationVerification.coverageVerification[0].falsificationAttempts = @()
Write-JsonFile -Path $verificationPath -Value $emptyFalsificationVerification
Assert-Throws -Pattern 'lacks a supported verdict or independent evidence' -Action {
    & (Join-Path $root 'scripts\Test-AgentOutcomeArtifact.ps1') -TaskId $taskId -AgentId review_verifier -ArtifactName 'review-verification.json' -Path $verificationPath -TaskRoot $taskRoot
}

$rejectedScopeVerification = $verification | ConvertTo-Json -Depth 30 | ConvertFrom-Json
$rejectedScopeVerification.scopeVerification.verdict = 'rejected'
Write-JsonFile -Path $verificationPath -Value $rejectedScopeVerification
Assert-Throws -Pattern "status must be 'review-rework-required'" -Action {
    & (Join-Path $root 'scripts\Test-AgentOutcomeArtifact.ps1') -TaskId $taskId -AgentId review_verifier -ArtifactName 'review-verification.json' -Path $verificationPath -TaskRoot $taskRoot
}
$rejectedScopeVerification.verificationStatus = 'review-rework-required'
Write-JsonFile -Path $verificationPath -Value $rejectedScopeVerification
& (Join-Path $root 'scripts\Test-AgentOutcomeArtifact.ps1') -TaskId $taskId -AgentId review_verifier -ArtifactName 'review-verification.json' -Path $verificationPath -TaskRoot $taskRoot

$staleVerification = $verification | ConvertTo-Json -Depth 30 | ConvertFrom-Json
$staleVerification.reviewArtifactSha256 = ('0' * 64)
Write-JsonFile -Path $verificationPath -Value $staleVerification
Assert-Throws -Pattern 'stale' -Action {
    & (Join-Path $root 'scripts\Test-AgentOutcomeArtifact.ps1') -TaskId $taskId -AgentId review_verifier -ArtifactName 'review-verification.json' -Path $verificationPath -TaskRoot $taskRoot
}

$invalidReview = $reviewFour | ConvertTo-Json -Depth 30 | ConvertFrom-Json
$invalidReview.reviewCoverage = @($invalidReview.reviewCoverage | Select-Object -First 10)
Write-JsonFile -Path $reviewPath -Value $invalidReview
Assert-Throws -Pattern 'every configured review dimension exactly once' -Action {
    & (Join-Path $root 'scripts\Test-AgentOutcomeArtifact.ps1') -TaskId $taskId -AgentId reviewer -ArtifactName 'review-result.json' -Path $reviewPath -TaskRoot $taskRoot
}

Write-JsonFile -Path $reviewPath -Value $reviewFour
$rejectedFindingVerification = New-Verification -Review $reviewFour -FindingVerdict rejected
Write-JsonFile -Path $verificationPath -Value $rejectedFindingVerification
& (Join-Path $root 'scripts\Test-AgentOutcomeArtifact.ps1') -TaskId $taskId -AgentId review_verifier -ArtifactName 'review-verification.json' -Path $verificationPath -TaskRoot $taskRoot
Assert-Throws -Pattern 'rejected by Review Verifier' -Action {
    & (Join-Path $root 'scripts\Set-ReviewDecision.ps1') -TaskId $taskId -FindingId 'REV-101' -Decision approved -DecidedBy 'test-user' -ConfigPath $testConfigPath
}

$rejectedLifecycleVerification = New-Verification -Review $reviewFour -LifecycleVerdict rejected -Status review-rework-required
Write-JsonFile -Path $verificationPath -Value $rejectedLifecycleVerification
& (Join-Path $root 'scripts\Test-AgentOutcomeArtifact.ps1') -TaskId $taskId -AgentId review_verifier -ArtifactName 'review-verification.json' -Path $verificationPath -TaskRoot $taskRoot
$rejectedLifecycleVerification.verificationStatus = 'passed'
Write-JsonFile -Path $verificationPath -Value $rejectedLifecycleVerification
Assert-Throws -Pattern "status must be 'review-rework-required'" -Action {
    & (Join-Path $root 'scripts\Test-AgentOutcomeArtifact.ps1') -TaskId $taskId -AgentId review_verifier -ArtifactName 'review-verification.json' -Path $verificationPath -TaskRoot $taskRoot
}

$rejectedLifecycleVerification.verificationStatus = 'review-rework-required'
Write-JsonFile -Path $verificationPath -Value $rejectedLifecycleVerification
& (Join-Path $root 'scripts\Set-AgentTaskStatus.ps1') -TaskId $taskId -Status review_pending -AgentId review_verifier -AgentStatus completed -Stage verification_completed -Message 'Synthetic verification requires Reviewer rework.' -ConfigPath $testConfigPath | Out-Null
$reworkContinuation = & (Join-Path $root 'scripts\Continue-AgentChain.ps1') -TaskId $taskId -CompletedAgentId review_verifier -PrepareOnly -ConfigPath $testConfigPath
if ([string]$reworkContinuation.Status -ne 'prepared' -or [string]$reworkContinuation.NextAgentId -ne 'reviewer') {
    throw 'Rejected coverage or lifecycle verification must route back to Reviewer.'
}
$reworkTask = Get-Content -LiteralPath (Join-Path $taskRoot 'task.json') -Raw -Encoding UTF8 | ConvertFrom-Json
if ([string]$reworkTask.agentStatuses.reviewer.status -ne 'pending' -or [string]$reworkTask.agentStatuses.review_verifier.status -ne 'pending') {
    throw 'Reviewer and Review Verifier must both be reset before rework verification.'
}

Write-JsonFile -Path $verificationPath -Value $rejectedFindingVerification
& (Join-Path $root 'scripts\Set-AgentTaskStatus.ps1') -TaskId $taskId -Status review_pending -AgentId reviewer -AgentStatus completed -Stage review_completed -Message 'Synthetic corrected review completed.' -ConfigPath $testConfigPath | Out-Null
& (Join-Path $root 'scripts\Set-AgentTaskStatus.ps1') -TaskId $taskId -AgentId review_verifier -AgentStatus completed -Stage verification_completed -Message 'Synthetic finding was rejected by the independent verifier.' -ConfigPath $testConfigPath | Out-Null
$rejectedFindingContinuation = & (Join-Path $root 'scripts\Continue-AgentChain.ps1') -TaskId $taskId -CompletedAgentId review_verifier -PrepareOnly -ConfigPath $testConfigPath
if ([string]$rejectedFindingContinuation.Status -ne 'prepared' -or [string]$rejectedFindingContinuation.NextAgentId -ne 'pipeline_monitor') {
    throw 'A verifier-rejected finding must remain auditable without blocking pipeline continuation.'
}

Write-JsonFile -Path $verificationPath -Value $verification
& (Join-Path $root 'scripts\Set-AgentTaskStatus.ps1') -TaskId $taskId -Status review_pending -AgentId review_verifier -AgentStatus completed -Stage verification_completed -Message 'Synthetic finding was confirmed by the independent verifier.' -ConfigPath $testConfigPath | Out-Null
$confirmedFindingContinuation = & (Join-Path $root 'scripts\Continue-AgentChain.ps1') -TaskId $taskId -CompletedAgentId review_verifier -PrepareOnly -ConfigPath $testConfigPath
if ([string]$confirmedFindingContinuation.Status -ne 'review-pending' -or [string]$confirmedFindingContinuation.Reason -notmatch 'undecided') {
    throw 'A verifier-confirmed finding without a human decision must stop at the review decision gate.'
}

$decision = & (Join-Path $root 'scripts\Set-ReviewDecision.ps1') -TaskId $taskId -FindingId 'REV-101' -Decision approved -DecidedBy 'test-user' -ConfigPath $testConfigPath
if ([string]$decision.reviewedRevision -ne 'rev-4' -or [string]$decision.reviewArtifactSha256 -ne [string]$verification.reviewArtifactSha256 -or [string]$decision.verificationVerdict -ne 'confirmed') {
    throw 'A human decision must be bound to the exact independently verified review artifact.'
}

$bypassDecision = & (Join-Path $root 'scripts\Set-ReviewDecision.ps1') -TaskId $taskId -FindingId 'REV-101' -Decision bypassed -DecidedBy 'test-user' -Note 'Accepted temporarily and tracked as explicit review debt.' -ConfigPath $testConfigPath
if ([string]$bypassDecision.techDebtItemId -ne 'TD-REV-101') { throw 'A bypass decision must create exact-review-bound technical debt.' }
$debtPath = Join-Path $taskRoot 'tech-debt-items.json'
$legacyDebt = Get-Content -LiteralPath $debtPath -Raw -Encoding UTF8 | ConvertFrom-Json
foreach ($propertyName in @('reviewVerificationArtifact','reviewedRevision','reviewArtifactSha256')) { $legacyDebt.items[0].PSObject.Properties.Remove($propertyName) }
Write-JsonFile -Path $debtPath -Value $legacyDebt
$migratedDebt = & (Join-Path $root 'scripts\New-ReviewTechDebtItem.ps1') -TaskId $taskId -FindingId 'REV-101' -Reason 'Accepted temporarily and migrated to exact review binding.' -CreatedBy 'test-user' -ConfigPath $testConfigPath
if ([string]$migratedDebt.reviewArtifactSha256 -ne [string]$verification.reviewArtifactSha256 -or [string]$migratedDebt.reviewedRevision -ne 'rev-4' -or @($migratedDebt.previousReviewBindings).Count -ne 1) {
    throw 'Legacy bypass debt must migrate fail-closed to the current independently verified review binding.'
}
$resolvedDebt = Get-Content -LiteralPath $debtPath -Raw -Encoding UTF8 | ConvertFrom-Json
$resolvedDebt.items[0].status = 'resolved'
Write-JsonFile -Path $debtPath -Value $resolvedDebt
$reopenedDebt = & (Join-Path $root 'scripts\New-ReviewTechDebtItem.ps1') -TaskId $taskId -FindingId 'REV-101' -Reason 'Explicitly bypassed again after debt resolution.' -CreatedBy 'test-user' -ConfigPath $testConfigPath
if ([string]$reopenedDebt.status -ne 'open' -or [string]$reopenedDebt.reviewArtifactSha256 -ne [string]$verification.reviewArtifactSha256) {
    throw 'A repeated explicit bypass must reopen the exact-review-bound technical-debt item.'
}
$invalidDebtReview = New-Review -Revision 'rev-5' -LifecycleStatus unchanged
Write-JsonFile -Path $reviewPath -Value $invalidDebtReview
Assert-Throws -Pattern 'must be omitted from active findings' -Action {
    & (Join-Path $root 'scripts\Test-AgentOutcomeArtifact.ps1') -TaskId $taskId -AgentId reviewer -ArtifactName 'review-result.json' -Path $reviewPath -TaskRoot $taskRoot
}
$reviewFive = New-Review -Revision 'rev-5' -LifecycleStatus unchanged
$reviewFive.findings = @()
$reviewFive.summary = 'The finding remains observable but is represented by open bypass debt instead of the active decision gate.'
$reviewFive.findingLifecycle[0].evidence = 'REV-101 remains observable at rev-5 and is tracked by open TD-REV-101.'
Write-JsonFile -Path $reviewPath -Value $reviewFive
& (Join-Path $root 'scripts\Test-AgentOutcomeArtifact.ps1') -TaskId $taskId -AgentId reviewer -ArtifactName 'review-result.json' -Path $reviewPath -TaskRoot $taskRoot
& (Join-Path $root 'scripts\Save-ReviewArtifactSnapshot.ps1') -TaskId $taskId -ConfigPath $testConfigPath | Out-Null
$verificationFive = New-Verification -Review $reviewFive
Write-JsonFile -Path $verificationPath -Value $verificationFive
& (Join-Path $root 'scripts\Test-AgentOutcomeArtifact.ps1') -TaskId $taskId -AgentId review_verifier -ArtifactName 'review-verification.json' -Path $verificationPath -TaskRoot $taskRoot
if (@($verificationFive.findingVerifications).Count -ne 0 -or [string]$verificationFive.lifecycleVerifications[0].claimedStatus -ne 'unchanged') {
    throw 'Open bypass debt must remain lifecycle-auditable without re-entering active finding verification.'
}

$originalTaskId=$taskId; $originalTaskRoot=$taskRoot; $originalReviewPath=$reviewPath; $originalVerificationPath=$verificationPath
$taskId=$originalTaskId+'-pending'; $taskRoot=Join-Path $stateRoot "tasks\$taskId"
$reviewPath=Join-Path $taskRoot 'review-result.json'; $verificationPath=Join-Path $taskRoot 'review-verification.json'
& (Join-Path $root 'scripts/New-AgentTask.ps1') -TaskId $taskId -TaskSelector 'synthetic-pending-publication' -Mode manual -RepositoryIds azure-planningspace-ps-excel-agent -ConfigPath $testConfigPath | Out-Null
$pendingTask = Get-Content -LiteralPath (Join-Path $taskRoot 'task.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$pendingTask.repositoryId = 'synthetic'
$pendingTask.repositoryIds = @('synthetic','unchanged-companion')
Write-JsonFile -Path (Join-Path $taskRoot 'task.json') -Value $pendingTask
$pendingCommit = '2222222222222222222222222222222222222222'
$pendingReview = New-Review -Revision $pendingCommit -LifecycleStatus resolved
$pendingReview.findings = @(); $pendingReview.findingLifecycle = @()
$pendingReview.reviewScope.repositories[0].targetRevision = $pendingCommit
$pendingCoverage = @($pendingReview.reviewCoverage | Where-Object { [string]$_.dimension -eq 'configuration-deployment' })[0]
$pendingCoverage.status = 'pending-downstream'
$pendingCoverage.downstreamObligation = [ordered]@{ evidenceKind='ci-build'; phase='post-push'; repositoryId='synthetic'; reviewedCommit=$pendingCommit; responsibleProducer='pipeline_monitor'; state='pending' }
Write-JsonFile -Path $reviewPath -Value $pendingReview
$pendingVerification = New-Verification -Review $pendingReview
$pendingVerification.coverageVerification | Where-Object { [string]$_.dimension -eq 'configuration-deployment' } | ForEach-Object { $_.claimedStatus='pending-downstream'; $_.downstreamObligation=$pendingCoverage.downstreamObligation }
Write-JsonFile -Path $verificationPath -Value $pendingVerification
foreach ($schemaArtifact in @('review-result','review-verification')) {
    if (-not (Get-Content -LiteralPath (Join-Path $taskRoot ($schemaArtifact+'.json')) -Raw | Test-Json -SchemaFile (Join-Path $root ('config/schemas/'+$schemaArtifact+'.schema.json')) -ErrorAction Stop)) { throw 'Pending publication schema rejected valid evidence.' }
}
& (Join-Path $root 'scripts/Publish-AgentOutcome.ps1') -TaskId $taskId -AgentId reviewer -Summary 'Pending downstream review publication validated.' -ArtifactNames 'review-result.json' -ConfigPath $testConfigPath | Out-Null
& (Join-Path $root 'scripts/Publish-AgentOutcome.ps1') -TaskId $taskId -AgentId review_verifier -Summary 'Independent exact pending obligation publication validated.' -ArtifactNames 'review-verification.json' -ConfigPath $testConfigPath | Out-Null
foreach ($field in @('evidenceKind','phase','repositoryId','reviewedCommit','responsibleProducer','state')) {
    $wrong=$pendingVerification|ConvertTo-Json -Depth 30|ConvertFrom-Json
    $entry=@($wrong.coverageVerification|Where-Object dimension -eq 'configuration-deployment')[0]
    $entry.downstreamObligation.$field='different-value'
    Write-JsonFile -Path $verificationPath -Value $wrong
    Assert-Throws -Pattern 'exact pending downstream obligation' -Action { & (Join-Path $root 'scripts/Test-AgentOutcomeArtifact.ps1') -TaskId $taskId -AgentId review_verifier -ArtifactName 'review-verification.json' -Path $verificationPath -TaskRoot $taskRoot }
}
$missing=$pendingVerification|ConvertTo-Json -Depth 30|ConvertFrom-Json
@($missing.coverageVerification|Where-Object dimension -eq 'configuration-deployment')[0].downstreamObligation=$null
Write-JsonFile -Path $verificationPath -Value $missing
Assert-Throws -Pattern 'exact pending downstream obligation' -Action { & (Join-Path $root 'scripts/Test-AgentOutcomeArtifact.ps1') -TaskId $taskId -AgentId review_verifier -ArtifactName 'review-verification.json' -Path $verificationPath -TaskRoot $taskRoot }
$missingField=$pendingVerification|ConvertTo-Json -Depth 30|ConvertFrom-Json
@($missingField.coverageVerification|Where-Object dimension -eq 'configuration-deployment')[0].downstreamObligation.PSObject.Properties.Remove('state')
Write-JsonFile -Path $verificationPath -Value $missingField
Assert-Throws -Pattern 'missing.*state' -Action { & (Join-Path $root 'scripts/Test-AgentOutcomeArtifact.ps1') -TaskId $taskId -AgentId review_verifier -ArtifactName 'review-verification.json' -Path $verificationPath -TaskRoot $taskRoot }
Write-JsonFile -Path $verificationPath -Value $pendingVerification
# Counterfactual: reinsert the original precedence defect in an isolated copy of
# the actual validator and prove that the same valid published documents fail.
$validatorText=Get-Content -LiteralPath (Join-Path $root 'scripts/Test-AgentOutcomeArtifact.ps1') -Raw
$legacyCondition='if ($null -eq $reviewObligation -or $null -eq $verificationObligation -or @(''evidenceKind'',''phase'',''repositoryId'',''reviewedCommit'',''responsibleProducer'',''state'') | Where-Object { [string]$reviewObligation.$_ -ne [string]$verificationObligation.$_ })'
$validatorText=$validatorText.Replace('if (@($mismatchedObligationFields).Count -gt 0)',$legacyCondition)
$validatorText=$validatorText.Replace("Import-Module (Join-Path `$PSScriptRoot 'AgentEcosystem.psm1') -Force",("Import-Module '"+(Join-Path $root 'scripts/AgentEcosystem.psm1')+"' -Force"))
$legacyValidator=Join-Path $runRoot 'legacy-pending-validator.ps1'
Write-Utf8NoBom -Path $legacyValidator -Content $validatorText
Assert-Throws -Pattern "property 'True'" -Action { & $legacyValidator -TaskId $taskId -AgentId review_verifier -ArtifactName 'review-verification.json' -Path $verificationPath -TaskRoot $taskRoot }
$pendingGate = & (Join-Path $root 'scripts\Test-PrePushReviewCoverage.ps1') -Review $pendingReview -Verification $pendingVerification -RepositoryId synthetic
if (-not [bool]$pendingGate.Allowed -or @($pendingGate.PendingObligations).Count -ne 1) { throw 'A verifier-confirmed exact-SHA pending CI obligation must permit only pre-push progression.' }
$legacyBlockedReview = $pendingReview | ConvertTo-Json -Depth 30 | ConvertFrom-Json
$legacyBlockedReview.reviewCoverage | Where-Object { [string]$_.dimension -eq 'configuration-deployment' } | ForEach-Object { $_.status='blocked'; $_.PSObject.Properties.Remove('downstreamObligation') }
$legacyBlockedGate = & (Join-Path $root 'scripts\Test-PrePushReviewCoverage.ps1') -Review $legacyBlockedReview -Verification $pendingVerification -RepositoryId synthetic
if ([bool]$legacyBlockedGate.Allowed) { throw 'Legacy blocked coverage must remain a delivery blocker.' }
$malformedPendingReview = $pendingReview | ConvertTo-Json -Depth 30 | ConvertFrom-Json
$malformedPendingReview.reviewCoverage | Where-Object { [string]$_.dimension -eq 'configuration-deployment' } | ForEach-Object { $_.downstreamObligation.repositoryId='wrong-repository' }
$malformedPendingGate = & (Join-Path $root 'scripts\Test-PrePushReviewCoverage.ps1') -Review $malformedPendingReview -Verification $pendingVerification -RepositoryId synthetic
if ([bool]$malformedPendingGate.Allowed) { throw 'Wrong-repository pending evidence must not permit delivery.' }

# A full-task review may include an unchanged companion repository. Exercise the
# real trusted continuation wrapper, not a source-text condition, so only the
# selected changed primary can advance to the pre-push Pipeline Monitor gate.
function Invoke-MultiScopePrepareOnly {
    param([Parameter(Mandatory)][object[]] $Scopes, [Parameter(Mandatory)][bool] $ExpectedAllowed, [string] $TaskPrimaryRepositoryId = 'synthetic')
    $candidate = $pendingReview | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $candidate.reviewScope.repositories = @($Scopes)
    Write-JsonFile -Path $reviewPath -Value $candidate
    $candidateVerification = New-Verification -Review $candidate
    $candidateVerification.coverageVerification | Where-Object { [string]$_.dimension -eq 'configuration-deployment' } | ForEach-Object {
        $_.claimedStatus = 'pending-downstream'
        $_.downstreamObligation = @($candidate.reviewCoverage | Where-Object { [string]$_.dimension -eq 'configuration-deployment' })[0].downstreamObligation
    }
    Write-JsonFile -Path $verificationPath -Value $candidateVerification
    $candidateTask = Get-Content -LiteralPath (Join-Path $taskRoot 'task.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $candidateTask.repositoryId = $TaskPrimaryRepositoryId
    Write-JsonFile -Path (Join-Path $taskRoot 'task.json') -Value $candidateTask
    & (Join-Path $root 'scripts\Set-AgentTaskStatus.ps1') -TaskId $taskId -Status review_pending -AgentId review_verifier -AgentStatus completed -Stage verification_completed -Message 'Synthetic multi-scope verification completed.' -ConfigPath $testConfigPath | Out-Null
    $prepared = & (Join-Path $root 'scripts\Invoke-OrchestratorContinuation.ps1') -TaskId $taskId -CompletedAgentId review_verifier -PrepareOnly -ConfigPath $testConfigPath
    $nextAgentId = if ($prepared.PSObject.Properties['NextAgentId']) { [string]$prepared.NextAgentId } else { '' }
    if ($ExpectedAllowed) {
        if ([string]$prepared.Status -ne 'prepared' -or $nextAgentId -ne 'pipeline_monitor') { throw "An unchanged companion scope must prepare Pipeline Monitor, got '$($prepared.Status)' / '$nextAgentId': $($prepared | ConvertTo-Json -Compress -Depth 6)" }
    }
    elseif ([string]$prepared.Status -ne 'review-pending') {
        throw "An ambiguous multi-repository delivery scope must remain review-pending, got '$($prepared.Status)'."
    }
}

$primaryScope = [ordered]@{ repositoryId='synthetic'; baseRevision='base-rev'; targetRevision=$pendingCommit; changedFiles=@('src/example.ps1') }
$unchangedCompanion = [ordered]@{ repositoryId='unchanged-companion'; baseRevision='same-rev'; targetRevision='same-rev'; changedFiles=@() }
Invoke-MultiScopePrepareOnly -Scopes @($primaryScope,$unchangedCompanion) -ExpectedAllowed $true
Invoke-MultiScopePrepareOnly -Scopes @($unchangedCompanion,$primaryScope) -ExpectedAllowed $true
Invoke-MultiScopePrepareOnly -Scopes @($primaryScope,[ordered]@{ repositoryId='second-changed'; baseRevision='base-2'; targetRevision='target-2'; changedFiles=@('src/second.ps1') }) -ExpectedAllowed $false
Invoke-MultiScopePrepareOnly -Scopes @([ordered]@{ repositoryId='non-primary'; baseRevision='base-2'; targetRevision='target-2'; changedFiles=@('src/non-primary.ps1') },$unchangedCompanion) -ExpectedAllowed $false
Invoke-MultiScopePrepareOnly -Scopes @($primaryScope,[ordered]@{ repositoryId='revision-mismatch-companion'; baseRevision='base-3'; targetRevision='target-3'; changedFiles=@() }) -ExpectedAllowed $false
Invoke-MultiScopePrepareOnly -Scopes @($primaryScope,[ordered]@{ repositoryId='synthetic'; baseRevision='same-primary'; targetRevision='same-primary'; changedFiles=@() }) -ExpectedAllowed $false
Invoke-MultiScopePrepareOnly -Scopes @($primaryScope,[ordered]@{ repositoryId='SYNTHETIC'; baseRevision='case-variant-primary'; targetRevision='case-variant-primary'; changedFiles=@() }) -ExpectedAllowed $false
Invoke-MultiScopePrepareOnly -Scopes @($primaryScope,$unchangedCompanion) -ExpectedAllowed $false -TaskPrimaryRepositoryId 'missing-primary'

# A previously delivered companion must be proven from Git, including when
# the task has released the workspace between verification and delivery.
$companionClone = Join-Path $runRoot 'companion'
function Invoke-CompanionFixtureGit {
    param([string[]] $Arguments)
    $out = @(& git -C $companionClone -c user.name=Fixture -c user.email=fixture@example.invalid -c commit.gpgsign=false @Arguments)
    if ($LASTEXITCODE) { throw "Companion fixture failed: $($Arguments[0])" }
    return $out
}
New-Item -ItemType Directory -Path $companionClone -Force | Out-Null
Invoke-CompanionFixtureGit @('init','-q','-b','main')
Invoke-CompanionFixtureGit @('commit','--allow-empty','-qm','base')
$companionBase = Invoke-CompanionFixtureGit @('rev-parse','HEAD')
Write-Utf8NoBom -Path (Join-Path $companionClone 'code.txt') -Content "reviewed"
Invoke-CompanionFixtureGit @('add','--','code.txt')
Invoke-CompanionFixtureGit @('commit','-qm','reviewed')
$companionTarget = Invoke-CompanionFixtureGit @('rev-parse','HEAD')
$companionUrl = [string]$testConfig.repositories[0].url
Invoke-CompanionFixtureGit @('remote','add','origin',$companionUrl)
Invoke-CompanionFixtureGit @('symbolic-ref','refs/remotes/origin/HEAD','refs/remotes/origin/main')
Invoke-CompanionFixtureGit @('update-ref','refs/remotes/origin/main',$companionBase)
$companionId = [string]$testConfig.repositories[0].id
$fixtureTaskPath = Join-Path $taskRoot 'task.json'
$fixtureTask = Get-Content -LiteralPath $fixtureTaskPath -Raw -Encoding UTF8 | ConvertFrom-Json
$previousIds = @($fixtureTask.repositoryIds)
$fixtureTask.repositoryIds = @('synthetic',$companionId)
Write-JsonFile -Path $fixtureTaskPath -Value $fixtureTask
Write-JsonFile -Path (Join-Path $taskRoot "workspaces/$companionId.json") -Value ([ordered]@{
    taskId=$taskId; repositoryId=$companionId; clonePath=$companionClone; baseSha=$companionBase; baseBranch='main'
    branch='main'; canonicalOrigin=$companionUrl; lifecycle='released'; runId='fixture'; leaseId='fixture'
})
$integratedScope = [ordered]@{ repositoryId=$companionId; baseRevision=$companionBase; targetRevision=$companionTarget; changedFiles=@('code.txt') }
Invoke-MultiScopePrepareOnly -Scopes @($primaryScope,$integratedScope) -ExpectedAllowed $false
Invoke-CompanionFixtureGit @('update-ref','refs/remotes/origin/main',$companionTarget)
Invoke-MultiScopePrepareOnly -Scopes @($primaryScope,$integratedScope) -ExpectedAllowed $true
$integratedScope.changedFiles = @('other.txt')
Invoke-MultiScopePrepareOnly -Scopes @($primaryScope,$integratedScope) -ExpectedAllowed $false
$integratedScope.changedFiles = @('code.txt')
Write-Utf8NoBom -Path (Join-Path $companionClone 'unexpected.txt') -Content 'unreviewed'
Invoke-MultiScopePrepareOnly -Scopes @($primaryScope,$integratedScope) -ExpectedAllowed $false
$fixtureTask = Get-Content -LiteralPath $fixtureTaskPath -Raw -Encoding UTF8 | ConvertFrom-Json
$fixtureTask.repositoryIds = $previousIds
Write-JsonFile -Path $fixtureTaskPath -Value $fixtureTask

# Approved, independently confirmed product rework is local remediation, not
# delivery.  It must therefore reach Developer before either the single-delivery
# scope or blocked-coverage pre-push gate is evaluated.
$approvedRework = $pendingReview | ConvertTo-Json -Depth 30 | ConvertFrom-Json
$approvedRework.reviewScope.repositories = @(
    $primaryScope,
    [ordered]@{ repositoryId='second-changed'; baseRevision='base-2'; targetRevision='target-2'; changedFiles=@('src/second.ps1') }
)
$approvedRework.findings = @((New-Finding))
$approvedRework.findingLifecycle = @([ordered]@{
    findingId='REV-101'; status='new'; firstSeenRevision=$pendingCommit; lastObservedRevision=$pendingCommit
    evidence='The approved synthetic finding remains active at the reviewed revision.'
})
$approvedRework.reviewCoverage | Where-Object { [string]$_.dimension -in @('requirements','security','testing','performance','concurrency') } | ForEach-Object { $_.status='blocked' }
Write-JsonFile -Path $reviewPath -Value $approvedRework
$approvedReworkVerification = New-Verification -Review $approvedRework
$approvedReworkVerification.coverageVerification | Where-Object { [string]$_.dimension -eq 'configuration-deployment' } | ForEach-Object {
    $_.downstreamObligation = @($approvedRework.reviewCoverage | Where-Object { [string]$_.dimension -eq 'configuration-deployment' })[0].downstreamObligation
}
Write-JsonFile -Path $verificationPath -Value $approvedReworkVerification
& (Join-Path $root 'scripts\Test-AgentOutcomeArtifact.ps1') -TaskId $taskId -AgentId review_verifier -ArtifactName 'review-verification.json' -Path $verificationPath -TaskRoot $taskRoot
& (Join-Path $root 'scripts\Set-AgentTaskStatus.ps1') -TaskId $taskId -Status review_pending -AgentId review_verifier -AgentStatus completed -Stage verification_completed -Message 'Synthetic approved multi-repository rework is ready.' -ConfigPath $testConfigPath | Out-Null
$undecidedReworkContinuation = & (Join-Path $root 'scripts\Continue-AgentChain.ps1') -TaskId $taskId -CompletedAgentId review_verifier -PrepareOnly -ConfigPath $testConfigPath
if ([string]$undecidedReworkContinuation.Status -ne 'review-pending' -or [string]$undecidedReworkContinuation.Reason -notmatch 'undecided') {
    throw 'A confirmed but undecided multi-repository finding must retain the decision gate.'
}
& (Join-Path $root 'scripts\Set-ReviewDecision.ps1') -TaskId $taskId -FindingId 'REV-101' -Decision approved -DecidedBy 'test-user' -ConfigPath $testConfigPath | Out-Null
$approvedReworkContinuation = & (Join-Path $root 'scripts\Continue-AgentChain.ps1') -TaskId $taskId -CompletedAgentId review_verifier -PrepareOnly -ConfigPath $testConfigPath
if ([string]$approvedReworkContinuation.Status -ne 'prepared' -or [string]$approvedReworkContinuation.NextAgentId -ne 'developer') {
    throw 'Approved confirmed rework must prepare Developer before blocked multi-repository delivery coverage is evaluated.'
}

# A rejected independent verdict cannot inherit approval from the same review.
$rejectedReworkVerification = New-Verification -Review $approvedRework -FindingVerdict rejected
$rejectedReworkVerification.coverageVerification | Where-Object { [string]$_.dimension -eq 'configuration-deployment' } | ForEach-Object {
    $_.downstreamObligation = @($approvedRework.reviewCoverage | Where-Object { [string]$_.dimension -eq 'configuration-deployment' })[0].downstreamObligation
}
Write-JsonFile -Path $verificationPath -Value $rejectedReworkVerification
# The prior prepare-only remediation marks downstream roles pending in the
# isolated task. Reset the fixture producer before exercising another outcome.
& (Join-Path $root 'scripts\Set-AgentTaskStatus.ps1') -TaskId $taskId -Status review_pending -AgentId review_verifier -AgentStatus completed -Stage verification_completed -Message 'Synthetic rejected finding verification completed.' -ConfigPath $testConfigPath | Out-Null
$rejectedReworkContinuation = & (Join-Path $root 'scripts\Continue-AgentChain.ps1') -TaskId $taskId -CompletedAgentId review_verifier -PrepareOnly -ConfigPath $testConfigPath
if ([string]$rejectedReworkContinuation.Status -ne 'review-pending') {
    throw 'Rejected findings must not route Developer even with a prior exact-review approval.'
}
# With no active rework, the same blocked coverage remains fail-closed before
# Pipeline Monitor can be prepared.
$blockedDelivery = $pendingReview | ConvertTo-Json -Depth 30 | ConvertFrom-Json
$blockedDelivery.reviewCoverage | Where-Object { [string]$_.dimension -eq 'requirements' } | ForEach-Object { $_.status='blocked' }
Write-JsonFile -Path $reviewPath -Value $blockedDelivery
$blockedDeliveryVerification = New-Verification -Review $blockedDelivery
$blockedDeliveryVerification.coverageVerification | Where-Object { [string]$_.dimension -eq 'configuration-deployment' } | ForEach-Object {
    $_.downstreamObligation = @($blockedDelivery.reviewCoverage | Where-Object { [string]$_.dimension -eq 'configuration-deployment' })[0].downstreamObligation
}
Write-JsonFile -Path $verificationPath -Value $blockedDeliveryVerification
& (Join-Path $root 'scripts\Test-AgentOutcomeArtifact.ps1') -TaskId $taskId -AgentId review_verifier -ArtifactName 'review-verification.json' -Path $verificationPath -TaskRoot $taskRoot
& (Join-Path $root 'scripts\Set-AgentTaskStatus.ps1') -TaskId $taskId -Status review_pending -AgentId review_verifier -AgentStatus completed -Stage verification_completed -Message 'Synthetic blocked delivery coverage is ready.' -ConfigPath $testConfigPath | Out-Null
$blockedDeliveryContinuation = & (Join-Path $root 'scripts\Continue-AgentChain.ps1') -TaskId $taskId -CompletedAgentId review_verifier -PrepareOnly -ConfigPath $testConfigPath
if ([string]$blockedDeliveryContinuation.Status -ne 'review-pending' -or [string]$blockedDeliveryContinuation.Reason -notmatch 'blocking review coverage') {
    throw 'No-finding delivery must remain fail-closed for blocked coverage.'
}

$taskId=$originalTaskId; $taskRoot=$originalTaskRoot; $reviewPath=$originalReviewPath; $verificationPath=$originalVerificationPath

[pscustomobject][ordered]@{
    Status = 'passed'
    TaskId = $taskId
    OutputRoot = $runRoot
    Snapshots = @((Get-Content -LiteralPath $snapshotOne.IndexPath -Raw -Encoding UTF8 | ConvertFrom-Json).snapshots).Count
    Checks = @(
        'review coverage completeness',
        'per-requirement shared scenario traceability',
        'full cumulative scope required before exact-SHA-bound incremental review',
        'independent scope rejection returns review rework',
        'approved confirmed local rework precedes blocked delivery coverage',
        'blocked no-rework delivery remains fail-closed',
        'new/unchanged/resolved/regressed lifecycle',
        'immutable review snapshots',
        'exact review hash binding',
        'independent finding gate',
        'verification rework status',
        'reviewer/verifier/pipeline control-plane routing',
        'open bypass debt remains unchanged, not falsely resolved',
        'legacy bypass debt exact-SHA migration and explicit reopen'
        'exact-SHA-bound pending downstream CI permits only pre-push progression while legacy and malformed coverage remain blocked',
        'actual pending schema, Reviewer publication and independent Verifier publication',
        'each of six obligation mismatches plus null and missing fields rejected',
        'original precedence defect fails against the same valid pending documents in an isolated validator copy'
        'actual Invoke-OrchestratorContinuation permits one changed primary with unchanged companions and blocks ambiguous, duplicate-primary including case aliases, and missing-primary multi-repository delivery scopes'
    )
}
