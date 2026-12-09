[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9._-]+$')][string] $TaskId,
    [Parameter(Mandatory)][string] $Diagnostic,
    [string] $ExecutionRunId,
    [string] $ExecutionAttemptId,
    [string] $ConfigPath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'config\agents.json'),
    [string] $CodexHome
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# A nested targeted workflow can throw through an Orchestrator continuation.
# Terminalize the abandoned target before the outer host records its own failure,
# so recovery can retry the failed role rather than leaving an impossible running
# state after the process exits.
if ($Diagnostic -notmatch "Targeted agent '([a-z][a-z0-9_]*)' host run ended without a terminal agent status; current status is '([^']+)'") {
    return [pscustomobject]@{ Resolved=$false; AgentId=$null; FailurePath=$null }
}

$agentId = $Matches[1]
$currentStatus = $Matches[2]
if ($currentStatus -in @('completed','waiting','failed','skipped')) {
    return [pscustomobject]@{ Resolved=$false; AgentId=$agentId; FailurePath=$null }
}

$failureParameters = @{
    TaskId = $TaskId
    AgentId = $agentId
    ExecutionAgentId = $agentId
    Stage = 'unterminated_targeted_host_run'
    Summary = "Targeted agent '$agentId' exited its host run without a terminal status."
    Diagnostic = $Diagnostic
    Evidence = @('host-terminalization-guard')
    ConfigPath = $ConfigPath
    CodexHome = $CodexHome
}
if ($ExecutionRunId) { $failureParameters.ExecutionRunId = $ExecutionRunId }
if ($ExecutionAttemptId) { $failureParameters.ExecutionAttemptId = $ExecutionAttemptId }
$failure = & (Join-Path $PSScriptRoot 'Write-AgentFailure.ps1') @failureParameters
[pscustomobject]@{ Resolved=$true; AgentId=$agentId; FailurePath=[string]$failure.FailurePath }
