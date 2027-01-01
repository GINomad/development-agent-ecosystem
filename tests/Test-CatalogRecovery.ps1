#Requires -Version 7.0
param([Parameter(Mandatory)][string]$OutputRoot)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$scripts=Join-Path (Split-Path $PSScriptRoot) 'scripts'
Import-Module "$scripts/AgentEcosystem.psm1" -Force
. "$scripts/TaskOwnership.ps1"
. "$scripts/CatalogRecovery.ps1"
. "$scripts/McpKnowledge.ps1"
$dir=Join-Path $OutputRoot ([guid]::NewGuid().ToString('N').Substring(0,8))
$profile=Get-Content "$scripts/../config/agents.json" -Raw | ConvertFrom-Json
$state=$profile.runtime.stateRoot=Join-Path $dir 'state'
$profile.knowledge.storageMode='obsidian'
$profile.knowledge.wiki.outputRoot=Join-Path $dir 'wiki'
$leases=$profile.workflow.workspaceScheduling.coordinatorStatePath=Join-Path $dir 'leases.json'
$id='sample-catalog'
$ctx=@{TaskId=$id;ConfigPath=(Join-Path $dir 'config.json');CodexHome=$dir}
Save-Ownership $ctx.ConfigPath $profile
$settings=Get-EcosystemConfig -ConfigPath $ctx.ConfigPath -CodexHome $dir
$folder=Join-Path $state "tasks/$id"
$taskFile=Join-Path $folder 'task.json'
$ownerPath=Get-OwnershipPath $state $id
Save-Ownership $ownerPath @{owner='ecosystem';status='running';workerPid=$PID;workerStart=[string](Get-Process -Id $PID).StartTime.ToUniversalTime().Ticks
    version=1;active=@{action='resume';target='orchestrator'};pending=@()}
$reason='Source revision changed. Publish the current knowledge library before reading knowledge.'
$failurePath=Join-Path $folder 'agent-failure-sample.json'
$signature='b'*64
$stamp=[datetime]::UtcNow
$failure=@{taskId=$id;agentId='orchestrator';executionAgentId='orchestrator';executionRunId='parent-run';executionAttemptId='parent-attempt'
    disposition='active';failureSignature=$signature;summary=$reason;occurredAtUtc=$stamp
    diagnostic=(@{scriptName='McpKnowledge.ps1';scriptStackTrace='Get-McpVaultSnapshot, New-McpSession.ps1'}|ConvertTo-Json)}
Save-Ownership $failurePath $failure
$task=@{taskId=$id;status='interrupted';revision=1;mode='manual';selector='sample';repositoryIds=@('alpha-demo-editor')
    updatedAtUtc=$stamp;workflowAttemptAgentId='developer';currentStage='health_recovery';agentStatuses=@{
        orchestrator=@{status='failed';message=$reason};health_check=@{status='failed';message='Independent coverage is incomplete.'}
        developer=@{status='running';updatedAtUtc=$stamp.AddSeconds(-1)};knowledge_keeper=@{status='pending'}}}
Save-Ownership $taskFile $task
$route=Join-Path $folder 'health-repair-routing.json'
$result=Join-Path $folder 'health-recovery-result.json'
Save-Ownership $route @{taskId=$id;failureSignature=$signature;sourceAgentId='orchestrator';status='pending';failurePath=$failurePath
    recoveryResultPath=$result;targetAgentId='knowledge_keeper';repairOwner='knowledge_keeper'}
