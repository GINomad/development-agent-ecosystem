#Requires -Version 7.0
[CmdletBinding()]
param(
    [object]$Request,
    [string]$ConfigPath=(Join-Path $PSScriptRoot '../config/agents.json'),
    [string]$CodexHome
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if ($env:ECOSYSTEM_MCP_SESSION_PATH) { throw 'Only an operator may use task control.' }
$stdio = $null -eq $Request
if ($stdio) { $Request = [Console]::In.ReadToEnd() }
$json = if ($Request -is [string]) { $Request } else { ConvertTo-Json -InputObject $Request -Compress -Depth 32 }
if ($json.Length -gt 131072) { throw 'Request is too large.' }
$command = $json | ConvertFrom-Json -AsHashtable
if ($command -isnot [Collections.IDictionary]) { throw 'Expected one command.' }
$operation = [string]$command['action']
$identity = [string]$command['taskId']
$key = [string]$command['requestId']
Import-Module (Join-Path $PSScriptRoot 'AgentEcosystem.psm1') -Force
. (Join-Path $PSScriptRoot 'TaskOwnership.ps1')

function ConvertTo-StableValue($Value) {
    if ($Value -is [Collections.IDictionary]) {
        $result=[ordered]@{}
        foreach ($name in @($Value.psbase.Keys | Sort-Object -CaseSensitive)) {
            $result[$name]=ConvertTo-StableValue $Value[$name]
        }
        return $result
    }
    if ($Value -is [array]) {
        $items=[Collections.Generic.List[object]]::new()
        foreach ($item in $Value) { $items.Add((ConvertTo-StableValue $item)) }
        return ,$items.ToArray()
    }
    return $Value
}

function Assert-Transfer {
    param($Transfer)
    if ($Transfer -isnot [Collections.IDictionary] -or !([string]$Transfer.goal).Trim()) { throw 'A user goal is required.' }
    foreach ($name in 'decisions','materials','constraints','acceptance','permissions','deliverables','questions','results','versions','failures') {
        if ($Transfer[$name] -isnot [array]) { throw "Missing handoff array $name." }
    }
    foreach ($item in $Transfer.materials) {
        if ($item -isnot [Collections.IDictionary] -or !$item.source -or !$item.content) { throw 'Materials need source and content.' }
    }
    if (!$Transfer.acceptance.Count) { throw 'Supply acceptance criteria.' }
}

function Invoke-OperatorCommand {
    if ($operation -eq 'discuss') { return @{status='discussion';started=$false} }
    if ($operation -notin 'start','followup','answer','resume','pause','switch','package','status','sync','result','finish','revalidate') {
        throw 'Unsupported operator action.'
    }
    if (!$identity) { return @{status='identify-task';started=$false} }
    $profile = Resolve-EcosystemConfigPath $ConfigPath
    $settings = Get-EcosystemConfig -ConfigPath $profile -CodexHome $CodexHome
    $root = Get-EcosystemStateRoot -Config $settings -CodexHome $CodexHome
    $path = Get-OwnershipPath $root $identity
    $taskRoot = Join-Path $root "tasks/$identity"
    $native = Join-Path $taskRoot 'task.json'
    $context = @{TaskId=$identity;ConfigPath=$profile;CodexHome=$CodexHome}
    $readOnly = $operation -in 'status','sync','result'
    if (!$readOnly -and $key -cnotmatch '^[A-Za-z0-9._:-]{8,150}$') { throw 'Supply a stable requestId.' }
    Invoke-EcosystemFileLock -LockPath "$path.lock" -Action {
        $record = Read-Ownership $path
        $task = Read-Ownership $native
        if ($record -and $record.taskId -cne $identity) { throw 'Use the original task identity.' }
        if ($readOnly) {
            if (!$record -and !$task) { throw 'Unknown task.' }
            $view = Get-OrchestrationView $taskRoot $record $command['cursor'] -WithEvents:($operation -eq 'sync')
            if ($operation -eq 'result' -and $record -and $record.owner -eq 'ecosystem' -and
                $record['sourceHandoff'] -and $record.status -eq 'blocked' -and
                $record.sourceHandoff.binding.generation -eq $record.generation -and
                $record.sourceHandoff.binding.revision -eq $task.revision) {
                . (Join-Path $PSScriptRoot 'ReviewedSource.ps1')
                Assert-SourceArtifacts $taskRoot $record.sourceHandoff
                $view | Add-Member -NotePropertyName sourceHandoff -NotePropertyValue $record.sourceHandoff
            }
            if ($operation -eq 'result' -and $record -and $record.owner -eq 'ecosystem' -and $record.status -ne 'completed') {
                $interim = @(Get-InterimDocuments $taskRoot $identity)
                if ($interim.Count) { $view | Add-Member -NotePropertyName interimArtifacts -NotePropertyValue $interim }
            }
            if ($operation -eq 'result' -and $record -and $record.status -eq 'completed') {
                $prefix = [IO.Path]::GetFullPath((Join-Path $taskRoot 'delivery')) + [IO.Path]::DirectorySeparatorChar
                foreach ($file in $record.artifacts) {
                    $uri = [uri]$file.uri
                    if (!$uri.IsFile -or !$uri.LocalPath.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase) -or
                        !(Test-Path -LiteralPath $uri.LocalPath -PathType Leaf) -or
                        (Get-FileHash -LiteralPath $uri.LocalPath).Hash -ne $file.sha256) {
                        throw 'Delivery integrity check failed. Request a new package from the same owner.'
                    }
                }
            }
            return @{taskId=$identity;orchestration=$view}
        }
        $canonical = ConvertTo-Json -InputObject (ConvertTo-StableValue $command) -Depth 32 -Compress
        $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($canonical)))
        if ($record -and $record.receipts.Contains($key)) {
            $saved = $record.receipts[$key]
            if ($saved.hash -cne $hash) { throw 'A request ID cannot be reused for a different command.' }
            if ($record.status -eq 'queued') { Start-OwnershipWorker $record $path $profile $CodexHome }
            return $saved.reply
        }
        if ($record -and $record['pendingKnowledge'] -and $record.pendingKnowledge.requestHash -cne $hash) {
            throw 'Retry the pending knowledge publication with the original finish request.'
        }
        if (!$record) {
            if ($operation -ne 'start') { throw 'Choose the owner of this task first.' }
            $record = @{taskId=$identity;version=0;owner='';status='choice';receipts=@{};pending=@();workerPid=0
                checkpoint=$null;artifacts=@();generation=0;formats=@();active=$null;handoff=$null}
        }
        if ($operation -eq 'start' -and $record.status -eq 'choice' -and !$command['mode']) {
            $ask = !$record.Contains('promptId')
            if ($ask) { $record['promptId']=$key; Save-Ownership $path $record }
            return @{taskId=$identity;status='choice';started=$false;promptId=$record['promptId'];notify=$ask
                question='Как выполнить задачу — в обычном чате или через Оркестратора?'
                options=@('В обычном чате','Через Оркестратора')}
        }
        if ($operation -eq 'start' -and $record.owner) { throw 'This task has an owner. Use status or followup.' }
        if ($operation -ne 'start' -and (!$record.owner -or [int]$command['version'] -ne $record.version)) { throw 'Stale task version. Sync and reconcile first.' }
        $live = Test-WorkerProcess $record
        $target = 'orchestrator'
        $enqueue = $false
        $diagnosis = $null
        $handoffRequest = $null
        if ($operation -eq 'package' -and $command.Contains('purpose')) {
            if ($command['purpose'] -cne 'reviewed-source' -or $command['prepareOnly'] -isnot [bool] -or
                !$task -or $record.owner -ne 'ecosystem' -or $record.status -ne 'blocked' -or
                $live -or $record.active -or $record.pending.Count -or $command['formats'] -isnot [array] -or
                ($command.formats -join ',') -cne 'zip,replit') { throw 'Expected a stopped source handoff request.' }
            $bound = & (Join-Path $PSScriptRoot 'Resolve-TaskLaunchConfig.ps1') -TaskId $identity -HostConfigPath $profile -CodexHome $CodexHome
            . (Join-Path $PSScriptRoot 'VerifiedDelivery.ps1')
            . (Join-Path $PSScriptRoot 'ReviewedSource.ps1')
            $plan = Get-SourceReview $taskRoot $context $bound.Config $record
            if ($command.prepareOnly) {
                return @{taskId=$identity;version=$record.version;status='reviewed-source-preview';binding=$plan.binding;confirmation=$plan.confirmation}
            }
            $handoffRequest = Get-SourceRequest $command $plan
        }
        $inputEventId = $null
        $phase = ''
        $message = ''
        $next = ''
        if ($operation -in 'start','switch') {
            if ($command['mode'] -notin 'chat','ecosystem' -or $command['mode'] -eq $record.owner) { throw 'Specify the new owner explicitly.' }
            if ($operation -eq 'switch' -and ($live -or $record.status -ne 'paused' -or !$record.checkpoint)) { throw 'Wait for a saved, stopped checkpoint.' }
            if ($task -and (($operation -eq 'start' -and $task.status -in 'running','queued') -or ($task['workflowProcessId'] -and (Get-Process -Id $task['workflowProcessId'] -ErrorAction SilentlyContinue)))) {
                throw 'The previous workflow must stop before handoff.'
            }
            if ($task) {
                $coordinatorPath = Resolve-EcosystemPath -Value $settings.workflow.workspaceScheduling.coordinatorStatePath -Config $settings -CodexHome $CodexHome
                $coordinator = Read-Ownership $coordinatorPath
                if ($coordinator -and @($coordinator.leases | Where-Object taskId -eq $identity).Count) { throw 'Wait for workspace lease release.' }
            }
            if ($task -and $operation -eq 'start' -and $command['mode'] -eq 'chat') { throw 'Adopt the existing workflow and pause it before switching.' }
            $record.owner = $command['mode']
            $record.version++
            $record.status = 'active'
            if ($record.owner -eq 'ecosystem') {
                Assert-Transfer $command['handoff']
                $scope = @($command['repositoryIds'] | Sort-Object -Unique)
                $project = [string]$command['projectId']
                if ($record['chatScope'] -and ($record.chatScope.projectId -cne $project -or
                    (Compare-Object @($record.chatScope.repositoryIds) $scope -CaseSensitive))) { throw 'Existing chat scope differs.' }
                $selector = ([string]$command['selector']).Trim()
                $valid = @($settings.projects | Where-Object { $_.id -eq $project -and $_.enabled })
                if (!$selector -or !$scope.Count -or $valid.Count -ne 1) { throw 'A configured project, repository scope and selector are required.' }
                foreach ($repo in $scope) {
                    if (!$repo -or $repo -notin $valid[0].repositoryIds -or $repo -notin @($settings.repositories | Where-Object enabled | ForEach-Object id)) {
                        throw 'Repository outside enabled project scope.'
                    }
                }
                if ($task -and ($task.selector -cne $selector -or $task.projectId -ne $project -or
                    (Compare-Object @($task.repositoryIds) $scope))) { throw 'Existing task scope differs.' }
                if (!$task) {
                    Invoke-EcosystemFileLock -LockPath (Join-Path $root 'operator/intake.lock') -Action {
                        foreach ($folder in Get-ChildItem -LiteralPath (Join-Path $root 'tasks') -Directory -ErrorAction SilentlyContinue) {
                            $other = Read-Ownership (Join-Path $folder.FullName 'task.json')
                            if ($other -and $other.projectId -eq $project -and $other.selector -eq $selector -and $other.status -ne 'completed') {
                                throw "Existing task $($other.taskId). Continue that task."
                            }
                        }
                        & (Join-Path $PSScriptRoot 'New-AgentTask.ps1') @context -Mode manual -TaskName $command['taskName'] -TaskType $command['taskType'] -TaskSelector $selector -ProjectId $project -RepositoryIds $scope | Out-Null
                    }
                }
                $record.handoff = $command['handoff']
                $record.formats = @($command['handoff'].deliverables | Where-Object { $_ -in 'zip','patch','replit' })
                $record.generation++
                $phase='accepted'; $message='Workflow Orchestrator accepted the handoff'; $next='Select scope and assign work'
                $enqueue=$true
            } elseif ($task) {
                $record.pending = @()
                $phase='paused'; $message='Checkpoint transferred to chat'; $next='Chat owns execution'
            } elseif ($command['projectId'] -or $command['repositoryIds']) {
                . (Join-Path $PSScriptRoot 'ChatTaskKnowledge.ps1')
                $record.chatScope = Get-ChatKnowledgeScope $settings $command
            }
        } elseif ($operation -eq 'pause') {
            if ($record.status -eq 'paused') { throw 'Already paused.' }
            if ($record.owner -eq 'chat') {
                if ($command['stopped'] -isnot [bool] -or !$command['stopped']) { throw 'Confirm that chat execution has stopped.' }
                Assert-Transfer $command['checkpoint']
                $record.checkpoint = $command['checkpoint']
            } else {
                if (!$live -and $record.active) { throw 'Recover the interrupted run before transferring ownership.' }
                $record.checkpoint = @{taskId=$identity;revision=$task.revision;stage=$task.currentStage;artifacts=$record.artifacts
                    pending=$record.pending;handoff=$record.handoff;workspaces='Preserved in place. Inspect local changes before editing.'}
                $phase='pausing'; $message='Stopping at the next safe role boundary'; $next='Preserve workspaces and release the lease'
            }
            $record.status = if ($live) {'pausing'} else {'paused'}
            if ($task -and !$live) { $phase='paused'; $message='Stopped with a saved checkpoint'; $next='Await resume or explicit transfer' }
            $record.version++
        } elseif ($record.owner -eq 'chat') {
            if ($operation -eq 'finish') {
                if ($live -or $record.status -notin 'active','completed') { throw 'Resume chat execution before finishing.' }
                if ($task -or $record['chatScope'] -or $command['projectId'] -or $command['repositoryIds'] -or $command['knowledge']) {
                    . (Join-Path $PSScriptRoot 'ChatTaskKnowledge.ps1')
                    # Two different tasks can claim the same new catalog ID.
                    # Serialize the version check and publication across chat owners.
                    $record.knowledge = Invoke-EcosystemFileLock -LockPath (Join-Path $root 'operator/chat-publication.lock') -TimeoutSeconds 900 -Action {
                        Publish-ChatTaskKnowledge $settings $profile $CodexHome $record $task $command $hash
                    }
                    $record.Remove('pendingKnowledge')
                } elseif ($command['noProject'] -isnot [bool] -or !$command.noProject) {
                    throw 'Supply the project scope and knowledge, or explicitly confirm noProject for unscoped work.'
                }
                $record.version++
                $record.status='completed'
            }
            elseif ($operation -eq 'resume' -and $record.status -eq 'paused') { $record.status='active'; $record.version++ }
            elseif ($operation -ne 'followup' -or $record.status -ne 'active') { throw 'Chat owns this task. No workflow was started.' }
        } else {
            if ($record.status -eq 'pausing' -or ($record.status -eq 'paused' -and $operation -ne 'resume')) { throw 'Execution is paused.' }
            if ($operation -eq 'finish') { throw 'Only the workflow can close a managed task.' }
            if (!$live -and $record.active -and $operation -ne 'resume') { throw 'Interrupted worker. Resume at the recorded checkpoint.' }
            if ($operation -eq 'revalidate') {
                if ($live -or $record.status -ne 'blocked' -or $record.active -or $record.pending.Count -or
                    $command['decision'] -cnotin 'validate-installed-repair','automatic-installed-repair','validate-updated-repair' -or
                    (Get-OrchestrationView $taskRoot $record '').questions.Count) { throw 'Expected an explicit decision for a stopped task.' }
                . (Join-Path $PSScriptRoot 'OwnerHealthValidation.ps1')
                $bound = & (Join-Path $PSScriptRoot 'Resolve-TaskLaunchConfig.ps1') -TaskId $identity -HostConfigPath $profile -CodexHome $CodexHome
                if (!$bound.Config.health.enabled) { throw 'Health checks are disabled.' }
                $candidate = Get-ValidationCandidate $taskRoot $task $command $bound.Config $CodexHome
                $reservation = 'lastValidationAttempt'
                if ($candidate.priorRequest) {
                    if ($record['lastValidationAttempt'] -cne $command.attemptId -or
                        !$record.receipts.Contains($candidate.priorRequest) -or
                        $record.receipts[$candidate.priorRequest].reply.version -ne $record.version) { throw 'Previous host check is not current.' }
                    $reservation = 'lastUpdatedValidationAttempt'
                }
                if ($record[$reservation] -eq $command.attemptId -or
                    (Test-Path -LiteralPath (Join-Path $taskRoot $candidate.receiptName))) {
                    throw 'That validation has already been requested.'
                }
                $record[$reservation] = $command.attemptId
                $validation = @{decision=$command.decision;attemptId=$command.attemptId;failureSignature=$command.failureSignature
                    taskRevision=$command.taskRevision;sourceRevision=$command.sourceRevision;evidenceHash=$candidate.evidenceHash}
                if ($candidate.priorRequest) { $validation.previousRevision = $command.previousRevision }
                $target = $candidate.agent
                $enqueue = $true
            } elseif ($operation -eq 'resume') {
                if ($live -or $record.status -eq 'completed') { throw 'No stopped work to resume.' }
                if ((Get-OrchestrationView $taskRoot $record '').questions.Count) { throw 'Answer the outstanding question before resuming its stage.' }
                if ($record.status -eq 'blocked' -and !$record.active -and !$record.pending.Count -and
                    $task -and !$task['workflowProcessId'] -and $task.agentStatuses.health_check.status -eq 'failed') {
                    $bound = & (Join-Path $PSScriptRoot 'Resolve-TaskLaunchConfig.ps1') -TaskId $identity -HostConfigPath $profile -CodexHome $CodexHome
                    $diagnosis = Get-PendingHostRecovery $taskRoot $task $record $bound.Config -OperatorResume
                }
                if ($record.active) {
                    if ($task['workflowProcessId'] -and (Get-Process -Id $task['workflowProcessId'] -ErrorAction SilentlyContinue)) { throw 'Workflow is still active.' }
                    $record.pending = @($record.active) + @($record.pending)
                    $record.active = $null
                }
                if ($record.status -eq 'paused') {
                    $record.status = 'queued'
                    $record.version++
                }
                $enqueue = !$record.pending.Count
            } elseif ($operation -eq 'package') {
                if (!$command['formats'] -or @($command['formats'] | Where-Object { $_ -notin 'zip','patch','replit' }).Count) { throw 'Invalid delivery format.' }
                if (!$handoffRequest) { $record.formats = @($record.formats + @($command['formats']) | Sort-Object -Unique) }
                $enqueue = $true
            } else {
                if (!([string]$command['text']).Trim()) { throw 'Supply operator input.' }
                $argsForComment = @{Author='user';Text=$command['text'];RequestId=$key}
                if ($operation -eq 'answer') {
                    $snapshot = Get-OrchestrationView $taskRoot $record ''
                    $question = @($snapshot.questions | Where-Object questionId -eq $command['questionId'])
                    if ($question.Count -ne 1 -or $command['revision'] -ne $task.revision -or $question[0].revision -ne $task.revision) {
                        throw 'Stale or missing question.'
                    }
                    $argsForComment.QuestionId = $command['questionId']
                    $target = $question[0].agent
                } else {
                    $argsForComment.TargetAgentId = 'orchestrator'
                    $record.generation++
                }
                $inputComment = & (Join-Path $PSScriptRoot 'Add-TaskComment.ps1') @context @argsForComment
                if ($operation -eq 'followup') { $inputEventId = $inputComment.CommentId }
                $enqueue = $true
            }
            $phase='queued'; $message='Operator instruction recorded'; $next='Continue at the next safe checkpoint'
            if ($operation -eq 'revalidate' -and $command.decision -ceq 'automatic-installed-repair') {
                $message='Automatic revalidation scheduled'
                $next='Check the installed repair before resuming'
            }
        }
        if ($enqueue) {
            $job = @{action=$operation;key=$key;target=$target;generation=$record.generation}
            if ($handoffRequest) {
                $job.sourceHandoff = $handoffRequest
                $record.Remove('sourceHandoff')
                $message = 'Orchestrator accepted a reviewed source handoff'
                $next = 'Verify the patch and list deferred checks for Replit'
            }
            if ($diagnosis) {
                $job = $diagnosis
                if ($record['lastHealthRequest'] -eq $job.key) { $record['lastReclassifiedRequest'] = $job.key }
                $record['lastHealthRequest'] = $job.key
                $target = 'health_check'
                $message = 'Scheduling diagnosis of the later failure'
                $next = 'Require a fresh validated repair before targeted resume'
            }
            if ($operation -eq 'revalidate') { $job.validation = $validation }
            if ($inputEventId) { $job.inputEventId = $inputEventId }
            $record.pending = @($record.pending) + @($job)
        }
        if ($record.pending.Count -and $record.owner -eq 'ecosystem' -and $record.status -notin 'paused','pausing') {
            $record.status = if ($live) {'running'} else {'queued'}
        }
        if ($phase) { Write-ControlEvent $context $phase $message $next $target $key }
        $reply = @{taskId=$identity;owner=$record.owner;version=$record.version;status=$record.status;requestId=$key;accepted=$true}
        if ($operation -eq 'finish' -and $record['knowledge']) { $reply.knowledge = $record.knowledge }
        $record.receipts[$key] = @{hash=$hash;reply=$reply}
        Save-Ownership $path $record
        if ($record.status -eq 'queued') { Start-OwnershipWorker $record $path $profile $CodexHome }
        return $reply
    }
}
$response = Invoke-OperatorCommand
if ($stdio) { $response | ConvertTo-Json -Depth 40 -Compress } else { $response }
