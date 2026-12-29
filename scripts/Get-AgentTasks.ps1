[CmdletBinding()]
param(
    [ValidatePattern('^[A-Za-z0-9._-]+$')][string] $TaskId,
    [switch] $IncludeCompleted,
    # The task-list endpoint renders only card fields.  Keeping the expensive
    # event/artifact projection opt-in prevents one large historical task from
    # delaying every card until its details have been selected.
    [switch] $Summary,
    [int] $EventLimit = 200,
    [string] $ConfigPath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'config\agents.json'),
    [string] $CodexHome
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'AgentEcosystem.psm1') -Force
. (Join-Path $PSScriptRoot 'TaskOwnership.ps1')
$config = Get-EcosystemConfig -ConfigPath $ConfigPath -CodexHome $CodexHome
$tasksRoot = Join-Path (Get-EcosystemStateRoot -Config $config -CodexHome $CodexHome) 'tasks'
$activeDisplayStatuses = @('created','queued','running','waiting_for_author','waiting_for_merge','handoff','held','review_pending','interrupted')
$agentIds = @(Get-EcosystemWorkflowAgents -Config $config | ForEach-Object { [string]$_.id })
$items = [Collections.Generic.List[object]]::new()
$capacity = [int]$config.workflow.workspaceScheduling.maxActiveTasks
$coordinatorPath = Resolve-EcosystemPath -Value ([string]$config.workflow.workspaceScheduling.coordinatorStatePath) -Config $config -CodexHome $CodexHome
$coordinator = if (Test-Path -LiteralPath $coordinatorPath -PathType Leaf) { try { Get-Content -LiteralPath $coordinatorPath -Raw -Encoding UTF8 | ConvertFrom-Json } catch { $null } } else { $null }
$coordinatorLeases = @(if ($coordinator -and $coordinator.PSObject.Properties['leases']) { $coordinator.leases })

function Format-TaskTime($Value) {
    if ($Value -is [datetime]) { return $Value.ToUniversalTime().ToString('o') }
    return [string]$Value
}

