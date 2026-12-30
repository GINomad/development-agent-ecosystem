[CmdletBinding()]
param([string]$OutputRoot = [IO.Path]::GetTempPath())
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$dir = Join-Path $OutputRoot ('startup-' + [guid]::NewGuid().ToString('N').Substring(0,8))
$scripts = Join-Path $dir 'scripts'
New-Item $scripts -ItemType Directory -Force | Out-Null
$config = Get-Content -LiteralPath (Join-Path $root 'config/agents.json') -Raw | ConvertFrom-Json
$config.runtime.stateRoot = Join-Path $dir 'state'
$config.workflow.workspaceScheduling.workspaceRoot = Join-Path $dir 'clones'
$config.workflow.workspaceScheduling.coordinatorStatePath = Join-Path $dir 'coordinator.json'
$path = Join-Path $dir 'fixture.json'
$sample = ($config | ConvertTo-Json -Depth 60).Replace('${REPO_ROOT}',$root.Replace('\','/')) | ConvertFrom-Json
$sample.workflow.orchestration.transitionEntryPoint = $config.workflow.orchestration.transitionEntryPoint
$sample | ConvertTo-Json -Depth 60 | Set-Content -LiteralPath $path -Encoding utf8
# Real task registration, ownership, admission, release and exception handlers.
# The failing checkout and repair runner are local stubs. Never run a provider.
foreach ($file in 'AgentEcosystem.psm1','New-AgentTask.ps1','Write-TaskConfigBinding.ps1','Add-TaskEvent.ps1',
    'Set-AgentTaskStatus.ps1','Write-AgentActivity.ps1','Test-WorkflowDispatchContract.ps1','Start-DevelopmentWorkflow.ps1',
    'TaskOwnership.ps1','VerifiedDelivery.ps1','Switch-TaskWorkspace.ps1','Release-TaskWorkspaceLease.ps1',
    'Repair-StaleTaskWorkspaceLeases.ps1','Resolve-TaskWorkspace.ps1',
    'Update-TaskWorkspaceLeaseHeartbeat.ps1','Write-AgentFailure.ps1','Get-ProviderFailureClassification.ps1') {
    Copy-Item -LiteralPath (Join-Path $root "scripts/$file") -Destination $scripts
}
Set-Content "$scripts/Repair-LegacyTaskWorkspaceBranches.ps1" -Value '# no legacy fixture'
@'
param($TaskId,$RepositoryIds,$RunId,$LeaseId,$ConfigPath,$CodexHome)
if ($TaskId -eq 'occupied') { throw 'Task already has a live controller.' }
if ($TaskId -eq 'git-error') { throw 'git clone failed for repository fixture' }
if ($TaskId -eq 'later') { return }
throw 'Synthetic failure. PRIVATE_TEST_DETAIL'
'@ | Set-Content "$scripts/Provision-TaskWorkspace.ps1"
@'
param($TaskId,$FailurePath,$ExecutionRunId,$WorkspaceLeaseId,$ConfigPath,$CodexHome,[switch]$SuppressExternalDelivery,[switch]$SuppressTargetedResume)
if (!$SuppressExternalDelivery -or !$SuppressTargetedResume) { throw 'Unsafe recovery.' }
$failure = Get-Content $FailurePath -Raw | ConvertFrom-Json
if ($failure.agentId -ne 'workflow_host' -or $failure.stage -ne 'workflow_startup' -or !$failure.executionAttemptId -or
    !$failure.executionRunId -or $failure.taskId -ne $TaskId -or !$failure.failureSignature -or
    (Get-Content $FailurePath -Raw) -match 'PRIVATE_TEST_DETAIL') { throw 'Incorrect startup evidence.' }
if ($TaskId -eq 'later' -and (!$WorkspaceLeaseId -or $ExecutionRunId -ne $failure.executionRunId)) { throw 'Missing active lease guard.' }
Add-Content (Join-Path (Split-Path $FailurePath) 'repairs') $TaskId
'@ | Set-Content "$scripts/Start-AgentHealthRecovery.ps1"
. "$scripts/TaskOwnership.ps1"
foreach ($id in 'occupied','git-error','retry','held','prior','later') {
    $context = @{TaskId=$id;ConfigPath=$path;CodexHome=(Join-Path $dir 'home')}
    $task = & "$scripts/New-AgentTask.ps1" @context -Mode manual -TaskSelector $id -RepositoryIds 'alpha-demo-editor'
    $status = if ($id -eq 'held') { 'held' } else { 'interrupted' }
    & "$scripts/Set-AgentTaskStatus.ps1" @context -Status $status -AgentId orchestrator -AgentStatus completed -Stage routed | Out-Null
    $ownerPath = Get-OwnershipPath $config.runtime.stateRoot $id
    $owner = @{taskId=$id;owner='ecosystem';status='running';workerPid=$PID;workerStart=[string](Get-Process -Id $PID).StartTime.ToUniversalTime().Ticks
        active=@{key='current';action='resume'};pending=@();version=1;checkpoint=$null;artifacts=@()}
    Save-Ownership $ownerPath $owner
    $caught = ''
    try {
        & "$scripts/Start-DevelopmentWorkflow.ps1" @context -Mode manual -TaskSelector $id -Resume -TargetAgentId orchestrator -HealthRecoveryRetry:($id -eq 'retry') -SkipChainContinuation | Out-Null
    } catch { $caught=$_.Exception.Message }
    $expected = switch ($id) {
        occupied { 'live controller' }
        git-error { 'git clone failed' }
        later { 'returned no repositories' }
        default { 'Synthetic failure' }
    }
    if ($caught -notmatch $expected) { throw "Original error not preserved for $id. Got: $caught" }
    $state = Read-Ownership (Join-Path $task.TaskRoot 'task.json')
    if ($state.agentStatuses.orchestrator.status -ne 'completed') { throw 'Startup overwrote a completed role.' }
    if ($id -eq 'held' -and $state.status -ne 'held') { throw 'An input gate was lost.' }
    $repairs = Join-Path $task.TaskRoot 'repairs'
    if ($id -in 'prior','later') {
        if (!(Test-Path $repairs) -or (@(Get-Content $repairs) -join ',') -ne $id) { throw "Expected a single host-only repair for $id." }
        if (Get-CurrentHostFailure $task.TaskRoot $state) { throw 'An agent retry was authorized for a host failure.' }
        $incomplete = Join-Path $task.TaskRoot 'agent-failure-zzz.json'
        foreach ($content in '','{') {
            [IO.File]::WriteAllText($incomplete,$content)
            if (Get-CurrentHostFailure $task.TaskRoot $state) { throw 'Invalid failure evidence authorized recovery.' }
        }
    } elseif (Test-Path $repairs) { throw "Unexpected repair for $id." }
    if (@((Read-Ownership $config.workflow.workspaceScheduling.coordinatorStatePath).leases).Count) { throw 'Leaked startup lease.' }
}
'PASS: host-only recovery before and after activation. Policy, retry, live controller and Git failures do not launch repair.'
