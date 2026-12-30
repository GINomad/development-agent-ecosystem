[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9._-]+$')][string] $TaskId,
    [Parameter(Mandatory)][ValidatePattern('^[a-z][a-z0-9_]*$')][string] $AgentId,
    [Parameter(Mandatory)][string] $Summary,
    [string[]] $ArtifactNames = @(),
    [string[]] $Evidence = @(),
    [switch] $PartialKnowledgePublication,
    [string] $ConfigPath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'config\agents.json'),
    [string] $CodexHome
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'AgentEcosystem.psm1') -Force
$config = Get-EcosystemConfig -ConfigPath $ConfigPath -CodexHome $CodexHome
$agent = @($config.agents | Where-Object { [string]$_.id -eq $AgentId }) | Select-Object -First 1
if (-not $agent) { throw "Unknown agent '$AgentId'." }
$stateRoot = Get-EcosystemStateRoot -Config $config -CodexHome $CodexHome
$taskRoot = Join-Path $stateRoot "tasks\$TaskId"
$taskPath = Join-Path $taskRoot 'task.json'
if (-not (Test-Path -LiteralPath $taskPath -PathType Leaf)) { throw "Task '$TaskId' was not found." }
$task = Get-Content -LiteralPath $taskPath -Raw -Encoding UTF8 | ConvertFrom-Json
if ($AgentId -eq 'orchestrator' -and (Test-Path -LiteralPath (Join-Path $stateRoot "operator/ownership/$TaskId.json"))) {
    $batch = & (Join-Path $PSScriptRoot 'Get-AgentCommentBatch.ps1') -TaskId $TaskId -AgentId $AgentId -ConfigPath $ConfigPath -CodexHome $CodexHome
    if ($batch.count) {
        throw "Pending orchestrator input: $($batch.eventIds -join ', '). Process the current batch with Set-WorkflowInputRoute.ps1 before publishing."
    }
}
$isPartialKnowledgePublication = [bool]$PartialKnowledgePublication
if ($isPartialKnowledgePublication) {
    if ($AgentId -ne 'knowledge_keeper') { throw 'Partial knowledge publication is restricted to Knowledge Keeper.' }
    if ($task.PSObject.Properties['closure'] -and [string]$task.closure.status -in @('knowledge-update-pending','completed')) { throw 'Partial knowledge publication is not permitted during final task closure.' }
    if ([string]$task.status -eq 'completed') { throw 'Partial knowledge publication is not permitted for a completed task.' }
}
$executionBindingEvidence = [Collections.Generic.List[string]]::new()
$executionBindingEvidence.Add("agent:$AgentId")
if ($task.PSObject.Properties['executionRunId'] -and -not [string]::IsNullOrWhiteSpace([string]$task.executionRunId)) {
    $executionBindingEvidence.Add("execution-run:$([string]$task.executionRunId)")
}
if ($task.PSObject.Properties['workspaceLeaseId'] -and -not [string]::IsNullOrWhiteSpace([string]$task.workspaceLeaseId)) {
    $executionBindingEvidence.Add("workspace-lease:$([string]$task.workspaceLeaseId)")
}
if ($task.PSObject.Properties['workflowAttemptId'] -and $task.PSObject.Properties['workflowAttemptAgentId'] -and [string]$task.workflowAttemptAgentId -eq $AgentId -and -not [string]::IsNullOrWhiteSpace([string]$task.workflowAttemptId)) {
    $executionBindingEvidence.Add("execution-attempt:$([string]$task.workflowAttemptId)")
}
if ($AgentId -eq 'knowledge_keeper' -and -not $isPartialKnowledgePublication) {
    if ([string]$task.status -in @('failed','waiting_for_input','held','review_pending')) { throw 'Knowledge Keeper cannot publish a final task outcome while the task is blocked or failed.' }
    $manualClosure = $task.PSObject.Properties['closure'] -and [string]$task.closure.kind -eq 'manual' -and [string]$task.closure.status -eq 'knowledge-update-pending'
    $completedPrClosure = $task.PSObject.Properties['closure'] -and [string]$task.closure.kind -eq 'pr-completed' -and [string]$task.closure.status -in @('knowledge-update-pending','completed')
    $routingArtifact = [string]$config.workflow.orchestration.routingArtifact
    $routingPath = Join-Path $taskRoot $routingArtifact
    $latestExecutionRoute = @()
    if (Test-Path -LiteralPath $routingPath -PathType Leaf) {
        $latestExecutionRoute = @(Get-Content -LiteralPath $routingPath -Encoding UTF8 | Where-Object { $_ } | ForEach-Object { try { $_ | ConvertFrom-Json } catch { } } | Where-Object { $_.PSObject.Properties['executionMode'] -and $_.PSObject.Properties['agentSequence'] }) | Select-Object -Last 1
    }
    $pipelineRequired = -not $latestExecutionRoute -or 'pipeline_monitor' -in @($latestExecutionRoute.agentSequence | ForEach-Object { [string]$_ })
    if ($completedPrClosure) {
        $pullRequestStatusPath = Join-Path $taskRoot 'pull-request-status.json'
        if (-not (Test-Path -LiteralPath $pullRequestStatusPath -PathType Leaf)) { throw 'Knowledge Keeper cannot publish a completed-PR closure without persisted pull-request-status.json evidence.' }
        $pullRequestStatus = Get-Content -LiteralPath $pullRequestStatusPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ([string]$pullRequestStatus.status -ne 'completed') { throw "Knowledge Keeper cannot publish a completed-PR closure while the persisted pull request status is '$([string]$pullRequestStatus.status)'." }
    }
    if (-not $manualClosure -and -not $completedPrClosure) {
        $deliveryAgentIds = @('requirements_analyst','developer','reviewer','review_verifier','pipeline_monitor')
        $requiredDeliveryAgentIds = @($deliveryAgentIds)
        if ($latestExecutionRoute) {
            $requiredDeliveryAgentIds = @($latestExecutionRoute.agentSequence | ForEach-Object { [string]$_ } | Where-Object { $_ -in $deliveryAgentIds })
        }
        foreach ($deliveryAgentId in $requiredDeliveryAgentIds) {
            $deliveryState = if ($task.PSObject.Properties['agentStatuses'] -and $task.agentStatuses.PSObject.Properties[$deliveryAgentId]) { [string]$task.agentStatuses.$deliveryAgentId.status } else { 'pending' }
            if ($deliveryState -ne 'completed') { throw "Knowledge Keeper cannot publish task-summary.json before '$deliveryAgentId' has a successful or validated no-op outcome." }
        }
    }
    $pipelineResultPath = Join-Path $taskRoot 'pipeline-result.json'
    if (Test-Path -LiteralPath $pipelineResultPath -PathType Leaf) {
        $pipelineResult = Get-Content -LiteralPath $pipelineResultPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $authorizedNoRunEndpoint = $false
        if ([string]$pipelineResult.overallResult -eq 'no-run' -and @($pipelineResult.runs).Count -eq 0 -and @($pipelineResult.queuedDefinitionIds).Count -eq 0 -and (Test-Path -LiteralPath $routingPath -PathType Leaf)) {
            # Recovery and orchestration routes may follow the user-authorized terminal route.
            # Select the latest route that itself proves the narrow no-run endpoint instead of
            # requiring it to remain the last execution route in the append-only ledger.
            $terminalRoute = @(Get-Content -LiteralPath $routingPath -Encoding UTF8 | Where-Object { $_ } | ForEach-Object { try { $_ | ConvertFrom-Json } catch { } } | Where-Object {
                $_.PSObject.Properties['executionMode'] -and $_.PSObject.Properties['agentSequence'] -and
                [string]$_.executionMode -eq 'knowledge-only' -and
                @($_.agentSequence).Count -eq 1 -and
                [string]$_.agentSequence[0] -eq 'knowledge_keeper' -and
                [string]$_.sourceType -eq 'user-comment'
            }) | Select-Object -Last 1
            $hasExplicitPipelineProhibition = $terminalRoute -and [string]$terminalRoute.rationale -match '(?i)explicitly.*prohibit.*pipeline'
            $legacyManualClosure = $manualClosure -and -not $terminalRoute -and
                [string]$task.closure.requestedBy -eq 'user' -and
                (Test-Path -LiteralPath (Join-Path $taskRoot 'task-closure.json') -PathType Leaf)
            # A persisted manual closure is itself the user's explicit authority
            # to retain truthful residual delivery evidence. New closures have a
            # durable knowledge-only route; this narrowly preserves existing
            # explicit pending closures created before that route existed.
            $authorizedNoRunEndpoint = ($terminalRoute -and ($manualClosure -or $hasExplicitPipelineProhibition)) -or $legacyManualClosure
        }
        if ([string]$pipelineResult.overallResult -ne 'succeeded' -and -not $authorizedNoRunEndpoint) { throw "Knowledge Keeper cannot complete the task while the latest exact-SHA pipeline result is '$([string]$pipelineResult.overallResult)'." }
    }
}
$required = @(@($agent.requiredArtifacts | ForEach-Object { [string]$_ }) + @($ArtifactNames) | Select-Object -Unique)
if ($isPartialKnowledgePublication) {
    # The configured final contract deliberately requires task-summary.json.
    # This on-demand path validates the same ledger, context and knowledge
    # artifacts while explicitly excluding that terminal-only artifact.
    if (@($required) -notcontains 'knowledge-update.json') { throw 'Knowledge Keeper partial publication requires knowledge-update.json in its configured artifact contract.' }
    $required = @($required | Where-Object { $_ -ne 'task-summary.json' })
}
$validated = [Collections.Generic.List[string]]::new()
$publicationEvidence = [Collections.Generic.List[string]]::new()
$taskSummarySha256 = $null
$knowledgeUpdateSha256 = $null
foreach ($name in $required) {
    if ([IO.Path]::GetFileName($name) -ne $name) { throw "Outcome artifact must be a direct task artifact: $name" }
    $path = Join-Path $taskRoot $name
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Required outcome artifact is missing: $name" }
    if ($task.PSObject.Properties['reopenedAtUtc'] -and $task.PSObject.Properties['revisionResetAgentIds'] -and $AgentId -in @($task.revisionResetAgentIds)) {
        $reopenedAt = [DateTime]::Parse([string]$task.reopenedAtUtc).ToUniversalTime()
        if ((Get-Item -LiteralPath $path).LastWriteTimeUtc -le $reopenedAt) { throw "Outcome artifact '$name' was not refreshed for task revision $([int]$task.revision)." }
    }
    if ([IO.Path]::GetExtension($name).Equals('.json', [StringComparison]::OrdinalIgnoreCase)) {
        $parsedArtifact = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
        & (Join-Path $PSScriptRoot 'Test-AgentOutcomeArtifact.ps1') -TaskId $TaskId -AgentId $AgentId -ArtifactName $name -Path $path -TaskRoot $taskRoot -ValidatePublication -ConfigPath $ConfigPath -CodexHome $CodexHome
        if ($name -eq 'task-summary.json') {
            if ([string]$parsedArtifact.taskId -ne $TaskId -or [string]$parsedArtifact.status -ne 'completed') { throw 'task-summary.json must identify this task and have status completed.' }
            foreach ($propertyName in @('completedAtUtc','repositories','outcomes','decisions','verification','knowledgeUpdates','artifacts','residualItems')) {
                if (-not $parsedArtifact.PSObject.Properties[$propertyName]) { throw "task-summary.json is missing '$propertyName'." }
            }
            $taskSummarySha256 = Get-EcosystemFileSha256 -Path $path
        }
        if ($name -eq 'knowledge-update.json') {
            # A partial publication must be bound to the exact knowledge
            # artifact that the trusted workflow host will later accept.
            $knowledgeUpdateSha256 = Get-EcosystemFileSha256 -Path $path
        }
    }
    elseif ($name.EndsWith('.jsonl', [StringComparison]::OrdinalIgnoreCase)) {
        foreach ($line in Get-Content -LiteralPath $path -Encoding UTF8) {
            if (-not [string]::IsNullOrWhiteSpace($line)) { $null = $line | ConvertFrom-Json }
        }
    }
    $validated.Add($path)
}

