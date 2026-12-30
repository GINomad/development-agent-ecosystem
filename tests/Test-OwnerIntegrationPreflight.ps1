#Requires -Version 7.0
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../scripts/TaskOwnership.ps1')
$roles = @('developer','reviewer','review_verifier','pipeline_monitor')
$question = @{type='question-opened';eventId='q';actor='pipeline_monitor';summary='Approval question';evidence=@('revision:1')}
$answer = @{type='user-comment';eventId='a';actor='user';targetAgentId='pipeline_monitor';timestampUtc='2026-01-01T00:01:00Z';evidence=@('q')}
$resolution = @{type='question-resolved';eventId='r';actor='user';evidence=@('q','a')}
function Invoke-Case($Events, $ExpectedLaunches, [switch]$Failed, [switch]$OtherBarrier) {
    $statuses = @{}
    foreach ($role in $roles) { $statuses[$role] = @{status='completed';message=''} }
    $statuses.pipeline_monitor = @{status='waiting';updatedAtUtc='2026-01-01T00:00:00Z';message=if ($OtherBarrier) {'Different barrier'} else {'Approval question'}}
    if ($Failed) { $statuses.reviewer.status = 'failed' }
    $task = @{revision=1;agentStatuses=$statuses}
    $launches = 0
    try {
        Assert-IntegrationPreflight $task $roles $Events
        foreach ($role in $roles) { $statuses[$role].status = 'pending' }
        $launches++
    } catch { if ($_.Exception.Message -ne 'Existing failure or approval gate.') { throw } }
    if ($launches -ne $ExpectedLaunches) { throw "Unexpected launch count: $launches" }
    if (!$ExpectedLaunches -and @($statuses.Values | Where-Object status -eq 'pending').Count) { throw 'Partial reset.' }
}
Invoke-Case @($question,$answer,$resolution) 1
Invoke-Case @($question) 0
Invoke-Case @($question,@{type='user-comment';eventId='a';actor='user';targetAgentId='pipeline_monitor';timestampUtc='2026-01-01T00:01:00Z';evidence=@()},$resolution) 0
Invoke-Case @($question,$answer,$resolution,@{type='task-reopened'}) 0
Invoke-Case @($question,$answer,$resolution) 0 -Failed
Invoke-Case @($question,$answer,$resolution) 0 -OtherBarrier
Invoke-Case @($question,$answer,$resolution,@{type='question-opened';eventId='q2';actor='developer';summary='Another gate';evidence=@('revision:1')}) 0
Write-Output 'Integration preflight: 7 cases passed.'
