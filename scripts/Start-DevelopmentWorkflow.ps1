[CmdletBinding()]
param(
    [ValidateSet('manual','automate')][string] $Mode,
    [string] $TaskSelector,
    [string] $TaskId,
    [string] $TaskName,
    [string] $TaskType,
    [string] $ProjectId,
    [string] $RepositoryId,
    [string[]] $RepositoryIds = @(),
    [string] $Workspace,
    [ValidatePattern('^[A-Za-z0-9._-]{12,128}$')][string] $ExecutionRunId,
    [ValidatePattern('^[A-Za-z0-9._-]{12,128}$')][string] $WorkspaceLeaseId,
    [string] $UserInstruction,
    [switch] $Resume,
    [ValidatePattern('^[a-z][a-z0-9_]*$')][string] $TargetAgentId,
    [switch] $ElevatedApproved,
    [switch] $HealthRecoveryRetry,
    # One-time receipt emitted by Start-OwnerAuthorizedTargetedResume.  This
    # permits only the explicitly approved Reviewer exception below.
    [string] $ManualTargetedResumeAuthorizationPath,
    [switch] $ContinueChain,
    [switch] $SkipChainContinuation,
    [switch] $PrepareOnly,
    [string] $ConfigPath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'config\agents.json'),
    [string] $CodexHome,
    [hashtable] $DashboardOwner
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'AgentEcosystem.psm1') -Force
$writeUtf8NoBomAtomic = (Get-Command Write-Utf8NoBomAtomic -ErrorAction Stop).ScriptBlock
function New-WorkflowHostErrorEvidence {
    param(
        [Parameter(Mandatory)][System.Management.Automation.ErrorRecord] $ErrorRecord,
        [AllowNull()][string] $TaskId,
        [AllowNull()][string] $RunId,
        [AllowNull()][string] $LeaseId
    )

    # Select metadata explicitly: InvocationInfo.Line and PositionMessage can contain commands.
    $boundedText = {
        param([AllowNull()][string] $Value, [int] $Limit)
        if ($null -eq $Value) { return $null }
        if ($Value.Length -gt $Limit) { return $Value.Substring(0, $Limit) }
        return $Value
    }
    $invocation = $ErrorRecord.InvocationInfo
    [pscustomobject][ordered]@{
        schemaVersion = 1
        timestampUtc = [DateTime]::UtcNow.ToString('o')
        taskId = & $boundedText $TaskId 128
        executionRunId = & $boundedText $RunId 128
        workspaceLeaseId = & $boundedText $LeaseId 128
        message = & $boundedText ([string]$ErrorRecord.Exception.Message) 2048
        exceptionType = & $boundedText ($ErrorRecord.Exception.GetType().FullName) 512
        fullyQualifiedErrorId = & $boundedText ([string]$ErrorRecord.FullyQualifiedErrorId) 1024
        scriptName = if ($null -ne $invocation) { & $boundedText ([string]$invocation.ScriptName) 1024 } else { $null }
        scriptLineNumber = if ($null -ne $invocation) { [int]$invocation.ScriptLineNumber } else { $null }
        scriptStackTrace = & $boundedText ([string]$ErrorRecord.ScriptStackTrace) 8192
    }
}

function Test-CurrentPartialKnowledgePublication {
    <#
    A partial Knowledge Keeper outcome is deliberately non-terminal.  The
    workflow host may omit only the terminal task-summary validation when the
    append-only ledger proves that the *current* Knowledge Keeper attempt
    published the exact current knowledge-update artifact.  Do not relax this
    check: a stale marker, another role, or a final closure remains ineligible.
    #>
    param(
        [Parameter(Mandatory)][string] $TaskRoot,
        [Parameter(Mandatory)][object] $Task,
        [Parameter(Mandatory)][string] $ExecutedAgentId
    )

    $result = [ordered]@{ Eligible=$false; Reason='not-knowledge-keeper'; KnowledgeUpdateSha256=$null }
    if ($ExecutedAgentId -ne 'knowledge_keeper') { return [pscustomobject]$result }
    if ([string]$Task.status -eq 'completed') { $result.Reason='task-completed'; return [pscustomobject]$result }
    if ($Task.PSObject.Properties['closure'] -and [string]$Task.closure.status -in @('knowledge-update-pending','completed')) { $result.Reason='final-closure-active'; return [pscustomobject]$result }
    if (-not $Task.PSObject.Properties['workflowAttemptId'] -or [string]::IsNullOrWhiteSpace([string]$Task.workflowAttemptId) -or -not $Task.PSObject.Properties['workflowAttemptAgentId'] -or [string]$Task.workflowAttemptAgentId -ne 'knowledge_keeper') { $result.Reason='current-knowledge-keeper-attempt-missing'; return [pscustomobject]$result }

    $knowledgeUpdatePath = Join-Path $TaskRoot 'knowledge-update.json'
    $ledgerPath = Join-Path $TaskRoot 'task-ledger.jsonl'
    if (-not (Test-Path -LiteralPath $knowledgeUpdatePath -PathType Leaf)) { $result.Reason='knowledge-update-missing'; return [pscustomobject]$result }
    if (-not (Test-Path -LiteralPath $ledgerPath -PathType Leaf)) { $result.Reason='task-ledger-missing'; return [pscustomobject]$result }
    $knowledgeUpdateSha256 = Get-EcosystemFileSha256 -Path $knowledgeUpdatePath
    $result.KnowledgeUpdateSha256 = $knowledgeUpdateSha256
    $expectedEvidence = [Collections.Generic.List[string]]::new()
    foreach ($value in @(
        'agent:knowledge_keeper',
        'knowledge-publication:partial',
        'task-summary:not-created',
        'final-publication:deferred',
        "knowledge-update-sha256:$knowledgeUpdateSha256",
        "execution-attempt:$([string]$Task.workflowAttemptId)"
    )) { $expectedEvidence.Add($value) }
    if ($Task.PSObject.Properties['executionRunId'] -and -not [string]::IsNullOrWhiteSpace([string]$Task.executionRunId)) { $expectedEvidence.Add("execution-run:$([string]$Task.executionRunId)") }
    if ($Task.PSObject.Properties['workspaceLeaseId'] -and -not [string]::IsNullOrWhiteSpace([string]$Task.workspaceLeaseId)) { $expectedEvidence.Add("workspace-lease:$([string]$Task.workspaceLeaseId)") }

    $events = [Collections.Generic.List[object]]::new()
    foreach ($line in @(Get-Content -LiteralPath $ledgerPath -Encoding UTF8)) {
        if ([string]::IsNullOrWhiteSpace([string]$line)) { continue }
        try { $events.Add(($line | ConvertFrom-Json)) } catch { $result.Reason='task-ledger-invalid'; return [pscustomobject]$result }
    }
    $fullKnowledgePath = [IO.Path]::GetFullPath($knowledgeUpdatePath)
    $hasExpectedEvidence = {
        param([object] $Event)
        $eventEvidence = @($Event.evidence | ForEach-Object { [string]$_ })
        foreach ($item in $expectedEvidence) { if ($item -notin $eventEvidence) { return $false } }
        return $true
    }
    $matchingResult = @($events | Where-Object {
        [string]$_.type -eq 'agent-result' -and [string]$_.actor -eq 'knowledge_keeper' -and
        $_.artifact -and [IO.Path]::GetFullPath([string]$_.artifact).Equals($fullKnowledgePath,[StringComparison]::OrdinalIgnoreCase) -and
        (& $hasExpectedEvidence $_)
    }) | Select-Object -Last 1
    $latestKnowledgeResult = @($events | Where-Object { [string]$_.type -eq 'agent-result' -and [string]$_.actor -eq 'knowledge_keeper' }) | Select-Object -Last 1
    if (-not $matchingResult -or -not $latestKnowledgeResult -or [string]$matchingResult.eventId -ne [string]$latestKnowledgeResult.eventId) { $result.Reason='current-partial-agent-result-missing'; return [pscustomobject]$result }
    $matchingUpdate = @($events | Where-Object {
        [string]$_.type -eq 'knowledge-updated' -and [string]$_.actor -eq 'knowledge_keeper' -and
        $_.artifact -and [IO.Path]::GetFullPath([string]$_.artifact).Equals($fullKnowledgePath,[StringComparison]::OrdinalIgnoreCase) -and
        (& $hasExpectedEvidence $_)
    }) | Select-Object -Last 1
    if (-not $matchingUpdate) { $result.Reason='current-partial-knowledge-update-event-missing'; return [pscustomobject]$result }
    $result.Eligible=$true
    $result.Reason='validated-current-partial-knowledge-publication'
    return [pscustomobject]$result
}


$config = Get-EcosystemConfig -ConfigPath $ConfigPath -CodexHome $CodexHome
if(-not @($config.projects|Where-Object enabled).Count){throw 'Connect a real project and its repositories using SETUP_WITH_LLM.md before starting a workflow.'}
$manualTargetedResumeException = [bool]$ManualTargetedResumeAuthorizationPath
$continuationInProgress = $false
if ([bool]$config.runtime.elevatedFallback.useByDefault) { $ElevatedApproved = $true }
if ($TargetAgentId -and -not @($config.agents | Where-Object { [string]$_.id -eq $TargetAgentId }).Count) { throw "Unknown target agent '$TargetAgentId'." }
$executionMode = if ($ElevatedApproved) { 'elevated-approved' } else { 'sandboxed' }
if ($ElevatedApproved) {
    if (-not [bool]$config.runtime.elevatedFallback.enabled) { throw 'Host-compatible workflow execution is not enabled.' }
    $workflowSandboxMode = [string]$config.runtime.elevatedFallback.sandboxMode
    $workflowApprovalPolicy = 'never'
}
else {
    $workflowSandboxMode = 'workspace-write'
    $workflowApprovalPolicy = [string]$config.runtime.approvalPolicy
}
if (-not $Mode) { $Mode = [string]$config.operation.mode }

if ($Mode -eq 'manual') {
    if (-not $TaskSelector) { throw 'Manual mode requires -TaskSelector (work item ID, URL, or a precise task description).' }
    if (-not $TaskId) {
        $candidate = ($TaskSelector -replace '^.*?([0-9]+).*$', '$1')
        $TaskId = if ($candidate -match '^[0-9]+$') { "task-$candidate" } else { 'task-' + (Get-Date -Format 'yyyyMMdd-HHmmss') }
    }
}
else {
    if (-not $TaskId) { $TaskId = 'automate-' + (Get-Date -Format 'yyyyMMdd-HHmmss') }
    if (-not $TaskSelector) { $TaskSelector = 'All enabled task sources assigned to the configured user.' }
}

