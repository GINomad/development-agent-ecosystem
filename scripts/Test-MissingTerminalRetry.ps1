[CmdletBinding()]
param(
    [Parameter(Mandatory)] $Failure,
    [Parameter(Mandatory)] $Task,
    [Parameter(Mandatory)] $Policy,
    [Parameter(Mandatory)][string] $TaskRoot,
    [string] $ExecutionRunId,
    [string] $WorkspaceLeaseId
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# This path handles loss of the role's final status, not a repair of ecosystem
# source. Only the host's terminal-state check can supply this failure record.
if ($Policy.PSObject.Properties['retryMissingTerminalStatus'] -and
    -not $Policy.retryMissingTerminalStatus) { return $false }
foreach ($key in 'taskId','agentId','executionAgentId','executionRunId','executionAttemptId',
                 'stage','exitCode','disposition','summary','diagnostic','failureId','failureSignature') {
    if (-not $Failure.PSObject.Properties[$key] -or
        [string]::IsNullOrWhiteSpace([string]$Failure.$key)) { return $false }
}
foreach ($key in 'taskId','executionRunId','workspaceLeaseId','workflowAttemptId','workflowAttemptAgentId','status','currentStage','agentStatuses') {
    if (-not $Task.PSObject.Properties[$key]) { return $false }
}
$role = [string]$Failure.agentId
if (-not $ExecutionRunId -or -not $WorkspaceLeaseId -or
    $Failure.taskId -ne $Task.taskId -or $Failure.executionRunId -ne $ExecutionRunId -or
    $Task.executionRunId -ne $ExecutionRunId -or $Task.workspaceLeaseId -ne $WorkspaceLeaseId -or
    $Task.workflowAttemptId -ne $Failure.executionAttemptId -or $Task.workflowAttemptAgentId -ne $role -or
    $Failure.executionAgentId -ne $role -or $role -notin @($Policy.allowedAgentIds) -or
    $role -notin @('requirements_analyst','developer','reviewer','review_verifier','knowledge_keeper') -or
    $Task.status -ne 'failed' -or $Task.currentStage -ne 'failed' -or
    -not $Task.agentStatuses.PSObject.Properties[$role] -or $Task.agentStatuses.$role.status -ne 'failed' -or
    $Failure.stage -ne 'failed' -or $Failure.disposition -ne 'active' -or [string]$Failure.exitCode -ne '0' -or
    $Failure.summary -notmatch "^Targeted agent '$role' host run ended without a terminal agent status; current status is '(running|pending)'\.") {
    return $false
}
try {
    $errorRecord = $Failure.diagnostic | ConvertFrom-Json
    if ($errorRecord.scriptName -ne (Join-Path $PSScriptRoot 'Assert-TargetAgentTerminalState.ps1')) { return $false }
    # A late result, a superseding failure, or a request for input takes
    # precedence. Require the exact attempt recorded by Write-AgentFailure.
    $ledger = Join-Path $TaskRoot 'task-ledger.jsonl'
    $found = $false
    $publication = $null
    # Release the file before any early return so the next workflow event
    # can be appended immediately on Windows.
    foreach ($line in [IO.File]::ReadAllLines($ledger)) {
        if (-not $line.Trim()) { continue }
        $event = $line | ConvertFrom-Json
        if ($role -eq 'knowledge_keeper' -and $event.actor -eq $role) {
            if ($event.type -eq 'knowledge-updated') { $publication = $event }
            if ($event.type -in @('knowledge-indexed','agent-result')) { $publication = $null }
        }
        if ($event.type -eq 'agent-failure' -and $event.actor -eq $role) {
            $found = @($event.evidence) -contains "execution-run:$ExecutionRunId" -and
                @($event.evidence) -contains "execution-attempt:$($Failure.executionAttemptId)" -and
                [IO.Path]::GetFileName([string]$event.artifact) -like "agent-failure-*-$($Failure.failureId).json"
        }
        elseif ($found -and ($event.type -in @('question-opened','external-action','task-reopened') -or
                   ($event.actor -eq $role -and $event.type -eq 'agent-result'))) { return $false }
    }
    if ($role -eq 'knowledge_keeper') {
        # A final publication can be retried only from the two validated
        # artifacts for this exact attempt. Never replay a partial update.
        if (-not $found -or -not $publication -or $Task.closure.status -ne 'knowledge-update-pending' -or
            $publication.evidence -notcontains "execution-run:$ExecutionRunId" -or
            $publication.evidence -notcontains "execution-attempt:$($Failure.executionAttemptId)") { return $false }
        foreach ($name in 'knowledge-update','task-summary') {
            $hash = (Get-FileHash -LiteralPath (Join-Path $TaskRoot "$name.json") -Algorithm SHA256 -ErrorAction Stop).Hash
            if ($publication.evidence -notcontains "${name}-sha256:$hash") { return $false }
        }
    }
    return $found
}
catch { return $false }