if ($AgentId -eq 'knowledge_keeper') {
    $publicationEvidence.Add("knowledge-update-sha256:$knowledgeUpdateSha256")
    if ($taskSummarySha256) {
        $publicationEvidence.Add("task-summary-sha256:$taskSummarySha256")
    }
    if ($isPartialKnowledgePublication) {
        # Final map semantic publication is a completed-task operation. The
        # curator can already have refreshed the revision-bound map before this.
        $publicationEvidence.Add('knowledge-publication:partial')
        $publicationEvidence.Add('task-summary:not-created')
        $publicationEvidence.Add('final-publication:deferred')
        $publicationEvidence.Add('repository-map-finalization:deferred:partial-publication')
    }
    else {
        # Bind final knowledge to this summary, even after a later partial update.
        $snapshotPath = Join-Path $taskRoot "summary-history/$taskSummarySha256/$knowledgeUpdateSha256.json"
        $currentKnowledge = Join-Path $taskRoot 'knowledge-update.json'
        if (-not (Test-Path -LiteralPath $snapshotPath)) {
            [IO.Directory]::CreateDirectory((Split-Path -Parent $snapshotPath)) | Out-Null
            [IO.File]::Copy($currentKnowledge,$snapshotPath,$false)
        }
        if ((Get-EcosystemFileSha256 $snapshotPath) -ne $knowledgeUpdateSha256) { throw 'Final knowledge snapshot changed.' }
        $mapPublication = & (Join-Path $PSScriptRoot 'Finalize-RepositoryKnowledgeMaps.ps1') -TaskId $TaskId -ConfigPath $ConfigPath -CodexHome $CodexHome
        foreach ($repositoryMap in @($mapPublication.RepositoryMaps)) {
            $publicationEvidence.Add("repository-map:$([string]$repositoryMap.RepositoryId):$([string]$repositoryMap.MapSha256)")
            # The content hash authenticates the map. Its source fingerprint locates it
            # without choosing a different task's newer graph or scanning every graph.
            $publicationEvidence.Add("repository-map-source:$($repositoryMap.RepositoryId):$($repositoryMap.SourceFingerprint):$($repositoryMap.MapSha256)")
        }
        if ($mapPublication.PSObject.Properties['Skipped'] -and [bool]$mapPublication.Skipped) {
            $publicationEvidence.Add("repository-map-finalization:skipped:$([string]$mapPublication.Reason)")
        }
    }
}

