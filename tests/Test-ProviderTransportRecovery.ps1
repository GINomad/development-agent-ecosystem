[CmdletBinding()]
param([string]$Scripts=(Join-Path $PSScriptRoot '../scripts'), [string]$OutputRoot=([IO.Path]::GetTempPath()))
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$root=Join-Path $OutputRoot ('retry-'+[guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($root)|Out-Null
$provider=Join-Path $Scripts 'Get-ProviderFailureClassification.ps1'
$mcp=Join-Path $Scripts 'Test-McpFailureClassification.ps1'
foreach($msg in @("Provider failure: API Error: Can't reach the API server - check your internet or DNS (ENOTFOUND)",'workspace routing discovery failed','Provider transport unavailable without progress; bounded retry budget exhausted.','No such host is known. (os error 11001)')){
    if((& $provider -Diagnostic $msg).Category -ne 'provider-transport' -or (& $mcp -Diagnostic $msg).Retryable){throw "Provider failure misrouted: $msg"}
}
foreach($msg in @('MCP transport failure recorded in Codex JSONL for server(s): ecosystem-read','MCP protocol error')){
    if((-not (& $mcp -Diagnostic $msg).Retryable) -or (& $provider -Diagnostic $msg).IsExternal){throw 'MCP outage misrouted.'}
}
foreach($msg in @('Invalid API key','Rate limit exceeded','Artifact is not public for this role.','{"type":"item.completed","message":"workspace routing discovery failed"}')){
    if((& $provider -Diagnostic $msg).Category -eq 'provider-transport'){throw 'Non-transport failure was retried.'}
}
$claim=Join-Path $Scripts 'Claim-ProviderTransportRetry.ps1'
$parameters=@{TaskRoot=$root;TaskId='test-task';RunId='test-run-123456';LeaseId='original-lease';AttemptId='test-attempt';AgentId='developer';DelaySeconds=0}
$state=@{taskId='test-task';status='running';executionRunId='test-run-123456';workspaceLeaseId='original-lease';workflowAttemptId='test-attempt';workflowAttemptAgentId='developer';agentStatuses=@{developer=@{status='running'}}}
function Save-RetryFixture { [IO.File]::WriteAllText((Join-Path $root 'task.json'),($state|ConvertTo-Json -Depth 5)) }
foreach($key in @('taskId','status','executionRunId','workspaceLeaseId','workflowAttemptId','workflowAttemptAgentId')){
    $old=$state[$key];$state[$key]='changed';Save-RetryFixture
    if((& $claim @parameters) -ne 'superseded'){throw "Stale retry accepted for $key"}
    $state[$key]=$old
}
$state.agentStatuses.developer.status='completed';Save-RetryFixture
if((& $claim @parameters) -ne 'superseded'){throw 'Completed role replayed.'}
$state.agentStatuses.developer.status='running';Save-RetryFixture
if((& $claim @parameters) -ne 'claimed'){throw 'Valid transport retry was blocked.'}
$parameters.AttemptId=$state.workflowAttemptId='next-attempt';Save-RetryFixture
if((& $claim @parameters) -ne 'exhausted'){throw 'Second transport retry was accepted.'}
$flow=Get-Content (Join-Path $Scripts 'Start-DevelopmentWorkflow.ps1') -Raw
if($flow.IndexOf('$externalClassification = &') -gt $flow.IndexOf('$mcpFailureClassification = &') -or -not $flow.Contains('if (-not $externalClassification.IsExternal -and -not $manualTargetedResumeException')){throw 'External outage can open the MCP circuit.'}
[pscustomobject]@{Passed=$true;Checks=20}
