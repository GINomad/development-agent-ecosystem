#Requires -Version 7.0
[CmdletBinding()]
param([Parameter(Mandatory)][string]$TaskId,[Parameter(Mandatory)][string]$ConfigPath,[string]$CodexHome)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module (Join-Path $PSScriptRoot 'AgentEcosystem.psm1') -Force
. (Join-Path $PSScriptRoot 'TaskOwnership.ps1')
. (Join-Path $PSScriptRoot 'VerifiedDelivery.ps1')
$settings = Get-EcosystemConfig -ConfigPath $ConfigPath -CodexHome $CodexHome
$root = Get-EcosystemStateRoot -Config $settings -CodexHome $CodexHome
$path = Get-OwnershipPath $root $TaskId
$taskRoot = Join-Path $root "tasks/$TaskId"
$native = Join-Path $taskRoot 'task.json'
$context = @{TaskId=$TaskId;ConfigPath=$ConfigPath;CodexHome=$CodexHome}

function Stop-AtCheckpoint {
    param($State)
    $doc = Read-Ownership $native
    $State.checkpoint.stage = $doc.currentStage
    $State.checkpoint['agentStatuses'] = $doc.agentStatuses
    $State.checkpoint['cursor'] = (Get-OrchestrationView $taskRoot $State '').cursor
    $State.checkpoint['manifests'] = @(Get-ChildItem -LiteralPath (Join-Path $taskRoot 'workspaces') -Filter '*.json' -ErrorAction SilentlyContinue | ForEach-Object FullName)
    $State.status = 'paused'
    $State.workerPid = 0
    $State.active = $null
    Write-ControlEvent $context paused 'Workflow stopped at a role boundary. Workspaces retained.' 'Await resume or explicit transfer'
    Save-Ownership $path $State
}

