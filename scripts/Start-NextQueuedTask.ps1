[CmdletBinding()]
param(
    [string] $CompletedTaskId,
    [switch] $ElevatedApproved,
    [string] $ConfigPath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'config\agents.json'),
    [string] $CodexHome,
    [hashtable] $DashboardOwner
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'AgentEcosystem.psm1') -Force
$config = Get-EcosystemConfig -ConfigPath $ConfigPath -CodexHome $CodexHome
$stateRoot = Get-EcosystemStateRoot -Config $config -CodexHome $CodexHome
$queued = [Collections.Generic.List[object]]::new()
$tasksRoot = Join-Path $stateRoot 'tasks'
if (Test-Path -LiteralPath $tasksRoot -PathType Container) {
    # Only immediate task directories own scheduling state. Never walk clones
    # or interpret a repository's own task.json as a workflow request.
    foreach ($directory in @(Get-ChildItem -LiteralPath $tasksRoot -Directory)) {
        if ($directory.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
        $taskFile=Join-Path $directory.FullName 'task.json'
        if (-not (Test-Path -LiteralPath $taskFile -PathType Leaf)) { continue }
        try { $task = Get-Content -LiteralPath $taskFile -Raw -Encoding UTF8 | ConvertFrom-Json } catch { continue }
        if (-not $task.PSObject.Properties['taskId'] -or [string]$task.taskId -ne $directory.Name -or -not $task.PSObject.Properties['status']) { continue }
        if ([string]$task.status -ne 'queued' -or [string]$task.taskId -eq $CompletedTaskId) { continue }
        $queued.Add($task)
    }
}
$coordinatorPath = Resolve-EcosystemPath -Value ([string]$config.workflow.workspaceScheduling.coordinatorStatePath) -Config $config -CodexHome $CodexHome
$reviewResumes=@{}
$leasedTaskIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
if (Test-Path -LiteralPath $coordinatorPath -PathType Leaf) {
    try {
        $coordinator = Get-Content -LiteralPath $coordinatorPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($coordinator.PSObject.Properties['queuedTasks']) {
            foreach ($pending in $coordinator.queuedTasks) {
                if ($pending.PSObject.Properties['reviewResumeInstruction']) { $reviewResumes[$pending.taskId]=[string]$pending.reviewResumeInstruction }
            }
        }
        foreach ($lease in @($coordinator.leases)) { $null = $leasedTaskIds.Add([string]$lease.taskId) }
    }
    catch { }
}
$candidates = @($queued | Where-Object { -not $leasedTaskIds.Contains([string]$_.taskId) } | Sort-Object @{ Expression={ try { [DateTime]::Parse([string]$_.createdAtUtc).ToUniversalTime() } catch { [DateTime]::MaxValue } } }, @{ Expression={ [string]$_.taskId } })
if (-not $candidates.Count) { return [pscustomobject]@{ Status='empty'; TaskId=$null } }
foreach ($next in $candidates) {
    if (Test-Path -LiteralPath (Join-Path $stateRoot "operator/ownership/$($next.taskId).json")) { continue }
    $repositoryIds = if ($next.PSObject.Properties['repositoryIds']) { @($next.repositoryIds) } elseif ($next.PSObject.Properties['repositoryId'] -and $next.repositoryId) { @([string]$next.repositoryId) } else { @() }
    $parameters = @{
        Mode = [string]$next.mode
        TaskSelector = [string]$next.selector
        TaskId = [string]$next.taskId
        RepositoryIds = @($repositoryIds)
        Resume = $true
        ConfigPath = $ConfigPath
        CodexHome = $CodexHome
    }
    # Only the fixed dashboard binding is resumable. Developer startup checks
    # the artifact, independent verification and latest decisions again.
    if ($reviewResumes.ContainsKey($next.taskId)) {
        $instruction=$reviewResumes[$next.taskId]
        if ($instruction -cnotmatch "^Process the explicit approved review finding 'REV-[0-9]{3,}' bound to review revision '[^'\r\n]+' and artifact SHA-256 '[a-fA-F0-9]{64}'\.$") {
            throw 'Invalid queued Developer review binding.'
        }
        $parameters.TargetAgentId='developer'
        $parameters.UserInstruction=$instruction
        $parameters.ContinueChain=$true
    }
    if ($ElevatedApproved -or [bool]$config.workflow.automaticContinuation.useElevatedExecution) { $parameters.ElevatedApproved = $true }
    if ($DashboardOwner) {
        $DashboardOwner.taskId=[string]$next.taskId
        $parameters.DashboardOwner=$DashboardOwner
    }
    try { return & (Join-Path $PSScriptRoot 'Start-DevelopmentWorkflow.ps1') @parameters }
    catch {
        if ($_.Exception.Message -match 'already has an active controller|active lease does not match') { continue }
        throw
    }
}
[pscustomobject]@{ Status='busy'; TaskId=$null; Message='Every queued candidate was admitted by another scheduler host.' }
