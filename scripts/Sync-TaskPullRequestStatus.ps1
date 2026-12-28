[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9._-]+$')][string] $TaskId,
    [Parameter(Mandatory)][string] $RepositoryId,
    [string] $PullRequestsJsonPath,
    [switch] $DoNotStartKnowledgeUpdate,
    [string] $ConfigPath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'config\agents.json'),
    [string] $CodexHome
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'AgentEcosystem.psm1') -Force

function ConvertTo-PullRequestList {
    param($Value)
    if ($null -eq $Value) { return @() }
    if ($Value -is [array]) { return @($Value.GetEnumerator()) }
    return @($Value)
}

function Test-UnfinalizedDelivery($Task, $TaskRoot, $RepositoryId) {
    # A completed run is eligible only when delivery finished and final
    # publication is still outstanding. Never infer authority from a UI badge.
    if (-not $Task.PSObject.Properties['currentStage'] -or $Task.currentStage -notin @('completed','awaiting_pull_request') -or
        ($Task.PSObject.Properties['closure'] -and $Task.closure) -or
        ($Task.PSObject.Properties['workflowProcessId'] -and $Task.workflowProcessId) -or
        -not $Task.PSObject.Properties['repositoryIds'] -or $RepositoryId -notin @($Task.repositoryIds) -or
        -not $Task.PSObject.Properties['agentStatuses'] -or -not $Task.agentStatuses) { return $false }
    $agents = $Task.agentStatuses
    if (@($agents.PSObject.Properties | Where-Object { $_.Value.status -eq 'running' }).Count) { return $false }
    foreach ($id in 'requirements_analyst','developer','reviewer','review_verifier') {
        if (-not $agents.PSObject.Properties[$id] -or $agents.$id.status -notin @('completed','skipped')) { return $false }
    }
    if (-not $agents.PSObject.Properties['pipeline_monitor'] -or $agents.pipeline_monitor.status -ne 'completed' -or
        -not $agents.PSObject.Properties['knowledge_keeper'] -or $agents.knowledge_keeper.status -notin @('pending','skipped','completed')) { return $false }
    # Partial curation also marks the keeper completed, but produces no final summary.
    $summary = Join-Path $TaskRoot 'task-summary.json'
    if (Test-Path -LiteralPath $summary -PathType Leaf) {
        if (-not $Task.PSObject.Properties['reopenedAtUtc'] -or -not $Task.reopenedAtUtc -or
            (Get-Item -LiteralPath $summary).LastWriteTimeUtc -ge ([datetime]$Task.reopenedAtUtc).ToUniversalTime()) { return $false }
    }
    return $true
}

$config = Get-EcosystemConfig -ConfigPath $ConfigPath -CodexHome $CodexHome
if (-not [bool]$config.pipeline.pullRequests.enabled) { return [pscustomobject]@{ Status='disabled'; TaskId=$TaskId } }
$repository = @($config.repositories | Where-Object { [string]$_.id -eq $RepositoryId -and [bool]$_.enabled }) | Select-Object -First 1
if (-not $repository -or $repository.provider -notin @('azure-devops','github','gitlab','json-feed')) { throw "Enabled remote repository '$RepositoryId' was not found." }
$taskRoot = Join-Path (Get-EcosystemStateRoot -Config $config -CodexHome $CodexHome) "tasks\$TaskId"
$taskPath = Join-Path $taskRoot 'task.json'
$task = Read-TaskStateWithRetry -Path $taskPath -MissingMessage "Task '$TaskId' was not found."
if ($task.PSObject.Properties['closure'] -and [string]$task.closure.status -in @('knowledge-update-pending','completed')) { return [pscustomobject]@{ Status=[string]$task.closure.status; TaskId=$TaskId } }
$finishedRun = $task.status -eq 'completed'
if ($task.status -in @('waiting_for_input','held','review_pending','failed') -or
    ($finishedRun -and -not (Test-UnfinalizedDelivery $task $taskRoot $RepositoryId))) {
    return [pscustomobject]@{ Status='task-gated'; TaskId=$TaskId; Gate=[string]$task.status }
}