$diagnosis=@{status='blocked';failureSignature=$signature;routeAgentId='knowledge_keeper';repairOwner='knowledge_keeper';requiresUserInput=$false}
Save-Ownership $result $diagnosis
$log=Join-Path $folder 'health-recovery-attempts.jsonl'
$records=@(
    @{type='recovery-started';attemptId='attempt';taskRevision=1;failureSignature=$signature;timestampUtc=$stamp}
    @{type='recovery-completed';attemptId='attempt';failureSignature=$signature;timestampUtc=$stamp;status='blocked';resultPath=$result}
    @{type='recovery-followup-failed';attemptId='attempt';failureSignature=$signature;ecosystemRepairStatus='blocked';error=$task.agentStatuses.health_check.message}
)
$records|ForEach-Object {$_|ConvertTo-Json -Compress}|Set-Content $log
$events=@(
    @{type='agent-failure';actor='orchestrator';taskId=$id;artifact=$failurePath;evidence=@('execution-run:parent-run','execution-attempt:parent-attempt')}
    @{type='workflow-status';actor='health_check';taskId=$id;artifact=$route;targetAgentId='knowledge_keeper';evidence=@($failurePath,$result)}
)
$events|ForEach-Object { $_.eventId=[guid]::NewGuid().ToString('N');$_.timestampUtc=$stamp;$_|ConvertTo-Json -Compress }|Set-Content "$folder/task-ledger.jsonl"
if (!(Get-CatalogDelegation $folder $task)) {throw 'Legacy routing incident not recognized.'}
$task.revision++
if (Get-CatalogDelegation $folder $task) {throw 'Different revision accepted.'}
$task.revision--
$diagnosis.requiresUserInput=$true
Save-Ownership $result $diagnosis
if (Get-CatalogDelegation $folder $task) {throw 'Human decision bypassed.'}
$diagnosis.requiresUserInput=$false
Save-Ownership $result $diagnosis
$task.agentStatuses.developer.updatedAtUtc=$stamp.AddSeconds(1)
if (Get-CatalogDelegation $folder $task) {throw 'Newer child attempt ignored.'}
$task=Read-Ownership $taskFile
$indexPath=Join-Path $state 'knowledge-catalog/index.json'
Save-Ownership $indexPath @{schemaVersion='1.0';generatedAtUtc=$stamp;entries=@();categories=@();tags=@();coverage=@{}}
& "$scripts/Export-ObsidianVault.ps1" -ConfigPath $ctx.ConfigPath -CodexHome $dir | Out-Null
$original=[IO.File]::ReadAllBytes($indexPath)
[IO.File]::AppendAllText($indexPath,' ')
$denied=$false
try { Confirm-CatalogRecovery $folder $task $ownerPath $ctx $settings ('c'*40) | Out-Null }
catch { $denied=$_.Exception.Message -ceq $reason }
if (!$denied) { throw 'Stale publication passed.' }
$lock=Join-Path $state 'knowledge-catalog/publication.lock'
$writer=[IO.File]::Open($lock,'OpenOrCreate','ReadWrite','None')
$reader=[powershell]::Create()
try {
    [void]$reader.AddScript({
        param($scripts,$settings,$dir)
        $ErrorActionPreference='Stop'
        Import-Module "$scripts/AgentEcosystem.psm1" -Force
        . "$scripts/McpKnowledge.ps1"
        Get-McpVaultSnapshot -Config $settings -CodexHome $dir
    }).AddArgument($scripts).AddArgument($settings).AddArgument($dir)
    $read=$reader.BeginInvoke()
    Start-Sleep -Milliseconds 500
    if ($read.IsCompleted) {throw 'Concurrent reader crossed the publication lock.'}
    [IO.File]::WriteAllBytes($indexPath,$original)
    $writer.Dispose()
    if (!$read.AsyncWaitHandle.WaitOne(10000) -or !$reader.EndInvoke($read)[0].catalogHash) {throw 'Catalog reader did not recover.'}
} finally { $writer.Dispose();$reader.Dispose() }
Save-Ownership $leases @{leases=@(@{taskId=$id})}
if (Confirm-CatalogRecovery $folder $task $ownerPath $ctx $settings ('c'*40)) {throw 'Lease ignored.'}
Save-Ownership $leases @{leases=@()}
$proof=Confirm-CatalogRecovery $folder $task $ownerPath $ctx $settings ('c'*40)
$after=Read-Ownership $taskFile
if (!$proof -or (Read-Ownership $proof.RecoveryEvidencePath).failureSignature -ne $signature -or
    $after.agentStatuses.health_check.status -ne 'completed' -or $after.agentStatuses.orchestrator.status -ne 'failed' -or
    $after.agentStatuses.knowledge_keeper.status -ne 'pending' -or (Read-Ownership $result).status -ne 'blocked') {throw 'Unexpected repair scope.'}
$records[0,1]|ForEach-Object {$_|ConvertTo-Json -Compress}|Set-Content $log
$task.currentStage='health_repair_routed'
$task.agentStatuses.health_check.status='pending'
if (!(Get-CatalogDelegation $folder $task)) {throw 'Pending catalog validation was lost.'}
'Catalog recovery passed.'
