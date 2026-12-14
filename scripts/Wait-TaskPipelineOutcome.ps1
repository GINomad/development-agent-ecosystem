[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9._-]+$')][string] $TaskId,
    [Parameter(Mandatory)][ValidatePattern('^[a-f0-9]{40}$')][string] $Commit,
    [ValidateRange(0,240)][int] $WaitSeconds = 180,
    [string] $ConfigPath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'config\agents.json'),
    [string] $CodexHome
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'AgentEcosystem.psm1') -Force
$config = Get-EcosystemConfig -ConfigPath $ConfigPath -CodexHome $CodexHome
$taskRoot = Join-Path (Get-EcosystemStateRoot -Config $config -CodexHome $CodexHome) "tasks\$TaskId"
$resultPath = Join-Path $taskRoot 'pipeline-result.json'
$timer = [Diagnostics.Stopwatch]::StartNew()
# A provider can move the original command to the background. Observe its
# publication locally without spawning another watcher, push or queue request.
do {
    $delivery = Get-Content -LiteralPath (Join-Path $taskRoot 'delivery-result.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($delivery.taskId -ne $TaskId -or $delivery.commit -ne $Commit) { throw 'Delivery does not match the requested task and commit.' }
    $task = Get-Content -LiteralPath (Join-Path $taskRoot 'task.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $state = [string]$task.agentStatuses.pipeline_monitor.status
    if ($state -eq 'failed') { return [pscustomobject]@{ Status='failed'; Commit=$Commit } }
    if ($state -eq 'completed' -and (Test-Path -LiteralPath $resultPath -PathType Leaf)) {
        $result = Get-Content -LiteralPath $resultPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($result.taskId -eq $TaskId -and $result.repositoryId -eq $delivery.repositoryId -and
            $result.branch -ceq $delivery.branch -and $result.commit -eq $Commit -and
            [DateTimeOffset]$result.observedAtUtc -ge [DateTimeOffset]$delivery.pushedAtUtc) {
            return [pscustomobject]@{ Status='published'; Commit=$Commit; OverallResult=$result.overallResult; Path=$resultPath }
        }
        throw 'Published pipeline result is stale or belongs to a different delivery.'
    }
    if ($state -ne 'running') { throw "No live monitor or matching publication. Role state is '$state'." }
    $remaining = $WaitSeconds * 1000 - $timer.ElapsedMilliseconds
    if ($remaining -le 0) { break }
    Start-Sleep -Milliseconds ([int][Math]::Min([long]3000,[long]$remaining))
} while ($true)
[pscustomobject]@{ Status='waiting'; Commit=$Commit }
