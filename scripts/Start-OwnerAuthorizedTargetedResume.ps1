[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9._-]+$')][string] $TaskId,
    [Parameter(Mandatory)][ValidateSet('reviewer')][string] $TargetAgentId,
    [Parameter(Mandatory)][ValidatePattern('^[a-f0-9]{64}$')][string] $FailureSignature,
    [Parameter(Mandatory)][string] $FailurePath,
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9]{16,128}$')][string] $OwnerAnswerEventId,
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9]{16,128}$')][string] $QuestionId,
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9]{16,128}$')][string] $ReviewerInputEventId,
    [Parameter(Mandatory)][ValidatePattern('^[a-f0-9]{40,64}$')][string] $SourceRevision,
    [Parameter(Mandatory)][ValidatePattern('^[a-f0-9]{40,64}$')][string] $SourceTree,
    [switch] $PrepareOnly,
    [switch] $ElevatedApproved,
    [string] $ConfigPath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'config\agents.json'),
    [string] $CodexHome
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'AgentEcosystem.psm1') -Force
$config = Get-EcosystemConfig -ConfigPath $ConfigPath -CodexHome $CodexHome
$taskRoot = Join-Path (Get-EcosystemStateRoot -Config $config -CodexHome $CodexHome) "tasks\$TaskId"
$taskPath = Join-Path $taskRoot 'task.json'
$ledgerPath = Join-Path $taskRoot 'task-ledger.jsonl'
$failurePath = [IO.Path]::GetFullPath($FailurePath)
$allowedRoot = [IO.Path]::GetFullPath($taskRoot) + [IO.Path]::DirectorySeparatorChar
if (-not (Test-Path -LiteralPath $taskPath -PathType Leaf) -or -not (Test-Path -LiteralPath $ledgerPath -PathType Leaf) -or -not $failurePath.StartsWith($allowedRoot, [StringComparison]::OrdinalIgnoreCase) -or -not (Test-Path -LiteralPath $failurePath -PathType Leaf)) { throw 'Manual targeted resume requires existing task, ledger, and public failure evidence inside the task root.' }
$task = Get-Content -LiteralPath $taskPath -Raw -Encoding UTF8 | ConvertFrom-Json
if (-not $task.PSObject.Properties['agentStatuses'] -or -not $task.agentStatuses.PSObject.Properties[$TargetAgentId] -or [string]$task.agentStatuses.$TargetAgentId.status -ne 'failed') { throw "Manual targeted resume requires '$TargetAgentId' to remain failed." }
$failure = Get-Content -LiteralPath $failurePath -Raw -Encoding UTF8 | ConvertFrom-Json
if ([string]$failure.agentId -ne $TargetAgentId -or [string]$failure.failureSignature -ne $FailureSignature) { throw 'Manual targeted resume failure binding does not match the failed target.' }
$taskRepositoryIds = @(if ($task.PSObject.Properties['repositoryIds']) { @($task.repositoryIds) } elseif ($task.PSObject.Properties['repositoryId']) { @([string]$task.repositoryId) } else { @() })
if ($taskRepositoryIds.Count -ne 1) { throw 'Manual targeted resume requires exactly one task repository workspace.' }
$workspace = & (Join-Path $PSScriptRoot 'Resolve-TaskWorkspace.ps1') -TaskId $TaskId -RepositoryId ([string]$taskRepositoryIds[0]) -AllowReleased -ConfigPath $ConfigPath -CodexHome $CodexHome
$workspacePath = [string]$workspace.Path
$actualRevision = (@(& git -C $workspacePath rev-parse HEAD 2>&1) | Select-Object -Last 1).Trim().ToLowerInvariant()
$actualTree = (@(& git -C $workspacePath rev-parse 'HEAD^{tree}' 2>&1) | Select-Object -Last 1).Trim().ToLowerInvariant()
$workingChanges = @(& git -C $workspacePath status --porcelain 2>&1)
if ($LASTEXITCODE -ne 0 -or $actualRevision -ne $SourceRevision.ToLowerInvariant() -or $actualTree -ne $SourceTree.ToLowerInvariant() -or $workingChanges.Count -ne 0) { throw 'Task workspace source does not exactly match the requested clean revision and tree.' }
$events = @(Get-Content -LiteralPath $ledgerPath -Encoding UTF8 | Where-Object { $_ } | ForEach-Object { $_ | ConvertFrom-Json })
$answer = @($events | Where-Object { [string]$_.eventId -eq $OwnerAnswerEventId -and [string]$_.type -eq 'user-comment' -and [string]$_.actor -eq 'user' -and @($_.evidence) -contains $QuestionId } | Select-Object -First 1)
$resolved = @($events | Where-Object { [string]$_.type -eq 'question-resolved' -and [string]$_.actor -eq 'user' -and @($_.evidence) -contains $QuestionId -and @($_.evidence) -contains $OwnerAnswerEventId } | Select-Object -First 1)
$input = @($events | Where-Object { [string]$_.eventId -eq $ReviewerInputEventId -and [string]$_.type -eq 'workflow-input-routed' -and [string]$_.targetAgentId -eq $TargetAgentId -and @($_.evidence) -contains $OwnerAnswerEventId } | Select-Object -First 1)
if (-not $answer.Count -or -not $resolved.Count -or -not $input.Count) { throw 'Manual targeted resume requires an exact user answer, linked resolved question, and unconsumed Reviewer route.' }
$acknowledged = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
foreach ($event in @($events | Where-Object { [string]$_.type -eq 'user-comment-acknowledged' })) { foreach ($id in @($event.evidence)) { if ($id) { $null = $acknowledged.Add([string]$id) } } }
if ($acknowledged.Contains($ReviewerInputEventId)) { throw 'Reviewer route was already consumed.' }
$receiptPath = Join-Path $taskRoot ("manual-targeted-resume-exception-$FailureSignature.json")
if (Test-Path -LiteralPath $receiptPath -PathType Leaf) { throw 'Manual targeted-resume exception was already consumed for this failure signature.' }
$receipt = [ordered]@{ schemaVersion=1; status='consumed'; consumedAtUtc=[DateTime]::UtcNow.ToString('o'); taskId=$TaskId; targetAgentId=$TargetAgentId; failureSignature=$FailureSignature; failurePath=$failurePath; ownerAnswerEventId=$OwnerAnswerEventId; questionId=$QuestionId; reviewerInputEventId=$ReviewerInputEventId; workspaceManifestPath=[string]$workspace.ManifestPath; workspacePath=$workspacePath; sourceRevision=$SourceRevision; sourceTree=$SourceTree; automaticHealthRecovery=$false; healthRepairRequired=$false; maxAdditionalAttempts=1 }
if ($PrepareOnly) { return [pscustomobject]@{ Status='validated'; Receipt=$receipt; AuthorizationPath=$receiptPath } }
try { $stream = [IO.File]::Open($receiptPath, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None); try { $writer = [IO.StreamWriter]::new($stream, (New-Object Text.UTF8Encoding($false))); try { $writer.Write(($receipt | ConvertTo-Json -Depth 8) + [Environment]::NewLine) } finally { $writer.Dispose() } } finally { $stream.Dispose() } }
catch { throw 'Unable to consume the one-time manual targeted-resume exception.' }
& (Join-Path $PSScriptRoot 'Add-TaskEvent.ps1') -TaskId $TaskId -Actor ecosystem -Type continuation-requested -Summary 'Consumed explicit owner-authorized one-time Reviewer continuation without Health repair.' -Artifact $receiptPath -Evidence @($FailureSignature,$OwnerAnswerEventId,$QuestionId,$ReviewerInputEventId,"source-revision:$SourceRevision","source-tree:$SourceTree") -TargetAgentId $TargetAgentId -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
return & (Join-Path $PSScriptRoot 'Start-DevelopmentWorkflow.ps1') -Mode ([string]$task.mode) -TaskId $TaskId -TaskSelector ([string]$task.selector) -Resume -TargetAgentId $TargetAgentId -SkipChainContinuation -ManualTargetedResumeAuthorizationPath $receiptPath -ElevatedApproved:$ElevatedApproved -ConfigPath $ConfigPath -CodexHome $CodexHome