# A generic "completed" can mean that the run ended before the PR was merged.
# Only infer a merge wait for a finished delivery with matching build evidence.
function Get-CompletedRunDisplayStatus($Task, $Root) {
    if (-not $Task.PSObject.Properties['agentStatuses'] -or -not $Task.agentStatuses) { return 'completed' }
    $agents = $Task.agentStatuses
    foreach ($id in @('requirements_analyst','developer','reviewer','review_verifier','pipeline_monitor')) {
        if (-not $agents.PSObject.Properties[$id] -or $agents.$id.status -notin @('completed','skipped')) { return 'completed' }
    }
    $keeper = if ($agents.PSObject.Properties['knowledge_keeper']) { [string]$agents.knowledge_keeper.status }
    if ($keeper -eq 'completed') {
        # A partial Knowledge Keeper run also records a completed agent.
        try {
            $summary = Get-Content -LiteralPath (Join-Path $Root 'task-summary.json') -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($summary.taskId -eq $Task.taskId -and $summary.status -eq 'completed') { return 'closed' }
        } catch { }
    }
    if ($agents.pipeline_monitor.status -ne 'completed' -or $keeper -in @('failed','running','waiting') -or -not $config.pipeline.pullRequests.enabled) { return 'completed' }
    try {
        $pipeline = Get-Content -LiteralPath (Join-Path $Root 'pipeline-result.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        $delivery = Get-Content -LiteralPath (Join-Path $Root 'delivery-result.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($pipeline.overallResult -ne 'succeeded' -or -not $pipeline.commit -or $pipeline.commit -ne $delivery.commit -or
            $pipeline.repositoryId -ne $delivery.repositoryId -or ($pipeline.branch -replace '^refs/heads/','') -cne ($delivery.branch -replace '^refs/heads/','')) { return 'completed' }
        $prPath = Join-Path $Root 'pull-request-status.json'
        if (Test-Path -LiteralPath $prPath) {
            $pr = Get-Content -LiteralPath $prPath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($pr.status -in $config.pipeline.pullRequests.completedStatuses) { return 'handoff' }
            if ($pr.status -in $config.pipeline.pullRequests.abandonedStatuses) { return 'waiting_for_author' }
        }
        return 'waiting_for_merge'
    } catch { return 'completed' }
}

function Get-StoppedRunDisplayStatus($Task, $Stage, $Root) {
    if ($Stage -in @('health_check','health_recovery') -and $Task.PSObject.Properties['agentStatuses'] -and
        $Task.agentStatuses -and $Task.agentStatuses.PSObject.Properties['health_check'] -and $Task.agentStatuses.health_check.status -eq 'running') {
        return 'running'
    }
    if ($Stage -in @('health_repair_routed','health_recovered','pipeline_remediation_pending','pipeline_remediation_routed',
            'pipeline_authority_handoff','orchestration_routed','stale_failure_reconciled','os_policy_compatibility_ready')) {
        return 'handoff'
    }
    if ($Stage -eq 'pipeline_non_success') {
        # A targeted monitor can replace the routing stage before Developer starts.
        try {
            $pipeline = Get-Content -LiteralPath (Join-Path $Root 'pipeline-result.json') -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($pipeline.overallResult -eq 'non-success' -and $pipeline.remediation.status -eq 'pending' -and
                $pipeline.remediation.targetAgentId -eq 'developer') { return 'handoff' }
        } catch { return 'interrupted' }
    }
    if ($Stage -like 'reopened_from_*' -or $Stage -in @('stopped_by_user','input_received','partial_knowledge_published','targeted_agent_completed','checkpoint_incomplete')) {
        return 'held'
    }
    return 'interrupted'
}

# A dashboard projection must not grant permission to start work. Use the
# persisted status for actions, and the activity label for display only.
function Get-TaskActivity($Task, $Scheduler, $Root) {
    $status=[string]$Task.status
    $stage=if ($Task.PSObject.Properties['currentStage']) { [string]$Task.currentStage }
    $activity=[ordered]@{ displayStatus=$status; label=$status; hint=''; pendingDecisions=$null; approvedFixes=0; leaseStale=$false }
    $grace=[int]$config.workflow.workspaceScheduling.staleLeaseGraceSeconds
    if ($Scheduler.lease) {
        $heartbeat=$Scheduler.lease.heartbeatAtUtc
        if ($heartbeat) { try { $activity.leaseStale=([datetime]::UtcNow-([datetime]$heartbeat).ToUniversalTime()).TotalSeconds -gt $grace } catch { $activity.leaseStale=$true } }
    }
    if ($status -eq 'running' -and $stage -match '-completed$' -and
        $Task.PSObject.Properties['lastAgentMessage'] -and $Task.lastAgentMessage) {
        $activity.hint=[string]$Task.lastAgentMessage
    }
    if ($status -eq 'interrupted' -and $Scheduler.lease -and $heartbeat -and -not $activity.leaseStale -and
        $stage -in @('targeted_agent_completed','checkpoint_incomplete') -and
        $Task.PSObject.Properties['executionRunId'] -and $Task.executionRunId -and $Task.executionRunId -eq $Scheduler.lease.runId -and
        $Task.PSObject.Properties['workspaceLeaseId'] -and $Task.workspaceLeaseId -and $Task.workspaceLeaseId -eq $Scheduler.lease.leaseId) {
        $activity.displayStatus='handoff'
        $activity.hint='Role finished. The workflow controller is still active.'
    } elseif ($status -eq 'running' -and $activity.leaseStale) {
        $activity.label='heartbeat overdue'
        $activity.hint='No recent workspace heartbeat. Check the controller before restarting.'
    } elseif ($status -eq 'running' -and -not $Scheduler.lease -and $Task.PSObject.Properties['workflowHeartbeatAtUtc'] -and $Task.workflowHeartbeatAtUtc -and $Task.PSObject.Properties['workspaceLeaseId'] -and $Task.workspaceLeaseId) {
        try {
            if (([datetime]::UtcNow-([datetime]$Task.workflowHeartbeatAtUtc).ToUniversalTime()).TotalSeconds -gt $grace) {
                $activity.label='lease missing'
                $activity.hint='No matching lease or recent heartbeat. Recovery required.'
            }
        } catch { $activity.hint='Heartbeat unavailable.' }
    } elseif ($status -eq 'review_pending') {
        try {
            $review=Join-Path $Root 'review-result.json'
            $hash=(Get-FileHash -LiteralPath $review -Algorithm SHA256).Hash
            $verification=Get-Content -LiteralPath (Join-Path $Root 'review-verification.json') -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($verification.verificationStatus -ne 'passed' -or $verification.reviewArtifactSha256 -ne $hash) { throw 'Unverified review' }
            $findings=@($verification.findingVerifications | Where-Object { $_.verdict -in @('confirmed','needs-human') })
            $decisions=Join-Path $Root 'review-decisions.json'
            $byId=@{}
            if (Test-Path -LiteralPath $decisions) {
                foreach ($entry in (Get-Content -LiteralPath $decisions -Raw -Encoding UTF8 | ConvertFrom-Json).decisions) {
                    if ($entry.PSObject.Properties['reviewArtifactSha256'] -and $entry.reviewArtifactSha256 -eq $hash -and $entry.reviewedRevision -eq $verification.reviewedRevision) { $byId[$entry.findingId]=$entry.decision }
                }
            }
            $approved=@($findings | Where-Object { $byId[$_.findingId] -eq 'approved' })
            $activity.approvedFixes=$approved.Count
            $activity.pendingDecisions=@($findings | Where-Object { $byId[$_.findingId] -notin @('approved','rejected','bypassed') }).Count
            if ($findings.Count -and $approved.Count -eq $findings.Count) {
                $activity.label='fixes approved'
                $activity.hint='Approved for Developer. Waiting for dispatch.'
            } elseif ($activity.pendingDecisions) {
                $activity.hint="Decisions pending · $($activity.pendingDecisions) / $($findings.Count)"
            } else { $activity.hint='Check review disposition and remaining delivery gates.' }
        } catch { $activity.hint='Review evidence unavailable or out of date.' }
    } elseif ($status -eq 'created') { $activity.label='not started' }
    $closure = if ($Task.PSObject.Properties['closure']) { $Task.closure }
    if ($status -in @('completed','interrupted') -and $closure -and $closure.status -eq 'completed') {
        $activity.displayStatus = 'closed'
        if ($closure.PSObject.Properties['reason'] -and $closure.reason -match '^Cancelled by the user') { $activity.label='cancelled' }
    } elseif ($status -eq 'completed' -and -not $closure -and $stage -in @('manually_closed','pr_completed','knowledge_published')) {
        $activity.displayStatus = 'closed'
    } elseif ($status -eq 'waiting_for_input' -or ($status -eq 'review_pending' -and
        ($activity.pendingDecisions -gt 0 -or ($null -eq $activity.pendingDecisions -and $stage -eq 'review_decision_required')))) {
        $activity.displayStatus = 'waiting_for_author'
    } elseif ($status -in @('completed','interrupted') -and -not $closure -and $stage -eq 'awaiting_pull_request') {
        $activity.displayStatus = 'waiting_for_merge'
    } elseif ($status -eq 'completed' -and $closure -and $closure.status -eq 'knowledge-update-pending') {
        $activity.displayStatus = 'handoff'
    } elseif ($status -eq 'completed' -and -not $closure -and $stage -eq 'completed') {
        $activity.displayStatus = Get-CompletedRunDisplayStatus $Task $Root
    } elseif ($status -in @('failed','interrupted') -and $activity.displayStatus -ne 'handoff') {
        $activity.displayStatus = Get-StoppedRunDisplayStatus $Task $stage $Root
    }
    switch ($activity.displayStatus) {
        'closed' { if ($activity.label -ne 'cancelled') { $activity.label = 'Closed' } }
        'interrupted' { $activity.label = 'Interrupted' }
        'running' {
            if ($status -ne 'running') {
                $activity.label = 'running'
                $activity.hint = 'Automatic recovery is running.'
            }
        }
        'handoff' {
            $activity.label = 'handoff'
            if ($status -eq 'completed') { $activity.hint = 'Waiting for final knowledge publication.' }
        }
        'held' { if ($status -ne 'held') { $activity.label = 'On hold' } }
        'waiting_for_author' { $activity.label = 'Waiting for Author' }
        'waiting_for_merge' {
            $activity.label = 'Waiting for Merge'
            $activity.hint = 'Delivery finished. Final knowledge publication awaits the PR merge.'
        }
    }
    return [pscustomobject]$activity
}

if (Test-Path -LiteralPath $tasksRoot -PathType Container) {
    $directories = if ($TaskId) { @(Get-Item -LiteralPath (Join-Path $tasksRoot $TaskId) -ErrorAction SilentlyContinue) } else { @(Get-ChildItem -LiteralPath $tasksRoot -Directory) }
    foreach ($directory in $directories) {
        if (-not $directory) { continue }
        $taskPath = Join-Path $directory.FullName 'task.json'
        if (-not (Test-Path -LiteralPath $taskPath -PathType Leaf)) { continue }
        try { $task = Get-Content -LiteralPath $taskPath -Raw -Encoding UTF8 | ConvertFrom-Json } catch { continue }
        $repositoryIds = @()
        if ($task.PSObject.Properties['repositoryIds']) { $repositoryIds = @($task.repositoryIds | ForEach-Object { [string]$_ } | Where-Object { $_ }) }
        elseif ($task.PSObject.Properties['repositoryId'] -and $task.repositoryId) { $repositoryIds = @([string]$task.repositoryId) }
        $status = if ($task.PSObject.Properties['status']) { [string]$task.status } else { 'created' }
        $projectId = if ($task.PSObject.Properties['projectId']) { [string]$task.projectId } else { '' }
        $project = @($config.projects | Where-Object { [string]$_.id -eq $projectId } | Select-Object -First 1)
        $projectName = if ($project.Count) { [string]$project[0].name } else { '' }
        $activeLease = @($coordinatorLeases | Where-Object { [string]$_.taskId -eq [string]$task.taskId } | Select-Object -First 1)
        $scheduler = [pscustomobject][ordered]@{ capacity=$capacity; activeTaskCount=$coordinatorLeases.Count; queuePosition=$null; lease=if ($activeLease.Count) { [pscustomobject][ordered]@{ runId=[string]$activeLease[0].runId; leaseId=[string]$activeLease[0].leaseId; lifecycle=[string]$activeLease[0].lifecycle; acquiredAtUtc=[string]$activeLease[0].acquiredAtUtc; heartbeatAtUtc=(Format-TaskTime $activeLease[0].heartbeatAtUtc); controllerProcessId=if ($activeLease[0].PSObject.Properties['controllerProcessId']) { [int]$activeLease[0].controllerProcessId } else { $null }; controllerStartedAtUtc=if ($activeLease[0].PSObject.Properties['controllerStartedAtUtc']) { [string]$activeLease[0].controllerStartedAtUtc } else { $null } } } else { $null } }
        $activity=Get-TaskActivity $task $scheduler $directory.FullName
        $owner = Read-Ownership (Join-Path (Split-Path $tasksRoot) "operator/ownership/$($directory.Name).json")
        # Avoid replaying the entire history of every hidden, archived task on each refresh.
        if (!$TaskId -and !$IncludeCompleted -and $activity.displayStatus -notin $activeDisplayStatuses -and
            (!$owner -or $owner.status -eq 'completed')) { continue }
        $orchestration = Get-OrchestrationView $directory.FullName $owner ''
        if ($owner -and $owner.owner) {
            $status = switch ($orchestration.status) {
                'interrupted' { 'interrupted' }
                'waiting' { 'waiting_for_input' }
                'paused' { 'held' }
                'blocked' { 'interrupted' }
                'completed' { 'completed' }
                'queued' { 'queued' }
                default { 'running' }
            }
            $activity.displayStatus = if ($status -eq 'waiting_for_input') { 'held' } else { $status }
            $activity.label = $orchestration.status
            $activity.hint = $orchestration.action
        }
        $isActive = $activity.displayStatus -in $activeDisplayStatuses
        if (-not $TaskId -and -not $IncludeCompleted -and -not $isActive) { continue }
        $statusTime=if ($task.PSObject.Properties['updatedAtUtc']) { Format-TaskTime $task.updatedAtUtc } else { Format-TaskTime $task.createdAtUtc }
        if ($Summary) {
            $items.Add([pscustomobject][ordered]@{
                taskId = [string]$task.taskId
                selector = [string]$task.selector
                mode = [string]$task.mode
                projectId = $projectId
                projectName = $projectName
                repositoryId = if ($repositoryIds.Count) { $repositoryIds[0] } else { '' }
                repositoryIds = @($repositoryIds)
                status = $status
                isActive = $isActive
                currentStage = if ($task.PSObject.Properties['currentStage']) { [string]$task.currentStage } else { '' }
                lastMessage = if ($task.PSObject.Properties['lastMessage']) { [string]$task.lastMessage } else { '' }
                createdAtUtc = [string]$task.createdAtUtc
                updatedAtUtc = $statusTime
                activity = $activity
                orchestration = $orchestration
                workflowProcessId = if ($task.PSObject.Properties['workflowProcessId']) { [int]$task.workflowProcessId } else { $null }
                executionRunId = if ($task.PSObject.Properties['executionRunId']) { [string]$task.executionRunId } else { $null }
                workspaceLeaseId = if ($task.PSObject.Properties['workspaceLeaseId']) { [string]$task.workspaceLeaseId } else { $null }
                workflowHeartbeatAtUtc = if ($task.PSObject.Properties['workflowHeartbeatAtUtc']) { [string]$task.workflowHeartbeatAtUtc } else { $null }
                revision = if ($task.PSObject.Properties['revision']) { [int]$task.revision } else { 1 }
                scheduler = $scheduler
            })
            continue
        }
        $events = [Collections.Generic.List[object]]::new()
        $ledgerPath = Join-Path $directory.FullName 'task-ledger.jsonl'
        if (Test-Path -LiteralPath $ledgerPath -PathType Leaf) {
            foreach ($line in @(Get-Content -LiteralPath $ledgerPath -Encoding UTF8)) {
                if ([string]::IsNullOrWhiteSpace($line)) { continue }
                try { $events.Add(($line | ConvertFrom-Json)) } catch { }
            }
        }
        $resolvedQuestionIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($resolvedEvent in @($events | Where-Object { $_.type -eq 'question-resolved' })) {
            foreach ($evidenceValue in @($resolvedEvent.evidence)) { if ($evidenceValue) { $null = $resolvedQuestionIds.Add([string]$evidenceValue) } }
        }
        # One agent owns at most one active input gate. A later question from the
        # same agent supersedes its earlier wording; once that latest question is
        # answered, older duplicates must not reappear on the dashboard.
        $latestQuestionByAgent = [ordered]@{}
        foreach ($questionEvent in @($events | Where-Object { $_.type -eq 'question-opened' } | Sort-Object timestampUtc)) {
            $latestQuestionByAgent[[string]$questionEvent.actor] = $questionEvent
        }
        $openQuestions = @($latestQuestionByAgent.Values | Where-Object {
            -not $resolvedQuestionIds.Contains([string]$_.eventId)
        } | Sort-Object timestampUtc)
        $lastEvent = @($events | Sort-Object timestampUtc -Descending | Select-Object -First 1)
        $lastUpdated = if ($lastEvent.Count) { [string]$lastEvent[0].timestampUtc } elseif ($task.PSObject.Properties['updatedAtUtc']) { [string]$task.updatedAtUtc } else { [string]$task.createdAtUtc }
        $acknowledgedCommentIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($ackEvent in @($events | Where-Object { $_.type -eq 'user-comment-acknowledged' })) {
            foreach ($evidenceValue in @($ackEvent.evidence)) { if ($evidenceValue) { $null = $acknowledgedCommentIds.Add([string]$evidenceValue) } }
        }
        $unacknowledgedComments = @($events | Where-Object { [string]$_.type -in @('user-comment','workflow-input-routed') -and -not $acknowledgedCommentIds.Contains([string]$_.eventId) })
        $modelRouteDecisions = @()
        $modelRoutingPath = Join-Path $directory.FullName ([string]$config.modelRouting.artifactName)
        if (Test-Path -LiteralPath $modelRoutingPath -PathType Leaf) {
            try { $modelRouteDecisions = @((Get-Content -LiteralPath $modelRoutingPath -Raw -Encoding UTF8 | ConvertFrom-Json).decisions) } catch { $modelRouteDecisions = @() }
        }
        $providerRouteDecisions = @()
        $providerRoutingPath = Join-Path $directory.FullName ([string]$config.providerRouting.artifactName)
        if (Test-Path -LiteralPath $providerRoutingPath -PathType Leaf) { try { $providerRouteDecisions = @((Get-Content -LiteralPath $providerRoutingPath -Raw -Encoding UTF8 | ConvertFrom-Json).decisions) } catch { $providerRouteDecisions = @() } }
        $providerOverrides = $null
        $providerOverridesPath = Join-Path $directory.FullName 'provider-overrides.json'
        if (Test-Path -LiteralPath $providerOverridesPath -PathType Leaf) { try { $providerOverrides = Get-Content -LiteralPath $providerOverridesPath -Raw -Encoding UTF8 | ConvertFrom-Json } catch { $providerOverrides = $null } }
        $agentStatuses = [ordered]@{}
        foreach ($agentId in $agentIds) {
            $value = $null
            if ($task.PSObject.Properties['agentStatuses'] -and $task.agentStatuses.PSObject.Properties[$agentId]) { $value = $task.agentStatuses.$agentId }
            $modelRoute = @($modelRouteDecisions | Where-Object { $_ -and $_.PSObject.Properties['agentId'] -and [string]$_.agentId -eq $agentId } | Select-Object -Last 1)
            $providerRoute = @($providerRouteDecisions | Where-Object { $_ -and $_.PSObject.Properties['agentId'] -and [string]$_.agentId -eq $agentId } | Select-Object -Last 1)
            $agentConfig = @($config.agents | Where-Object { [string]$_.id -eq $agentId } | Select-Object -First 1)
            $providerOverride = if ($providerOverrides -and $providerOverrides.agents.PSObject.Properties[$agentId]) { [string]$providerOverrides.agents.PSObject.Properties[$agentId].Value.provider } else { '' }
            $providerLimit = $null
            $providerLimitPath = Join-Path $directory.FullName ('provider-limit-'+$agentId+'.json')
            if (Test-Path -LiteralPath $providerLimitPath -PathType Leaf) { try { $providerLimit = Get-Content -LiteralPath $providerLimitPath -Raw -Encoding UTF8 | ConvertFrom-Json } catch { $providerLimit = $null } }
            $agentStatuses[$agentId] = [pscustomobject][ordered]@{
                status = if ($value) { [string]$value.status } else { 'pending' }
                updatedAtUtc = if ($value) { Format-TaskTime $value.updatedAtUtc } else { $null }
                message = if ($value -and $value.PSObject.Properties['message']) { [string]$value.message } else { '' }
                unreadCommentCount = @($unacknowledgedComments | Where-Object { $_.PSObject.Properties['targetAgentId'] -and [string]$_.targetAgentId -eq $agentId }).Count
                provider = if ($providerOverride) { $providerOverride } elseif ($providerRoute.Count) { [string]$providerRoute[0].provider } elseif ($agentConfig.Count) { [string]$agentConfig[0].provider } else { [string]$config.providerRouting.defaultProvider }
                providerRoute = if ($providerRoute.Count) { [pscustomobject][ordered]@{ tier=[string]$providerRoute[0].tier; model=[string]$providerRoute[0].model; reasoningEffort=[string]$providerRoute[0].reasoningEffort; decisionId=[string]$providerRoute[0].decisionId } } else { $null }
                providerLimit = $providerLimit
                modelRoute = if ($modelRoute.Count) { [pscustomobject][ordered]@{ complexity=[string]$modelRoute[0].complexity; model=[string]$modelRoute[0].model; reasoningEffort=[string]$modelRoute[0].reasoningEffort; confidence=[double]$modelRoute[0].confidence; decisionId=[string]$modelRoute[0].decisionId } } else { $null }
            }
        }
        $workspaceManifests = [Collections.Generic.List[object]]::new()
        $workspaceManifestRoot = Join-Path $directory.FullName 'workspaces'
        foreach ($workspaceManifestFile in @(Get-ChildItem -LiteralPath $workspaceManifestRoot -Filter '*.json' -File -ErrorAction SilentlyContinue)) {
            try {
                $workspaceManifest = Get-Content -LiteralPath $workspaceManifestFile.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
                if ([string]$workspaceManifest.repositoryId -notin $repositoryIds) { continue }
                $workspaceManifests.Add([pscustomobject][ordered]@{ repositoryId=[string]$workspaceManifest.repositoryId; path=[string]$workspaceManifest.clonePath; branch=[string]$workspaceManifest.branch; baseSha=[string]$workspaceManifest.baseSha; canonicalOrigin=[string]$workspaceManifest.canonicalOrigin; lifecycle=[string]$workspaceManifest.lifecycle; runId=[string]$workspaceManifest.runId; leaseId=[string]$workspaceManifest.leaseId; updatedAtUtc=[string]$workspaceManifest.updatedAtUtc })
            }
            catch { }
        }
        $artifacts = @(Get-ChildItem -LiteralPath $directory.FullName -File | Where-Object { $_.Name -notin @('task.json','task-ledger.jsonl') -and $_.Name -notlike '*.lock' } | ForEach-Object { [pscustomobject]@{ name=$_.Name; path=$_.FullName; lastWriteTimeUtc=$_.LastWriteTimeUtc.ToString('o'); length=$_.Length } })
        $eventSlice = if ($EventLimit -gt 0) { @($events | Sort-Object timestampUtc -Descending | Select-Object -First $EventLimit) } else { @($events | Sort-Object timestampUtc -Descending) }
        if ($EventLimit -gt 0) {
            $pinnedReviewEvents = @($events | Where-Object { [string]$_.type -in @('review-question-opened','review-question-answered') })
            $sourceCommentIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
            foreach ($questionEvent in @($pinnedReviewEvents | Where-Object { [string]$_.type -eq 'review-question-opened' })) {
                $sourceCommentId = @($questionEvent.evidence | Select-Object -First 1)
                if ($sourceCommentId.Count -and $sourceCommentId[0]) { $null = $sourceCommentIds.Add([string]$sourceCommentId[0]) }
            }
            $pinnedReviewEvents += @($events | Where-Object { [string]$_.type -eq 'user-comment' -and $sourceCommentIds.Contains([string]$_.eventId) })
            $eventById = [ordered]@{}
            foreach ($projectedEvent in @($eventSlice) + @($pinnedReviewEvents)) { $eventById[[string]$projectedEvent.eventId] = $projectedEvent }
            $eventSlice = @($eventById.Values | Sort-Object timestampUtc -Descending)
        }
        $items.Add([pscustomobject][ordered]@{
            taskId = [string]$task.taskId
            selector = [string]$task.selector
            mode = [string]$task.mode
            projectId = $projectId
            projectName = $projectName
            repositoryId = if ($repositoryIds.Count) { $repositoryIds[0] } else { '' }
            repositoryIds = @($repositoryIds)
            status = $status
            isActive = $isActive
            currentStage = if ($task.PSObject.Properties['currentStage']) { [string]$task.currentStage } else { '' }
            lastMessage = if ($task.PSObject.Properties['lastMessage']) { [string]$task.lastMessage } elseif ($lastEvent.Count) { [string]$lastEvent[0].summary } else { '' }
            createdAtUtc = [string]$task.createdAtUtc
            updatedAtUtc = $statusTime
            lastEventAtUtc = $lastUpdated
            activity = $activity
            orchestration = $orchestration
            workflowProcessId = if ($task.PSObject.Properties['workflowProcessId']) { [int]$task.workflowProcessId } else { $null }
            executionRunId = if ($task.PSObject.Properties['executionRunId']) { [string]$task.executionRunId } else { $null }
            workspaceLeaseId = if ($task.PSObject.Properties['workspaceLeaseId']) { [string]$task.workspaceLeaseId } else { $null }
            workflowHeartbeatAtUtc = if ($task.PSObject.Properties['workflowHeartbeatAtUtc']) { [string]$task.workflowHeartbeatAtUtc } else { $null }
            revision = if ($task.PSObject.Properties['revision']) { [int]$task.revision } else { 1 }
            scheduler = $scheduler
            workspaces = @($workspaceManifests)
            hasUnreadUserComments = @($unacknowledgedComments).Count -gt 0
            commentCount = @($events | Where-Object { $_.type -eq 'user-comment' }).Count
            openQuestions = @($openQuestions)
            agentStatuses = [pscustomobject]$agentStatuses
            events = $eventSlice
            artifacts = $artifacts
        })
    }
}

$sortedItems = @($items | Sort-Object updatedAtUtc -Descending)
$queuedItems = @($sortedItems | Where-Object { [string]$_.status -eq 'queued' } | Sort-Object @{Expression={ try { [DateTime]::Parse([string]$_.createdAtUtc).ToUniversalTime() } catch { [DateTime]::MaxValue } }}, @{Expression={[string]$_.taskId}})
for ($queueIndex = 0; $queueIndex -lt $queuedItems.Count; $queueIndex++) { $queuedItems[$queueIndex].scheduler.queuePosition = $queueIndex + 1 }
[pscustomobject]@{ Tasks=$sortedItems; Scheduler=[pscustomobject][ordered]@{ capacity=$capacity; activeTaskCount=$coordinatorLeases.Count; queuedTaskCount=$queuedItems.Count }; GeneratedAtUtc=[DateTime]::UtcNow.ToString('o') }