$ownerFile = Join-Path (Get-EcosystemStateRoot -Config $config -CodexHome $CodexHome) "operator/ownership/$TaskId.json"
$managedOwner = $null
if (Test-Path -LiteralPath $ownerFile) {
    . (Join-Path $PSScriptRoot 'TaskOwnership.ps1')
    . (Join-Path $PSScriptRoot 'VerifiedDelivery.ps1')
    $managedOwner = Read-Ownership $ownerFile
    if ($managedOwner.owner -ne 'ecosystem' -or $managedOwner.workerPid -ne $PID -or !(Test-WorkerProcess $managedOwner)) {
        throw 'Use the task owner to continue this task.'
    }
    if ($managedOwner.status -eq 'pausing') { return }
}
$requestedRepositoryIds = [Collections.Generic.List[string]]::new()
foreach ($id in @($RepositoryIds) + @($RepositoryId)) {
    $value = [string]$id
    if ([string]::IsNullOrWhiteSpace($value) -or $requestedRepositoryIds.Contains($value)) { continue }
    $requestedRepositoryIds.Add($value)
}
if ($Resume -and -not $requestedRepositoryIds.Count) {
    $persistedTaskPath = Join-Path (Get-EcosystemStateRoot -Config $config -CodexHome $CodexHome) "tasks\$TaskId\task.json"
    if (Test-Path -LiteralPath $persistedTaskPath -PathType Leaf) {
        $persistedTask = Get-Content -LiteralPath $persistedTaskPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $persistedRepositoryIds = @(if ($persistedTask.PSObject.Properties['repositoryIds']) {
            @($persistedTask.repositoryIds)
        }
        elseif ($persistedTask.PSObject.Properties['repositoryId'] -and $persistedTask.repositoryId) {
            @([string]$persistedTask.repositoryId)
        }
        else {
            @()
        })
        foreach ($id in $persistedRepositoryIds) {
            $value = [string]$id
            if (-not [string]::IsNullOrWhiteSpace($value) -and -not $requestedRepositoryIds.Contains($value)) { $requestedRepositoryIds.Add($value) }
        }
        if (-not $ProjectId -and $persistedTask.PSObject.Properties['projectId'] -and -not [string]::IsNullOrWhiteSpace([string]$persistedTask.projectId)) {
            $ProjectId = [string]$persistedTask.projectId
        }
    }
}
if (-not $requestedRepositoryIds.Count) {
    throw "Task '$TaskId' has no repository scope. Specify -RepositoryId or -RepositoryIds when starting a new workflow; resume requires a persisted task repositoryIds (legacy repositoryId is accepted)."
}
$repositories = [Collections.Generic.List[object]]::new()
foreach ($id in $requestedRepositoryIds) {
    $repository = @($config.repositories | Where-Object { $_.id -eq $id -and $_.enabled }) | Select-Object -First 1
    if (-not $repository) { throw "Enabled repository '$id' was not found." }
    $repositories.Add($repository)
}
if (-not $repositories.Count) { throw 'At least one enabled repository is required.' }
$RepositoryIds = @($repositories | ForEach-Object { [string]$_.id })
$RepositoryId = $RepositoryIds[0]
$matchingProjects = @($config.projects | Where-Object {
    $candidateRepositoryIds = @($_.repositoryIds)
    $_.enabled -and @($RepositoryIds | Where-Object { $_ -notin $candidateRepositoryIds }).Count -eq 0
})
if ($ProjectId) { $matchingProjects = @($matchingProjects | Where-Object { $_.id -eq $ProjectId }) }
if ($matchingProjects.Count -ne 1) { throw 'Selected repositories must belong to exactly one enabled project. Specify -ProjectId when required.' }
$ProjectId = [string]$matchingProjects[0].id
$task = & (Join-Path $PSScriptRoot 'New-AgentTask.ps1') -TaskId $TaskId -TaskSelector $TaskSelector -Mode $Mode -TaskName $TaskName -TaskType $TaskType -ProjectId $ProjectId -RepositoryIds $RepositoryIds -Resume:$Resume -ConfigPath $ConfigPath -CodexHome $CodexHome
if (-not $Resume -and -not [string]::IsNullOrWhiteSpace($UserInstruction)) {
    & (Join-Path $PSScriptRoot 'Add-TaskComment.ps1') -TaskId $TaskId -Text $UserInstruction -Author user -TargetAgentId ([string]$config.workflow.orchestration.agentId) -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
}
$taskDocumentPath = Join-Path $task.TaskRoot 'task.json'
$taskDocument = Get-Content -LiteralPath $taskDocumentPath -Raw -Encoding UTF8 | ConvertFrom-Json
$targetIsFailed = $false
if ($TargetAgentId -and $taskDocument.PSObject.Properties['agentStatuses'] -and $taskDocument.agentStatuses.PSObject.Properties[$TargetAgentId]) {
    $targetIsFailed = [string]$taskDocument.agentStatuses.$TargetAgentId.status -eq 'failed'
}
if ($ManualTargetedResumeAuthorizationPath) {
    if (-not ($Resume -and $TargetAgentId -eq 'reviewer' -and -not $HealthRecoveryRetry -and -not $PrepareOnly)) {
        throw 'Manual targeted-resume authorization is valid only for a non-Health, non-prepare Reviewer resume.'
    }
    $authorizationPath = [IO.Path]::GetFullPath($ManualTargetedResumeAuthorizationPath)
    $authorizedRoot = [IO.Path]::GetFullPath($task.TaskRoot) + [IO.Path]::DirectorySeparatorChar
    if (-not $authorizationPath.StartsWith($authorizedRoot, [StringComparison]::OrdinalIgnoreCase) -or -not (Test-Path -LiteralPath $authorizationPath -PathType Leaf)) {
        throw 'Manual targeted-resume authorization must be an existing receipt inside the task root.'
    }
    $authorization = Get-Content -LiteralPath $authorizationPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ([string]$authorization.status -ne 'consumed' -or [string]$authorization.taskId -ne $TaskId -or [string]$authorization.targetAgentId -ne $TargetAgentId -or [string]::IsNullOrWhiteSpace([string]$authorization.failureSignature) -or [string]::IsNullOrWhiteSpace([string]$authorization.ownerAnswerEventId) -or [string]::IsNullOrWhiteSpace([string]$authorization.questionId) -or [string]::IsNullOrWhiteSpace([string]$authorization.reviewerInputEventId) -or [string]::IsNullOrWhiteSpace([string]$authorization.failurePath)) {
        throw 'Manual targeted-resume authorization receipt is invalid, stale, or not consumed.'
    }
    $failurePath = [IO.Path]::GetFullPath([string]$authorization.failurePath)
    if (-not $failurePath.StartsWith($authorizedRoot, [StringComparison]::OrdinalIgnoreCase) -or -not (Test-Path -LiteralPath $failurePath -PathType Leaf)) { throw 'Manual targeted-resume receipt failure evidence is unavailable.' }
    $failure = Get-Content -LiteralPath $failurePath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ([string]$failure.agentId -ne $TargetAgentId -or [string]$failure.failureSignature -ne [string]$authorization.failureSignature -or -not $targetIsFailed) { throw 'Manual targeted-resume receipt does not match the current failed Reviewer.' }
    $ledgerPath = Join-Path $task.TaskRoot 'task-ledger.jsonl'
    $events = @(Get-Content -LiteralPath $ledgerPath -Encoding UTF8 | Where-Object { $_ } | ForEach-Object { $_ | ConvertFrom-Json })
    $validOwnerAnswer = @($events | Where-Object { [string]$_.eventId -eq [string]$authorization.ownerAnswerEventId -and [string]$_.type -eq 'user-comment' -and [string]$_.actor -eq 'user' -and @($_.evidence) -contains [string]$authorization.questionId }).Count -eq 1
    $validResolution = @($events | Where-Object { [string]$_.type -eq 'question-resolved' -and [string]$_.actor -eq 'user' -and @($_.evidence) -contains [string]$authorization.questionId -and @($_.evidence) -contains [string]$authorization.ownerAnswerEventId }).Count -ge 1
    $validInput = @($events | Where-Object { [string]$_.eventId -eq [string]$authorization.reviewerInputEventId -and [string]$_.type -eq 'workflow-input-routed' -and [string]$_.targetAgentId -eq $TargetAgentId -and @($_.evidence) -contains [string]$authorization.ownerAnswerEventId }).Count -eq 1
    if (-not ($validOwnerAnswer -and $validResolution -and $validInput)) { throw 'Manual targeted-resume receipt no longer has exact user, question, and Reviewer-route evidence.' }
    # Keep the resolved workspace in its own variable.  -Workspace is the
    # caller's string override and is normalized later for the workflow host.
    $manualResumeWorkspaceRecord = & (Join-Path $PSScriptRoot 'Resolve-TaskWorkspace.ps1') -TaskId $TaskId -RepositoryId $RepositoryId -AllowReleased -ConfigPath $ConfigPath -CodexHome $CodexHome
    $actualRevision = (@(& git -C ([string]$manualResumeWorkspaceRecord.Path) rev-parse HEAD 2>&1) | Select-Object -Last 1).Trim().ToLowerInvariant()
    $actualTree = (@(& git -C ([string]$manualResumeWorkspaceRecord.Path) rev-parse 'HEAD^{tree}' 2>&1) | Select-Object -Last 1).Trim().ToLowerInvariant()
    $workingChanges = @(& git -C ([string]$manualResumeWorkspaceRecord.Path) status --porcelain 2>&1)
    if ($LASTEXITCODE -ne 0 -or $actualRevision -ne [string]$authorization.sourceRevision -or $actualTree -ne [string]$authorization.sourceTree -or $workingChanges.Count -ne 0) { throw 'Manual targeted-resume receipt source no longer matches the clean bound revision and tree.' }
    $claimPath = Join-Path $task.TaskRoot ("manual-targeted-resume-invocation-$([string]$authorization.failureSignature).json")
    try { [IO.File]::Open($claimPath, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None).Dispose() }
    catch { throw 'Manual targeted-resume receipt was already claimed or cannot be claimed atomically.' }
}
elseif ($targetIsFailed -and $Resume -and -not $HealthRecoveryRetry -and -not $PrepareOnly) {
    throw "Target agent '$TargetAgentId' is failed. Use Start-HealthTargetedResume after a repaired Health result, or the explicit owner-authorized Reviewer exception launcher."
}
$allowUnroutedTarget = [bool]$HealthRecoveryRetry -or [bool]$PrepareOnly
$null = & (Join-Path $PSScriptRoot 'Test-WorkflowDispatchContract.ps1') -TaskId $TaskId -TargetAgentId $TargetAgentId -AllowUnroutedTarget:$allowUnroutedTarget -ConfigPath $ConfigPath -CodexHome $CodexHome
if (-not $ExecutionRunId) { $ExecutionRunId = [guid]::NewGuid().ToString('N') }
$leaseParameters = @{ TaskId=$TaskId; RunId=$ExecutionRunId; PrepareOnly=[bool]$PrepareOnly; ConfigPath=$ConfigPath; CodexHome=$CodexHome }
if ($WorkspaceLeaseId) { $leaseParameters.ExpectedLeaseId = $WorkspaceLeaseId }
if ($Resume -and $TargetAgentId -eq 'developer' -and $UserInstruction -like 'Process the explicit approved review finding *') {
    $leaseParameters.ReviewResumeInstruction=$UserInstruction
}
$sourceConfigPath = $ConfigPath
$launchPrepared = $false
$ownsWorkspaceLease = $false
$roleAttemptId = [guid]::NewGuid().ToString('N')
try {
$workspaceLease = & (Join-Path $PSScriptRoot 'Switch-TaskWorkspace.ps1') @leaseParameters
if ([string]$workspaceLease.Status -in @('queued','would-queue')) {
    return [pscustomobject]@{ Mode=$Mode; TaskId=$TaskId; TaskRoot=$task.TaskRoot; RepositoryIds=@($RepositoryIds); WorkspaceLease=$workspaceLease; Status=[string]$workspaceLease.Status }
}
$ownsWorkspaceLease = -not $PrepareOnly -and -not [bool]$WorkspaceLeaseId -and [string]$workspaceLease.Status -eq 'active'
$heartbeatScriptPath = Join-Path $PSScriptRoot 'Update-TaskWorkspaceLeaseHeartbeat.ps1'
$heartbeatTaskId = $TaskId
$heartbeatRunId = [string]$workspaceLease.RunId
$heartbeatLeaseId = [string]$workspaceLease.LeaseId
function Update-CurrentWorkspaceLeaseHeartbeat {
    param([Parameter(Mandatory)][string] $HeartbeatConfigPath)
    if ($PrepareOnly) { return }
    & $heartbeatScriptPath -TaskId $heartbeatTaskId -RunId $heartbeatRunId -LeaseId $heartbeatLeaseId -ConfigPath $HeartbeatConfigPath -CodexHome $CodexHome | Out-Null
}
Update-CurrentWorkspaceLeaseHeartbeat -HeartbeatConfigPath $ConfigPath
$workspaceRecords = @($workspaceLease.Workspaces)
if (-not $workspaceRecords.Count) { throw "Workspace lease for task '$TaskId' returned no repositories." }
$primaryWorkspace = @($workspaceRecords | Where-Object { [string]$_.RepositoryId -eq $RepositoryId } | Select-Object -First 1)
if (-not $primaryWorkspace.Count) { throw "Primary task workspace for repository '$RepositoryId' was not resolved." }
$resolvedPrimaryWorkspace = [IO.Path]::GetFullPath([string]$primaryWorkspace[0].Path)
if ($Workspace -and [IO.Path]::GetFullPath($Workspace) -ne $resolvedPrimaryWorkspace) { Write-Warning 'The -Workspace override is ignored; task execution always uses its isolated clone.' }
$Workspace = $resolvedPrimaryWorkspace
$workspacePaths = [Collections.Generic.List[string]]::new()
foreach ($record in $workspaceRecords) {
    $workspacePath = [IO.Path]::GetFullPath([string]$record.Path)
    if (-not $workspacePaths.Contains($workspacePath)) { $workspacePaths.Add($workspacePath) }
    if (-not $PrepareOnly) {
        if (-not (Test-Path -LiteralPath $workspacePath -PathType Container)) { throw "Task workspace was not found: $workspacePath" }
        if (-not (Test-Path -LiteralPath (Join-Path $workspacePath '.git'))) { throw "Task workspace is not a Git repository: $workspacePath" }
    }
}
$executionConfigPath = $null
$executionContextPath = $null
if (-not $PrepareOnly) {
    $sourceConfigPath = [IO.Path]::GetFullPath($ConfigPath)
    $executionConfigPath = Join-Path $task.TaskRoot "execution-config-$ExecutionRunId.json"
    if (-not (Test-Path -LiteralPath $executionConfigPath -PathType Leaf)) {
        & $writeUtf8NoBomAtomic -Path $executionConfigPath -Content (($config | ConvertTo-Json -Depth 40) + [Environment]::NewLine)
    }
    $ConfigPath = $executionConfigPath
    $config = Get-EcosystemConfig -ConfigPath $ConfigPath -CodexHome $CodexHome
}
$bootstrapLockPath = Join-Path (Get-EcosystemStateRoot -Config $config -CodexHome $CodexHome) 'runtime-bootstrap.lock'
Update-CurrentWorkspaceLeaseHeartbeat -HeartbeatConfigPath $ConfigPath
$bootstrap = Invoke-EcosystemFileLock -LockPath $bootstrapLockPath -TimeoutSeconds ([int]$config.workflow.workspaceScheduling.lockTimeoutSeconds) -Action {
    $importResult = & (Join-Path $PSScriptRoot 'Import-InitialKnowledge.ps1') -ProjectId $ProjectId -ConfigPath $ConfigPath -CodexHome $CodexHome
    Update-CurrentWorkspaceLeaseHeartbeat -HeartbeatConfigPath $ConfigPath
    $standardsPath = Resolve-EcosystemPath -Value ([string]$config.knowledge.globalStandardsPath) -Config $config -CodexHome $CodexHome
    if (-not (Test-Path -LiteralPath $standardsPath -PathType Leaf)) { throw "Configured global coding standards were not found: $standardsPath" }
    $codexSelected='codex' -in $config.agents.provider -or
        ($config.providerRouting.limitFallback.enabled -and $config.providerRouting.limitFallback.provider -eq 'codex')
    $overridePath=Join-Path $task.TaskRoot 'provider-overrides.json'
    if(-not $codexSelected -and (Test-Path -LiteralPath $overridePath -PathType Leaf)){
        $overrides=Get-Content -LiteralPath $overridePath -Raw|ConvertFrom-Json
        $codexSelected=@($overrides.agents.PSObject.Properties|Where-Object {$_.Value.provider -eq 'codex'}).Count -gt 0
    }
    if($codexSelected){
        $syncParameters = @{ TaskRoot=$task.TaskRoot; RunId=$ExecutionRunId; InvocationId=$roleAttemptId; ConfigPath=$ConfigPath; CodexHome=$CodexHome }
        if ($ElevatedApproved) { $syncParameters.IncludeHostCompatibilityProfile = $true }
        $syncResult = & (Join-Path $PSScriptRoot 'New-AgentLaunchBundle.ps1') @syncParameters
    }else{
        $syncResult=[pscustomobject]@{Installed=$false;OutputDirectory=$null;AgentFiles=@();Reason='No agent is assigned to Codex.'}
    }
    Update-CurrentWorkspaceLeaseHeartbeat -HeartbeatConfigPath $ConfigPath
    return [pscustomobject]@{ KnowledgeImport=$importResult; GlobalStandardsPath=$standardsPath; Sync=$syncResult }
}
Update-CurrentWorkspaceLeaseHeartbeat -HeartbeatConfigPath $ConfigPath
$knowledgeImport = $bootstrap.KnowledgeImport
$globalStandardsPath = [string]$bootstrap.GlobalStandardsPath
$sync = $bootstrap.Sync
if (-not $PrepareOnly) {
    $ecosystemRevision = 'unavailable'
    $previousPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $revisionOutput = @(& git -C (Get-EcosystemRoot) rev-parse HEAD 2>&1)
        if ($LASTEXITCODE -eq 0 -and $revisionOutput.Count) { $ecosystemRevision = ([string]$revisionOutput[0]).Trim() }
    }
    finally { $ErrorActionPreference = $previousPreference }
    $executionContextPath = Join-Path $task.TaskRoot "execution-context-$ExecutionRunId.json"
    if (-not (Test-Path -LiteralPath $executionContextPath -PathType Leaf)) {
        $executionContextDocument = [ordered]@{
            schemaVersion = '2.0.0'
            taskId = $TaskId
            projectId = $ProjectId
            runId = [string]$workspaceLease.RunId
            leaseId = [string]$workspaceLease.LeaseId
            createdAtUtc = [DateTime]::UtcNow.ToString('o')
            ecosystemRevision = $ecosystemRevision
            configSnapshotPath = $executionConfigPath
            globalStandardsPath = $globalStandardsPath
            technicalKnowledgeRoot = Resolve-EcosystemPath -Value ([string]$config.knowledge.technicalRoot) -Config $config -CodexHome $CodexHome
            domainKnowledgeRoot = [string]$knowledgeImport.ManagedRoot
            agentFiles = @($sync.AgentFiles)
            configSha256 = if ($sync.PSObject.Properties['ConfigSha256']) { [string]$sync.ConfigSha256 } else { $null }
            launchBundlePath = if ($sync.PSObject.Properties['ManifestPath']) { [string]$sync.ManifestPath } else { $null }
            sourceTreeFingerprint = if ($sync.PSObject.Properties['ManifestPath']) { [string](Get-Content -LiteralPath $sync.ManifestPath -Raw | ConvertFrom-Json).sourceTreeFingerprint } else { $null }
            launchBundleFingerprint = if ($sync.PSObject.Properties['Fingerprint']) { [string]$sync.Fingerprint } else { $null }
            repositories = @($workspaceRecords | ForEach-Object { [ordered]@{ repositoryId=[string]$_.RepositoryId; path=[string]$_.Path; canonicalOrigin=[string]$_.CanonicalOrigin; baseSha=[string]$_.BaseSha; branch=[string]$_.Branch; manifestPath=[string]$_.ManifestPath } })
        }
        & $writeUtf8NoBomAtomic -Path $executionContextPath -Content (($executionContextDocument | ConvertTo-Json -Depth 20) + [Environment]::NewLine)
    }
}
$agentProfileSuffix = if ($ElevatedApproved) { [string]$config.runtime.elevatedFallback.agentProfileSuffix } else { '' }
$orchestratorAgentName = 'development_workflow_orchestrator' + $agentProfileSuffix
$knowledgeAgentName = 'development_knowledge_keeper' + $agentProfileSuffix
$requirementsAgentName = 'development_requirements_analyst' + $agentProfileSuffix
$developerAgentName = 'development_implementer' + $agentProfileSuffix
$reviewerAgentName = 'development_reviewer' + $agentProfileSuffix
$reviewVerifierAgentName = 'development_review_verifier' + $agentProfileSuffix
$pipelineAgentName = 'development_pipeline_monitor' + $agentProfileSuffix
$healthAgentName = 'development_health_check' + $agentProfileSuffix
$resumePlan = $null
$resumeScope = 'new-workflow'
if ($Resume) {
    $resumeParameters = @{ TaskId=$TaskId; ConfigPath=$ConfigPath; CodexHome=$CodexHome }
    if ($TargetAgentId) { $resumeParameters.TargetAgentId = $TargetAgentId }
    $resumePlan = & (Join-Path $PSScriptRoot 'Get-AgentResumePlan.ps1') @resumeParameters
    if (-not [bool]$resumePlan.HasWork) { throw "Task '$TaskId' has no unfinished agents to resume." }
    $resumeScope = [string]$resumePlan.Mode
    Write-Utf8NoBom -Path (Join-Path $task.TaskRoot 'resume-plan.json') -Content (($resumePlan | ConvertTo-Json -Depth 20) + [Environment]::NewLine)
}

