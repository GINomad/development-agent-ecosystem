param([string]$OutputRoot=([IO.Path]::GetTempPath()))
$m=Split-Path -Parent $PSScriptRoot
$ErrorActionPreference='Stop'
$dir=Join-Path $OutputRoot ('queue-bounds-'+[guid]::NewGuid().ToString('N'))
$nested=Join-Path $dir 'tasks/outer/clone/mock'
New-Item -ItemType Directory -Path $nested -Force|Out-Null
$cfg=Get-Content "$m/config/agents.json" -Raw|ConvertFrom-Json
$cfg.runtime.stateRoot=$dir
$cfg.workflow.workspaceScheduling.coordinatorStatePath=Join-Path $dir 'workspace-coordinator.json'
$cfg|ConvertTo-Json -Depth 100|Set-Content "$dir/agents.json"
@{taskId='outer';status='completed'}|ConvertTo-Json|Set-Content "$dir/tasks/outer/task.json"
@{taskId='mock';status='queued'}|ConvertTo-Json|Set-Content "$nested/task.json"
$out=& "$m/scripts/Start-NextQueuedTask.ps1" -ConfigPath "$dir/agents.json"
if($out.Status -ne 'empty'){throw 'Nested file reached scheduler'}
@{taskId='outer';status='queued'}|ConvertTo-Json|Set-Content "$dir/tasks/outer/task.json"
@{leases=@(@{taskId='outer'})}|ConvertTo-Json -Depth 4|Set-Content "$dir/workspace-coordinator.json"
$out=& "$m/scripts/Start-NextQueuedTask.ps1" -ConfigPath "$dir/agents.json"
if($out.Status -ne 'empty'){throw 'Active lease incorrectly admitted'}
'Passed: nested task ignored, lease respected'
$id='outer'
$cfg.workflow.workspaceScheduling.workspaceRoot=Join-Path $dir 'clones'
$cfg|ConvertTo-Json -Depth 100|Set-Content "$dir/agents.json"
$selector='Synthetic approved revision'
@{taskId=$id;selector=$selector;mode='manual';repositoryIds=@('azure-planningspace-ps-excel-agent');status='created';currentStage='created';lastMessage='';updatedAtUtc='2026-01-02T00:00:00Z';createdAtUtc='2026-01-01T00:00:00Z';agentStatuses=@{}}|ConvertTo-Json|Set-Content "$dir/tasks/outer/task.json"
New-Item -ItemType Directory -Path "$dir/tasks/older" -Force|Out-Null
@{taskId='older';status='queued';createdAtUtc='2025-01-01T00:00:00Z';updatedAtUtc='2025-01-01T00:00:00Z'}|ConvertTo-Json|Set-Content "$dir/tasks/older/task.json"
@{leases=@();queuedTasks=@(@{taskId='older';runId=('d'*32);createdAtUtc='2025-01-01T00:00:00Z';queuedAtUtc='2026-01-01T00:00:00Z'});updatedAtUtc='2026-01-01T00:00:00Z'}|ConvertTo-Json -Depth 5|Set-Content "$dir/workspace-coordinator.json"
$ins="Process the explicit approved review finding 'REV-010' bound to review revision 'sha123' and artifact SHA-256 '$('b'*64)'."
$q=& "$m/scripts/Switch-TaskWorkspace.ps1" -TaskId outer -RunId ('b'*32) -ReviewResumeInstruction $ins -ConfigPath "$dir/agents.json"
if($q.Status -ne 'queued'){throw "Expected queue $($q.Status)"}
$retry=& "$m/scripts/Switch-TaskWorkspace.ps1" -TaskId outer -RunId ('c'*32) -ConfigPath "$dir/agents.json"
if ($retry.Status -ne 'queued') {throw 'Queue retry did not wait for older task'}
@{taskId='older';status='completed'}|ConvertTo-Json|Set-Content "$dir/tasks/older/task.json"
$next=(Get-Content "$m/scripts/Start-NextQueuedTask.ps1" -Raw).Replace('(Join-Path $PSScriptRoot ''AgentEcosystem.psm1'')',"'$m/scripts/AgentEcosystem.psm1'")
$next|Set-Content "$dir/Start-NextQueuedTask.ps1"
'param($TaskId,$Mode,$TaskSelector,$RepositoryIds,$Resume,$ConfigPath,$CodexHome,$TargetAgentId,$UserInstruction,$ContinueChain,$ElevatedApproved,$DashboardOwner) [pscustomobject]@{Role=$TargetAgentId;Bound=$UserInstruction;Continue=$ContinueChain}'|Set-Content "$dir/Start-DevelopmentWorkflow.ps1"
$owner=[hashtable]::Synchronized(@{taskId='previous'})
$o=& "$dir/Start-NextQueuedTask.ps1" -DashboardOwner $owner -ConfigPath "$dir/agents.json"
if ($owner.taskId -ne 'outer') {throw 'Queue did not transfer runspace ownership'}
if($o.Role -ne 'developer' -or $o.Bound -cne $ins -or !$o.Continue){throw 'Developer binding lost'}
'Passed: queued Developer instruction retained and forwarded to synthetic receiver'
