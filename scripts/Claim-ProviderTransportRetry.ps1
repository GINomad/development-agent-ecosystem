[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$TaskRoot,
    [Parameter(Mandatory)][string]$TaskId,
    [Parameter(Mandatory)][ValidatePattern('^[a-z][a-z0-9_]*$')][string]$AgentId,
    [Parameter(Mandatory)][ValidatePattern('^[a-zA-Z0-9._-]{12,128}$')][string]$RunId,
    [Parameter(Mandatory)][string]$LeaseId,
    [Parameter(Mandatory)][string]$AttemptId,
    [ValidateRange(0,60)][int]$DelaySeconds=30
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$marker=Join-Path $TaskRoot "transport-retry-$RunId-$AgentId.json"
function Test-CurrentOwner {
    $state=Get-Content -LiteralPath (Join-Path $TaskRoot 'task.json') -Raw -Encoding UTF8|ConvertFrom-Json
    foreach($key in @('taskId','status','executionRunId','workspaceLeaseId','workflowAttemptId','workflowAttemptAgentId','agentStatuses')){
        if(-not $state.PSObject.Properties[$key]){return $false}
    }
    return ($state.taskId -eq $TaskId -and $state.status -eq 'running' -and $state.executionRunId -eq $RunId -and
        $state.workspaceLeaseId -eq $LeaseId -and $state.workflowAttemptId -eq $AttemptId -and
        $state.workflowAttemptAgentId -eq $AgentId -and $state.agentStatuses.PSObject.Properties[$AgentId] -and
        $state.agentStatuses.$AgentId.status -eq 'running')
}
if(-not (Test-CurrentOwner)){return 'superseded'}
if([IO.File]::Exists($marker)){return 'exhausted'}
if($DelaySeconds){Start-Sleep -Seconds $DelaySeconds}
if(-not (Test-CurrentOwner)){return 'superseded'}
# Atomic claim is shared across nested resumes and automatic provider switches.
try { $stream=[IO.File]::Open($marker,'CreateNew','Write','None') }
catch [IO.IOException] {if([IO.File]::Exists($marker)){return 'exhausted'};throw}
try {
    $receipt=[ordered]@{taskId=$TaskId;agentId=$AgentId;runId=$RunId;leaseId=$LeaseId;attemptId=$AttemptId;atUtc=[DateTime]::UtcNow.ToString('o')}
    $bytes=[Text.Encoding]::UTF8.GetBytes(($receipt|ConvertTo-Json -Compress))
    $stream.Write($bytes,0,$bytes.Length)
} finally { $stream.Dispose() }
if(-not (Test-CurrentOwner)){return 'superseded'}
'claimed'