$deliveryPath = Join-Path $taskRoot 'delivery-result.json'
$pipelinePath = Join-Path $taskRoot 'pipeline-result.json'
$delivery = if (Test-Path -LiteralPath $deliveryPath -PathType Leaf) { Get-Content -LiteralPath $deliveryPath -Raw -Encoding UTF8 | ConvertFrom-Json } else { $null }
$pipeline = if (Test-Path -LiteralPath $pipelinePath -PathType Leaf) { Get-Content -LiteralPath $pipelinePath -Raw -Encoding UTF8 | ConvertFrom-Json } else { $null }
if ($finishedRun -and (-not $pipeline -or -not $delivery -or $delivery.commit -notmatch '^[a-f0-9]{40}$' -or
    ($delivery.PSObject.Properties['taskId'] -and $delivery.taskId -ne $TaskId) -or
    ($pipeline.PSObject.Properties['taskId'] -and $pipeline.taskId -ne $TaskId))) {
    return [pscustomobject]@{ Status='stale-exact-sha'; TaskId=$TaskId }
}
$ledgerPath = Join-Path $taskRoot 'task-ledger.jsonl'
$ledgerEvents = if (Test-Path -LiteralPath $ledgerPath -PathType Leaf) { @(Get-Content -LiteralPath $ledgerPath -Encoding UTF8 | Where-Object { $_ } | ForEach-Object { try { $_ | ConvertFrom-Json } catch { } }) } else { @() }
$revisionStartUtc = if ($task.PSObject.Properties['reopenedAtUtc'] -and $task.reopenedAtUtc) { [DateTime]::Parse([string]$task.reopenedAtUtc).ToUniversalTime() } else { [DateTime]::MinValue }
$currentRevisionDeveloperOutcomes = @($ledgerEvents | Where-Object {
    if ([string]$_.type -ne 'agent-result' -or [string]$_.actor -ne 'developer') { return $false }
    [DateTime]::Parse([string]$_.timestampUtc).ToUniversalTime() -ge $revisionStartUtc
})
$latestDeveloperOutcome = @($currentRevisionDeveloperOutcomes | Sort-Object timestampUtc -Descending | Select-Object -First 1)
if ($task.PSObject.Properties['reopenedAtUtc'] -and -not $latestDeveloperOutcome.Count) {
    return [pscustomobject]@{ Status='awaiting-current-revision-delivery'; TaskId=$TaskId; Revision=if ($task.PSObject.Properties['revision']) { [int]$task.revision } else { 1 } }
}
if ($latestDeveloperOutcome.Count) {
    $expectedCommitEvidence = @($latestDeveloperOutcome[0].evidence | Where-Object { [string]$_ -match '^commit:[0-9a-fA-F]{40}$' } | Select-Object -First 1)
    if ($expectedCommitEvidence.Count) {
        $expectedCommit = ([string]$expectedCommitEvidence[0]).Substring('commit:'.Length)
        $deliveryCommit = if ($delivery -and $delivery.PSObject.Properties['commit']) { [string]$delivery.commit } else { '' }
        $pipelineCommit = if ($pipeline -and $pipeline.PSObject.Properties['commit']) { [string]$pipeline.commit } else { '' }
        if ($deliveryCommit -ne $expectedCommit -or $pipelineCommit -ne $expectedCommit -or [string]$pipeline.overallResult -ne 'succeeded') {
            return [pscustomobject]@{ Status='stale-exact-sha'; TaskId=$TaskId; ExpectedCommit=$expectedCommit; DeliveryCommit=$deliveryCommit; PipelineCommit=$pipelineCommit }
        }
    }
}
# Do not let a retained pipeline from an earlier delivery displace active work.
$waiting = $task.status -eq 'interrupted' -and $task.currentStage -eq 'awaiting_pull_request'
$monitor = $DoNotStartKnowledgeUpdate -and $task.status -eq 'running' -and $task.agentStatuses.pipeline_monitor.status -eq 'running' -and
    -not @($task.agentStatuses.PSObject.Properties | Where-Object { $_.Name -ne 'pipeline_monitor' -and $_.Value.status -eq 'running' }).Count
