[CmdletBinding()]
param(
    [string] $ConfigPath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'config\agents.json'),
    [string] $OutputRoot = (Join-Path (Split-Path -Parent $PSScriptRoot) '.test-output\workflow-recovery-december'),
    [string] $CodexHome
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $root 'scripts\AgentEcosystem.psm1') -Force

$runRoot = Join-Path $OutputRoot ('run-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $runRoot -Force | Out-Null
$config = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
$config.runtime.stateRoot = Join-Path $runRoot 'state'
$config.workflow.workspaceScheduling.coordinatorStatePath = Join-Path $runRoot 'state\workspace-coordinator.json'
$fixtureConfig = Join-Path $runRoot 'agents.json'
Write-Utf8NoBom -Path $fixtureConfig -Content (($config | ConvertTo-Json -Depth 40) + [Environment]::NewLine)

$stateRoot = [IO.Path]::GetFullPath([string]$config.runtime.stateRoot)
$taskId = 'heartbeat-' + [guid]::NewGuid().ToString('N')
$runId = 'r' * 32
$leaseId = 'l' * 32
$taskRoot = Join-Path $stateRoot "tasks\$taskId"
New-Item -ItemType Directory -Path $taskRoot -Force | Out-Null
$task = [ordered]@{
    taskId = $taskId
    status = 'running'
    executionRunId = $runId
    workspaceLeaseId = $leaseId
    agentStatuses = [ordered]@{ developer = [ordered]@{ status = 'running' } }
}
Write-Utf8NoBom -Path (Join-Path $taskRoot 'task.json') -Content (($task | ConvertTo-Json -Depth 12) + [Environment]::NewLine)
$coordinator = [ordered]@{
    schemaVersion = '2.0.0'
    leases = @([ordered]@{ taskId = $taskId; runId = $runId; leaseId = $leaseId; lifecycle = 'active'; heartbeatAtUtc = [DateTime]::UtcNow.AddMinutes(-1).ToString('o') })
    updatedAtUtc = [DateTime]::UtcNow.AddMinutes(-1).ToString('o')
}
Write-Utf8NoBom -Path ([string]$config.workflow.workspaceScheduling.coordinatorStatePath) -Content (($coordinator | ConvertTo-Json -Depth 12) + [Environment]::NewLine)

$taskPath = Join-Path $taskRoot 'task.json'
$readyPath = Join-Path $runRoot 'task-reader-lock-ready'
$readerLock = Start-Job -ScriptBlock {
    param($Path,$ReadyPath)
    $stream = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::None)
    try { [IO.File]::WriteAllText($ReadyPath, 'ready'); Start-Sleep -Milliseconds 250 }
    finally { $stream.Dispose() }
} -ArgumentList $taskPath,$readyPath
try {
    $deadline = [DateTime]::UtcNow.AddSeconds(5)
    while (-not (Test-Path -LiteralPath $readyPath) -and [DateTime]::UtcNow -lt $deadline) { Start-Sleep -Milliseconds 10 }
    if (-not (Test-Path -LiteralPath $readyPath)) { throw 'Synthetic task-state sharing lock was not acquired.' }
    $heartbeat = @(& (Join-Path $root 'scripts\Update-TaskWorkspaceLeaseHeartbeat.ps1') -TaskId $taskId -RunId $runId -LeaseId $leaseId -ConfigPath $fixtureConfig -CodexHome $CodexHome | Select-Object -Last 1)[0]
}
finally {
    Wait-Job -Job $readerLock -Timeout 5 | Out-Null
    Receive-Job -Job $readerLock -ErrorAction SilentlyContinue | Out-Null
    Remove-Job -Job $readerLock -Force -ErrorAction SilentlyContinue
}
if ([string]$heartbeat.Status -ne 'updated') { throw 'Heartbeat did not update a task with its active run and lease.' }
$updated = Get-Content -LiteralPath (Join-Path $taskRoot 'task.json') -Raw -Encoding UTF8 | ConvertFrom-Json
if ([string]::IsNullOrWhiteSpace([string]$updated.workflowHeartbeatAtUtc)) { throw 'Heartbeat timestamp was not persisted to task state.' }

