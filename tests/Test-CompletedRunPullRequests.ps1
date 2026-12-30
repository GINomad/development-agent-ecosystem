param([string] $OutputRoot = (Join-Path (Split-Path -Parent $PSScriptRoot) '.test-output/pr-sync'))

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$fixture = Join-Path $OutputRoot ([guid]::NewGuid().ToString('N').Substring(0,12))
$scripts = Join-Path $fixture 'scripts'
$state = Join-Path $fixture 'state'
New-Item -ItemType Directory -Force $scripts,$state | Out-Null
# Exercise the registered poller and its real transition scripts. Replace only
# the external Azure CLI and model launches in this isolated script directory.
foreach ($name in 'Sync-ActiveTaskPullRequests','Sync-TaskPullRequestStatus','Get-AgentTasks','TaskOwnership','Set-AgentTaskStatus',
    'Request-TaskClosure','Open-AgentQuestion','Add-TaskComment','Add-TaskEvent','Get-AgentCommentBatch',
    'Acknowledge-AgentCommentBatch','Set-WorkflowInputRoute','Write-AgentActivity','Invoke-OrchestratorContinuation','Continue-AgentChain') {
    Copy-Item -LiteralPath (Join-Path $root "scripts/$name.ps1") -Destination $scripts
}
$module = Get-Content -LiteralPath (Join-Path $root 'scripts/AgentEcosystem.psm1') -Raw -Encoding UTF8
$module.Replace('return (Split-Path -Parent $PSScriptRoot)',"return '$($root.Replace("'","''"))'") | Set-Content (Join-Path $scripts 'AgentEcosystem.psm1') -Encoding UTF8
$config = Get-Content -LiteralPath (Join-Path $root 'config/agents.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$config.runtime.stateRoot = $state
$config.workflow.workspaceScheduling.coordinatorStatePath = Join-Path $state 'coordinator.json'
$repo = 'azure-alpha-sample-client-agent'
$profile = ($config.repositories | Where-Object id -eq $repo).credentialProfile
$cli = Join-Path $scripts 'fixture-az.ps1'
($config.credentialProfiles | Where-Object id -eq $profile).cliPath = $cli
$configPath = Join-Path $fixture 'agents.json'
$config | ConvertTo-Json -Depth 60 | Set-Content $configPath -Encoding UTF8
@'
$ref = $args[[array]::IndexOf($args, '--source-branch') + 1]
$name = $ref.Split('/')[-1]
Get-Content -LiteralPath (Join-Path $PSScriptRoot "$name.json") -Raw
exit 0
'@ | Set-Content $cli -Encoding UTF8
@'
param($Mode,$TaskSelector,$TaskId,$RepositoryIds,$UserInstruction,[switch]$Resume,$TargetAgentId,
    [switch]$ElevatedApproved,[switch]$SkipChainContinuation,$ConfigPath,$CodexHome)
if (-not $Resume -or $TargetAgentId -notin @('orchestrator','knowledge_keeper')) { throw 'Unexpected dispatch.' }
Add-Content (Join-Path $PSScriptRoot "$TaskId.launches") $TargetAgentId
if ($TargetAgentId -eq 'knowledge_keeper') { return }
$common = @{TaskId=$TaskId;ConfigPath=$ConfigPath}
$batch = & "$PSScriptRoot/Get-AgentCommentBatch.ps1" @common -AgentId orchestrator
if ($batch.count -ne 1) { throw 'Expected one PR closure input.' }
& "$PSScriptRoot/Set-WorkflowInputRoute.ps1" @common -SourceEventId $batch.comments[0].eventId -TargetAgentIds knowledge_keeper -ExecutionMode knowledge-only -Rationale 'Verified completed PR.' | Out-Null
& "$PSScriptRoot/Set-AgentTaskStatus.ps1" @common -AgentId orchestrator -AgentStatus completed -Stage orchestration_complete | Out-Null
& "$PSScriptRoot/Invoke-OrchestratorContinuation.ps1" @common -CompletedAgentId orchestrator | Out-Null
'@ | Set-Content (Join-Path $scripts 'Start-DevelopmentWorkflow.ps1') -Encoding UTF8

function Write-FixturePr($Id, $Status, $Commit) {
    @{pullRequestId=42;title='Synthetic';sourceRefName="refs/heads/feature/$Id";status=$Status;lastMergeSourceCommit=@{commitId=$Commit}} |
        ConvertTo-Json -Depth 5 | Set-Content (Join-Path $scripts "$Id.json") -Encoding UTF8
}
function Invoke-FixturePoll {
    $result = & "$scripts/Sync-ActiveTaskPullRequests.ps1" -ConfigPath $configPath
    foreach ($entry in $result.Entries) {
        if ($entry.error) { throw "Poll failed for $($entry.taskId): $($entry.error)" }
    }
    return $result.Entries
}
$commit = 'a' * 40
$protected = @('manual','published','rework','stale','wrong-head','leased','input','reopened','newer-commit')
foreach ($id in @('active','immediate','skipped','abandoned') + $protected) {
    $dir = Join-Path $state "tasks/$id"
    New-Item -ItemType Directory -Force $dir | Out-Null
    $agents = @{}
    foreach ($role in 'orchestrator','requirements_analyst','developer','reviewer','review_verifier','pipeline_monitor','knowledge_keeper') {
        $agents[$role] = @{status='completed';updatedAtUtc=$null}
    }
    $agents.knowledge_keeper.status = 'pending'
    if ($id -eq 'skipped') { $agents.knowledge_keeper.status = 'skipped' }
    $task = @{taskId=$id;selector=$id;status='completed';currentStage='completed';repositoryIds=@($repo);mode='manual';createdAtUtc='2026-01-01T00:00:00Z';agentStatuses=$agents}
    if ($id -eq 'manual') { $task.closure = @{kind='manual';status='completed'} }
    if ($id -eq 'published') {
        $agents.knowledge_keeper.status = 'completed'
        @{taskId=$id;status='completed'} | ConvertTo-Json | Set-Content "$dir/task-summary.json" -Encoding UTF8
    }
    if ($id -eq 'rework') { $agents.developer.status = 'pending' }
    if ($id -eq 'input') { $task.status = 'waiting_for_input' }
    if ($id -eq 'reopened') { $task.reopenedAtUtc = '2026-01-02T00:00:00Z' }
    if ($id -eq 'newer-commit') {
        @{type='agent-result';actor='developer';timestampUtc='2026-01-03T00:00:00Z';evidence=@('commit:' + ('b' * 40))} |
            ConvertTo-Json -Compress | Set-Content "$dir/task-ledger.jsonl" -Encoding UTF8
    }
    $task | ConvertTo-Json -Depth 10 | Set-Content "$dir/task.json" -Encoding UTF8
    $delivery = @{taskId=$id;repositoryId=$repo;branch="feature/$id";commit=$commit}
    $delivery | ConvertTo-Json | Set-Content "$dir/delivery-result.json" -Encoding UTF8
    $delivery.overallResult = 'succeeded'
    if ($id -eq 'stale') { $delivery.commit = 'b' * 40 }
    $delivery | ConvertTo-Json | Set-Content "$dir/pipeline-result.json" -Encoding UTF8
    $status = if ($id -in @('active','abandoned')) { $id } else { 'completed' }
    $head = if ($id -eq 'wrong-head') { 'b' * 40 } else { $commit }
    Write-FixturePr $id $status $head
}
@{leases=@(@{taskId='leased';leaseId='lease';runId='run';lifecycle='active';acquiredAtUtc='now';heartbeatAtUtc='now'})} |
    ConvertTo-Json -Depth 5 | Set-Content $config.workflow.workspaceScheduling.coordinatorStatePath -Encoding UTF8
$first = Invoke-FixturePoll
if (($first | Where-Object taskId -eq 'active').status -ne 'waiting' -or
    ($first | Where-Object taskId -eq 'immediate').status -ne 'completion-requested' -or
    ($first | Where-Object taskId -eq 'abandoned').status -ne 'waiting-for-input') { throw 'Unexpected first poll.' }
$waiting = Get-Content "$state/tasks/active/task.json" -Raw | ConvertFrom-Json
if ($waiting.currentStage -ne 'awaiting_pull_request' -or $waiting.status -ne 'interrupted' -or
    (Test-Path "$scripts/active.launches")) { throw 'Active PR started an agent or lost the wait.' }
Write-FixturePr 'active' 'completed' $commit
$null = Invoke-FixturePoll
$null = Invoke-FixturePoll
foreach ($id in 'active','immediate','skipped') {
    $closure = Get-Content "$state/tasks/$id/task-closure.json" -Raw | ConvertFrom-Json
    if ($closure.kind -ne 'pr-completed' -or $closure.status -ne 'knowledge-update-pending' -or
        ((Get-Content "$scripts/$id.launches") -join ',') -ne 'orchestrator,knowledge_keeper') { throw "Incorrect finalization sequence for $id." }
}
foreach ($id in $protected) {
    if ((Test-Path "$scripts/$id.launches") -or (Test-Path "$state/tasks/$id/pull-request-status.json")) { throw "Poll displaced $id." }
}
if ((Test-Path "$scripts/abandoned.launches") -or (Get-Content "$state/tasks/abandoned/task.json" -Raw | ConvertFrom-Json).status -ne 'waiting_for_input') { throw 'Abandonment must ask the author.' }
[pscustomobject]@{Passed=$true;Checks=@('active-then-merged','merged-first-poll','skipped-keeper','exactly-once','abandoned')+$protected}
