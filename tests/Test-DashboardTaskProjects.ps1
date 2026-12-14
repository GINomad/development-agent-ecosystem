param([string]$ScriptPath=(Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts/Get-AgentTasks.ps1'), [string]$RepositoryRoot=(Split-Path -Parent $PSScriptRoot), [string]$OutputRoot=(Join-Path (Split-Path -Parent $PSScriptRoot) '.test-output/task-projects'))
$ErrorActionPreference='Stop'
$fixture=Join-Path $OutputRoot ('project-projection-'+[guid]::NewGuid().ToString('N'))
$state=Join-Path $fixture 'state'
[void](New-Item -ItemType Directory -Path (Join-Path $state 'tasks') -Force)
$config=Get-Content (Join-Path $RepositoryRoot 'config/agents.json') -Raw|ConvertFrom-Json
$config.runtime.stateRoot=$state
$config.workflow.workspaceScheduling.coordinatorStatePath=Join-Path $state 'workspace-coordinator.json'
($config.projects|Where-Object id -eq 'planning-space').name='PlanningSpace'
$configPath=Join-Path $fixture 'agents.json'
$config|ConvertTo-Json -Depth 100|Set-Content $configPath -Encoding utf8
foreach($case in @(@{id='planning';project='planning-space'},@{id='lss';project='lss'},@{id='legacy';project=$null})){
 $taskRoot=Join-Path $state ('tasks/'+$case.id)
 [void](New-Item -ItemType Directory -Path $taskRoot -Force)
 $task=[ordered]@{taskId=$case.id;selector='Synthetic task';mode='manual';repositoryIds=@('azure-planningspace-ps-excel-agent');status='created';createdAtUtc='2026-10-29T00:00:00Z';updatedAtUtc='2026-10-29T00:00:00Z';agentStatuses=@{}}
 if($case.project){$task.projectId=$case.project}
 $task|ConvertTo-Json -Depth 10|Set-Content (Join-Path $taskRoot 'task.json') -Encoding utf8
}
$lease=@{taskId='planning';runId='run1';leaseId='lease1';lifecycle='active';acquiredAtUtc=[datetime]::UtcNow.ToString('o');heartbeatAtUtc=[datetime]::UtcNow.ToString('o')}
@{leases=@($lease);queuedTasks=@()}|ConvertTo-Json -Depth 10|Set-Content $config.workflow.workspaceScheduling.coordinatorStatePath -Encoding utf8
$planningFile=Join-Path $state 'tasks/planning/task.json'
$planning=Get-Content $planningFile -Raw|ConvertFrom-Json
$planning.status='interrupted'
$planning|Add-Member -NotePropertyMembers @{currentStage='targeted_agent_completed';executionRunId='run1';workspaceLeaseId='lease1'}
$planning|ConvertTo-Json -Depth 10|Set-Content $planningFile -Encoding utf8
$finishedFile=Join-Path $state 'tasks/lss/task.json'
$finished=Get-Content $finishedFile -Raw|ConvertFrom-Json
$finished.status='running'
$finished|Add-Member -NotePropertyMembers @{currentStage='reviewer-completed';lastMessage='Reviewer started';lastAgentMessage='Review completed'}
$finished|ConvertTo-Json -Depth 10|Set-Content $finishedFile -Encoding utf8
$before=@{}
Get-ChildItem (Join-Path $state 'tasks') -Recurse -File|ForEach-Object{$before[$_.FullName]=(Get-FileHash $_.FullName).Hash}
foreach($summary in @($true,$false)){
 $result=& $ScriptPath -Summary:$summary -IncludeCompleted -ConfigPath $configPath
 $p=@($result.Tasks|Where-Object taskId -eq planning)[0]
 if($p.activity.label -ne 'handoff' -or $p.status -ne 'interrupted'){throw 'A live role handoff must preserve the underlying status'}
 if(-not $p.PSObject.Properties['projectId'] -or $p.projectId -ne 'planning-space'){throw "Summary=$summary lost persisted projectId"}
 if(-not $p.PSObject.Properties['projectName'] -or $p.projectName -ne 'PlanningSpace'){throw "Summary=$summary lost configured projectName"}
 if(($result.Tasks|Where-Object taskId -eq lss).activity.hint -ne 'Review completed'){throw 'Stale start message masked role completion'}
 $legacy=@($result.Tasks|Where-Object taskId -eq legacy)[0]
 if($legacy.PSObject.Properties['projectId'] -and $legacy.projectId){throw 'Genuinely legacy task must not receive an inferred project'}
}
foreach($file in $before.Keys){if((Get-FileHash $file).Hash -ne $before[$file]){throw "Read-only projection modified $file"}}
$planning.currentStage='checkpoint_incomplete'
$planning|ConvertTo-Json -Depth 10|Set-Content $planningFile -Encoding utf8
if(((& $ScriptPath -Summary -ConfigPath $configPath).Tasks|Where-Object taskId -eq planning).activity.label -ne 'handoff'){throw 'Orchestrator handoff missing'}
$lease.leaseId='different'
@{leases=@($lease);queuedTasks=@()}|ConvertTo-Json -Depth 10|Set-Content $config.workflow.workspaceScheduling.coordinatorStatePath -Encoding utf8
if(((& $ScriptPath -Summary -ConfigPath $configPath).Tasks|Where-Object taskId -eq planning).activity.label -eq 'handoff'){throw 'A different lease cannot mask an interruption'}
@{passed=$true;cases=@('summary project metadata','detail project metadata','genuine legacy preserved','source task files unchanged');fixture=$fixture}|ConvertTo-Json