function Get-OwnerResult {
    param($State, $Task, $Config)
    $routePath = Join-Path $taskRoot $Config.workflow.orchestration.routingArtifact
    if (!(Test-Path -LiteralPath $routePath)) { throw 'Missing route.' }
    $route = Get-Content -LiteralPath $routePath -Tail 1 | ConvertFrom-Json
    $policy = $Config.workflow.orchestration.executionModes.($route.executionMode)
    foreach ($role in $policy.agentSequence) {
        if ($Task.agentStatuses[$role].status -ne 'completed') { throw "Incomplete stage $role." }
    }
    $files = @()
    $pins = @()
    if ($policy.codeChangesAllowed) {
        $pins = @(Get-DeliveryPins $context $Config)
        Assert-DeliveryProof $taskRoot $State.active.generation $pins
    } elseif ($State.formats.Count) { throw 'Packaging requires an approved code delivery scope.' }
    $delivery = Join-Path $taskRoot ('delivery/' + [guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($delivery)
    if ($State.formats.Count) {
        Write-ControlEvent $context packaging 'Building delivery files' 'Verify contents, clean application and rollback'
        foreach ($pin in $pins) {
            $clone = & (Join-Path $PSScriptRoot 'Resolve-TaskWorkspace.ps1') @context -RepositoryId $pin.repository -AllowReleased
            $files += @(New-VerifiedPackage $clone.Path $pin (Join-Path $delivery ("set-"+$files.Count)) $State.formats)
        }
        $finalPins = @(Get-DeliveryPins $context $Config)
        if ((Get-DeliveryFingerprint $finalPins) -ne (Get-DeliveryFingerprint $pins)) { throw 'Integration required.' }
        Assert-DeliveryProof $taskRoot $State.active.generation $finalPins
    }
    foreach ($role in $policy.agentSequence) {
        $agent = $Config.agents | Where-Object id -eq $role | Select-Object -First 1
        foreach ($name in $agent.requiredArtifacts) {
            if ([IO.Path]::GetFileName($name) -cne $name) { throw 'Invalid artifact name.' }
            if ($name -in 'task-ledger.jsonl','context-pack.json') { continue }
            $file = Join-Path $taskRoot $name
            if (!(Test-Path -LiteralPath $file -PathType Leaf)) { throw "Incomplete stage $role." }
            if ((Get-Item -LiteralPath $file).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Unexpected artifact link.' }
            if ($name -notin 'implementation-plan.json','developer-publication-evidence.json') {
                $copy = Join-Path $delivery $name
                [IO.File]::Copy($file,$copy)
                $file = $copy
                $files += @{uri=([uri]$file).AbsoluteUri;sha256=(Get-FileHash -LiteralPath $file).Hash;agent=$role}
            }
        }
    }
    $report = Join-Path $delivery 'report.json'
    Save-Ownership $report @{taskId=$TaskId;revision=$Task.revision;generation=$State.active.generation
        executionMode=$route.executionMode;roles=$policy.agentSequence;integration=$pins;files=$files}
    $files += @{uri=([uri]$report).AbsoluteUri;sha256=(Get-FileHash -LiteralPath $report).Hash;agent='orchestrator'}
    $files
}

while ($true) {
    $owner = Invoke-EcosystemFileLock -LockPath "$path.lock" -Action {
        $state = Read-Ownership $path
        if (!$state -or $state.workerPid -ne $PID -or !(Test-WorkerProcess $state) -or $state.owner -ne 'ecosystem') { return }
        if ($state.status -eq 'pausing') { Stop-AtCheckpoint $state; return }
        if (!$state.pending.Count) { $state.workerPid=0; Save-Ownership $path $state; return }
        $state.active = $state.pending[0]
        $state.pending = @($state.pending | Select-Object -Skip 1)
        $state.status = 'running'
        Save-Ownership $path $state
        $state
    }
    if (!$owner) { break }
    $status = 'blocked'
    $retry = $null
    $files = @()
    $job = $owner.active
    $sourceReceipt = $null
    $agentId = $job.target
    $message = "Unable to run $agentId. Existing work retained."
    $next = 'Check configured access, agent availability and diagnostics, then resume'
    $continuationFailure = @()
    try {
        $launch = & (Join-Path $PSScriptRoot 'Resolve-TaskLaunchConfig.ps1') -TaskId $TaskId -HostConfigPath $ConfigPath -CodexHome $CodexHome
        $task = Read-Ownership $native
        if ($job.action -in 'followup','integrate','switch' -and $task.status -eq 'completed') {
            $boundary = if ($job.action -eq 'integrate') { 'developer' } else { 'requirements_analyst' }
            # The revision boundary invalidates old results. Only the operator's
            # actual request may dispatch a specialist on this new revision.
            & (Join-Path $PSScriptRoot 'Reopen-AgentTask.ps1') @context -ExpectedRevision $task.revision -ResumeFrom $boundary -OperatorInputPending:($job.action -in 'followup','switch') -Reason 'Continue the same managed request with the new input.' | Out-Null
        }
        if ($job.action -ne 'package') {
            $run = @{TaskId=$TaskId;ConfigPath=$launch.ConfigPath;CodexHome=$CodexHome;Mode='manual';TaskSelector=$task.selector
                RepositoryIds=@($task.repositoryIds);ProjectId=$task.projectId;Resume=$true;TargetAgentId=$agentId}
            if ($job.action -eq 'integrate') {
                $previousRoute = Get-Content -LiteralPath (Join-Path $taskRoot $settings.workflow.orchestration.routingArtifact) -Tail 1 | ConvertFrom-Json
                $stages = $settings.workflow.orchestration.executionModes.($previousRoute.executionMode).agentSequence
                $integrationRoles = @($stages | Where-Object { $_ -in 'developer','reviewer','review_verifier','pipeline_monitor','knowledge_keeper' })
                Assert-IntegrationPreflight $task $integrationRoles @(Read-ControlLedger $taskRoot -IncludeUserComments)
                foreach ($role in $integrationRoles) {
                    & (Join-Path $PSScriptRoot 'Set-AgentTaskStatus.ps1') @context -AgentId $role -AgentStatus pending -Stage integration -Message 'Target changed. Repeat integration and independent checks.' | Out-Null
                }
                $run.UserInstruction = 'In the assigned clone integrate the current configured base, retain independent changes, resolve conflicts, repeat clean tests and report exact commits. Never bypass an approval.'
            }
            if ($job.action -eq 'health') {
                $current = Get-CurrentHostFailure $taskRoot $task
                if (!$current -or $current.Failure.agentId -ne $agentId -or $job.key -ne ('health-' + $current.Failure.failureSignature) -or
                    !$launch.Config.health.enabled -or !$launch.Config.health.automaticRecovery.enabled -or
                    (Get-OrchestrationView $taskRoot $owner '').questions.Count) { throw 'Health request changed.' }
                Write-ControlEvent $context dispatch 'Starting independent Health Check' 'Validate the repair before any retry' health_check
                $diagnosis = @(& (Join-Path $PSScriptRoot 'Start-AgentHealthRecovery.ps1') -TaskId $TaskId -FailurePath $current.Path -ConfigPath $launch.ConfigPath -CodexHome $CodexHome -SuppressExternalDelivery -SuppressTargetedResume)
                if ($diagnosis.Count -and $diagnosis[-1].PSObject.Properties['Status'] -and $diagnosis[-1].Status -eq 'external-dependency') {
                    $message = 'Health Check skipped because of an external provider failure.'
                    $next = 'Resolve the provider issue before requesting another run'
                    throw $message
                }
                $task = Read-Ownership $native
            }
            if ($job.action -eq 'revalidate') {
                $message = 'Host verification did not complete. Existing work retained.'
                $next = 'Inspect the validation receipt and current host revision'
                . (Join-Path $PSScriptRoot 'OwnerHealthValidation.ps1')
                $notice = if ($job.validation['decision'] -ceq 'automatic-installed-repair') {
                    'Automatically validating the installed repair'
                } else { 'Validating the installed repair at operator request' }
                Write-ControlEvent $context dispatch $notice 'Run the full suite before targeted resume' health_check
                $verification = Invoke-OwnerValidation $taskRoot $path $context
                $task = Read-Ownership $native
            }
            if ($job.action -eq 'resume' -and $agentId -eq 'orchestrator' -and $task.agentStatuses.orchestrator.status -eq 'failed') {
                if (Resolve-RemoteCheckFailure $taskRoot $task $owner $context $launch.Config) {
                    $task = Read-Ownership $native
                }
            }
            # A validated host-only repair goes back through normal coordination.
            # It cannot authorize a targeted retry of Health Check or a product role.
            $hostRepair = $job.action -eq 'revalidate' -and $agentId -eq 'health_check'
            if ($hostRepair) {
                $source = & (Join-Path $PSScriptRoot 'Get-EcosystemSourceFingerprint.ps1')
                if ($source.Dirty -or $source.Revision -ne $job.validation.sourceRevision -or
                    $task.agentStatuses.health_check.status -ne 'completed' -or
                    $task.agentStatuses.orchestrator.status -ne 'completed') { throw 'Revalidation was superseded.' }
                Write-ControlEvent $context checking 'Host repair verified' 'Check current delivery evidence before continuing' health_check
                $route = Get-Content -LiteralPath (Join-Path $taskRoot $launch.Config.workflow.orchestration.routingArtifact) -Tail 1 | ConvertFrom-Json
                if ($launch.Config.workflow.orchestration.executionModes.($route.executionMode).codeChangesAllowed -and
                    $task.agentStatuses.review_verifier.status -eq 'completed') {
                    $pins = @(Get-DeliveryPins $context $launch.Config)
                    Assert-DeliveryProof $taskRoot $job.generation $pins
                }
                $agentId = $run.TargetAgentId = 'orchestrator'
            }
            if ($job.action -eq 'health' -or ($job.action -eq 'revalidate' -and !$hostRepair) -or
                ($job.action -eq 'resume' -and $task.agentStatuses[$agentId].status -eq 'failed')) {
                $message = 'A failed role requires a validated Health Check repair.'
                $next = 'Verify the latest failure and the host validation receipt before resuming'
                $source = & (Join-Path $PSScriptRoot 'Get-EcosystemSourceFingerprint.ps1')
                if ($job.action -eq 'revalidate') {
                    $proof = $verification
                    if ($source.Revision -ne $job.validation.sourceRevision -or
                        $task.agentStatuses.health_check.status -ne 'completed' -or
                        $task.agentStatuses[$agentId].status -ne 'failed') { throw 'Revalidation was superseded.' }
                } else {
                    $proof = Get-OwnerHealthRetry $taskRoot $task $agentId $source.Revision
                    if (!$proof -and !$source.Dirty -and $agentId -eq 'orchestrator' -and
                        $job.action -in 'resume','health' -and $task.currentStage -in 'health_recovery','health_repair_routed') {
                        . (Join-Path $PSScriptRoot 'CatalogRecovery.ps1')
                        $proof = Confirm-CatalogRecovery $taskRoot $task $path $context $launch.Config $source.Revision
                    }
                }
                if ($source.Dirty -or !$proof -or !$launch.Config.health.enabled -or
                    !$launch.Config.health.automaticRecovery.enabled) { throw $message }
                Write-ControlEvent $context dispatch "Resuming $agentId after verified repair" 'Check the targeted retry limit' $agentId
                & (Join-Path $PSScriptRoot 'Start-HealthTargetedResume.ps1') @context @proof | Out-Null
            } else {
                Write-ControlEvent $context dispatch "Assigning $agentId" 'Inspect outcome and outstanding gates' $agentId
                $workflowOutput = @(& (Join-Path $PSScriptRoot 'Start-DevelopmentWorkflow.ps1') @run)
                $continuationFailure = @($workflowOutput | Where-Object { $_.PSObject.Properties['NextAgentId'] -and $_.PSObject.Properties['Reason'] -and $_.Status -eq 'failed' } | Select-Object -Last 1)
            }
        }
        $task = Read-Ownership $native
        $snapshot = Get-OrchestrationView $taskRoot $owner ''
        if ($job.action -eq 'package' -and $job['sourceHandoff']) {
            $message='Source handoff validation failed. No release or task change.'
            $next='Review the source preview, evidence and open decisions'
            Write-ControlEvent $context packaging 'Preparing reviewed source for Replit' 'Verify archive, instructions and rollback'
            . (Join-Path $PSScriptRoot 'ReviewedSource.ps1')
            $sourceReceipt = Invoke-SourceHandoff $taskRoot $context $launch.Config $owner $job.sourceHandoff
            $message='Reviewed source and Replit instructions available. Release checks remain open.'
            $next='Retrieve sourceHandoff with result and complete the listed checks in Replit'
        } elseif ($task.status -eq 'queued') {
            $retry=$job; $status='queued'; $message='Waiting for an isolated workspace'; $next='Retry through the capacity coordinator'
        } elseif ($snapshot.questions.Count -or $task.status -in 'held','review_pending','waiting_for_input') {
            $status='waiting'; $message=if ($snapshot.questions.Count) { 'Waiting for an operator decision' } else { "Waiting at $($task.currentStage)" }; $next='Receive a decision for this version'
        } elseif ($job['inputEventId'] -and $job.inputEventId -notin @(Get-RoutedFollowupIds $taskRoot)) {
            $message='Orchestrator did not route and acknowledge the current followup.'
            $next='Process the pending operator input before returning results'
        } elseif ($task.status -eq 'completed') {
            $message='Delivery checks incomplete. No files released.'
            $next='Inspect scope, integration and independent verification'
            $files = @(Get-OwnerResult $owner $task $launch.Config)
            $status='completed'; $message='All selected stages and delivery checks passed'; $next='Return verified results'
        } else {
            if ($continuationFailure.Count) {
                $message = [string]$continuationFailure[0].Reason
                $next = "Resolve the failed gate for $([string]$continuationFailure[0].NextAgentId) before continuing"
            } else {
                $message="Workflow stopped at $($task.currentStage)"
                $next='Resolve the recorded gate before continuing'
            }
        }
    } catch {
        $failure = $_.Exception.Message
        $location = [IO.Path]::GetFileName($_.InvocationInfo.ScriptName)
        $next = "$next. $location line $($_.InvocationInfo.ScriptLineNumber) ($($_.Exception.GetType().Name))"
        if ($job['sourceHandoff']) {
            $message='Source handoff validation failed. Existing workflow retained.'
        } elseif ($_.Exception.Data['deliveryRemoteUnavailable']) {
            $message = $failure
            $next = 'Check access to the configured remote branch, then resume to repeat the check'
        } elseif ($failure -in 'Integration required.','Fresh review required.' -and !$job['retried']) {
            $route = Get-Content -LiteralPath (Join-Path $taskRoot $settings.workflow.orchestration.routingArtifact) -Tail 1 | ConvertFrom-Json
            if ($settings.workflow.orchestration.executionModes.($route.executionMode).codeChangesAllowed) {
                $retry=@{action='integrate';key=$job.key;target='developer';generation=$job.generation;retried=$true}
                $status='rework'; $message='Base or reviewed version changed'; $next='Repeat integration, tests, review and independent verification'
            }
        } elseif ($failure -match '^(Missing route|Independent coverage is incomplete|Uncommitted workspace changes|Origin changed|Packaging requires|Incomplete stage|Delivery check failed at git|Untrusted workspace)') {
            $message=$failure
        }
        # Never forward command lines, credentials, agent reasoning or raw exception text.
    }
    $again = Invoke-EcosystemFileLock -LockPath "$path.lock" -Action {
        $state = Read-Ownership $path
        if ($state.workerPid -ne $PID) { return $false }
        if ($state.status -eq 'pausing') { Stop-AtCheckpoint $state; return $false }
        $state.active=$null
        if ($sourceReceipt) {
            if ($state.generation -eq $job.generation -and !$state.pending.Count) {
                $state['sourceHandoff']=$sourceReceipt
            } else {
                $message='Source request superseded. Preview the current revision again.'
            }
        }
        if ($status -eq 'completed' -and $state.pending.Count) {
            $handled = @(Get-RoutedFollowupIds $taskRoot)
            $state.pending = @($state.pending | Where-Object { !$_['inputEventId'] -or $_.inputEventId -notin $handled })
        }
        if ($retry) { $state.pending = @($retry)+@($state.pending) }
        if ($state.pending.Count -and $status -eq 'completed') {
            $state.status='queued'
        } else {
            $state.status=$status
            if ($status -eq 'completed') { $state.artifacts=$files }
            Write-ControlEvent $context $status $message $next $agentId
        }
        if (!$state.pending.Count) { $state.workerPid=0 }
        Save-Ownership $path $state
        return [bool]$state.pending.Count
    }
    if (!$again) {
        if ($status -eq 'blocked' -and $job.action -ne 'revalidate' -and !$job['sourceHandoff']) {
            Request-HostRecovery $root $TaskId $ConfigPath $CodexHome -ValidationOnly:($job.action -eq 'health') | Out-Null
        }
        break
    }
    if ($status -eq 'queued') { Start-Sleep -Seconds 5 }
}