# The exceptional Reviewer retry must be bound to the exact question and user
# answer.  A separately valid answer, resolution and route must not authorize
# a retry for an unrelated question.
$reviewTaskId = 'owner-review-' + [guid]::NewGuid().ToString('N')
$reviewTaskRoot = Join-Path $stateRoot "tasks\$reviewTaskId"
$reviewWorkspace = Join-Path $runRoot 'review-workspace'
New-Item -ItemType Directory -Path (Join-Path $reviewTaskRoot 'workspaces') -Force | Out-Null
New-Item -ItemType Directory -Path $reviewWorkspace -Force | Out-Null
& git -C $reviewWorkspace init | Out-Null
& git -C $reviewWorkspace config user.email 'fixture@example.invalid' | Out-Null
& git -C $reviewWorkspace config user.name 'Fixture' | Out-Null
[IO.File]::WriteAllText((Join-Path $reviewWorkspace 'README.md'), 'fixture')
& git -C $reviewWorkspace add README.md | Out-Null
& git -C $reviewWorkspace commit -m fixture | Out-Null
$revision = (& git -C $reviewWorkspace rev-parse HEAD).Trim().ToLowerInvariant()
$tree = (& git -C $reviewWorkspace rev-parse 'HEAD^{tree}').Trim().ToLowerInvariant()
$repositoryId = [string]$config.repositories[0].id
$reviewTask = [ordered]@{ taskId=$reviewTaskId; mode='manual'; selector='owner-review-fixture'; status='failed'; repositoryIds=@($repositoryId); agentStatuses=[ordered]@{ reviewer=[ordered]@{ status='failed' } } }
Write-Utf8NoBom -Path (Join-Path $reviewTaskRoot 'task.json') -Content (($reviewTask | ConvertTo-Json -Depth 12) + [Environment]::NewLine)
$manifest = [ordered]@{ taskId=$reviewTaskId; repositoryId=$repositoryId; clonePath=$reviewWorkspace; branch='fixture'; baseSha=$revision; canonicalOrigin='https://example.invalid/fixture.git'; lifecycle='released'; runId=('q' * 32); leaseId=('w' * 32); manifestPath=(Join-Path $reviewTaskRoot "workspaces\$repositoryId.json") }
Write-Utf8NoBom -Path $manifest.manifestPath -Content (($manifest | ConvertTo-Json -Depth 12) + [Environment]::NewLine)
$signature = 'a' * 64
$failurePath = Join-Path $reviewTaskRoot 'agent-failure-fixture.json'
Write-Utf8NoBom -Path $failurePath -Content (([ordered]@{ agentId='reviewer'; failureSignature=$signature } | ConvertTo-Json) + [Environment]::NewLine)
$questionGuidance = [ordered]@{ required=$true; request='Fixture question'; reason='Fixture'; options=@('Proceed'); recommendedOption='Proceed'; recommendationRationale='Fixture' }
$question = & (Join-Path $root 'scripts\Add-TaskEvent.ps1') -TaskId $reviewTaskId -Actor reviewer -Type question-opened -Summary 'Fixture question' -HumanIntervention $questionGuidance -ConfigPath $fixtureConfig -CodexHome $CodexHome
$goodAnswer = & (Join-Path $root 'scripts\Add-TaskEvent.ps1') -TaskId $reviewTaskId -Actor user -Type user-comment -Summary 'Fixture answer' -Evidence @([string]$question.eventId) -ConfigPath $fixtureConfig -CodexHome $CodexHome
$null = & (Join-Path $root 'scripts\Add-TaskEvent.ps1') -TaskId $reviewTaskId -Actor user -Type question-resolved -Summary 'Fixture resolved' -Evidence @([string]$question.eventId,[string]$goodAnswer.eventId) -ConfigPath $fixtureConfig -CodexHome $CodexHome
$goodRoute = & (Join-Path $root 'scripts\Add-TaskEvent.ps1') -TaskId $reviewTaskId -Actor orchestrator -Type workflow-input-routed -Summary 'Fixture reviewer route' -TargetAgentId reviewer -Evidence @([string]$goodAnswer.eventId) -ConfigPath $fixtureConfig -CodexHome $CodexHome
$validReceipt = & (Join-Path $root 'scripts\Start-OwnerAuthorizedTargetedResume.ps1') -TaskId $reviewTaskId -TargetAgentId reviewer -FailureSignature $signature -FailurePath $failurePath -OwnerAnswerEventId ([string]$goodAnswer.eventId) -QuestionId ([string]$question.eventId) -ReviewerInputEventId ([string]$goodRoute.eventId) -SourceRevision $revision -SourceTree $tree -PrepareOnly -ConfigPath $fixtureConfig -CodexHome $CodexHome
if ([string]$validReceipt.Status -ne 'validated') { throw 'Exact owner answer, resolution and reviewer route were not accepted.' }
$wrongAnswer = & (Join-Path $root 'scripts\Add-TaskEvent.ps1') -TaskId $reviewTaskId -Actor user -Type user-comment -Summary 'Unrelated answer' -ConfigPath $fixtureConfig -CodexHome $CodexHome
$null = & (Join-Path $root 'scripts\Add-TaskEvent.ps1') -TaskId $reviewTaskId -Actor user -Type question-resolved -Summary 'Unrelated resolution' -Evidence @([string]$question.eventId,[string]$wrongAnswer.eventId) -ConfigPath $fixtureConfig -CodexHome $CodexHome
$wrongRoute = & (Join-Path $root 'scripts\Add-TaskEvent.ps1') -TaskId $reviewTaskId -Actor orchestrator -Type workflow-input-routed -Summary 'Unrelated reviewer route' -TargetAgentId reviewer -Evidence @([string]$wrongAnswer.eventId) -ConfigPath $fixtureConfig -CodexHome $CodexHome
$unrelatedRejected = $false
try { & (Join-Path $root 'scripts\Start-OwnerAuthorizedTargetedResume.ps1') -TaskId $reviewTaskId -TargetAgentId reviewer -FailureSignature $signature -FailurePath $failurePath -OwnerAnswerEventId ([string]$wrongAnswer.eventId) -QuestionId ([string]$question.eventId) -ReviewerInputEventId ([string]$wrongRoute.eventId) -SourceRevision $revision -SourceTree $tree -PrepareOnly -ConfigPath $fixtureConfig -CodexHome $CodexHome | Out-Null }
catch { $unrelatedRejected = $_.Exception.Message -eq 'Manual targeted resume requires an exact user answer, linked resolved question, and unconsumed Reviewer route.' }
if (-not $unrelatedRejected) { throw 'An unrelated user answer authorized the owner-approved Reviewer retry.' }

