param([string]$ScriptPath=(Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts/Get-AgentTasks.ps1'), [string]$RepositoryRoot=(Split-Path -Parent $PSScriptRoot), [string]$OutputRoot=(Join-Path (Split-Path -Parent $PSScriptRoot) '.test-output/task-projects'))
$ErrorActionPreference='Stop'
$fixture=Join-Path $OutputRoot ('project-projection-'+[guid]::NewGuid().ToString('N'))
$state=Join-Path $fixture 'state'
[void](New-Item -ItemType Directory -Path (Join-Path $state 'tasks') -Force)
$config=Get-Content (Join-Path $RepositoryRoot 'config/agents.json') -Raw|ConvertFrom-Json
$config.runtime.stateRoot=$state
$config.workflow.workspaceScheduling.coordinatorStatePath=Join-Path $state 'workspace-coordinator.json'
($config.projects|Where-Object id -eq 'alpha').name='Alpha'
$configPath=Join-Path $fixture 'agents.json'
$config|ConvertTo-Json -Depth 100|Set-Content $configPath -Encoding utf8
foreach($case in @(@{id='planning';project='alpha'},@{id='beta';project='beta'},@{id='legacy';project=$null})){
 $taskRoot=Join-Path $state ('tasks/'+$case.id)
 [void](New-Item -ItemType Directory -Path $taskRoot -Force)
 $task=[ordered]@{taskId=$case.id;selector='Synthetic task';mode='manual';repositoryIds=@('azure-alpha-sample-client-agent');status='created';createdAtUtc='2026-10-29T00:00:00Z';updatedAtUtc='2026-10-29T00:00:00Z';agentStatuses=@{}}
 if($case.ContainsKey('project') -and $case.project){$task.projectId=$case.project}
 $task|ConvertTo-Json -Depth 10|Set-Content (Join-Path $taskRoot 'task.json') -Encoding utf8
}
$lease=@{taskId='planning';runId='run1';leaseId='lease1';lifecycle='active';acquiredAtUtc=[datetime]::UtcNow.ToString('o');heartbeatAtUtc=[datetime]::UtcNow.ToString('o')}
@{leases=@($lease);queuedTasks=@()}|ConvertTo-Json -Depth 10|Set-Content $config.workflow.workspaceScheduling.coordinatorStatePath -Encoding utf8
$planningFile=Join-Path $state 'tasks/planning/task.json'
$planning=Get-Content $planningFile -Raw|ConvertFrom-Json
$planning.status='interrupted'
$planning|Add-Member -NotePropertyMembers @{currentStage='targeted_agent_completed';executionRunId='run1';workspaceLeaseId='lease1'}
$planning|ConvertTo-Json -Depth 10|Set-Content $planningFile -Encoding utf8
$finishedFile=Join-Path $state 'tasks/beta/task.json'
$finished=Get-Content $finishedFile -Raw|ConvertFrom-Json
$finished.status='running'
$finished|Add-Member -NotePropertyMembers @{currentStage='reviewer-completed';lastMessage='Reviewer started';lastAgentMessage='Review completed'}
$finished|ConvertTo-Json -Depth 10|Set-Content $finishedFile -Encoding utf8

# These are independent task snapshots. Both dashboard endpoints must agree,
# including when the stored run status differs from the task badge.
$cases = @(
    @{id='pr-wait'; status='interrupted'; stage='awaiting_pull_request'; display='waiting_for_merge'}
    @{id='run-finished'; status='completed'; stage='completed'; display='waiting_for_merge'; delivery=$true}
    @{id='partial'; status='completed'; stage='completed'; display='waiting_for_merge'; delivery=$true; keeper='completed'}
    @{id='stale-build'; status='completed'; stage='completed'; display='completed'; delivery=$true}
    @{id='merged-pending'; status='completed'; stage='completed'; display='handoff'; delivery=$true; pr='completed'}
    @{id='abandoned'; status='completed'; stage='completed'; display='waiting_for_author'; delivery=$true; pr='abandoned'}
    @{id='manual'; status='completed'; stage='manually_closed'; display='closed'}
    @{id='final'; status='completed'; stage='knowledge_published'; display='closed'}
    @{id='all-done'; status='completed'; stage='completed'; display='closed'; delivery=$true; keeper='completed'}
    @{id='merged'; status='completed'; stage='pr_completed'; display='closed'; closure=@{kind='pr-completed';status='completed'}}
    @{id='publishing'; status='queued'; stage='pr_completed_orchestration'; display='queued'; closure=@{kind='pr-completed';status='knowledge-update-pending'}}
    @{id='question'; status='waiting_for_input'; stage='health_check'; display='waiting_for_author'}
    @{id='decision'; status='review_pending'; stage='review_decision_required'; display='waiting_for_author'}
    @{id='verified-finding'; status='review_pending'; stage='review_pending'; display='waiting_for_author'; review=$true}
    @{id='approved'; status='review_pending'; stage='review_decision_required'; display='review_pending'; review=$true}
    @{id='coverage'; status='review_pending'; stage='review_coverage_blocked'; display='review_pending'}
    @{id='error'; status='failed'; stage='failed'; display='interrupted'}
    @{id='launch'; status='interrupted'; stage='launch_failed'; display='interrupted'}
    @{id='stopped'; status='interrupted'; stage='stopped_by_user'; display='held'}
    @{id='recovery'; status='failed'; stage='health_recovery'; display='running'; health='running'}
    @{id='recovery-failed'; status='failed'; stage='health_recovery'; display='interrupted'; health='failed'}
    @{id='repair'; status='interrupted'; stage='pipeline_remediation_routed'; display='handoff'}
    @{id='automatic-fix'; status='interrupted'; stage='pipeline_non_success'; display='handoff'}
    @{id='no-fix'; status='interrupted'; stage='pipeline_non_success'; display='interrupted'}
)
foreach ($case in $cases) {
    $taskRoot = Join-Path $state ('tasks/' + $case.id)
    [void](New-Item -ItemType Directory -Path $taskRoot -Force)
    $agents = @{}
    if ($case.ContainsKey('health') -and $case.health) { $agents.health_check = @{status=$case.health;updatedAtUtc=$null} }
    if ($case.ContainsKey('review') -and $case.review) {
        $review = Join-Path $taskRoot 'review-result.json'
        '{}' | Set-Content $review
        $hash = (Get-FileHash $review).Hash
        $verification = @{verificationStatus='passed';reviewArtifactSha256=$hash;reviewedRevision='v1';findingVerifications=@(@{findingId='F1';verdict='confirmed'})}
        $verification | ConvertTo-Json -Depth 5 | Set-Content (Join-Path $taskRoot 'review-verification.json')
        if ($case.id -eq 'approved') {
            $decision = @{reviewArtifactSha256=$hash;reviewedRevision='v1';findingId='F1';decision='approved'}
            @{decisions=@($decision)} | ConvertTo-Json -Depth 5 | Set-Content (Join-Path $taskRoot 'review-decisions.json')
        }
    }
    if ($case.id -eq 'automatic-fix') {
        @{overallResult='non-success';remediation=@{status='pending';targetAgentId='developer'}} | ConvertTo-Json | Set-Content (Join-Path $taskRoot 'pipeline-result.json')
    }
    if ($case.ContainsKey('delivery') -and $case.delivery) {
        foreach ($role in 'requirements_analyst','developer','reviewer','review_verifier','pipeline_monitor','knowledge_keeper') {
            $agents[$role] = @{status='completed';updatedAtUtc=$null}
        }
        if (-not ($case.ContainsKey('keeper') -and $case.keeper)) { $agents.knowledge_keeper.status='pending' }
        $result = @{repositoryId='fixture';branch='feature';commit=('a' * 40)}
        $result | ConvertTo-Json | Set-Content (Join-Path $taskRoot 'delivery-result.json')
        $result.overallResult = 'succeeded'
        if ($case.id -eq 'stale-build') { $result.commit = 'b' * 40 }
        $result | ConvertTo-Json | Set-Content (Join-Path $taskRoot 'pipeline-result.json')
        if ($case.ContainsKey('pr') -and $case.pr) { @{status=$case.pr} | ConvertTo-Json | Set-Content (Join-Path $taskRoot 'pull-request-status.json') }
        if ($case.id -eq 'all-done') {
            @{taskId=$case.id;status='completed'} | ConvertTo-Json | Set-Content (Join-Path $taskRoot 'task-summary.json')
        }
    }
    $snapshot = @{taskId=$case.id;mode='manual';selector='Synthetic task';status=$case.status;currentStage=$case.stage;createdAtUtc='2026-10-29T00:00:00Z';agentStatuses=$agents}
    if ($case.ContainsKey('closure') -and $case.closure) { $snapshot.closure = $case.closure }
    $snapshot | ConvertTo-Json -Depth 10 | Set-Content (Join-Path $taskRoot 'task.json')
}
$labels = @{waiting_for_merge='Waiting for Merge';waiting_for_author='Waiting for Author';closed='Closed';interrupted='Interrupted'}
$before=@{}
Get-ChildItem (Join-Path $state 'tasks') -Recurse -File|ForEach-Object{$before[$_.FullName]=(Get-FileHash $_.FullName).Hash}
foreach($summary in @($true,$false)){
 $result=& $ScriptPath -Summary:$summary -IncludeCompleted -ConfigPath $configPath
 foreach ($case in $cases) {
    $item = $result.Tasks | Where-Object taskId -eq $case.id
    if ($item.status -ne $case.status -or $item.activity.displayStatus -ne $case.display) {
        throw "Summary=$summary $($case.id) expected $($case.status)/$($case.display), got $($item.status)/$($item.activity.displayStatus)"
    }
    if ($labels[$case.display] -and $item.activity.label -cne $labels[$case.display]) { throw "Incorrect label for $($case.id)" }
    if ($case.id -eq 'approved' -and $item.activity.label -ne 'fixes approved') { throw 'Approved findings no longer need input' }
    if ($item.isActive -ne ($case.display -notin @('completed','closed'))) { throw "Incorrect active flag for $($case.id)" }
    if (-not $summary -and $case.ContainsKey('health') -and $case.health -and $item.agentStatuses.health_check.status -ne $case.health) { throw 'Recovery changed the agent status' }
 }
 $p=@($result.Tasks|Where-Object taskId -eq planning)[0]
 if($p.activity.label -ne 'handoff' -or $p.status -ne 'interrupted'){throw 'A live role handoff must preserve the underlying status'}
 if(-not $p.PSObject.Properties['projectId'] -or $p.projectId -ne 'alpha'){throw "Summary=$summary lost persisted projectId"}
 if(-not $p.PSObject.Properties['projectName'] -or $p.projectName -ne 'Alpha'){throw "Summary=$summary lost configured projectName"}
 if(($result.Tasks|Where-Object taskId -eq beta).activity.hint -ne 'Review completed'){throw 'Stale start message masked role completion'}
 $legacy=@($result.Tasks|Where-Object taskId -eq legacy)[0]
 if($legacy.PSObject.Properties['projectId'] -and $legacy.projectId){throw 'Genuinely legacy task must not receive an inferred project'}
}
$active = (& $ScriptPath -Summary -ConfigPath $configPath).Tasks.taskId
if ('run-finished' -notin $active -or 'pr-wait' -notin $active -or 'manual' -in $active -or 'final' -in $active) { throw 'Active must retain merge waits and exclude closed tasks' }
foreach($file in $before.Keys){if((Get-FileHash $file).Hash -ne $before[$file]){throw "Read-only projection modified $file"}}
$planning.currentStage='checkpoint_incomplete'
$planning|ConvertTo-Json -Depth 10|Set-Content $planningFile -Encoding utf8
if(((& $ScriptPath -Summary -ConfigPath $configPath).Tasks|Where-Object taskId -eq planning).activity.label -ne 'handoff'){throw 'Orchestrator handoff missing'}
$lease.leaseId='different'
@{leases=@($lease);queuedTasks=@()}|ConvertTo-Json -Depth 10|Set-Content $config.workflow.workspaceScheduling.coordinatorStatePath -Encoding utf8
if(((& $ScriptPath -Summary -ConfigPath $configPath).Tasks|Where-Object taskId -eq planning).activity.label -eq 'handoff'){throw 'A different lease cannot mask an interruption'}
@{passed=$true;cases=@('summary project metadata','detail project metadata','genuine legacy preserved','source task files unchanged','active filter') + $cases.id;fixture=$fixture}|ConvertTo-Json