if (-not ($waiting -or $finishedRun -or $monitor -or ($DoNotStartKnowledgeUpdate -and $task.status -eq 'created'))) {
    return [pscustomobject]@{ Status='task-gated'; TaskId=$TaskId; Gate=[string]$task.status }
}
if ($pipeline -and $delivery -and ($pipeline.overallResult -ne 'succeeded' -or $pipeline.commit -ne $delivery.commit -or
    $pipeline.repositoryId -ne $RepositoryId -or $delivery.repositoryId -ne $RepositoryId -or ($pipeline.branch -replace '^refs/heads/','') -cne ($delivery.branch -replace '^refs/heads/',''))) {
    return [pscustomobject]@{ Status='stale-exact-sha'; TaskId=$TaskId }
}
$branch = $null
if ($delivery) { $branch = [string]$delivery.branch }
elseif ($pipeline) { $branch = [string]$pipeline.branch }
    if ([string]::IsNullOrWhiteSpace($branch)) { throw 'A delivered working branch is required before PR synchronization.' }
$sourceRef = 'refs/heads/' + ($branch -replace '^refs/heads/','')

if ($PullRequestsJsonPath) {
    $parsedPullRequests = Get-Content -LiteralPath $PullRequestsJsonPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $pullRequests = @(ConvertTo-PullRequestList -Value $parsedPullRequests)
}
elseif($repository.provider -ne 'azure-devops'){
    $adapterRoot=Join-Path (Split-Path -Parent $PSScriptRoot) 'plugins/development-agent-ecosystem/skills/azure-pr-review-monitor/scripts'
    . (Join-Path $adapterRoot 'agent_config.ps1')
    . (Join-Path $adapterRoot 'providers/provider_dispatch.ps1')
    $profile=Get-AgentCredentialProfile -Config $config -Repository $repository
    $short=$sourceRef.Substring(11)
    $expected=if($pipeline){$pipeline.commit}elseif($delivery){$delivery.commit}else{throw 'Missing delivery revision.'}
    if($repository.provider -eq 'github'){
        $descriptor=Get-RepositoryDescriptor -Url $repository.url
        $list=Invoke-GitHubJson -Profile $profile -Arguments @('pr','list','--repo',(Get-GitHubRepositorySpec $descriptor),'--state','all','--head',$short,'--limit','100','--json','number,title,state,url,headRefName,headRefOid,isCrossRepository,createdAt')
        $rows=@(foreach($row in $list){
            if($row.isCrossRepository){continue}
            [pscustomobject]@{sourceBranch=$row.headRefName;sourceCommit=$row.headRefOid;id=$row.number;title=$row.title;url=$row.url;status=$row.state;createdAtUtc=$row.createdAt}
        })
    }else{
        $rows=@(Get-ReviewAdapterPage $repository $profile 1 0 $short)
    }
    $pullRequests=@(foreach($row in $rows){
        if($row.sourceBranch -cne $short -or $row.sourceCommit -ine $expected -or ($row.PSObject.Properties['fork'] -and $row.fork)){continue}
        if(([uri]$row.url).Scheme -ne 'https' -or ([uri]$row.url).Authority -ine ([uri]$repository.url).Authority -or ([uri]$row.url).UserInfo){throw 'Invalid pull request link.'}
        $state=switch($row.status){'open'{'active'} 'merged'{'completed'} 'closed'{'abandoned'} default{throw 'Unknown pull request state.'}}
        [pscustomobject]@{sourceRefName=$sourceRef;pullRequestId=[int]$row.id;status=$state;title=$row.title;url=$row.url;creationDate=$row.createdAtUtc}
    })
}
else {
    $credential = @($config.credentialProfiles | Where-Object { [string]$_.id -eq [string]$repository.credentialProfile }) | Select-Object -First 1
    $azPath = [string]$credential.cliPath
    if (-not (Test-Path -LiteralPath $azPath -PathType Leaf)) { throw "Azure CLI was not found: $azPath" }
    $previous = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $json = @(& $azPath repos pr list --organization ([string]$repository.organizationUrl) --project ([string]$repository.project) --repository ([string]$repository.repository) --source-branch $sourceRef --status all --top 25 --only-show-errors --output json 2>&1 | ForEach-Object { [string]$_ })
        $exitCode = [int]$LASTEXITCODE
    }
    finally { $ErrorActionPreference = $previous }
    if ($exitCode -ne 0) { throw "Azure PR query failed with exit code $exitCode. $(@($json | Select-Object -Last 8) -join ' ')" }
    $parsedPullRequests = ($json -join [Environment]::NewLine) | ConvertFrom-Json
    $pullRequests = @(ConvertTo-PullRequestList -Value $parsedPullRequests)
}
$matching = @($pullRequests | Where-Object {
    $sourceProperty = $_.PSObject.Properties['sourceRefName']
    $sourceProperty -and [string]$sourceProperty.Value -ceq $sourceRef
} | Sort-Object {
    $creationProperty = $_.PSObject.Properties['creationDate']
    if ($creationProperty -and $creationProperty.Value) { [datetime]::Parse([string]$creationProperty.Value) } else { [datetime]::MinValue }
} -Descending)
$pr = $matching | Select-Object -First 1
$status = if ($pr) { ([string]$pr.status).ToLowerInvariant() } else { 'not-created' }
if ($pr -and $repository.provider -eq 'azure-devops' -and $pipeline -and $delivery) {
    # Branch names can be reused. Do not select an older merged PR when the
    # newest PR for this branch points at a different source commit.
    $sourceCommit = if ($pr.PSObject.Properties['lastMergeSourceCommit'] -and $pr.lastMergeSourceCommit) { [string]$pr.lastMergeSourceCommit.commitId }
    if (($sourceCommit -and $sourceCommit -ne $delivery.commit) -or
        ($status -in $config.pipeline.pullRequests.completedStatuses -and -not $sourceCommit)) {
        return [pscustomobject]@{ Status='stale-exact-sha'; TaskId=$TaskId }
    }
}
if ($finishedRun) {
    # Restore the normal wait once, even if the first poll already found a
    # merge. The normal closure and abandoned-PR paths retain all their guards.
    $transition = & (Join-Path $PSScriptRoot 'Set-AgentTaskStatus.ps1') -ExpectedTaskState $task -TaskId $TaskId -Status interrupted -Stage awaiting_pull_request -Message 'Delivery succeeded. Restored PR monitoring before final knowledge publication.' -ClearProcessId -ConfigPath $ConfigPath -CodexHome $CodexHome
    if ($transition.Status -eq 'task-changed') { return $transition }
    $task = Read-TaskStateWithRetry -Path $taskPath
    if ($task.status -ne 'interrupted' -or $task.currentStage -ne 'awaiting_pull_request' -or
        [datetimeoffset]$task.updatedAtUtc -ne [datetimeoffset]$transition.UpdatedAtUtc) {
        return [pscustomobject]@{ Status='task-changed'; TaskId=$TaskId }
    }
    $waiting = $true
}
$result = [ordered]@{
    taskId=$TaskId; repositoryId=$RepositoryId; branch=$branch; sourceRefName=$sourceRef; status=$status
    pullRequestId=if ($pr) { [int]$pr.pullRequestId } else { $null }
    title=if ($pr) { [string]$pr.title } else { $null }
    url=if ($pr -and $pr.PSObject.Properties['url']) { [string]$pr.url } else { $null }
    createdBy=if ($pr -and $pr.PSObject.Properties['createdBy']) { [string]$pr.createdBy.displayName } else { $null }
    syncedAtUtc=[DateTime]::UtcNow.ToString('o')
}
$resultPath = Join-Path $taskRoot 'pull-request-status.json'
$previousStatus = $null
if (Test-Path -LiteralPath $resultPath -PathType Leaf) { try { $previousStatus = [string](Get-Content -LiteralPath $resultPath -Raw -Encoding UTF8 | ConvertFrom-Json).status } catch {} }
# The remote call may outlive the task run. Never hold the task lock across
# network I/O or role dispatch. Check the same snapshot inside each mutation.
$published = Invoke-EcosystemFileLock -LockPath (Join-Path $taskRoot 'task-state.lock') -TimeoutSeconds 30 -Action {
    $current = Read-TaskStateWithRetry -Path $taskPath
    if (-not (Test-TaskTransitionSnapshot -Expected $task -Current $current)) { return $false }
    Write-Utf8NoBomAtomic -Path $resultPath -Content (($result | ConvertTo-Json -Depth 8) + [Environment]::NewLine)
    return $true
}
if (-not $published) { return [pscustomobject]@{ Status='task-changed'; TaskId=$TaskId } }
if ($previousStatus -ne $status) {
    & (Join-Path $PSScriptRoot 'Add-TaskEvent.ps1') -TaskId $TaskId -Actor pipeline_monitor -Type pr-status -Summary "Pull request status for '$branch' changed to '$status'." -Artifact $resultPath -Evidence @("pr:$($result.pullRequestId)") -TargetAgentId orchestrator -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
}