# Simulate a transient missing task.json without relying on process scheduling.
& {
    $reader = (Get-Command Read-TaskStateWithRetry).ScriptBlock.ToString()
    $delayedPath = Join-Path $runRoot 'delayed-task.json'
    function Start-Sleep { param($Milliseconds); [IO.File]::WriteAllText($delayedPath,'{"taskId":"available"}') }
    $recovered = & ([scriptblock]::Create($reader)) -Path $delayedPath
    if ($recovered.taskId -ne 'available') { throw 'A missing task file was not retried.' }
    $missing = $false
    try { Read-TaskStateWithRetry -Path (Join-Path $runRoot 'permanently-absent.json') -MissingMessage 'Permanently absent.' -MaximumAttempts 1 | Out-Null }
    catch { $missing = $_.Exception.Message -eq 'Permanently absent.' }
    if (-not $missing) { throw 'A persistently missing task file was not reported.' }
}

# A successful old delivery must never own an in-flight role or a failure.
& {
    $repo = 'azure-alpha-sample-client-agent'
    $id = 'pr-race-' + [guid]::NewGuid().ToString('N')
    $created = & (Join-Path $root 'scripts/New-AgentTask.ps1') -TaskId $id -TaskSelector synthetic-pr-race -Mode manual -RepositoryIds $repo -ConfigPath $fixtureConfig
    $path = $created.TaskPath
    $state = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
    $state | Add-Member executionRunId ('a'*32) -Force
    $state | Add-Member workspaceLeaseId ('b'*32) -Force
    $state | Add-Member workflowProcessId 4321 -Force
    $state.currentStage='developer'
    $state.agentStatuses.developer.status='running'
    $delivery = @{repositoryId=$repo;commit=('1'*40);branch='feature/synthetic-pr';overallResult='succeeded'}
    foreach ($name in @('pipeline-result.json','delivery-result.json')) {
        Write-Utf8NoBom -Path (Join-Path $created.TaskRoot $name) -Content ($delivery | ConvertTo-Json)
    }
    $prPath = Join-Path $runRoot 'active-pr.json'
    Write-Utf8NoBom -Path $prPath -Content (@{pullRequestId=123;status='active';sourceRefName='refs/heads/feature/synthetic-pr';title='Synthetic'} | ConvertTo-Json)
    $arguments = @{TaskId=$id; RepositoryId=$repo; PullRequestsJsonPath=$prPath; ConfigPath=$fixtureConfig}
    foreach ($gate in @('running','failed','queued','interrupted','completed')) {
        $state.status=$gate
        Write-Utf8NoBom -Path $path -Content ($state | ConvertTo-Json -Depth 20)
        $sync = & (Join-Path $root 'scripts/Sync-TaskPullRequestStatus.ps1') @arguments
        if ($sync.Status -ne 'task-gated' -or (Test-Path (Join-Path $created.TaskRoot 'pull-request-status.json'))) { throw "PR sync displaced $gate." }
    }
    $state.status='interrupted'
    $state.currentStage='awaiting_pull_request'
    $state.agentStatuses.developer.status='completed'
    Write-Utf8NoBom -Path $path -Content ($state | ConvertTo-Json -Depth 20)
    $before = Get-Content $path -Raw | ConvertFrom-Json
    $hash = Get-EcosystemFileSha256 -Path $path
    $sync = & (Join-Path $root 'scripts/Sync-TaskPullRequestStatus.ps1') @arguments
    if ($sync.Status -ne 'waiting' -or (Get-EcosystemFileSha256 -Path $path) -ne $hash) { throw 'Polling rewrote a waiting task.' }
    # Replacing a run without changing status or stage must invalidate the old read.
    $state.executionRunId='c'*32
    Write-Utf8NoBom -Path $path -Content ($state | ConvertTo-Json -Depth 20)
    $guard = @{TaskId=$id; ExpectedTaskState=$before; ConfigPath=$fixtureConfig}
    $hash = Get-EcosystemFileSha256 -Path $path
    $ledger = Join-Path $created.TaskRoot 'task-ledger.jsonl'
    $ledgerHash = Get-EcosystemFileSha256 -Path $ledger
    $transition = & (Join-Path $root 'scripts/Set-AgentTaskStatus.ps1') @guard -Status interrupted -Stage awaiting_pull_request -ClearProcessId
    $closure = & (Join-Path $root 'scripts/Request-TaskClosure.ps1') @guard -Kind pr-completed -Reason 'Synthetic completed pull request.'
    $question = & (Join-Path $root 'scripts/Open-AgentQuestion.ps1') @guard -AgentId pipeline_monitor -Question 'Continue?' -Reason 'Abandoned.' -Options 'Reopen' -RecommendedOption 'Reopen' -RecommendationRationale 'Preserve history.'
    if ($transition.Status -ne 'task-changed' -or $closure.Status -ne 'task-changed' -or $question.Status -ne 'task-changed' -or
        (Get-EcosystemFileSha256 -Path $path) -ne $hash -or (Get-EcosystemFileSha256 -Path $ledger) -ne $ledgerHash) {
        throw 'A stale lifecycle writer changed the newer run or ledger.'
    }
}
$source = Get-Content -LiteralPath (Join-Path $root 'scripts\AgentEcosystem.psm1') -Raw -Encoding UTF8
if ($source -notmatch 'function Read-TaskStateWithRetry' -or $source -notmatch 'catch \[System\.IO\.IOException\]') {
    throw 'Heartbeat reader does not retry transient task-state sharing violations.'
}
$workflowSource = Get-Content -LiteralPath (Join-Path $root 'scripts\Start-DevelopmentWorkflow.ps1') -Raw -Encoding UTF8
if ($workflowSource -notmatch 'allowManualClosureHandoff' -or $workflowSource -notmatch 'ManualTargetedResumeAuthorizationPath') {
    throw 'Workflow does not retain the explicit manual-closure handoff or one-time Reviewer resume gate.'
}
# Execute the actual host's outer and inner continuation gates under strict mode.
# Replace only the dispatch with a marker so this test cannot start a real workflow.
$gateStart=$workflowSource.IndexOf('    if (-not $SkipChainContinuation -and -not $preservedPartialKnowledgeGate')
$gateEnd=$workflowSource.IndexOf('$continuationStartedAtUtc=', $gateStart)
if ($gateStart -lt 0 -or $gateEnd -lt $gateStart) { throw 'Continuation gate not found.' }
$gate=[scriptblock]::Create($workflowSource.Substring($gateStart,$gateEnd-$gateStart)+'return $true } }; return $false')
$gateRoot=Join-Path $runRoot 'host-gates'
New-Item -ItemType Directory -Force $gateRoot|Out-Null
& {
    Set-StrictMode -Version Latest
    $task=@{TaskRoot=$gateRoot}
    $config=@{workflow=@{automaticContinuation=@{enabled=$true}}}
    $SkipChainContinuation=$false
    $preservedPartialKnowledgeGate=$false
    foreach($case in @(@('requirements_analyst','','completed',$true),@('orchestrator','knowledge-update-pending','completed',$true),@('knowledge_keeper','knowledge-update-pending','completed',$false),@('orchestrator','completed','completed',$false),@('developer','knowledge-update-pending','completed',$false),@('requirements_analyst','','failed',$false))){
        $executedAgentId=$TargetAgentId=$case[0]
        $fixture=@{agentStatuses=@{$executedAgentId=@{status=$case[2]}}}
        if($case[1]){$fixture.closure=@{kind='manual';status=$case[1]}}
        [IO.File]::WriteAllText((Join-Path $gateRoot 'task.json'),($fixture|ConvertTo-Json -Depth 6))
        if((& $gate) -ne $case[3]){throw "Incorrect host continuation decision for $case"}
    }
}
$provisionSource = Get-Content -LiteralPath (Join-Path $root 'scripts\Provision-TaskWorkspace.ps1') -Raw -Encoding UTF8
if ($provisionSource -notmatch 'Resolve-UnownedWorkspaceRecoveryPath' -or $provisionSource -notmatch 'Provisioning a new isolated recovery workspace') {
    throw 'Workspace provisioning does not preserve an unowned path before allocating a recovery clone.'
}

