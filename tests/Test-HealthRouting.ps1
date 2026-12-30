param([string] $OutputRoot)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$scripts = Join-Path $root 'scripts'
Import-Module (Join-Path $scripts 'AgentEcosystem.psm1') -Force
# Keep standalone diagnostics out of the trusted host's source fingerprint and Git index.
$prefix = [IO.Path]::GetFullPath($root).TrimEnd('\','/') + [IO.Path]::DirectorySeparatorChar
if (!$OutputRoot -or ([IO.Path]::GetFullPath($OutputRoot).TrimEnd('\','/') + [IO.Path]::DirectorySeparatorChar).StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) {
    $OutputRoot = Join-Path $root ('.health-validation-' + [guid]::NewGuid().ToString('N'))
    Write-Verbose "Isolated fixture root: $OutputRoot"
}
$config = Get-Content -LiteralPath (Join-Path $root 'config/agents.json') -Raw | ConvertFrom-Json
$dir = Join-Path $OutputRoot ([guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $dir -Force | Out-Null
$config.runtime.stateRoot = Join-Path $dir 'state'
$config.workflow.workspaceScheduling.coordinatorStatePath = Join-Path $dir 'coordinator.json'
$repo = $config.repositories | Where-Object id -eq 'alpha-demo-editor'
$repo.allowedExecutionModes = @('local-poc-delivery')
$configPath = Join-Path $dir 'agents.json'
$config | ConvertTo-Json -Depth 60 | Set-Content -LiteralPath $configPath -Encoding utf8
$context = @{TaskId='example-recovery';ConfigPath=$configPath}
$task = & "$scripts/New-AgentTask.ps1" @context -Mode manual -TaskSelector example -RepositoryIds $repo.id
$route = "$scripts/Set-WorkflowInputRoute.ps1"
$contract = "$scripts/Test-WorkflowDispatchContract.ps1"
$chain = "$scripts/Continue-AgentChain.ps1"
$product = & "$scripts/Add-TaskComment.ps1" @context -Text 'Review the sample change.'
$decision = & $route @context -SourceEventId $product.CommentId -ExecutionMode local-poc-delivery -TargetAgentIds reviewer -Rationale 'Local review.'
& "$scripts/Set-AgentTaskStatus.ps1" @context -AgentId orchestrator -AgentStatus completed -Stage routed | Out-Null
& "$scripts/Set-AgentTaskStatus.ps1" @context -AgentId developer -AgentStatus failed -Stage check | Out-Null
$request = & "$scripts/Add-TaskComment.ps1" @context -Text 'Diagnose the workflow host.'
$before = Get-Content $task.TaskPath -Raw | ConvertFrom-Json
$beforeHash = (Get-FileHash $decision.RoutingPath).Hash
$health = & $route @context -SourceEventId $request.CommentId -ExecutionMode ecosystem-repair -TargetAgentIds health_check -Rationale 'Check the host.'
$duplicate = & $route @context -SourceEventId $request.CommentId -ExecutionMode local-poc-delivery -TargetAgentIds developer -Rationale 'Duplicate.'
$after = Get-Content $task.TaskPath -Raw | ConvertFrom-Json
if ($health.RoutingPath -eq $decision.RoutingPath -or (Get-FileHash $decision.RoutingPath).Hash -ne $beforeHash -or
    $duplicate.Status -ne 'already-routed' -or $duplicate.Routing.routingId -ne $health.Routing.routingId -or
    $before.status -ne $after.status -or ($before.agentStatuses | ConvertTo-Json -Depth 10) -cne ($after.agentStatuses | ConvertTo-Json -Depth 10)) {
    throw 'Health routing replaced the product policy, changed a role, or duplicated a decision.'
}
$plan = & $chain @context -CompletedAgentId orchestrator -PrepareOnly
$dispatch = & $contract @context -TargetAgentId health_check
if ($plan.NextAgentId -ne 'health_check' -or $dispatch.ExecutionMode -ne 'local-poc-delivery') { throw 'Maintenance did not take priority.' }
$batch = & "$scripts/Get-AgentCommentBatch.ps1" @context -AgentId health_check
if ($batch.count -ne 1) { throw 'Expected exactly one maintenance input.' }
& "$scripts/Acknowledge-AgentCommentBatch.ps1" @context -AgentId health_check -EventIds $batch.eventIds | Out-Null
$plan = & $chain @context -CompletedAgentId orchestrator -PrepareOnly
if ($plan.NextAgentId -ne 'reviewer') { throw 'An acknowledged maintenance input displaced product review.' }
$other = & "$scripts/Add-TaskComment.ps1" @context -Text 'Another request.'
try {
    & $route @context -SourceEventId $other.CommentId -ExecutionMode full-delivery -TargetAgentIds developer -Rationale 'Forbidden delivery.' | Out-Null
    throw 'The product restriction was lost.'
} catch { if ($_.Exception.Message -notmatch 'does not allow execution mode') { throw } }
try {
    & $route @context -SourceEventId $other.CommentId -ExecutionMode ecosystem-repair -TargetAgentIds developer -Rationale 'Invalid target.' | Out-Null
    throw 'A product role entered the maintenance route.'
} catch { if ($_.Exception.Message -notmatch 'outside execution mode') { throw } }
$context.TaskId = 'example-standalone'
$null = & "$scripts/New-AgentTask.ps1" @context -Mode manual -TaskSelector example-health -RepositoryIds $repo.id
$only = & "$scripts/Add-TaskComment.ps1" @context -Text 'Check the host only.'
$null = & $route @context -SourceEventId $only.CommentId -ExecutionMode ecosystem-repair -TargetAgentIds health_check -Rationale 'Maintenance only.'
$null = & $contract @context -TargetAgentId health_check
try {
    $null = & $contract @context -TargetAgentId developer
    throw 'Standalone maintenance dispatched a product role.'
} catch { if ($_.Exception.Message -notmatch 'outside execution mode') { throw } }
'PASS: independent Health Check routing, priority, replay, and restricted dispatch.'

. "$scripts/TaskOwnership.ps1"
$signature = 'd' * 64
$revision = 'a' * 40
$attempt = [guid]::NewGuid().ToString('N')
$state = @{taskId='example';revision=2;agentStatuses=@{health_check=@{status='completed'};orchestrator=@{status='failed'}}}
$failureFile = Join-Path $dir 'agent-failure-example.json'
$proof = Join-Path $dir 'health-recovery-result.json'
$history = Join-Path $dir 'health-recovery-attempts.jsonl'
$now = [datetimeoffset]::UtcNow
@{taskId='example';agentId='orchestrator';failureSignature=$signature;disposition='active';occurredAtUtc=$now} |
    ConvertTo-Json | Set-Content $failureFile
@{status='repaired';failureSignature=$signature} | ConvertTo-Json | Set-Content $proof
if (Get-OwnerHealthRetry $dir $state orchestrator $revision) { throw 'Unvalidated model response accepted.' }
$started = @{type='recovery-started';failureSignature=$signature;attemptId=$attempt;taskRevision=2;timestampUtc=$now.AddSeconds(1)}
$completed = @{type='recovery-completed';failureSignature=$signature;attemptId=$attempt;status='repaired';resultPath=$proof;commit=$revision}
$started, $completed | ForEach-Object { $_ | ConvertTo-Json -Compress } | Set-Content $history
$retry = Get-OwnerHealthRetry $dir $state orchestrator $revision
if ($retry.FailurePath -ne $failureFile -or $retry.RecoveryEvidencePath -ne $proof) { throw 'Verified repair did not reach the owner.' }
if (Get-OwnerHealthRetry $dir $state orchestrator ('b' * 40)) { throw 'Stale commit accepted.' }
$state.revision++
if (Get-OwnerHealthRetry $dir $state orchestrator $revision) { throw 'Stale task revision accepted.' }
$state.revision--
$started | ConvertTo-Json -Compress | Add-Content $history
if (Get-OwnerHealthRetry $dir $state orchestrator $revision) { throw 'Incomplete attempt accepted.' }
'PASS: the owner requires a matching host validation receipt before targeted resume.'