if ($AgentId -eq 'reviewer') {
    $snapshot = & (Join-Path $PSScriptRoot 'Save-ReviewArtifactSnapshot.ps1') -TaskId $TaskId -ConfigPath $ConfigPath -CodexHome $CodexHome
    $publicationEvidence.Add([string]$snapshot.IndexPath)
    $publicationEvidence.Add([string]$snapshot.SnapshotPath)
}

if ($AgentId -eq 'knowledge_keeper') {
    $publicationEvidence.Add('knowledge-catalog-required:1.0')
    $publicationEvidence.Add('obsidian-publication-required:1.0')
    # Only validated, hash-bound inputs enter the index. Publish both partial
    # and final notes before any successful outcome or continuation request.
    $knowledgePath = Join-Path $taskRoot 'knowledge-update.json'
    & (Join-Path $PSScriptRoot 'Add-TaskEvent.ps1') -TaskId $TaskId -Actor knowledge_keeper -Type knowledge-updated -Summary 'Knowledge Keeper validated the knowledge update for indexing and Obsidian publication.' -Artifact $knowledgePath -Evidence (@($publicationEvidence) + @($executionBindingEvidence) | Select-Object -Unique) -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
    try {
        $catalogPublication = & (Join-Path $PSScriptRoot 'Update-KnowledgeCatalog.ps1') -ConfigPath $ConfigPath -CodexHome $CodexHome -PublicationTaskId $TaskId -PublicationSha256 $knowledgeUpdateSha256
        if (-not $isPartialKnowledgePublication) {
            foreach ($repositoryMap in @($mapPublication.RepositoryMaps)) {
                if ($repositoryMap.MapSha256 -notin $catalogPublication.indexedMapHashes) {
                    throw "Obsidian publication is missing the finalized repository map for '$($repositoryMap.RepositoryId)'."
                }
            }
        }
        $vaultEvidence = "obsidian-catalog-sha256:$($catalogPublication.obsidianCatalogHash)"
        $publicationEvidence.Add($vaultEvidence)
    }
    catch {
        $catalogError=$_
        $failureParameters = @{ TaskId=$TaskId; AgentId='knowledge_keeper'; AgentStatus='failed'; Message='Knowledge indexing or Obsidian publication failed. Retry Knowledge Keeper publication.'; ConfigPath=$ConfigPath; CodexHome=$CodexHome }
        if (-not $isPartialKnowledgePublication) { $failureParameters.Stage='knowledge_index_failed' }
        & (Join-Path $PSScriptRoot 'Set-AgentTaskStatus.ps1') @failureParameters | Out-Null
        throw $catalogError
    }
}