# A fresh lease at the same path must survive retirement of a released clone.
& {
    $sandbox=Join-Path $runRoot 'cleanup-test'
    $clone=Join-Path $sandbox 'clones/task/repo'
    $targetTask=Join-Path $sandbox 'state/tasks/test-cleanup'
    $testScripts=Join-Path $sandbox 'scripts'
    New-Item -ItemType Directory -Force $clone,"$targetTask/workspaces",$testScripts | Out-Null
    $local=Get-Content $fixtureConfig -Raw|ConvertFrom-Json
    $local.runtime.stateRoot=Join-Path $sandbox 'state'
    $local.workflow.workspaceScheduling.workspaceRoot=Join-Path $sandbox 'clones'
    $local.workflow.workspaceScheduling.coordinatorStatePath=Join-Path $sandbox 'state/workspace-coordinator.json'
    $cfg=Join-Path $sandbox 'agents.json'
    Write-Utf8NoBom -Path $cfg -Content ($local|ConvertTo-Json -Depth 60)
    Write-Utf8NoBom -Path "$targetTask/task.json" -Content '{"status":"completed","taskId":"test-cleanup","closure":{"status":"completed"}}'
    Write-Utf8NoBom -Path "$targetTask/task-summary.json" -Content '{"taskId":"test-cleanup","status":"completed"}'
    Write-Utf8NoBom -Path "$targetTask/workspaces/repo.json" -Content (@{taskId='test-cleanup';repositoryId='repo';lifecycle='released';clonePath=$clone}|ConvertTo-Json)
    [void][IO.Directory]::CreateDirectory((Join-Path $clone '.git'))
    $long='\\?\'+[IO.Path]::GetFullPath($clone)+('\deep-path'*32)+'\leaf'
    if ($PSVersionTable.PSVersion.Major -lt 7) {
        # The legacy framework cannot create a deep fixture with CreateDirectory.
        Add-Type -Namespace LongPathFixture -Name Native -MemberDefinition '[System.Runtime.InteropServices.DllImport("kernel32.dll",CharSet=System.Runtime.InteropServices.CharSet.Unicode,SetLastError=true)] public static extern bool CreateDirectoryW(string path,System.IntPtr attributes);'
        $cursor='\\?\'+[IO.Path]::GetFullPath($clone)
        foreach($segment in @(1..32|ForEach-Object {'deep-path'})+@('leaf')){
            $cursor+='\'+$segment
            if(-not [LongPathFixture.Native]::CreateDirectoryW($cursor,[IntPtr]::Zero)){throw "Long directory fixture failed ($([Runtime.InteropServices.Marshal]::GetLastWin32Error()))."}
        }
    } else {
        [void][IO.Directory]::CreateDirectory($long)
        [IO.File]::WriteAllText(($long+'\original.txt'),'long path')
    }
    Write-Utf8NoBom -Path "$clone/original" -Content 'old'
    Write-Utf8NoBom -Path "$testScripts/Save-TaskDiffSnapshot.ps1" -Content '[pscustomobject]@{SnapshotPath=$taskPath}'
    $cleanup=Get-Content (Join-Path $root 'scripts/Remove-CompletedTaskWorkspaces.ps1') -Raw
    $cleanup=$cleanup.Replace("(Join-Path "+'$PSScriptRoot'+" 'AgentEcosystem.psm1')","'$(Join-Path $root 'scripts/AgentEcosystem.psm1')'")
    $probe=@'
                $probe=[IO.File]::Open("$coordinatorPath.lock",'OpenOrCreate','ReadWrite','None')
                $probe.Dispose()
                if (Test-Path -LiteralPath $clone) { throw 'Clone still attached.' }
                [void][IO.Directory]::CreateDirectory($clone)
                [IO.File]::WriteAllText((Join-Path $clone 'replacement'),'new')
                Remove-WorkspaceDirectoryWithRetry -Path $safePath
'@
    $cleanup=$cleanup.Replace('                Remove-WorkspaceDirectoryWithRetry -Path $safePath',$probe)
    # Hold a child handle until the first Windows rename retry, then allow retirement.
    $moveLock=[IO.File]::Open("$clone/original",'Open','Read','None')
    try {
        $cleanup=$cleanup.Replace('Start-Sleep -Milliseconds (50 * $moveAttempt)', '$moveLock.Dispose()')
        Write-Utf8NoBom -Path "$testScripts/Remove-CompletedTaskWorkspaces.ps1" -Content $cleanup
        $cleanupResult=& "$testScripts/Remove-CompletedTaskWorkspaces.ps1" -TaskId 'test-cleanup' -ConfigPath $cfg
    } finally { $moveLock.Dispose() }
    if($cleanupResult.Status -ne 'cleaned' -or -not (Test-Path "$clone/replacement") -or (Test-Path "$clone/original") -or @(Get-ChildItem (Split-Path $clone -Parent) -Filter '.retired-*' -Force).Count){throw 'Cleanup did not preserve the new workspace.'}
    # Missing .git after a legacy interruption cannot authorize disposal.
    Write-Utf8NoBom -Path "$targetTask/workspaces/repo.json" -Content (@{taskId='test-cleanup';repositoryId='repo';lifecycle='released';clonePath=$clone}|ConvertTo-Json)
    $retry=& "$testScripts/Remove-CompletedTaskWorkspaces.ps1" -TaskId 'test-cleanup' -ConfigPath $cfg
    if($retry.Status -ne 'retained' -or -not (Test-Path "$clone/replacement") -or -not (Test-Path "$targetTask/workspace-cleanup-retained.json")){throw 'An unverified partial clone must be retained.'}
}
[pscustomobject]@{ Passed=$true; Checks=@('cleanup-outside-coordinator-lock','active-lease-heartbeat','transient-task-state-sharing-retry','transient-task-state-missing-retry','pr-lifecycle-snapshot-guards','manual-closure-knowledge-handoff','owner-authorized-reviewer-retry-gate','unrelated-answer-rejected','unowned-workspace-recovery-path'); OutputRoot=$runRoot }