$executedAgentId = if ($TargetAgentId) { $TargetAgentId } else { [string]$config.workflow.orchestration.agentId }
if ($executedAgentId -eq 'developer' -and $UserInstruction -like 'Process the explicit approved review finding *') {
    $UserInstruction = & (Join-Path $PSScriptRoot 'Resolve-ApprovedReviewInstruction.ps1') -TaskRoot $task.TaskRoot -TaskId $TaskId -Instruction $UserInstruction
}
$activeAgent = @($config.agents | Where-Object { [string]$_.id -eq $executedAgentId }) | Select-Object -First 1
$workflowRouteExecutionMode = ''
$workflowRoutingPath = Join-Path $task.TaskRoot ([string]$config.workflow.orchestration.routingArtifact)
if (Test-Path -LiteralPath $workflowRoutingPath -PathType Leaf) {
    $latestWorkflowRoute = @(Get-Content -LiteralPath $workflowRoutingPath -Encoding UTF8 | Where-Object { $_ } | ForEach-Object { try { $_ | ConvertFrom-Json } catch { } } | Where-Object { $_.PSObject.Properties['executionMode'] }) | Select-Object -Last 1
    if ($latestWorkflowRoute) { $workflowRouteExecutionMode = [string]$latestWorkflowRoute.executionMode }
}
if ($executedAgentId -eq 'health_check') { $workflowRouteExecutionMode = 'ecosystem-repair' }
$agentWorkingDirectory = Resolve-AgentWorkingDirectory -ProductWorkspace $Workspace -AgentId $executedAgentId -WorkflowExecutionMode $workflowRouteExecutionMode
$ecosystemWorkingDirectorySelected = $agentWorkingDirectory.Equals([IO.Path]::GetFullPath((Get-EcosystemRoot)), [StringComparison]::OrdinalIgnoreCase)
$contextPack = $null
if (-not $PrepareOnly) {
    # The context pack is a generated recipient envelope, never an immutable
    # artifact it can summarize.  Exclude it before issuing a new pack; the
    # issuer also enforces this invariant for other callers.
    $contextArtifactNames = if ($resumePlan) { @(@($resumePlan.ChangedArtifactNames) + @($resumePlan.UnchangedArtifactNames) | Where-Object { [string]$_ -ne 'context-pack.json' } | Select-Object -Unique) } else { @() }
    $contextPack = & (Join-Path $PSScriptRoot 'Update-AgentContextPack.ps1') -TaskId $TaskId -RecipientAgentId $executedAgentId -ArtifactNames $contextArtifactNames -AttemptId $roleAttemptId -RunId ([string]$workspaceLease.RunId) -LeaseId ([string]$workspaceLease.LeaseId) -ConfigPath $ConfigPath -CodexHome $CodexHome
}
$modelRouteParameters = @{
    TaskId = $TaskId
    AgentId = $executedAgentId
    TaskSelector = $TaskSelector
    UserInstruction = $UserInstruction
    RepositoryIds = @($RepositoryIds)
    ChangedArtifactNames = if ($resumePlan) { @($resumePlan.ChangedArtifactNames) } else { @() }
    HealthRecoveryRetry = [bool]$HealthRecoveryRetry
    NoPersist = [bool]$PrepareOnly
    ConfigPath = $ConfigPath
    CodexHome = $CodexHome
}
$modelRoute = & (Join-Path $PSScriptRoot 'Resolve-AgentModelRoute.ps1') @modelRouteParameters
$providerRoute = & (Join-Path $PSScriptRoot 'Resolve-AgentProviderRoute.ps1') -TaskId $TaskId -AgentId $executedAgentId -Tier ([string]$modelRoute.complexity) -NoPersist:$PrepareOnly -ConfigPath $ConfigPath -CodexHome $CodexHome
$capacityFallback = $config.modelRouting.capacityFallback
$capacityFallbackTier = @($config.modelRouting.tiers | Where-Object { [string]$_.id -eq [string]$capacityFallback.tier }) | Select-Object -First 1
if (-not $capacityFallbackTier) { throw 'Configured capacity fallback tier does not exist.' }
$activeRolePrompt = [Collections.Generic.List[string]]::new()
foreach ($pathValue in @($activeAgent.promptPaths)) {
    $path = Resolve-EcosystemPath -Value ([string]$pathValue) -Config $config -CodexHome $CodexHome
    $activeRolePrompt.Add((Get-Content -LiteralPath $path -Raw).Trim())
}
$availableSkillPaths = @($activeAgent.skillPaths | ForEach-Object { Resolve-EcosystemPath -Value ([string]$_) -Config $config -CodexHome $CodexHome })
$availableSkillPaths += @(& (Join-Path $PSScriptRoot 'Get-ProjectSkillPaths.ps1') -Config $config -AgentId $executedAgentId -RepositoryIds $RepositoryIds -CodexHome $CodexHome)
$activeRolePrompt.Add("Fallback skill files (use list_skills first and copy the exact returned items[].id into read_skill name. Never pass these paths or derived names to MCP. Respect the repository scope and fallback policy):`n" + ($availableSkillPaths -join "`n"))
$roleDirectory = @($config.agents | Where-Object { [string]$_.id -ne [string]$config.workflow.orchestration.agentId } | ForEach-Object {
    $responsibilities = @($_.responsibilities | ForEach-Object { [string]$_ }) -join ' | '
    "$([string]$_.id): $([string]$_.description) Responsibilities: $responsibilities"
}) -join [Environment]::NewLine
$executionIdentity = if ($TargetAgentId) { "You are the '$TargetAgentId' role for this exact targeted run. Execute that role's work yourself in this Codex process; do not merely announce or simulate a handoff." } else { 'You are the primary workflow coordinator for the configured development agent ecosystem. Orchestrator owns intake classification and dispatch; Knowledge Keeper is an on-demand knowledge service and final knowledge publisher.' }
$targetExecutionContract = if ($TargetAgentId) { @"
Targeted execution contract:
- Perform the '$TargetAgentId' work directly under the role prompt below. The installed custom-agent name is a policy reference, not a background process that survives this `codex exec` run.
- Do not call collaboration spawn or wait, do not claim that another agent is active, and do not stop after merely setting '$TargetAgentId' to running.
- For a targeted Orchestrator run, call `$(Join-Path $PSScriptRoot 'Publish-AgentOutcome.ps1') -TaskId '$TaskId' -AgentId orchestrator -Summary '<concise routing outcome>'` before returning and require it to succeed. Final prose or an activity entry is not terminal publication.
- Before returning, leave '$TargetAgentId' in exactly one terminal status: completed after validated outcome publication, waiting after an explicit input gate, or failed with structured failure evidence. A running or pending status at host exit is an execution failure.
- Execute no other role. After a successful terminal outcome, return to the trusted PowerShell host, which alone decides automatic chain continuation.
"@ } else { @"
Coordinator execution contract:
- Execute Orchestrator work directly in this Codex process. Do not claim a delivery agent is running unless its separate targeted host run has actually started.
- Before returning, call `$(Join-Path $PSScriptRoot 'Publish-AgentOutcome.ps1') -TaskId '$TaskId' -AgentId orchestrator -Summary '<concise routing outcome>'` and require it to succeed. A final response or activity entry does not make Orchestrator terminal.
- After the Orchestrator outcome is published, return to the trusted PowerShell host; the host starts the selected role in a separate targeted invocation.
"@ }
$handoffNote = ''
if ($managedOwner) {
    $controlContext = @{TaskId=$TaskId;ConfigPath=$ConfigPath;CodexHome=$CodexHome}
    $roleBatch = & (Join-Path $PSScriptRoot 'Get-AgentCommentBatch.ps1') @controlContext -AgentId $executedAgentId
    $handoffNote = Get-ManagedRoleInput -Owner $managedOwner -AgentId $executedAgentId -Batch $roleBatch
    $codeRoute = $workflowRouteExecutionMode -and $config.workflow.orchestration.executionModes.$workflowRouteExecutionMode.codeChangesAllowed
    if ($codeRoute -and $executedAgentId -in 'reviewer','review_verifier','pipeline_monitor','knowledge_keeper') {
        $rolePins = @(Get-DeliveryPins $controlContext $config)
        $pinBefore = Get-DeliveryFingerprint $rolePins
        if ($executedAgentId -in 'reviewer','review_verifier') {
            $pinJson = ConvertTo-Json -InputObject $rolePins -Compress -Depth 5
            $handoffNote += "`nRequired review scope from the trusted host (repository, current base, HEAD and tree): $pinJson`nReview exactly each current base..HEAD range. The clone manifest baseSha is historical, not the current review base. If the base advances, a fresh review is required.`n"
        }
        if ($executedAgentId -in 'pipeline_monitor','knowledge_keeper') {
            Assert-DeliveryProof $task.TaskRoot $managedOwner.active.generation $rolePins
        }
    }
    Write-ControlEvent $controlContext dispatch "Running $executedAgentId" 'Check outcome and remaining gates' $executedAgentId
}
$prompt = @"
$handoffNote
$executionIdentity

Task ID: $TaskId
Mode: $Mode
Task selector: $TaskSelector
Task state: $($task.TaskRoot)
Practice policy: Obtain the task practiceVersion from get_task_state through MCP when available, otherwise read task.json in the task state directory. Its practiceVersion is authoritative for requirements-analysis.json; use the analyze-requirements templates for spec-practices-1.0.0. On legacy resumes without a task version, preserve the existing analysis version (or legacy if absent). Never upgrade a resumed task implicitly.
Validated context pack: $(if ($contextPack) { [string]$contextPack.ContextPath } else { 'prepare-only; not written' })
Ecosystem root: $(Get-EcosystemRoot)
Trusted ecosystem configuration: $ConfigPath
Primary workspace: $([IO.Path]::GetFullPath($Workspace))
Active working directory: $agentWorkingDirectory$(if ($ecosystemWorkingDirectorySelected) { ' (automatically selected for ecosystem maintenance)' } else { '' })
All target workspaces: $($workspacePaths -join '; ')
Repository config IDs: $($RepositoryIds -join ', ')
Global coding standards (apply to every repository): use ecosystem-read MCP list_knowledge and read_knowledge for the published Obsidian or local folder standards. Never open shared knowledge files directly, including during recovery.
Additional user instruction: $UserInstruction
Execution mode: $executionMode ($workflowSandboxMode)
Provider route: $($providerRoute.provider); $($providerRoute.tier) -> $($providerRoute.model) with $($providerRoute.reasoningEffort) reasoning (decision $($providerRoute.decisionId))
Health recovery retry: $([bool]$HealthRecoveryRetry)
Resume scope: $resumeScope
Target agent: $(if ($TargetAgentId) { $TargetAgentId } else { 'none' })
Unfinished agents permitted in this run: $(if ($resumePlan) { @($resumePlan.UnfinishedAgentIds) -join ', ' } else { 'all roles under normal gates' })
Agents preserved from the checkpoint: $(if ($resumePlan) { @($resumePlan.PreservedAgentIds) -join ', ' } else { 'none' })
Changed artifacts since the previous checkpoint: $(if ($resumePlan -and @($resumePlan.ChangedArtifactNames).Count) { @($resumePlan.ChangedArtifactNames) -join ', ' } else { 'none' })
Unchanged artifacts available through existing summaries: $(if ($resumePlan -and @($resumePlan.UnchangedArtifactNames).Count) { @($resumePlan.UnchangedArtifactNames) -join ', ' } else { 'none' })

Resume rules:
- The coordinator admits up to $([int]$config.workflow.workspaceScheduling.maxActiveTasks) tasks concurrently. This run owns lease $([string]$workspaceLease.LeaseId) and may use only the task clones listed above.
- Every (task, repository) pair has a full Git clone and a unique task branch recorded in its workspace manifest. Never use repository.localWorkspace, another task's clone, Git worktree, or Git stash for task scheduling.
- The clone persists across role runs while this task remains open; leases are task-local and released when a workflow host exits. Final summarized closure removes only this task clone, and a later reopen provisions it again. A failure, stop, or dirty worktree in another task must not alter this task's status, branch, queue position, or files.
- On a new workflow or a non-targeted checkpoint resume, dispatch $orchestratorAgentName first. It must classify the requested outcome, select the narrowest workflow.orchestration.executionModes entry, and route the task-created event and every pending comment addressed to orchestrator through Set-WorkflowInputRoute.ps1 with explicit -ExecutionMode before any newly selected role starts.
- On an explicit targeted-agent resume, execute that exact role directly in this process. Do not replace it, delegate it, or start another role in that targeted invocation.
- Orchestrator must use the freshly loaded role directory below, select the smallest sufficient target set, and use Requirements Analyst as the configured fallback when the evidence is actionable but ownership remains unclear.
- Routed workflow-input events are the only general comments a delivery agent consumes. Explicit agent comments and linked question answers remain direct.
- A checkpoint resume MUST dispatch only the listed unfinished agents. Do not rerun a completed agent, repeat its completed work, or regenerate its artifacts. Consume completed artifacts as immutable checkpoint input.
- A targeted-agent resume MUST execute only the exact target role and reach its terminal status before this process returns. No other role may be started, reset, or have its artifacts rewritten.
- A role skipped by the active Orchestrator execution policy is intentionally excluded and must not make the checkpoint unfinished. A later routing decision may select it again. Preserve running, completed, waiting, and failed roles when the policy changes.
- Each permitted agent chooses the largest coherent bounded work block that stays inside ready scope, its role, approval gates, and configured context limits. It may execute successive blocks in the same invocation.
- At the end of every work block, the active agent calls Get-AgentCommentBatch.ps1 once, applies all applicable comments as one batch, acknowledges the processed IDs once, and decides whether another block is necessary. No restart is needed while that agent is still running. A comment addressed to another agent remains pending for that agent.
- If a batched comment is wholly or partly outside the active agent's configured responsibilities, that agent calls Request-OrchestratorCommentRouting.ps1 once for the affected IDs instead of acting outside its authority. After the agent publishes a successful outcome, dispatch Orchestrator before the normal next role; after Orchestrator routes the remainder, dispatch its earliest eligible target automatically. Do not require a manual restart for this authority handoff.
- Obtain context-pack summaries through MCP get_context_pack first; direct fallback is limited to task evidence and allowed skills. Resolve knowledge references exclusively through MCP even when the circuit is open. Reuse summaries for unchanged artifacts. Read only the listed changed artifacts plus a role's own private checkpoint; reopen an unchanged artifact only for a named evidence gap.

Live task control:
- The persistent ledger is $($task.TaskRoot)\task-ledger.jsonl.
- Read pending ledger comments once after each completed work block and once immediately before terminal outcome publication. Do not idle-wait or poll the ledger or subagents while a block is running.
- User comments may clarify, pause, or redirect in-scope work, but they do not bypass approval gates or authorize unrelated external writes.
- Update visible per-agent state with $(Join-Path $PSScriptRoot 'Set-AgentTaskStatus.ps1') before and after every handoff. Use running, waiting, completed, failed, or skipped based only on evidence.
- For every ecosystem script invocation, use the trusted ecosystem configuration path above. Do not infer, inspect, or substitute a configuration file from the task-state directory or another workspace; it can be a legacy task artifact and fail current control-plane validation.
- Agent-owned status updates must never pass ProcessId, ExecutionRunId, WorkspaceLeaseId, or ClearProcessId. Those controller identity fields are written only by the trusted workflow host.
- Write concise factual live entries with $(Join-Path $PSScriptRoot 'Write-AgentActivity.ps1') before and after each material action, handoff, test batch, blocker, or recovery step. Never include credentials, tokens, secrets, or invented activity.
- When comments have been incorporated, record a user-comment-acknowledged event whose evidence contains the processed comment event IDs, then call Set-AgentTaskStatus.ps1 with -AcknowledgeComments.
- If any agent requires user input, call $(Join-Path $PSScriptRoot 'Open-AgentQuestion.ps1') with the task ID, agent ID, exact question, why automation cannot safely proceed, actionable options, one recommended option copied exactly from them, and its rationale. It publishes structured guidance and atomically sets the task to waiting_for_input and that agent to waiting. Do not invent an answer or report a bare blocker only in prose.
- A dashboard answer is authoritative only when the ledger contains its question-resolved event. Reread the linked user-comment before resuming the held scope.
- Do not retry an identical failed execution more than $([int]$config.runtime.executionGuard.maxIdenticalFailures) times. On the third failure, stop immediately, persist the failure evidence, and hand it to development_health_check. Do not enter a wait loop after the retry limit.
- A Health Check targeted retry is the single post-repair attempt for its failure signature. If that retry fails, persist the new failure and stop; do not dispatch Health Check recursively from the retry.
- In elevated-approved mode, the standing user policy selects host-compatible execution for every role to avoid Windows process-creation error 1260. This does not authorize external writes, requirement assumptions, unapproved review fixes, or work outside the target workspace and ecosystem root.

Configured role directory (authoritative for routing):
$roleDirectory

$targetExecutionContract

The trusted host follows only the latest persisted Orchestrator agentSequence. Full delivery remains Requirements Analyst -> Developer -> Reviewer -> Review Verifier -> Pipeline Monitor -> Knowledge Keeper, while research-only and other narrow modes stop after their configured roles. Reviewer and Review Verifier always run in separate targeted invocations; only findings independently marked confirmed or needs-human may enter the human decision gate. In host-compatible mode the current invocation uses the approved host-compatible sandbox. Dispatch Health Check only through the trusted host when an agent fails, a required artifact is missing or invalid, a workflow is stuck, or a dashboard/runtime contract fails. In automate mode, enumerate assigned tasks but process no more than $($config.operation.automate.maxTasksPerRun) tasks in this run. Do not implement held scope. Do not apply proposed review findings without independent verification and explicit human decisions. Do not perform external writes without explicit authorization.

$($activeRolePrompt -join ([Environment]::NewLine + [Environment]::NewLine))
"@

$result = [pscustomobject]@{
    Mode = $Mode
    TaskId = $TaskId
    TaskRoot = $task.TaskRoot
    RunId = [string]$workspaceLease.RunId
    LeaseId = [string]$workspaceLease.LeaseId
    ExecutionConfigPath = $executionConfigPath
    ExecutionContextPath = $executionContextPath
    Workspace = [IO.Path]::GetFullPath($Workspace)
    WorkingDirectory = $agentWorkingDirectory
    Workspaces = @($workspacePaths)
    RepositoryIds = @($RepositoryIds)
    ManagedKnowledgeRoot = $knowledgeImport.ManagedRoot
    GlobalStandardsPath = $globalStandardsPath
    AgentFiles = @($sync.AgentFiles)
    Prompt = $prompt
    ResumeScope = $resumeScope
    TargetAgentId = $TargetAgentId
    ModelRoute = $modelRoute
    ProviderRoute = $providerRoute
    WorkspaceLease = $workspaceLease
    UnfinishedAgentIds = if ($resumePlan) { @($resumePlan.UnfinishedAgentIds) } else { @() }
}
if ($PrepareOnly) { return $result }

$statusScript = Join-Path $PSScriptRoot 'Set-AgentTaskStatus.ps1'
$startMessage = if ($TargetAgentId) { "Targeted restart started for agent '$TargetAgentId'." } elseif ($Resume) { "Checkpoint resume started through Orchestrator for unfinished agents: $(@($resumePlan.UnfinishedAgentIds) -join ', ')." } else { 'Workflow started. Orchestrator is classifying task intake.' }
$startMessage += " Provider: $($providerRoute.provider); model route: $($providerRoute.tier), $($providerRoute.model), reasoning $($providerRoute.reasoningEffort)."
$startStage = if ($TargetAgentId) { $TargetAgentId } else { 'orchestrator' }
& $statusScript -TaskId $TaskId -Status running -Stage $startStage -Message $startMessage -ProcessId $PID -ExecutionRunId ([string]$workspaceLease.RunId) -WorkspaceLeaseId ([string]$workspaceLease.LeaseId) -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
$updateOrchestratorStatus = -not $TargetAgentId -or $TargetAgentId -eq 'orchestrator'
& $statusScript -TaskId $TaskId -AgentId $executedAgentId -AgentStatus running -Stage $executedAgentId -Message $startMessage -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
$attemptTaskPath = Join-Path $task.TaskRoot 'task.json'
Invoke-EcosystemFileLock -LockPath (Join-Path $task.TaskRoot 'task-state.lock') -TimeoutSeconds 30 -Action {
    $attemptTask = Get-Content -LiteralPath $attemptTaskPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $attemptTask | Add-Member -NotePropertyName workflowAttemptId -NotePropertyValue $roleAttemptId -Force
    $attemptTask | Add-Member -NotePropertyName workflowAttemptAgentId -NotePropertyValue $executedAgentId -Force
    & $writeUtf8NoBomAtomic -Path $attemptTaskPath -Content (($attemptTask | ConvertTo-Json -Depth 24) + [Environment]::NewLine)
} | Out-Null

$providerLogName = if ([string]$providerRoute.provider -eq 'codex') { 'workflow-codex.jsonl' } else { 'workflow-' + [string]$providerRoute.provider + '.jsonl' }
$codexLogPath = Join-Path $task.TaskRoot $providerLogName

$finalResponsePath = Join-Path $task.TaskRoot 'workflow-final-response.md'
$guardArtifactPath = Join-Path $task.TaskRoot 'workflow-execution-guard.json'
$transportGuardParameters = @{
    MaxTransportFailures = if ($config.runtime.executionGuard.PSObject.Properties['maxTransportFailures']) { [int]$config.runtime.executionGuard.maxTransportFailures } else { 3 }
    TransportNoProgressSeconds = if ($config.runtime.executionGuard.PSObject.Properties['transportNoProgressSeconds']) { [int]$config.runtime.executionGuard.transportNoProgressSeconds } else { 300 }
}
$arguments = [Collections.Generic.List[string]]::new()
foreach ($argument in @('-a', $workflowApprovalPolicy, '--model', [string]$providerRoute.model, '--config', ('model_reasoning_effort="' + [string]$providerRoute.reasoningEffort + '"'), '--config', 'notify=[]', 'exec', '-C', $agentWorkingDirectory)) { $arguments.Add([string]$argument) }
if ($sync.PSObject.Properties['Overrides']) {
    foreach ($profileOverride in @($sync.Overrides)) { $arguments.Add('--config'); $arguments.Add([string]$profileOverride) }
}
# Every role must be able to consume its validated task artifacts.  Product roles do
# not run from the task-state directory, so include only this task's directory in
# their explicit provider allowlist as well as their secondary workspaces.
$additionalDirectories = if ($ecosystemWorkingDirectorySelected) { @($task.TaskRoot) } else { @($task.TaskRoot) + @($workspacePaths | Select-Object -Skip 1) + @((Get-EcosystemRoot)) }
$mcpStateRoot=Get-EcosystemStateRoot -Config $config -CodexHome $CodexHome
$mcpExecution = if ($HealthRecoveryRetry) { [pscustomobject]@{ Mode='classic'; Reason='health-recovery-mcp-disabled'; Servers=@() } } else { & (Join-Path $PSScriptRoot 'Resolve-McpExecutionMode.ps1') -TaskId $TaskId -AgentId $executedAgentId -ConfigPath $ConfigPath -CodexHome $CodexHome }
$mcpCanaryClaimId = $TaskId+'-'+$executedAgentId
$mcpCanaryCompletionRecorded = $false
$mcpJsonlFailedServers = @()
$mcpSession = $null
$tokenTaskState=Get-Content -LiteralPath (Join-Path $task.TaskRoot 'task.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$tokenTaskRevision=if($tokenTaskState.PSObject.Properties['revision']){[Nullable[int]][int]$tokenTaskState.revision}else{$null}
function Complete-CurrentMcpCanary([bool]$Succeeded) {
    if (-not $mcpExecution -or [string]$mcpExecution.Mode -ne 'mcp') { return }
    foreach($candidate in @($mcpExecution.Servers)){
        $statePath=Join-Path $mcpStateRoot ('health\mcp\'+[string]$candidate.name+'.json')
        try{
            # A server without a previous circuit failure has no recovery claim.
            if(-not (Test-Path -LiteralPath $statePath -ErrorAction Stop)){continue}
            $state=Get-Content -LiteralPath $statePath -Raw -Encoding UTF8 -ErrorAction Stop|ConvertFrom-Json
            if([string]$state.state -eq 'half-open' -and [string]$state.canaryClaimId -eq $mcpCanaryClaimId){
                & (Join-Path $PSScriptRoot 'Complete-McpCanary.ps1') -ServerName ([string]$candidate.name) -ClaimId $mcpCanaryClaimId -Succeeded $Succeeded -ConfigPath $ConfigPath -CodexHome $CodexHome|Out-Null
            }
        }catch{Write-Warning "MCP canary completion failed: $($_.Exception.Message)"}
    }
}

function Write-CurrentMcpRoleMetric([string]$Outcome,[Nullable[int]]$QualityProxy) {
    if (-not (Get-Variable -Name workflowStartedAtUtc -ErrorAction SilentlyContinue)) { return }
    $configuredMode=if($mcpExecution){[string]$mcpExecution.Mode}else{'classic'}
    $transcriptSummary=& (Join-Path $PSScriptRoot 'Get-McpTranscriptSummary.ps1') -Path $codexLogPath -AttemptId $roleAttemptId
    $fallbackReasons=@()
    $activityPath=Join-Path $task.TaskRoot 'agent-activity.jsonl'
    if(Test-Path -LiteralPath $activityPath){
        foreach($line in [IO.File]::ReadLines($activityPath)){
            try{$activity=$line|ConvertFrom-Json}catch{continue}
            if($activity -and $activity.PSObject.Properties['operation'] -and [string]$activity.operation -eq 'mcp-file-fallback' -and [string]$activity.agentId -eq $executedAgentId -and [DateTime]::Parse([string]$activity.timestampUtc).ToUniversalTime() -ge $workflowStartedAtUtc){$fallbackReasons+=([string]$activity.target+': '+[string]$activity.details)}
        }
    }
    if($configuredMode -eq 'classic-after-mcp-failure'){$fallbackReasons+=([string]$mcpExecution.Reason)}
    $fallbackUsed=$fallbackReasons.Count -gt 0
    $effectiveMode=if($configuredMode -eq 'mcp' -and [int]$transcriptSummary.CallCount -gt 0){if($fallbackUsed){'mcp-with-tool-fallback'}else{'mcp'}}elseif($configuredMode -eq 'classic-after-mcp-failure'){'classic-after-mcp-failure'}else{'classic'}
    $qualityObserved=$null -ne $QualityProxy
    $artifactValidation=if(-not $qualityObserved){'not-observed'}elseif([double]$QualityProxy -gt 0){'passed'}else{'failed'}
    & (Join-Path $PSScriptRoot 'Write-RoleAttemptMetric.ps1') -TaskRoot $task.TaskRoot -TaskId $TaskId -AttemptId $roleAttemptId -RunId ([string]$workspaceLease.RunId) -LeaseId ([string]$workspaceLease.LeaseId) -AgentId $executedAgentId -ConfiguredMode $configuredMode -EffectiveMode $effectiveMode -Status $Outcome -DurationMs ([int]([DateTime]::UtcNow-$workflowStartedAtUtc).TotalMilliseconds) -QualityObserved:$qualityObserved -QualityValue $QualityProxy -QualitySource $(if($qualityObserved){'artifact-validation'}else{$null}) -QualityComparable:$false -ArtifactValidation $artifactValidation -McpCallCount ([int]$transcriptSummary.CallCount) -McpSucceededCallCount ([int]$transcriptSummary.SucceededCallCount) -FallbackUsed:$fallbackUsed -FallbackReasons $fallbackReasons | Out-Null
}
function New-McpFailureDiagnostic([string]$Server,[string]$ErrorMessage) {
    $path=Join-Path $task.TaskRoot ('mcp-failure-'+$executedAgentId+'-'+[guid]::NewGuid().ToString('N')+'.json')
    $diagnostic=[ordered]@{schemaVersion=1;taskId=$TaskId;attemptId=$roleAttemptId;agentId=$executedAgentId;runId=[string]$workspaceLease.RunId;leaseId=[string]$workspaceLease.LeaseId;server=$Server;error=$ErrorMessage;codexLogPath=$codexLogPath;createdAtUtc=[DateTime]::UtcNow.ToString('o')}
    & $writeUtf8NoBomAtomic -Path $path -Content (($diagnostic|ConvertTo-Json -Depth 8)+[Environment]::NewLine)
    return $path
}
$enabledMcpServerNames = if ($HealthRecoveryRetry) { @() } else { @($mcpExecution.Servers | ForEach-Object { [string]$_.name }) }
if ([string]$providerRoute.provider -eq 'codex') {
    # Provider routing already resolved and validated this exact executable. Reuse it
    # so MCP setup does not depend on a helper being visible in the runner scope.
    $mcpCodexCliPath=[string]$providerRoute.command
    if(-not $mcpCodexCliPath){throw 'Codex CLI was not found for MCP inventory verification.'}
    foreach ($override in @(& (Join-Path $PSScriptRoot 'Get-CodexMcpOverrides.ps1') -CodexPath $mcpCodexCliPath -EnabledServers $enabledMcpServerNames -ServerPolicies @($mcpExecution.Servers) -ToolTimeoutSeconds ([int]$config.mcp.resilience.toolTimeoutSeconds))) { $arguments.Add('--config'); $arguments.Add($override) }
}
if ([string]$mcpExecution.Mode -eq 'mcp') {
    $mcpSession = & (Join-Path $PSScriptRoot 'New-McpSession.ps1') -TaskId $TaskId -AgentId $executedAgentId -RunId ([string]$workspaceLease.RunId) -LeaseId ([string]$workspaceLease.LeaseId) -TaskRoot $task.TaskRoot -Workspaces $workspacePaths -AllowedTools @($mcpExecution.Servers|Where-Object{[string]$_.name -eq 'ecosystem-read'}|ForEach-Object{@($_.roleTools)}|Select-Object -Unique) -Config $config -AttemptId $roleAttemptId
    if (@($mcpSession.Session.allowedTools | Where-Object { $_ -in @('get_artifact_summary','read_artifact_evidence') }).Count) {
        $artifactList = ConvertTo-Json -InputObject @($mcpSession.Session.publicArtifacts) -Compress
        $prompt += [Environment]::NewLine + "Only these exact artifact names are available to get_artifact_summary and read_artifact_evidence for this role: $artifactList. An empty list means no calls. Never guess names or pass paths, private checkpoints or input subfolders. A denial grants no file access. Follow the task evidence rules for separately authorized sources."
    }
    foreach ($mcpServer in @($mcpExecution.Servers)) {
        $serverName = [string]$mcpServer.name
        if ($serverName -ne 'ecosystem-read') { continue }
        $resolvedMcpArguments = @($mcpServer.arguments | ForEach-Object {
            $value = [string]$_
            Expand-EcosystemValue -Value $value -RepositoryRoot (Get-EcosystemRoot) -CodexHome (Get-DefaultCodexHome -Override $CodexHome) -StateRoot $mcpStateRoot
        })
        $arguments.Add('--config')
        $arguments.Add(('mcp_servers.{0}.command="{1}"' -f $serverName,([string]$mcpServer.command).Replace('"','\\"')))
        $arguments.Add('--config')
        $arguments.Add(('mcp_servers.{0}.args={1}' -f $serverName,($resolvedMcpArguments | ConvertTo-Json -Compress)))
        if ($serverName -eq 'ecosystem-read') {
            $arguments.Add('--config'); $arguments.Add(('mcp_servers.{0}.env.ECOSYSTEM_MCP_SESSION_PATH="{1}"' -f $serverName,([string]$mcpSession.Path).Replace('"','\\"')))
        }
    }
}
foreach ($directory in $additionalDirectories) {
    $resolvedDirectory = [IO.Path]::GetFullPath([string]$directory)
    if ($resolvedDirectory -eq $agentWorkingDirectory) { continue }
    $arguments.Add('--add-dir')
    $arguments.Add($resolvedDirectory)
}
foreach ($argument in @('-s', $workflowSandboxMode, '--json', '-o', $finalResponsePath, '-')) { $arguments.Add([string]$argument) }
$workflowStartedAtUtc = [DateTime]::UtcNow
$launchPrepared = $true
try {
    $runHeader = [ordered]@{ type='ecosystem-workflow-run'; taskId=$TaskId; attemptId=$roleAttemptId; startedAtUtc=$workflowStartedAtUtc.ToString('o'); runner=([string]$providerRoute.provider + ' cli'); provider=[string]$providerRoute.provider; providerRouteDecisionId=[string]$providerRoute.decisionId; modelRouteDecisionId=[string]$modelRoute.decisionId; model=[string]$providerRoute.model; reasoningEffort=[string]$providerRoute.reasoningEffort } | ConvertTo-Json -Compress
    Add-EcosystemUtf8Line -Path $codexLogPath -Line $runHeader
    $leaseHeartbeatAction = New-WorkspaceLeaseHeartbeatAction -HeartbeatScriptPath $heartbeatScriptPath -TaskId $heartbeatTaskId -RunId $heartbeatRunId -LeaseId $heartbeatLeaseId -ConfigPath $ConfigPath -CodexHome $CodexHome
    $initialHeartbeat = & $leaseHeartbeatAction
    if ([string]$initialHeartbeat.Status -ne 'updated') {
        throw "Initial workspace lease heartbeat was not accepted: $([string]$initialHeartbeat.Detail)"
    }
    try {
    if ([string]$providerRoute.provider -eq 'adapter') {
        $roleArgs=@{
            Driver=$config.providerRouting.providers.adapter;Kind='role';Role=$executedAgentId;Model=$providerRoute.model
            Prompt=$prompt;WorkingDirectory=$agentWorkingDirectory;Directories=@($additionalDirectories)
            LogPath=$codexLogPath;GuardArtifactPath=$guardArtifactPath;FinalResponsePath=$finalResponsePath
            ReadOnly=($activeAgent.sandboxMode -eq 'read-only');Servers=@($mcpExecution.Servers)
            MaxRunMinutes=$config.runtime.executionGuard.maxRunMinutes;MaxIdenticalFailures=$config.runtime.executionGuard.maxIdenticalFailures
            PollMilliseconds=$config.runtime.executionGuard.pollMilliseconds;HeartbeatAction=$leaseHeartbeatAction
            HeartbeatIntervalSeconds=$config.workflow.workspaceScheduling.leaseHeartbeatSeconds
        }
        if($mcpSession){$roleArgs.Session=[string]$mcpSession.Path}
        $guardResult=& (Join-Path $PSScriptRoot 'Invoke-AgentAdapter.ps1') @roleArgs @transportGuardParameters
    } elseif ([string]$providerRoute.provider -eq 'copilot') {
        $copilotParams=@{ Prompt=$prompt; WorkingDirectory=$agentWorkingDirectory; LogPath=$codexLogPath; FinalResponsePath=$finalResponsePath; GuardArtifactPath=$guardArtifactPath; Model=[string]$providerRoute.model; ReasoningEffort=[string]$providerRoute.reasoningEffort; MaxIdenticalFailures=[int]$config.runtime.executionGuard.maxIdenticalFailures; MaxRunMinutes=[int]$config.runtime.executionGuard.maxRunMinutes; PollMilliseconds=[int]$config.runtime.executionGuard.pollMilliseconds; HeartbeatAction=$leaseHeartbeatAction; HeartbeatIntervalSeconds=[int]$config.workflow.workspaceScheduling.leaseHeartbeatSeconds; CliPath=[string]$providerRoute.command; AdditionalDirectories=$additionalDirectories; ReadOnly=([string]$activeAgent.sandboxMode -eq 'read-only'); McpServers=@($mcpExecution.Servers) }
        if ($mcpSession) { $copilotParams.McpSessionPath=[string]$mcpSession.Path }
        $guardResult=& (Join-Path $PSScriptRoot 'Invoke-CopilotRole.ps1') @copilotParams
    } elseif ([string]$providerRoute.provider -eq 'claude') {
        $claudeArguments=[Collections.Generic.List[string]]::new()
        foreach($argument in @('-p','--output-format','stream-json','--verbose','--model',[string]$providerRoute.model,'--no-session-persistence','--permission-mode','acceptEdits','--permission-prompts','none')){$claudeArguments.Add($argument)}
        # Claude's acceptEdits mode does not approve shell tools.  With prompts disabled for
        # non-interactive workflow runs, explicitly allow only the two shell tools used by
        # the role contracts; this avoids silently denying their required local validation.
        foreach($tool in @('Bash','PowerShell')){$claudeArguments.Add('--allowedTools');$claudeArguments.Add($tool)}
        $claudeExternalMcp=@($mcpExecution.Servers|Where-Object{[string]$_.name -ne 'ecosystem-read'})
        if ($mcpSession -and @($mcpSession.Session.allowedTools).Count) {
            $claudeMcpConfig=Join-Path $task.TaskRoot ('claude-mcp-'+$roleAttemptId+'.json')
            $claudeMcpTools=@($mcpSession.Session.allowedTools|ForEach-Object{[string]$_})
            # Bound this local read-only server independently of unrelated external tools.
            $claudeMcpServer=[ordered]@{type='stdio';timeout=60000;command=(Get-Command powershell.exe -ErrorAction Stop).Source;args=@('-NoProfile','-File',(Join-Path $PSScriptRoot 'Start-EcosystemReadMcpServer.ps1'));env=@{ECOSYSTEM_MCP_SESSION_PATH=[string]$mcpSession.Path}}
            & $writeUtf8NoBomAtomic -Path $claudeMcpConfig -Content ((@{mcpServers=@{'ecosystem-read'=$claudeMcpServer}}|ConvertTo-Json -Depth 8)+[Environment]::NewLine)
            if(-not $claudeExternalMcp.Count){$claudeArguments.Add('--strict-mcp-config')}
            $claudeArguments.Add('--mcp-config');$claudeArguments.Add($claudeMcpConfig)
            foreach($tool in $claudeMcpTools){$claudeArguments.Add('--allowedTools');$claudeArguments.Add(('mcp__ecosystem-read__'+$tool))}
        }
        foreach($mcpServer in $claudeExternalMcp){
            $serverName=[string]$mcpServer.name
            if($serverName -notmatch '^[A-Za-z0-9._-]+$'){throw "Invalid Claude MCP server name '$serverName'."}
            & ([string]$providerRoute.command) mcp get $serverName 2>$null|Out-Null
            if($LASTEXITCODE -ne 0){throw "MCP server '$serverName' is not registered in Claude."}
            foreach($tool in @($mcpServer.roleTools|ForEach-Object{[string]$_})){
                if($tool -notmatch '^[A-Za-z0-9._-]+$'){throw "Invalid Claude MCP tool name '$tool'."}
                $claudeArguments.Add('--allowedTools');$claudeArguments.Add(('mcp__'+$serverName+'__'+$tool))
            }
        }
        foreach($directory in $additionalDirectories){$claudeArguments.Add('--add-dir');$claudeArguments.Add([IO.Path]::GetFullPath([string]$directory))}
        $guardResult=& (Join-Path $PSScriptRoot 'Invoke-GuardedCodex.ps1') @transportGuardParameters -Provider claude -FilePath ([string]$providerRoute.command) -Arguments @($claudeArguments) -Prompt $prompt -WorkingDirectory $agentWorkingDirectory -LogPath $codexLogPath -GuardArtifactPath $guardArtifactPath -MaxIdenticalFailures ([int]$config.runtime.executionGuard.maxIdenticalFailures) -MaxRunMinutes ([int]$config.runtime.executionGuard.maxRunMinutes) -PollMilliseconds ([int]$config.runtime.executionGuard.pollMilliseconds) -HeartbeatAction $leaseHeartbeatAction -HeartbeatIntervalSeconds ([int]$config.workflow.workspaceScheduling.leaseHeartbeatSeconds)
        if (-not [bool]$guardResult.guardTriggered -and [int]$guardResult.exitCode -eq 0){& (Join-Path $PSScriptRoot 'Export-ClaudeResult.ps1') -LogPath $codexLogPath -OutputPath $finalResponsePath|Out-Null}
    } else {
    $codexCliPath = [string]$providerRoute.command
    if (-not $codexCliPath) { throw 'Codex CLI was not found.' }
    $guardResult = & (Join-Path $PSScriptRoot 'Invoke-CapacityAwareCodex.ps1') @transportGuardParameters -FilePath $codexCliPath -Arguments @($arguments) -Prompt $prompt -WorkingDirectory $agentWorkingDirectory -LogPath $codexLogPath -GuardArtifactPath $guardArtifactPath -CapacityFallbackEnabled ([bool]$capacityFallback.enabled) -FallbackModel ([string]$capacityFallbackTier.model) -FallbackReasoningEffort ([string]$capacityFallbackTier.reasoningEffort) -MaxCapacityFallbackAttempts ([int]$capacityFallback.maxAttempts) -MaxIdenticalFailures ([int]$config.runtime.executionGuard.maxIdenticalFailures) -MaxRunMinutes ([int]$config.runtime.executionGuard.maxRunMinutes) -PollMilliseconds ([int]$config.runtime.executionGuard.pollMilliseconds) -HeartbeatAction $leaseHeartbeatAction -HeartbeatIntervalSeconds ([int]$config.workflow.workspaceScheduling.leaseHeartbeatSeconds)
    }
    } finally {
        $tokenUsagePath=$null
        if ((Get-Variable -Name guardResult -ErrorAction SilentlyContinue) -and $guardResult -and $guardResult.PSObject.Properties['usagePath']) { $tokenUsagePath=[string]$guardResult.usagePath }
        try {
            & (Join-Path $PSScriptRoot 'Write-AgentTokenUsage.ps1') -TaskRoot $task.TaskRoot -TaskId $TaskId -AgentId $executedAgentId -RunId ([string]$workspaceLease.RunId) -AttemptId $roleAttemptId -Provider ([string]$providerRoute.provider) -Model ([string]$providerRoute.model) -LogPath $codexLogPath -UsagePath $tokenUsagePath -TaskRevision $tokenTaskRevision | Out-Null
        } catch { Write-Warning "Token usage persistence failed: $($_.Exception.Message)" }
    }
    $codexExitCode = [int]$guardResult.exitCode
    if ([bool]$guardResult.guardTriggered) { throw [string]$guardResult.reason }
    $providerExecutionFailure = & (Join-Path $PSScriptRoot 'Resolve-ProviderExecutionFailure.ps1') -ExitCode $codexExitCode -Provider ([string]$providerRoute.provider) -LogPath $codexLogPath -FailureDetail ([string]$guardResult.failureDetail) -Reason ([string]$guardResult.reason)
    if ([bool]$providerExecutionFailure.ShouldThrow) { throw [string]$providerExecutionFailure.Message }
    # Codex can return exit 0 while its JSONL transcript contains a rejected MCP tool call.
    # Treat that as a transport failure before accepting the agent's terminal artifact.
    if ([string]$mcpExecution.Mode -eq 'mcp' -and (Test-Path -LiteralPath $codexLogPath)) {
        $mcpTranscriptSummary=& (Join-Path $PSScriptRoot 'Get-McpTranscriptSummary.ps1') -Path $codexLogPath -AttemptId $roleAttemptId
        foreach($serverName in @($mcpTranscriptSummary.TransportFailedServers)) {
            & (Join-Path $PSScriptRoot 'Set-McpCircuitState.ps1') -ServerName $serverName -State open -FailureSignature 'codex-jsonl-mcp-tool-call-failed' -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
            $diagnosticPath=New-McpFailureDiagnostic $serverName 'Codex JSONL recorded a failed MCP tool call.'
            & (Join-Path $PSScriptRoot 'Start-McpHealthRecovery.ps1') -ServerName $serverName -FailureSignature 'codex-jsonl-mcp-tool-call-failed' -TaskId $TaskId -AgentId $executedAgentId -FailurePath $diagnosticPath -ExecutionRunId ([string]$workspaceLease.RunId) -WorkspaceLeaseId ([string]$workspaceLease.LeaseId) -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
        }
        $mcpJsonlFailedServers=@($mcpTranscriptSummary.TransportFailedServers)
        if($mcpJsonlFailedServers.Count){ throw ('MCP transport failure recorded in Codex JSONL for server(s): '+($mcpJsonlFailedServers -join ', ')) }
    }
    if ($executedAgentId -eq 'pipeline_monitor') {
        # The provider may exit while its shell still holds the exact watcher.
        # Keep the lease until publication, then apply the normal terminal guard.
        $watcherDeadline = $workflowStartedAtUtc.AddMinutes([int]$config.runtime.executionGuard.maxRunMinutes)
        $null = & (Join-Path $PSScriptRoot 'Wait-ActivePipelineWatcher.ps1') -TaskRoot $task.TaskRoot -RunId $heartbeatRunId -LeaseId $heartbeatLeaseId -Heartbeat $leaseHeartbeatAction -DeadlineUtc $watcherDeadline
    }
    $terminalState = & (Join-Path $PSScriptRoot 'Assert-TargetAgentTerminalState.ps1') -TaskId $TaskId -AgentId $executedAgentId -ConfigPath $ConfigPath -CodexHome $CodexHome
    $mcpTerminalOutcome = & (Join-Path $PSScriptRoot 'Resolve-McpTerminalOutcome.ps1') -AgentStatus ([string]$terminalState.AgentStatus)
    $qualityEvidence=$null
    $partialKnowledgePublication = [pscustomobject]@{ Eligible=$false; Reason='not-evaluated'; KnowledgeUpdateSha256=$null }
    if([bool]$mcpTerminalOutcome.Succeeded){
        try{
            $agentDefinition=@($config.agents|Where-Object{[string]$_.id -eq $executedAgentId}|Select-Object -First 1)
            if(-not $agentDefinition){throw 'Agent definition is unavailable for artifact validation.'}
            $artifactValidationTask = Get-Content -LiteralPath (Join-Path $task.TaskRoot 'task.json') -Raw -Encoding UTF8 | ConvertFrom-Json
            $partialKnowledgePublication = Test-CurrentPartialKnowledgePublication -TaskRoot $task.TaskRoot -Task $artifactValidationTask -ExecutedAgentId $executedAgentId
            $requiredArtifacts = @($agentDefinition.requiredArtifacts | ForEach-Object { [string]$_ })
            if ([bool]$partialKnowledgePublication.Eligible) {
                # task-summary.json is terminal-only.  The helper above binds
                # this exception to the current KK attempt and exact update.
                $requiredArtifacts = @($requiredArtifacts | Where-Object { $_ -ne 'task-summary.json' })
            }
            foreach($artifactName in $requiredArtifacts){$artifactPath=Join-Path $task.TaskRoot ([string]$artifactName);if(-not(Test-Path -LiteralPath $artifactPath -PathType Leaf)){throw "Required artifact '$artifactName' is missing."};if([IO.Path]::GetExtension([string]$artifactName) -eq '.json'){& (Join-Path $PSScriptRoot 'Test-AgentOutcomeArtifact.ps1') -TaskId $TaskId -AgentId $executedAgentId -ArtifactName ([string]$artifactName) -Path $artifactPath -TaskRoot $task.TaskRoot -ConfigPath $ConfigPath -CodexHome $CodexHome|Out-Null}}
            $qualityEvidence=[Nullable[int]]1
        }catch{$qualityEvidence=[Nullable[int]]0;$mcpTerminalOutcome=[pscustomobject]@{Succeeded=$false;MetricStatus='failed';QualityProxy=0;Reason=('artifact-validation: '+$_.Exception.Message)}}
    }
    Complete-CurrentMcpCanary ([bool]$mcpTerminalOutcome.Succeeded)
    $mcpCanaryCompletionRecorded = $true
    Write-CurrentMcpRoleMetric ([string]$mcpTerminalOutcome.MetricStatus) $qualityEvidence
    if(-not [bool]$mcpTerminalOutcome.Succeeded){ return [pscustomobject]@{TaskId=$TaskId;AgentId=$executedAgentId;Status=[string]$terminalState.AgentStatus;McpMode=[string]$mcpExecution.Mode} }
    $currentTask = Get-Content -LiteralPath (Join-Path $task.TaskRoot 'task.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $currentStatus = [string]$currentTask.status
    if ($managedOwner -and $codeRoute -and $executedAgentId -in 'reviewer','review_verifier' -and $currentTask.agentStatuses.$executedAgentId.status -eq 'completed') {
        $after = @(Get-DeliveryPins $controlContext $config)
        Save-RoleVerification $task.TaskRoot $executedAgentId $managedOwner.active.generation $after $pinBefore $roleAttemptId
    }
    if ($TargetAgentId) {
        & (Join-Path $PSScriptRoot 'Resolve-StaleAgentQuestions.ps1') -TaskId $TaskId -AgentId $TargetAgentId -RestartedAtUtc $workflowStartedAtUtc -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
    }
    if ($TargetAgentId -eq 'health_check' -and -not $HealthRecoveryRetry -and [bool]$config.health.automaticRecovery.enabled) {
        $diagnosisPath = Join-Path $task.TaskRoot 'health-check-result.json'
        $diagnosis = $null
        if (Test-Path -LiteralPath $diagnosisPath -PathType Leaf) {
            $diagnosis = Get-Content -LiteralPath $diagnosisPath -Raw -Encoding UTF8 | ConvertFrom-Json
        }
        $healthStatus = [string]$currentTask.agentStatuses.health_check.status
        $diagnosisSha256 = if ($diagnosis) { Get-EcosystemFileSha256 -Path $diagnosisPath } else { '' }
        $diagnosisEvidenceKey = if ($diagnosisSha256) { "health-diagnosis-sha256:$diagnosisSha256" } else { '' }
        $completedEcosystemRecovery = $healthStatus -eq 'completed' -and $diagnosis -and
            $diagnosis.PSObject.Properties['repairOwner'] -and [string]$diagnosis.repairOwner -eq 'ecosystem_recovery' -and
            (-not $diagnosis.PSObject.Properties['requiresUserInput'] -or -not [bool]$diagnosis.requiresUserInput)
        $healthRecoveryEligible = $healthStatus -eq 'waiting' -or $completedEcosystemRecovery
        $failurePath = $null
        if ($healthRecoveryEligible -and $completedEcosystemRecovery) {
            # A maintenance diagnosis may name an affected component without
            # authorizing a retry of the role that last used that component.
            $affected = if ($diagnosis.PSObject.Properties['affectedAgent']) { [string]$diagnosis.affectedAgent } else { '' }
            $failedRole = $affected -in @($config.health.automaticRecovery.targetedResume.allowedAgentIds) -and
                $currentTask.agentStatuses.PSObject.Properties[$affected] -and $currentTask.agentStatuses.$affected.status -eq 'failed'
            $failureOwner = if ($failedRole) { $affected } else { 'workflow_host' }
            foreach ($candidate in @(Get-ChildItem -LiteralPath $task.TaskRoot -Filter 'agent-failure-*.json' -File | Sort-Object LastWriteTimeUtc -Descending)) {
                try { $candidateFailure = Get-Content -LiteralPath $candidate.FullName -Raw -Encoding UTF8 | ConvertFrom-Json } catch { continue }
                if ($candidateFailure -and $candidateFailure.agentId -eq $failureOwner -and [string]$candidateFailure.stage -eq 'health_diagnosis_recovery' -and $diagnosisEvidenceKey -and @($candidateFailure.evidence) -contains $diagnosisEvidenceKey) {
                    $failurePath = $candidate.FullName
                    break
                }
            }
            if (-not $failurePath) {
                $diagnostic = if ($diagnosis.PSObject.Properties['rootCause'] -and -not [string]::IsNullOrWhiteSpace([string]$diagnosis.rootCause)) { [string]$diagnosis.rootCause } else { [string]$diagnosis.summary }
                $diagnosisSignatureEvidence = if ($diagnosis.PSObject.Properties['failureSignature'] -and -not [string]::IsNullOrWhiteSpace([string]$diagnosis.failureSignature)) { "health-diagnosis-signature:$([string]$diagnosis.failureSignature)" } else { $null }
                $diagnosisEvidence = @($diagnosisPath, $diagnosisEvidenceKey)
                if ($diagnosisSignatureEvidence) { $diagnosisEvidence += $diagnosisSignatureEvidence }
                $hostIdentity = if ($failedRole) { @{} } else { @{ExecutionRunId=$ExecutionRunId;ExecutionAttemptId=$roleAttemptId} }
                $failureResult = & (Join-Path $PSScriptRoot 'Write-AgentFailure.ps1') -TaskId $TaskId -AgentId $failureOwner -Stage health_diagnosis_recovery @hostIdentity -Summary ([string]$diagnosis.summary) -Diagnostic $diagnostic -Evidence $diagnosisEvidence -ConfigPath $ConfigPath -CodexHome $CodexHome
                $failurePath = [string]$failureResult.FailurePath
            }
        }
        elseif ($healthRecoveryEligible) {
            foreach ($candidate in @(Get-ChildItem -LiteralPath $task.TaskRoot -Filter 'agent-failure-*.json' -File | Sort-Object LastWriteTimeUtc -Descending)) {
                try { $candidateFailure = Get-Content -LiteralPath $candidate.FullName -Raw -Encoding UTF8 | ConvertFrom-Json } catch { continue }
                if ($candidateFailure -and [string]$candidateFailure.agentId -notin 'health_check','workflow_host') { $failurePath = $candidate.FullName; break }
            }
        }
        if ($healthRecoveryEligible -and $failurePath -and $diagnosis) {
            & (Join-Path $PSScriptRoot 'Write-AgentActivity.ps1') -TaskId $TaskId -AgentId health_check -Level progress -Stage health_recovery_handoff -Summary 'Health Check completed diagnosis and handed the bounded correction to automatic recovery.' -Details "Failure: $failurePath; diagnosis: $diagnosisPath" -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
            $recoveryParameters = @{ TaskId=$TaskId; FailurePath=$failurePath; DiagnosisPath=$diagnosisPath; ConfigPath=$ConfigPath; CodexHome=$CodexHome }
            if ($completedEcosystemRecovery -and !$failedRole) { $recoveryParameters.SuppressTargetedResume = $true }
            $recoveryParameters.ExecutionRunId = [string]$workspaceLease.RunId
            $recoveryParameters.WorkspaceLeaseId = [string]$workspaceLease.LeaseId
            if ($ElevatedApproved) { $recoveryParameters.ElevatedApproved = $true }
            $postDiagnosisRecovery = & (Join-Path $PSScriptRoot 'Start-AgentHealthRecovery.ps1') @recoveryParameters
            if ($postDiagnosisRecovery.PSObject.Properties['TargetedResume'] -and $postDiagnosisRecovery.TargetedResume) { return $postDiagnosisRecovery.TargetedResume }
            if ([string]$postDiagnosisRecovery.Status -in @('repaired','already-repaired')) { return $postDiagnosisRecovery }
            $currentTask = Get-Content -LiteralPath (Join-Path $task.TaskRoot 'task.json') -Raw -Encoding UTF8 | ConvertFrom-Json
            $currentStatus = [string]$currentTask.status
        }
    }
    $closurePendingKnowledgeUpdate = $currentTask.PSObject.Properties['closure'] -and [string]$currentTask.closure.status -eq 'knowledge-update-pending'
    $finalKnowledgePublication = $null
    if (-not $closurePendingKnowledgeUpdate) {
        $finalKnowledgePublication = & (Join-Path $PSScriptRoot 'Complete-FinalKnowledgePublication.ps1') -TaskId $TaskId -ConfigPath $ConfigPath -CodexHome $CodexHome
        if ([bool]$finalKnowledgePublication.Completed) {
            $currentStatus = 'completed'
            $currentTask = Get-Content -LiteralPath (Join-Path $task.TaskRoot 'task.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        }
    }
    # A verified on-demand publication is not a task closure.  Recover this
    # exact current KK attempt from a prior failed state so deterministic
    # continuation can route the already-pending delivery work.
    $partialKnowledgePublicationHandled = $false
    # Initialized for every role because the common continuation tail reads it
    # under StrictMode.
    $preservedPartialKnowledgeGate = $false
    $finalKnowledgePublicationCompleted = $finalKnowledgePublication -and [bool]$finalKnowledgePublication.Completed
    if ($TargetAgentId -eq 'knowledge_keeper' -and -not $finalKnowledgePublicationCompleted) {
        $partialKnowledgePublication = Test-CurrentPartialKnowledgePublication -TaskRoot $task.TaskRoot -Task $currentTask -ExecutedAgentId $executedAgentId
        if ([bool]$partialKnowledgePublication.Eligible) {
            $currentStageBeforePartial = if ($currentTask.PSObject.Properties['currentStage']) { [string]$currentTask.currentStage } else { '' }
            $preservedPartialKnowledgeGate = $currentStatus -in @('waiting_for_input','held','review_pending') -or $currentStageBeforePartial -in @('awaiting_pull_request','pipeline_non_success')
            if (-not $preservedPartialKnowledgeGate) {
                & $statusScript -TaskId $TaskId -Status interrupted -Stage partial_knowledge_published -Message 'Knowledge Keeper published verified partial knowledge; final task publication remains gated while routed delivery work continues.' -ClearProcessId -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
                $currentStatus = 'interrupted'
                $currentTask = Get-Content -LiteralPath (Join-Path $task.TaskRoot 'task.json') -Raw -Encoding UTF8 | ConvertFrom-Json
            }
            $partialKnowledgePublicationHandled = $true
        }
    }
    if ($Resume -and -not $TargetAgentId -and $currentStatus -notin @('failed','waiting_for_input','held','review_pending','completed')) {
        $remainingPlan = & (Join-Path $PSScriptRoot 'Get-AgentResumePlan.ps1') -TaskId $TaskId -PreserveArtifactIndex -ConfigPath $ConfigPath -CodexHome $CodexHome
        if ([bool]$remainingPlan.HasWork) {
            & $statusScript -TaskId $TaskId -Status interrupted -Stage checkpoint_incomplete -Message "Checkpoint run ended with unfinished agents: $(@($remainingPlan.UnfinishedAgentIds) -join ', ')." -ClearProcessId -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
            $currentStatus = 'interrupted'
            $currentTask = Get-Content -LiteralPath (Join-Path $task.TaskRoot 'task.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        }
    }
    if ($TargetAgentId -and -not $partialKnowledgePublicationHandled -and $currentStatus -notin @('failed','waiting_for_input','held','review_pending','completed')) {
        $closureComplete = $TargetAgentId -eq 'knowledge_keeper' -and $currentTask.PSObject.Properties['closure'] -and [string]$currentTask.closure.status -eq 'knowledge-update-pending' -and [string]$currentTask.agentStatuses.knowledge_keeper.status -eq 'completed'
        $preservePipelineNonSuccess = $false
        $targetedPipelinePath = Join-Path $task.TaskRoot 'pipeline-result.json'
        if ($TargetAgentId -eq 'pipeline_monitor' -and (Test-Path -LiteralPath $targetedPipelinePath -PathType Leaf)) {
            $targetedPipelineResult = Get-Content -LiteralPath $targetedPipelinePath -Raw -Encoding UTF8 | ConvertFrom-Json
            $preservePipelineNonSuccess = [string]$targetedPipelineResult.overallResult -ne 'succeeded'
        }
        $preserveAwaitingPullRequest = $currentStatus -eq 'interrupted' -and $currentTask.PSObject.Properties['currentStage'] -and [string]$currentTask.currentStage -eq 'awaiting_pull_request'
        if ($closureComplete) {
            $completedAtUtc = [DateTime]::UtcNow.ToString('o')
            $taskStatePath = Join-Path $task.TaskRoot 'task.json'
            $currentTask = Invoke-EcosystemFileLock -LockPath (Join-Path $task.TaskRoot 'task-state.lock') -TimeoutSeconds 30 -Action {
                $document = Get-Content -LiteralPath $taskStatePath -Raw -Encoding UTF8 | ConvertFrom-Json
                if (-not $document.PSObject.Properties['closure']) { throw 'Task closure disappeared before completion could be persisted.' }
                $document.closure.status = 'completed'
                $document.closure.completedAtUtc = $completedAtUtc
                & $writeUtf8NoBomAtomic -Path $taskStatePath -Content (($document | ConvertTo-Json -Depth 24) + [Environment]::NewLine)
                $document
            }
            $closureKind = [string]$currentTask.closure.kind
            & (Join-Path $PSScriptRoot 'Add-TaskEvent.ps1') -TaskId $TaskId -Actor knowledge_keeper -Type task-closed -Summary "Task closure '$closureKind' completed after the required knowledge update. Reason: $([string]$currentTask.closure.reason)" -Artifact (Join-Path $task.TaskRoot 'task-summary.json') -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
            & $statusScript -TaskId $TaskId -Status completed -Stage $(if ($closureKind -eq 'manual') { 'manually_closed' } else { 'pr_completed' }) -Message 'Task closure completed. Knowledge and the final task summary were updated.' -ClearProcessId -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
            $currentStatus = 'completed'
            $currentTask = Get-Content -LiteralPath (Join-Path $task.TaskRoot 'task.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        }
        if (-not $closureComplete -and $TargetAgentId -eq 'knowledge_keeper' -and -not $partialKnowledgePublicationHandled -and (-not $finalKnowledgePublication -or -not [bool]$finalKnowledgePublication.Completed) -and -not $preserveAwaitingPullRequest -and -not $preservePipelineNonSuccess) {
            $preservedKnowledgeStage = if ($currentTask.PSObject.Properties['currentStage'] -and [string]$currentTask.currentStage -in @('awaiting_pull_request','pipeline_non_success')) { [string]$currentTask.currentStage } else { 'knowledge_publication_incomplete' }
            $knowledgeStatusParameters = @{ TaskId=$TaskId; Status='interrupted'; Stage=$preservedKnowledgeStage; ClearProcessId=$true; ConfigPath=$ConfigPath; CodexHome=$CodexHome }
            if ($preservedKnowledgeStage -eq 'knowledge_publication_incomplete') { $knowledgeStatusParameters.Message = 'Knowledge Keeper completed curation without a current validated final task summary; task finalization remains open.' }
            & $statusScript @knowledgeStatusParameters | Out-Null
            $currentStatus = 'interrupted'
            $currentTask = Get-Content -LiteralPath (Join-Path $task.TaskRoot 'task.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        }
        elseif (-not $closureComplete -and -not $partialKnowledgePublicationHandled -and -not $preserveAwaitingPullRequest -and -not $preservePipelineNonSuccess) {
        $remainingPlan = & (Join-Path $PSScriptRoot 'Get-AgentResumePlan.ps1') -TaskId $TaskId -PreserveArtifactIndex -ConfigPath $ConfigPath -CodexHome $CodexHome
        if ([bool]$remainingPlan.HasWork) {
            & $statusScript -TaskId $TaskId -Status interrupted -Stage targeted_agent_completed -Message "Targeted restart for '$TargetAgentId' finished. Remaining agents: $(@($remainingPlan.UnfinishedAgentIds) -join ', ')." -ClearProcessId -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
            $currentStatus = 'interrupted'
        }
        else {
            & $statusScript -TaskId $TaskId -Status completed -Stage completed -Message "Targeted restart for '$TargetAgentId' finished and no unfinished agents remain." -ClearProcessId -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
            $currentStatus = 'completed'
        }
        $currentTask = Get-Content -LiteralPath (Join-Path $task.TaskRoot 'task.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        }
        elseif ($preserveAwaitingPullRequest) {
            & $statusScript -TaskId $TaskId -Status interrupted -Stage awaiting_pull_request -Message "Targeted restart for '$TargetAgentId' finished; exact-commit delivery succeeded and the task is awaiting pull-request lifecycle evidence." -ClearProcessId -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
            $currentStatus = 'interrupted'
            $currentTask = Get-Content -LiteralPath (Join-Path $task.TaskRoot 'task.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        }
        elseif ($preservePipelineNonSuccess) {
            & $statusScript -TaskId $TaskId -Status interrupted -Stage pipeline_non_success -Message "Targeted Pipeline Monitor finished with '$([string]$targetedPipelineResult.overallResult)'; the task remains open for automatic remediation or Orchestrator routing." -ClearProcessId -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
            $currentStatus = 'interrupted'
            $currentTask = Get-Content -LiteralPath (Join-Path $task.TaskRoot 'task.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        }
    }
    $currentStage = if ($currentTask.PSObject.Properties['currentStage']) { [string]$currentTask.currentStage } else { $currentStatus }
    if ($currentStatus -in @('waiting_for_input','held')) {
        if ($updateOrchestratorStatus) {
            & $statusScript -TaskId $TaskId -AgentId orchestrator -AgentStatus waiting -Stage $currentStage -Message 'The orchestration run stopped at an explicit user-input gate.' -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
        }
    }
    elseif ($currentStatus -eq 'review_pending') {
        if ($updateOrchestratorStatus) {
            & $statusScript -TaskId $TaskId -AgentId orchestrator -AgentStatus completed -Stage review_pending -Message 'Orchestration is waiting for review verification, missing review evidence, or human decisions.' -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
        }
    }
    elseif ($currentStatus -eq 'interrupted') {
        if ($updateOrchestratorStatus) {
            & $statusScript -TaskId $TaskId -AgentId orchestrator -AgentStatus completed -Stage checkpoint_incomplete -Message 'Orchestrator completed coordination; one or more routed agents remain unfinished.' -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
        }
    }
    elseif ($currentStatus -notin @('failed','interrupted','completed')) {
        if ($updateOrchestratorStatus) {
            & $statusScript -TaskId $TaskId -AgentId orchestrator -AgentStatus completed -Stage completed -Message 'Orchestrator completed intake routing and workflow coordination.' -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
        }
        & $statusScript -TaskId $TaskId -Status completed -Stage completed -Message 'Workflow completed. Review task artifacts for the final outcome.' -ClearProcessId -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
    }
    if ($currentStatus -notin @('created','queued','running','failed')) {
        try { & (Join-Path $PSScriptRoot 'Resolve-RecoveredControlPlaneStatuses.ps1') -TaskId $TaskId -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null }
        catch { Write-Warning "Control-plane status reconciliation failed: $($_.Exception.Message)" }
    }
    # A manual closure must not restart delivery roles.  It still needs one
    # Orchestrator-to-Knowledge Keeper handoff after the routing outcome.
    # Previously the broad manual-closure exclusion also suppressed that
    # handoff, leaving the same checkpoint incomplete on every resume.
    if (-not $SkipChainContinuation -and -not $preservedPartialKnowledgeGate -and [bool]$config.workflow.automaticContinuation.enabled) {
        $chainTask = Get-Content -LiteralPath (Join-Path $task.TaskRoot 'task.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        $manualClosure = $chainTask.PSObject.Properties['closure'] -and [string]$chainTask.closure.kind -eq 'manual'
        $allowManualClosureHandoff = $manualClosure -and [string]$chainTask.closure.status -eq 'knowledge-update-pending' -and
            $TargetAgentId -ne 'knowledge_keeper' -and [string]$executedAgentId -eq 'orchestrator'
        if ((-not $manualClosure -or $allowManualClosureHandoff) -and [string]$chainTask.agentStatuses.$executedAgentId.status -eq 'completed') {
            $continuationStartedAtUtc=[DateTime]::UtcNow
            try {
                $continuationInProgress = $true
                $continuationResult = & (Join-Path $PSScriptRoot 'Invoke-OrchestratorContinuation.ps1') -TaskId $TaskId -CompletedAgentId $executedAgentId -ExecutionRunId ([string]$workspaceLease.RunId) -WorkspaceLeaseId ([string]$workspaceLease.LeaseId) -ElevatedApproved:$ElevatedApproved -ConfigPath $ConfigPath -CodexHome $CodexHome
                $continuationInProgress = $false
                $continuationStatus = if ($continuationResult.Status -eq 'failed') { 'failed' } else { 'succeeded' }
                & (Join-Path $PSScriptRoot 'Write-WorkflowContinuationMetric.ps1') -TaskRoot $task.TaskRoot -TaskId $TaskId -AttemptId $roleAttemptId -RunId ([string]$workspaceLease.RunId) -AgentId $executedAgentId -Status $continuationStatus -DurationMs ([int]([DateTime]::UtcNow-$continuationStartedAtUtc).TotalMilliseconds) | Out-Null
                if ($managedOwner -and $continuationResult.Status -eq 'failed') { return $continuationResult }
            }
            catch {
                & (Join-Path $PSScriptRoot 'Write-WorkflowContinuationMetric.ps1') -TaskRoot $task.TaskRoot -TaskId $TaskId -AttemptId $roleAttemptId -RunId ([string]$workspaceLease.RunId) -AgentId $executedAgentId -Status failed -DurationMs ([int]([DateTime]::UtcNow-$continuationStartedAtUtc).TotalMilliseconds) -ErrorClass $_.Exception.GetType().FullName | Out-Null
                throw
            }
        }
    }
}
catch {
    $workflowHostError = $_
    # A delivery probe can fail in a nested continuation, after the calling
    # role already finished. Let the owner repeat the probe on explicit resume.
    if ($managedOwner -and $workflowHostError.Exception.Data['deliveryRemoteUnavailable']) {
        if ($ownsWorkspaceLease) {
            & $statusScript @controlContext -Status interrupted -Stage delivery_remote_unavailable -ClearProcessId `
                -ExpectedExecutionRunId $heartbeatRunId -ExpectedWorkspaceLeaseId $heartbeatLeaseId `
                -Message $workflowHostError.Exception.Message | Out-Null
        }
        throw
    }
    if ($managedOwner -and $workflowHostError.Exception.Message -in 'Integration required.','Fresh review required.') { throw $workflowHostError }
    $workflowHostErrorPath = $null
    $workflowHostErrorEvidence = $null
    try {
        $hostRunId = if ((Get-Variable -Name workspaceLease -ErrorAction SilentlyContinue) -and $null -ne $workspaceLease -and $workspaceLease.PSObject.Properties['RunId']) { [string]$workspaceLease.RunId } else { $ExecutionRunId }
        $hostLeaseId = if ((Get-Variable -Name workspaceLease -ErrorAction SilentlyContinue) -and $null -ne $workspaceLease -and $workspaceLease.PSObject.Properties['LeaseId']) { [string]$workspaceLease.LeaseId } else { $WorkspaceLeaseId }
        $workflowHostErrorEvidence = New-WorkflowHostErrorEvidence -ErrorRecord $workflowHostError -TaskId $TaskId -RunId $hostRunId -LeaseId $hostLeaseId
        $workflowHostErrorPath = Join-Path $task.TaskRoot ('workflow-host-error-' + [guid]::NewGuid().ToString('N') + '.json')
        & $writeUtf8NoBomAtomic -Path $workflowHostErrorPath -Content (($workflowHostErrorEvidence | ConvertTo-Json -Depth 4) + [Environment]::NewLine)
    }
    catch {
        $workflowHostErrorPath = $null
        Write-Warning 'Workflow host-error evidence could not be persisted; retaining the original workflow exception.'
    }
    try {
        if ((Get-Variable -Name mcpExecution -ErrorAction SilentlyContinue) -and -not $mcpCanaryCompletionRecorded) { Complete-CurrentMcpCanary $false }
        Write-CurrentMcpRoleMetric 'failed' 0
    }
    catch { Write-Warning 'Workflow failure metrics could not be persisted; retaining the original workflow exception.' }
    $failureMessage = [string]$workflowHostError.Exception.Message
    # If a nested targeted role returns while still running, make that role
    # terminal before attributing the continuation failure to Orchestrator.
    # Codex/Claude child processes cannot outlive this host process.
    if ($continuationInProgress) {
        try {
            & (Join-Path $PSScriptRoot 'Resolve-UnterminatedTargetAgentState.ps1') -TaskId $TaskId -Diagnostic $failureMessage -ExecutionRunId ([string]$workspaceLease.RunId) -ExecutionAttemptId $roleAttemptId -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
        }
        catch { Write-Warning "Could not terminalize nested targeted role: $($_.Exception.Message)" }
    }
    $failureAgentId = if ($continuationInProgress) { 'orchestrator' } elseif ((Get-Variable -Name executedAgentId -ErrorAction SilentlyContinue) -and $executedAgentId) { [string]$executedAgentId } elseif ($TargetAgentId) { $TargetAgentId } else { 'orchestrator' }
    $isProviderLimit = [bool](& (Join-Path $PSScriptRoot 'Test-ProviderLimitDiagnostic.ps1') -Diagnostic $failureMessage)
    if ($isProviderLimit) {
        $alternativeProviders=@($config.providerRouting.providers.PSObject.Properties.Name|Where-Object{$_ -ne [string]$providerRoute.provider})
        $limitFallbackProvider=[string]$config.providerRouting.limitFallback.provider
        $automaticProviderFallback=[bool]$config.providerRouting.limitFallback.enabled -and
            [string]$providerRoute.provider -ne $limitFallbackProvider
        $providerLimitPath=Join-Path $task.TaskRoot ('provider-limit-'+$failureAgentId+'.json')
        $providerLimitMessage=if($automaticProviderFallback){
            "Provider '$([string]$providerRoute.provider)' reached a usage or capacity limit. Automatically switching this role to '$limitFallbackProvider' and restarting it."
        }elseif(-not $alternativeProviders.Count){
            "Provider '$([string]$providerRoute.provider)' reached a usage limit. Resume after the limit resets or configure another runner."
        }elseif($config.providerRouting.limitFallback.enabled -and [string]$providerRoute.provider -eq $limitFallbackProvider){
            "Provider '$([string]$providerRoute.provider)' reached a usage or capacity limit. Automatic fallback is unavailable because this role already uses '$limitFallbackProvider'."
        }else{
            "Provider '$([string]$providerRoute.provider)' reached a usage or capacity limit. Switch this agent to $($alternativeProviders -join ' or ') and restart only this role."
        }
        $providerLimit=[ordered]@{
            schemaVersion=2;taskId=$TaskId;agentId=$failureAgentId;provider=[string]$providerRoute.provider
            observedAtUtc=[DateTime]::UtcNow.ToString('o');category='usage-limit';alternatives=$alternativeProviders
            fallbackProvider=$limitFallbackProvider;automaticFallback=$automaticProviderFallback
            message=$providerLimitMessage
        }
        & $writeUtf8NoBomAtomic -Path $providerLimitPath -Content (($providerLimit|ConvertTo-Json -Depth 8)+[Environment]::NewLine)
        & (Join-Path $PSScriptRoot 'Write-AgentActivity.ps1') -TaskId $TaskId -AgentId $failureAgentId -Level warning -Stage provider_limit -Summary ([string]$providerLimit.message) -Operation provider-switch -Target ($alternativeProviders -join ',') -Evidence @($providerLimitPath) -ConfigPath $ConfigPath -CodexHome $CodexHome|Out-Null
        $failureMessage=[string]$providerLimit.message
        if($automaticProviderFallback -and -not $manualTargetedResumeException){
            & (Join-Path $PSScriptRoot 'Switch-TaskAgentProvider.ps1') -TaskId $TaskId -AgentId $failureAgentId -Provider $limitFallbackProvider -AutomaticLimitFallback -ConfigPath $ConfigPath -CodexHome $CodexHome|Out-Null
            & (Join-Path $PSScriptRoot 'Write-AgentActivity.ps1') -TaskId $TaskId -AgentId $failureAgentId -Level progress -Stage provider_limit_fallback -Summary "Restarting '$failureAgentId' with provider '$limitFallbackProvider' after the original provider reached its limit." -Operation provider-restart -Target $limitFallbackProvider -Evidence @($providerLimitPath) -ConfigPath $ConfigPath -CodexHome $CodexHome|Out-Null
            return & $PSCommandPath -Mode $Mode -TaskId $TaskId -TaskSelector $TaskSelector -RepositoryIds $RepositoryIds -Resume -TargetAgentId $failureAgentId -ExecutionRunId ([string]$workspaceLease.RunId) -WorkspaceLeaseId ([string]$workspaceLease.LeaseId) -ElevatedApproved:$ElevatedApproved -HealthRecoveryRetry:$HealthRecoveryRetry -SkipChainContinuation:$SkipChainContinuation -ConfigPath $ConfigPath -CodexHome $CodexHome
        }
    }
    $externalClassification = & (Join-Path $PSScriptRoot 'Get-ProviderFailureClassification.ps1') -Diagnostic $failureMessage
    if ((Get-Variable -Name guardResult -ErrorAction SilentlyContinue) -and $guardResult -and [string]$guardResult.failureKind -eq 'provider-transport') {
        $externalClassification = [pscustomobject]@{ IsExternal=$true; Category='provider-transport' }
    }
    $mcpFailureClassification = & (Join-Path $PSScriptRoot 'Test-McpFailureClassification.ps1') -Diagnostic $failureMessage
    if (-not $externalClassification.IsExternal -and -not $manualTargetedResumeException -and -not $HealthRecoveryRetry -and [bool]$mcpFailureClassification.Retryable) {
        $mcpSignature = (Get-FileHash -Algorithm SHA256 -InputStream ([IO.MemoryStream]::new([Text.Encoding]::UTF8.GetBytes($failureMessage)))).Hash.ToLowerInvariant()
        $recoveryServers=@(if(@($mcpJsonlFailedServers).Count){@($mcpJsonlFailedServers)}else{@($mcpExecution.Servers|ForEach-Object{[string]$_.name}|Where-Object{$_}|Select-Object -Unique)})
        if(-not $recoveryServers.Count){$recoveryServers=@('ecosystem-read')}
        foreach($serverName in $recoveryServers){if(-not @($mcpJsonlFailedServers).Count){& (Join-Path $PSScriptRoot 'Set-McpCircuitState.ps1') -ServerName $serverName -State open -FailureSignature $mcpSignature -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null;$diagnosticPath=New-McpFailureDiagnostic $serverName $failureMessage;& (Join-Path $PSScriptRoot 'Start-McpHealthRecovery.ps1') -ServerName $serverName -FailureSignature $mcpSignature -TaskId $TaskId -AgentId $failureAgentId -FailurePath $diagnosticPath -ExecutionRunId ([string]$workspaceLease.RunId) -WorkspaceLeaseId ([string]$workspaceLease.LeaseId) -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null};& (Join-Path $PSScriptRoot 'Write-McpMetric.ps1') -TaskRoot $task.TaskRoot -TaskId $TaskId -AgentId $failureAgentId -Server $serverName -Status failed -RunId ([string]$workspaceLease.RunId) -LeaseId ([string]$workspaceLease.LeaseId) -AttemptId $roleAttemptId -ErrorClass 'transport-or-protocol' -FallbackUsed | Out-Null}
        if ($TargetAgentId) { return & $PSCommandPath -Mode $Mode -TaskId $TaskId -TaskSelector $TaskSelector -RepositoryIds $RepositoryIds -Resume -TargetAgentId $TargetAgentId -ExecutionRunId ([string]$workspaceLease.RunId) -WorkspaceLeaseId ([string]$workspaceLease.LeaseId) -ElevatedApproved:$ElevatedApproved -HealthRecoveryRetry -SkipChainContinuation -ConfigPath $ConfigPath -CodexHome $CodexHome }
    }
    # Connection loss does not invalidate the MCP session policy or justify source repair.
    # Retry only an unfinished authoring/analysis attempt once, preserving its original lease.
    if ($externalClassification.Category -eq 'provider-transport' -and -not $HealthRecoveryRetry -and
        -not $manualTargetedResumeException -and -not $continuationInProgress -and $TargetAgentId -eq $failureAgentId -and
        $failureAgentId -in @('requirements_analyst','developer','reviewer','review_verifier')) {
        $transportRetry = & (Join-Path $PSScriptRoot 'Claim-ProviderTransportRetry.ps1') -TaskRoot $task.TaskRoot -TaskId $TaskId -AgentId $failureAgentId -RunId $workspaceLease.RunId -LeaseId $workspaceLease.LeaseId -AttemptId $roleAttemptId
        if ($transportRetry -eq 'superseded') { return [pscustomobject]@{Status='stale-superseded';TaskId=$TaskId;AgentId=$failureAgentId} }
        if ($transportRetry -eq 'claimed') {
            & (Join-Path $PSScriptRoot 'Write-AgentActivity.ps1') -TaskId $TaskId -AgentId $failureAgentId -Level progress -Stage provider_retry -Summary 'Provider connection interrupted. Resuming the same role once from its checkpoint with the same MCP policy.' -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
            return & $PSCommandPath -Mode $Mode -TaskId $TaskId -TaskSelector $TaskSelector -RepositoryIds $RepositoryIds -Resume -TargetAgentId $failureAgentId -ExecutionRunId ([string]$workspaceLease.RunId) -WorkspaceLeaseId ([string]$workspaceLease.LeaseId) -ElevatedApproved:$ElevatedApproved -HealthRecoveryRetry:$HealthRecoveryRetry -SkipChainContinuation:$SkipChainContinuation -ConfigPath $ConfigPath -CodexHome $CodexHome
        }
    }
    $failureEvidence = @($workflowHostErrorPath, $codexLogPath, $finalResponsePath, $guardArtifactPath, (Join-Path $task.TaskRoot ('provider-limit-'+$failureAgentId+'.json'))) | Where-Object { $_ -and (Test-Path -LiteralPath $_ -PathType Leaf) }
    $hostDiagnostic = if ($null -ne $workflowHostErrorEvidence) {
        [ordered]@{
            exceptionType = $workflowHostErrorEvidence.exceptionType
            fullyQualifiedErrorId = $workflowHostErrorEvidence.fullyQualifiedErrorId
            scriptName = $workflowHostErrorEvidence.scriptName
            scriptLineNumber = $workflowHostErrorEvidence.scriptLineNumber
            scriptStackTrace = $workflowHostErrorEvidence.scriptStackTrace
        } | ConvertTo-Json -Depth 4 -Compress
    } else { [string]$workflowHostError.Exception.Message }
    $lastDiagnostic = if ((Get-Variable -Name guardResult -ErrorAction SilentlyContinue) -and $null -ne $guardResult -and [bool]$guardResult.guardTriggered -and -not [string]::IsNullOrWhiteSpace([string]$guardResult.failureDetail)) { [string]$guardResult.failureDetail } else { $hostDiagnostic }
    $failureExitCode = if (Get-Variable -Name codexExitCode -ErrorAction SilentlyContinue) { [Nullable[int]]$codexExitCode } else { $null }
    try {
        $failureHandoff = & (Join-Path $PSScriptRoot 'Write-AgentFailure.ps1') -TaskId $TaskId -AgentId $failureAgentId -ExecutionAgentId $failureAgentId -ExecutionRunId ([string]$workspaceLease.RunId) -ExecutionAttemptId $roleAttemptId -Stage failed -Summary $failureMessage -ExitCode $failureExitCode -Diagnostic $lastDiagnostic -Evidence $failureEvidence -ConfigPath $ConfigPath -CodexHome $CodexHome
    } catch {
        Write-Warning "Failure recording failed ($($_.Exception.GetType().Name)). Preserving the original workflow error."
        throw $workflowHostError
    }
    if ([bool]$failureHandoff.Stale -and -not $continuationInProgress) {
        & (Join-Path $PSScriptRoot 'Write-AgentActivity.ps1') -TaskId $TaskId -AgentId $failureAgentId -Level warning -Stage stale_failure_ignored -Summary "Ignored a stale failure superseded by a completed '$failureAgentId' outcome." -Evidence @([string]$failureHandoff.FailurePath, "superseded-by-result:$([string]$failureHandoff.SupersedingResultEventId)") -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
        return [pscustomobject]@{ Status='stale-superseded'; TaskId=$TaskId; AgentId=$failureAgentId; FailurePath=[string]$failureHandoff.FailurePath; SupersedingResultEventId=[string]$failureHandoff.SupersedingResultEventId }
    }
    if ([bool]$externalClassification.IsExternal) {
        & $statusScript -TaskId $TaskId -AgentId $failureAgentId -AgentStatus waiting -Stage provider_unavailable -Message $failureMessage -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
        & $statusScript -TaskId $TaskId -Status interrupted -Stage provider_unavailable -Message $failureMessage -ClearProcessId -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
        return [pscustomobject]@{ Status='interrupted'; TaskId=$TaskId; AgentId=$failureAgentId; Category=[string]$externalClassification.Category; FailurePath=[string]$failureHandoff.FailurePath; SourceRecoverySkipped=$true }
    }
    & $statusScript -TaskId $TaskId -AgentId $failureAgentId -AgentStatus failed -Stage failed -Message $failureMessage -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
    & $statusScript -TaskId $TaskId -Status failed -Stage failed -Message $failureMessage -ClearProcessId -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
    # A branch mismatch needs workspace reconciliation, not a host repair.
    if ($failureMessage -match "^Existing local branch '.+' points to '[0-9a-f]{40}' instead of task HEAD '[0-9a-f]{40}'\.$") {
        & $statusScript -TaskId $TaskId -Status interrupted -Stage workspace_branch_conflict -Message $failureMessage -ClearProcessId -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
        return [pscustomobject]@{ Status='interrupted'; TaskId=$TaskId; AgentId=$failureAgentId; FailurePath=[string]$failureHandoff.FailurePath; AutomaticRecoverySuppressed=$true }
    }
    if ($manualTargetedResumeException) {
        return [pscustomobject]@{ Status='failed'; TaskId=$TaskId; AgentId=$failureAgentId; FailurePath=[string]$failureHandoff.FailurePath; ManualTargetedResumeExceptionConsumed=$true; AutomaticRecoverySuppressed=$true }
    }
    $hostCompatibilityReady = $false
    $automaticTargetedResume = $null
    # A successful provider exit without a final status is a checkpoint
    # problem. Retry the affected role before running a source repair suite.
    # Write-AgentFailure has already terminalized this direct target.
    if (-not $HealthRecoveryRetry -and -not $continuationInProgress -and
        $TargetAgentId -eq $failureAgentId -and [bool]$config.health.enabled -and
        [bool]$config.health.checkOnWorkflowFailure -and [bool]$config.health.automaticRecovery.enabled -and
        [bool]$config.health.automaticRecovery.targetedResume.enabled -and
        $failureMessage.StartsWith("Targeted agent '$failureAgentId' host run ended without a terminal agent status")) {
        $retryParameters = @{
            TaskId = $TaskId
            FailurePath = $failureHandoff.FailurePath
            RecoveryEvidencePath = $failureHandoff.FailurePath
            RetryMissingTerminalStatus = $true
            ExecutionRunId = [string]$workspaceLease.RunId
            WorkspaceLeaseId = [string]$workspaceLease.LeaseId
            ConfigPath = $ConfigPath
            CodexHome = $CodexHome
            ElevatedApproved = [bool]$ElevatedApproved
        }
        $checkpointRetry = & (Join-Path $PSScriptRoot 'Start-HealthTargetedResume.ps1') @retryParameters
        if ($checkpointRetry.Status -ne 'not-eligible') { return $checkpointRetry }
    }
    if (-not $HealthRecoveryRetry -and [bool]$config.health.enabled -and [bool]$config.health.checkOnWorkflowFailure) {
        try {
            $healthCheckResult = & (Join-Path $PSScriptRoot 'Invoke-EcosystemHealthCheck.ps1') -TaskId $TaskId -Repair -ConfigPath $ConfigPath -CodexHome $CodexHome
            $postHealthTask = Get-Content -LiteralPath (Join-Path $task.TaskRoot 'task.json') -Raw -Encoding UTF8 | ConvertFrom-Json
            $hostCompatibilityReady = [string]$postHealthTask.currentStage -eq 'os_policy_compatibility_ready'
            if ($hostCompatibilityReady -and [bool]$config.health.automaticRecovery.targetedResume.enabled) {
                $taskHealthEvidencePath = Join-Path $task.TaskRoot 'health-check-result.json'
                if (Test-Path -LiteralPath $taskHealthEvidencePath -PathType Leaf) {
                    $targetedParameters = @{
                        TaskId = $TaskId
                        FailurePath = [string]$failureHandoff.FailurePath
                        RecoveryEvidencePath = $taskHealthEvidencePath
                        ConfigPath = $ConfigPath
                        CodexHome = $CodexHome
                    }
                    $targetedParameters.ExecutionRunId = [string]$workspaceLease.RunId
                    $targetedParameters.WorkspaceLeaseId = [string]$workspaceLease.LeaseId
                    if ($ElevatedApproved) { $targetedParameters.ElevatedApproved = $true }
                    $automaticTargetedResume = & (Join-Path $PSScriptRoot 'Start-HealthTargetedResume.ps1') @targetedParameters
                }
            }
        }
        catch { Write-Warning "Health check also failed: $($_.Exception.Message)" }
    }
    if (-not $HealthRecoveryRetry -and [bool]$config.health.automaticRecovery.enabled -and -not $hostCompatibilityReady) {
        try {
            $healthRecoveryResult = & (Join-Path $PSScriptRoot 'Start-AgentHealthRecovery.ps1') -TaskId $TaskId -FailurePath $failureHandoff.FailurePath -ExecutionRunId ([string]$workspaceLease.RunId) -WorkspaceLeaseId ([string]$workspaceLease.LeaseId) -ConfigPath $ConfigPath -CodexHome $CodexHome
            if ($healthRecoveryResult.PSObject.Properties['TargetedResume']) { $automaticTargetedResume = $healthRecoveryResult.TargetedResume }
        }
        catch { Write-Warning "Automatic health recovery failed: $($_.Exception.Message)" }
    }
    if ($automaticTargetedResume -and [string]$automaticTargetedResume.Status -in @('completed','waiting','interrupted')) {
        return $automaticTargetedResume
    }
    throw $workflowHostError
}
}
catch {
    $startupFailure=$_
    $releasedProvision = $startupFailure.Exception.Data['releasedProvisioningRun'] -eq $ExecutionRunId
    if (!$launchPrepared -and !$PrepareOnly -and ($ownsWorkspaceLease -or $releasedProvision) -and
        $taskDocument.status -notin 'held','review_pending','waiting_for_input','completed') {
        try {
            $startupContext = @{TaskId=$TaskId;ConfigPath=$sourceConfigPath;CodexHome=$CodexHome}
            $guard = if ($ownsWorkspaceLease) {
                @{ExpectedExecutionRunId=$heartbeatRunId;ExpectedWorkspaceLeaseId=$heartbeatLeaseId}
            } else {
                # A failed provision has already relinquished its lease. Do not
                # clear another worker's PID or touch a newer task snapshot.
                @{ExpectedTaskState=$taskDocument}
            }
            if ($releasedProvision -and $taskDocument.PSObject.Properties['workflowProcessId'] -and
                $taskDocument.workflowProcessId -and (Get-Process -Id $taskDocument.workflowProcessId -ErrorAction SilentlyContinue)) {
                throw 'An existing controller is still running.'
            }
            $location = [IO.Path]::GetFileName($startupFailure.InvocationInfo.ScriptName)
            $summary = "Workflow startup failed in $location at line $($startupFailure.InvocationInfo.ScriptLineNumber)."
            $interrupted = & (Join-Path $PSScriptRoot 'Set-AgentTaskStatus.ps1') @startupContext @guard -Status interrupted -Stage launch_failed -Message $summary -ClearProcessId
            if ($interrupted.Status -eq 'interrupted' -and !$HealthRecoveryRetry -and !$ManualTargetedResumeAuthorizationPath -and
                $TargetAgentId -ne 'health_check' -and $config.health.enabled -and $config.health.automaticRecovery.enabled -and
                $taskDocument.agentStatuses.health_check.status -notin 'running','waiting','failed') {
                if (!$managedOwner) { . (Join-Path $PSScriptRoot 'TaskOwnership.ps1') }
                $startupRepair = @{Context=$startupContext;TaskRoot=$task.TaskRoot;ErrorRecord=$startupFailure;Owner=$managedOwner
                    RunId=$ExecutionRunId;AttemptId=$roleAttemptId;Summary=$summary}
                if ($ownsWorkspaceLease) { $startupRepair.LeaseId=$heartbeatLeaseId }
                Invoke-StartupRecovery @startupRepair
            }
        } catch { Write-Warning "Startup diagnostics failed ($($_.Exception.GetType().Name)). The original error is retained." }
    }
    throw $startupFailure
}
finally {
    if ($ownsWorkspaceLease) {
        $leaseReleased = $false
        try {
            & (Join-Path $PSScriptRoot 'Release-TaskWorkspaceLease.ps1') -TaskId $TaskId -LeaseId ([string]$workspaceLease.LeaseId) -Reason 'workflow-exit' -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
            $leaseReleased = $true
        }
        catch { Write-Warning "Workspace lease release failed: $($_.Exception.Message)" }
        if ($leaseReleased -and !$managedOwner) {
            try { & (Join-Path $PSScriptRoot 'Remove-CompletedTaskWorkspaces.ps1') -TaskId $TaskId -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null }
            catch { Write-Warning "Completed-task workspace cleanup failed: $($_.Exception.Message)" }
        }
        if ($leaseReleased -and -not $SkipChainContinuation) {
            try { & (Join-Path $PSScriptRoot 'Start-NextQueuedTask.ps1') -DashboardOwner $DashboardOwner -CompletedTaskId $TaskId -ElevatedApproved:$ElevatedApproved -ConfigPath $sourceConfigPath -CodexHome $CodexHome | Out-Null }
            catch { Write-Warning "Queued-task continuation failed: $($_.Exception.Message)" }
        }
    }
}