$primaryArtifact = if ($validated.Count) { $validated[$validated.Count - 1] } else { $null }
# Persist completion before continuation bookkeeping; partial knowledge publication
# preserves the existing task stage and its outstanding delivery gates.
$outcomeStatusParameters = @{ TaskId=$TaskId; AgentId=$AgentId; AgentStatus='completed'; Message=$Summary; ConfigPath=$ConfigPath; CodexHome=$CodexHome }
if (-not $isPartialKnowledgePublication) { $outcomeStatusParameters.Stage = "$AgentId-completed" }
& (Join-Path $PSScriptRoot 'Set-AgentTaskStatus.ps1') @outcomeStatusParameters | Out-Null

$continuationRequest = $null
if ([bool]$config.workflow.automaticContinuation.enabled -and ($AgentId -in @('orchestrator','requirements_analyst','developer','reviewer','review_verifier','pipeline_monitor','health_check') -or $isPartialKnowledgePublication)) {
    $requestId = [guid]::NewGuid().ToString('N')
    $continuationRequest = & (Join-Path $PSScriptRoot 'Add-TaskEvent.ps1') -TaskId $TaskId -Actor $AgentId -Type continuation-requested -Summary "Successful '$AgentId' outcome is returned to Orchestrator for the next deterministic decision." -Artifact $primaryArtifact -Evidence @("continuation-request:$requestId", "completed-agent:$AgentId") -TargetAgentId orchestrator -ConfigPath $ConfigPath -CodexHome $CodexHome
}
$continuationEvidence = if ($continuationRequest) { @("continuation-event:$([string]$continuationRequest.eventId)") } else { @() }
$event = & (Join-Path $PSScriptRoot 'Add-TaskEvent.ps1') -TaskId $TaskId -Actor $AgentId -Type agent-result -Summary $Summary -Artifact $primaryArtifact -Evidence (@($validated) + @($publicationEvidence) + @($Evidence) + @($executionBindingEvidence) + $continuationEvidence | Select-Object -Unique) -ConfigPath $ConfigPath -CodexHome $CodexHome
if ($AgentId -eq 'knowledge_keeper') {
    & (Join-Path $PSScriptRoot 'Add-TaskEvent.ps1') -TaskId $TaskId -Actor knowledge_keeper -Type knowledge-indexed -Summary 'Published knowledge is indexed and available through MCP in Obsidian.' -Artifact $knowledgePath -Evidence @("knowledge-outcome:$([string]$event.eventId)","knowledge-update-sha256:$knowledgeUpdateSha256",'knowledge-catalog-version:1.0',$vaultEvidence) -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
}
$checkpointPath = Join-Path (Join-Path $taskRoot 'agent-checkpoints') "$AgentId.json"
if (Test-Path -LiteralPath $checkpointPath -PathType Leaf) {
    $checkpoint = Get-Content -LiteralPath $checkpointPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $checkpoint | Add-Member -NotePropertyName publishedAtUtc -NotePropertyValue ([DateTime]::UtcNow.ToString('o')) -Force
    $checkpoint | Add-Member -NotePropertyName outcomeEventId -NotePropertyValue ([string]$event.eventId) -Force
    Write-Utf8NoBom -Path $checkpointPath -Content (($checkpoint | ConvertTo-Json -Depth 8) + [Environment]::NewLine)
}
[pscustomobject]@{ TaskId=$TaskId; AgentId=$AgentId; EventId=[string]$event.eventId; Artifacts=@($validated) }