if ($status -in @($config.pipeline.pullRequests.completedStatuses)) {
    $reason = "Remote pull request $($result.pullRequestId) completed for $branch."
    $closure = & (Join-Path $PSScriptRoot 'Request-TaskClosure.ps1') -TaskId $TaskId -Reason $reason -Kind pr-completed -ExpectedTaskState $task -ConfigPath $ConfigPath -CodexHome $CodexHome
    if ($closure.Status -eq 'task-changed') { return $closure }
    if (-not $DoNotStartKnowledgeUpdate) {
        $workflowParameters = @{
            Mode=[string]$task.mode; TaskSelector=[string]$task.selector; TaskId=$TaskId; RepositoryIds=@($task.repositoryIds)
            UserInstruction='The task PR completed. Run only Orchestrator to validate the terminal evidence and route the final publication command to Knowledge Keeper.'
            Resume=$true; TargetAgentId='orchestrator'; ElevatedApproved=$true; ConfigPath=$ConfigPath; CodexHome=$CodexHome
        }
        & (Join-Path $PSScriptRoot 'Start-DevelopmentWorkflow.ps1') @workflowParameters | Out-Null
    }
    return [pscustomobject]@{ Status='completion-requested'; Result=[pscustomobject]$result; Closure=$closure; ResultPath=$resultPath }
}
if ($status -in @($config.pipeline.pullRequests.abandonedStatuses)) {
    $prOptions = @(
        ('Reopen pull request {0} and continue monitoring it.' -f $result.pullRequestId)
        ('Provide the ID of a replacement pull request for {0}.' -f $branch)
        'Confirm that the task should be closed manually without a completed pull request.'
    )
    $prQuestion = ('Pull request {0} for {1} was abandoned. Choose how delivery should continue.' -f $result.pullRequestId, $branch)
    $question = & (Join-Path $PSScriptRoot 'Open-AgentQuestion.ps1') -ExpectedTaskState $task -TaskId $TaskId -AgentId pipeline_monitor -Question $prQuestion -Reason 'An abandoned pull request cannot prove that the reviewed commit was merged, and only a human can choose the intended delivery path.' -Options $prOptions -RecommendedOption $prOptions[0] -RecommendationRationale 'Reopening the original pull request preserves its review history and exact branch-to-commit traceability.' -Evidence @($resultPath) -ConfigPath $ConfigPath -CodexHome $CodexHome
    if ($question.PSObject.Properties['Status'] -and $question.Status -eq 'task-changed') { return $question }
    return [pscustomobject]@{ Status='waiting-for-input'; Result=[pscustomobject]$result; ResultPath=$resultPath }
}
if (-not $waiting) {
    $transition = & (Join-Path $PSScriptRoot 'Set-AgentTaskStatus.ps1') -ExpectedTaskState $task -TaskId $TaskId -Status interrupted -Stage awaiting_pull_request -Message "Build succeeded; waiting for the task PR on '$branch' to complete." -ClearProcessId -ConfigPath $ConfigPath -CodexHome $CodexHome
    if ($transition.Status -eq 'task-changed') { return $transition }
}
[pscustomobject]@{ Status='waiting'; Result=[pscustomobject]$result; ResultPath=$resultPath }
