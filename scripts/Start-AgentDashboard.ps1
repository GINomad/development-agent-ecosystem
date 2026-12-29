[CmdletBinding()]
param(
    [switch] $NoOpen,
    [int] $MaxRequests = 0,
    [ValidateRange(1024,65535)][int] $ReviewDashboardPort = 47831,
    [string] $ConfigPath,
    [string] $CodexHome
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ([string]::IsNullOrWhiteSpace($ConfigPath)) {
    $ConfigPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'config\agents.json'
}
Import-Module (Join-Path $PSScriptRoot 'AgentEcosystem.psm1') -Force
$config = Get-EcosystemConfig -ConfigPath $ConfigPath -CodexHome $CodexHome
$root = Get-EcosystemRoot
$dashboardRoot = Join-Path $root 'dashboard'
$stateRoot = Get-EcosystemStateRoot -Config $config -CodexHome $CodexHome
$runspaceLogPath = Join-Path $stateRoot 'dashboard-runspaces.jsonl'
$scriptRuns = [Collections.Generic.List[object]]::new()
$insightRuns = @{}
$insightCache = @{}
$address = [string]$config.ui.listenAddress
$port = [int]$config.ui.port
if ($address -ne '127.0.0.1') { throw 'Dashboard is restricted to 127.0.0.1.' }

$random = New-Object byte[] 32
$rng = [Security.Cryptography.RandomNumberGenerator]::Create()
try { $rng.GetBytes($random) } finally { $rng.Dispose() }
$token = [Convert]::ToBase64String($random).TrimEnd('=').Replace('+','-').Replace('/','_')
$prefix = 'http://' + $address + ':' + $port + '/'

function Send-Bytes {
    param($Response, [byte[]] $Bytes, [string] $ContentType, [int] $StatusCode = 200)
    $Response.StatusCode = $StatusCode
    $Response.ContentType = $ContentType
    $Response.ContentLength64 = $Bytes.Length
    $Response.Headers['Cache-Control'] = 'no-store'
    $Response.Headers['X-Content-Type-Options'] = 'nosniff'
    $Response.Headers['Referrer-Policy'] = 'no-referrer'
    $Response.Headers['Content-Security-Policy'] = "default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' blob:; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'"
    $Response.OutputStream.Write($Bytes, 0, $Bytes.Length)
    $Response.OutputStream.Close()
}

function Send-Json {
    param($Response, $Value, [int] $StatusCode = 200)
    $json = ($Value | ConvertTo-Json -Depth 20 -Compress)
    Send-Bytes -Response $Response -Bytes ((New-Object Text.UTF8Encoding($false)).GetBytes($json)) -ContentType 'application/json; charset=utf-8' -StatusCode $StatusCode
}

function Read-JsonBody {
    param($Request)
    $reader = New-Object IO.StreamReader($Request.InputStream, $Request.ContentEncoding)
    try { $raw = $reader.ReadToEnd() } finally { $reader.Dispose() }
    if ([string]::IsNullOrWhiteSpace($raw)) { return [pscustomobject]@{} }
    return $raw | ConvertFrom-Json
}

function Complete-InsightRequests {
    foreach ($key in @($insightRuns.Keys)) {
        $run = $insightRuns[$key]
        if (-not $run.Async.IsCompleted) { continue }
        try {
            $results = $run.PowerShell.EndInvoke($run.Async)
            if ($run.PowerShell.Streams.Error.Count -gt 0) { throw ($run.PowerShell.Streams.Error | Out-String) }
            if ($results.Count -ne 1) { throw 'Analytics returned an unexpected result.' }
            $insightCache[$key] = [pscustomobject]@{ Value=$results[0]; CompletedAtUtc=[DateTime]::UtcNow }
            foreach ($waitingResponse in $run.Responses) {
                try { Send-Json -Response $waitingResponse -Value $results[0] }
                catch { try { $waitingResponse.Abort() } catch { } }
            }
        }
        catch {
            $diagnostic = $_.Exception.Message
            foreach ($waitingResponse in $run.Responses) {
                try { Send-Json -Response $waitingResponse -Value @{ error=$diagnostic } -StatusCode 500 }
                catch { try { $waitingResponse.Abort() } catch { } }
            }
        }
        finally {
            $run.PowerShell.Dispose()
            $insightRuns.Remove($key)
        }
    }
}

function Start-InsightRequest {
    param([hashtable] $Parameters, $Response)
    $key = if ($Parameters.ContainsKey('ProjectId')) { [string]$Parameters.ProjectId } else { '*' }
    if ($Parameters.ContainsKey('Section')) { $key += '|' + [string]$Parameters.Section }
    # Keep the last successful projection visible while a slow refresh runs.
    # The original generatedAtUtc remains intact, exposing the data's age.
    $servedCached = $insightCache.ContainsKey($key)
    if ($servedCached) {
        Send-Json -Response $Response -Value $insightCache[$key].Value
        if (([DateTime]::UtcNow - $insightCache[$key].CompletedAtUtc).TotalSeconds -lt 30 -or $insightRuns.ContainsKey($key) -or $insightRuns.Count -ge 8) { return }
    }
    if ($insightRuns.ContainsKey($key)) {
        if ($insightRuns[$key].Responses.Count -ge 32) {
            Send-Json -Response $Response -Value @{ error='Too many pending analytics requests.' } -StatusCode 429
            return
        }
        $insightRuns[$key].Responses.Add($Response)
        return
    }
    if ($insightRuns.Count -ge 8) {
        Send-Json -Response $Response -Value @{ error='Analytics is busy. Retry shortly.' } -StatusCode 429
        return
    }
    $runner = [PowerShell]::Create()
    $null = $runner.AddCommand((Join-Path $PSScriptRoot 'Get-DashboardInsights.ps1')).AddParameters($Parameters)
    try { $async = $runner.BeginInvoke() }
    catch { $runner.Dispose(); throw }
    $responses = [Collections.Generic.List[object]]::new()
    if (-not $servedCached) { $responses.Add($Response) }
    $insightRuns[$key] = [pscustomobject]@{ PowerShell=$runner; Async=$async; Responses=$responses }
}

function Get-ObjectPropertyValue {
    param([AllowNull()] $Source, [Parameter(Mandatory)][string] $Name)
    if ($null -eq $Source) { return $null }
    $property = $Source.PSObject.Properties[$Name]
    if ($null -eq $property) { return $null }
    return $property.Value
}

function Get-RequestedRepositoryIds {
    param([Parameter(Mandatory)] $Source, [switch] $Required)
    $values = @()
    if ($Source.PSObject.Properties['repositoryIds']) { $values = @($Source.repositoryIds) }
    elseif ($Source.PSObject.Properties['repositoryId']) { $values = @($Source.repositoryId) }
    $ids = [Collections.Generic.List[string]]::new()
    foreach ($value in $values) {
        $id = [string]$value
        if ([string]::IsNullOrWhiteSpace($id) -or $ids.Contains($id)) { continue }
        $ids.Add($id)
    }
    if ($Required -and -not $ids.Count) { throw 'Select at least one enabled repository.' }
    return @($ids)
}

function Get-EnabledRepositories {
    param([Parameter(Mandatory)] $Config, [Parameter(Mandatory)][string[]] $RepositoryIds)
    $result = [Collections.Generic.List[object]]::new()
    foreach ($id in $RepositoryIds) {
        $repository = @($Config.repositories | Where-Object { $_.id -eq $id -and $_.enabled }) | Select-Object -First 1
        if (-not $repository) { throw "Enabled repository '$id' was not found." }
        $result.Add($repository)
    }
    return @($result)
}

function Start-ScriptRunspace {
    param([Parameter(Mandatory)][string] $ScriptPath, [Parameter(Mandatory)][hashtable] $Parameters, [string] $TaskId)
    $runId = [guid]::NewGuid().ToString('N')
    if ([IO.Path]::GetFileName($ScriptPath) -in @('Start-DevelopmentWorkflow.ps1','Start-HealthTargetedResume.ps1','Start-AgentHealthRecovery.ps1') -and -not $Parameters.ContainsKey('ExecutionRunId')) {
        $Parameters.ExecutionRunId = $runId
    }
    $runner = [PowerShell]::Create()
    # Core cmdlets used by workflow scripts must be initialized explicitly in the long-lived host runspace.
    $null = $runner.AddCommand('Import-Module').AddParameter('Name', 'Microsoft.PowerShell.Utility').AddParameter('ErrorAction', 'Stop').AddStatement()
    $null = $runner.AddCommand($ScriptPath)
    # A single runspace can serve successive queued tasks. Track the current
    # owner so stop and review actions cannot target a previous workflow.
    $owner=[hashtable]::Synchronized(@{taskId=$TaskId})
    if ([IO.Path]::GetFileName($ScriptPath) -eq 'Start-DevelopmentWorkflow.ps1') {
        $null=$runner.AddParameter('DashboardOwner',$owner)
    }
    foreach ($key in $Parameters.Keys) {
        $value = $Parameters[$key]
        if ($null -eq $value -or ([string]$value).Length -eq 0) { continue }
        if ($value -is [bool]) {
            if ($value) { $null = $runner.AddParameter($key) }
        }
        else { $null = $runner.AddParameter($key, $value) }
    }
    try { $async = $runner.BeginInvoke() }
    catch { $runner.Dispose(); throw }
    $run = [pscustomobject][ordered]@{ runId=$runId; owner=$owner; initialTaskId=$TaskId; startedAtUtc=[DateTime]::UtcNow.ToString('o'); PowerShell=$runner; Async=$async }
    $run | Add-Member -MemberType ScriptProperty -Name taskId -Value { $this.owner.taskId }
    $scriptRuns.Add($run)
    return $run
}

function Clear-CompletedScriptRunspaces {
    for ($index = $scriptRuns.Count - 1; $index -ge 0; $index--) {
        $run = $scriptRuns[$index]
        if (-not $run.Async.IsCompleted) { continue }
        $status = 'completed'
        $diagnostic = ''
        try { $null = $run.PowerShell.EndInvoke($run.Async) }
        catch { $status = 'failed'; $diagnostic = $_.Exception.Message }
        if ($run.PowerShell.Streams.Error.Count) {
            $status = 'failed'
            $diagnostic = (($run.PowerShell.Streams.Error | ForEach-Object { $_.ToString() }) -join [Environment]::NewLine)
        }
        $record = [ordered]@{ type='dashboard-runspace-completed'; runId=$run.runId; taskId=$run.taskId; initialTaskId=$run.initialTaskId; startedAtUtc=$run.startedAtUtc; completedAtUtc=[DateTime]::UtcNow.ToString('o'); status=$status; diagnostic=$diagnostic } | ConvertTo-Json -Compress
        [IO.File]::AppendAllText($runspaceLogPath, $record + [Environment]::NewLine, (New-Object Text.UTF8Encoding($false)))
        if ($status -eq 'failed' -and -not [string]::IsNullOrWhiteSpace([string]$run.taskId)) {
            $boundedDiagnostic = if ($diagnostic.Length -gt 2000) { $diagnostic.Substring(0, 2000) + ' [truncated]' } else { $diagnostic }
            try {
                & (Join-Path $PSScriptRoot 'Add-TaskEvent.ps1') -TaskId ([string]$run.taskId) -Actor ecosystem -Type agent-failure -Summary "Dashboard runspace $([string]$run.runId) failed: $boundedDiagnostic" -Artifact $runspaceLogPath -Evidence @("dashboard-run-id:$([string]$run.runId)") -TargetAgentId health_check -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
            }
            catch { Write-Warning "Unable to publish dashboard runspace failure for task '$([string]$run.taskId)': $($_.Exception.Message)" }
        }
        $run.PowerShell.Dispose()
        $scriptRuns.RemoveAt($index)
    }
}

function Test-TaskWorkflowActive {
    param([Parameter(Mandatory)] $Task)
    foreach ($run in @($scriptRuns)) {
        if ([string]$run.taskId -eq [string]$Task.taskId -and -not $run.Async.IsCompleted) { return $true }
    }
    if ($Task.PSObject.Properties['workflowProcessId']) {
        $workflowProcessId = [int]$Task.workflowProcessId
        $workflowProcess = if ($workflowProcessId -gt 0 -and $workflowProcessId -ne $PID) { Get-CimInstance Win32_Process -Filter ("ProcessId=$workflowProcessId") -ErrorAction SilentlyContinue } else { $null }
        $workflowCommandLine = if ($workflowProcess) { [string]$workflowProcess.CommandLine } else { '' }
        if ($workflowCommandLine -match 'Start-DevelopmentWorkflow\.ps1' -and $workflowCommandLine -match [regex]::Escape([string]$Task.taskId)) { return $true }
    }
    return $false
}

function Assert-TaskViewIsCurrent {
    param([Parameter(Mandatory)] $Task, [Parameter(Mandatory)] $Body)
    $expectedRevision = Get-ObjectPropertyValue -Source $Body -Name 'expectedRevision'
    if ($null -eq $expectedRevision) { throw 'This action requires the task revision from the current dashboard view. Refresh and retry.' }
    $currentRevision = if ($Task.PSObject.Properties['revision']) { [int]$Task.revision } else { 1 }
    if ([int]$expectedRevision -ne $currentRevision) { throw 'The task revision changed after this dashboard view was loaded. Refresh and retry.' }
    $expectedRunId = [string](Get-ObjectPropertyValue -Source $Body -Name 'runId')
    $expectedLeaseId = [string](Get-ObjectPropertyValue -Source $Body -Name 'leaseId')
    $currentRunId = if ($Task.PSObject.Properties['executionRunId']) { [string]$Task.executionRunId } else { '' }
    $currentLeaseId = if ($Task.PSObject.Properties['workspaceLeaseId']) { [string]$Task.workspaceLeaseId } else { '' }
    if ($expectedRunId -ne $currentRunId) { throw 'The task run changed after this dashboard view was loaded. Refresh and retry.' }
    if ($expectedLeaseId -ne $currentLeaseId) { throw 'The task workspace lease changed after this dashboard view was loaded. Refresh and retry.' }
}

function Assert-TaskControllerIsIdle {
    param([Parameter(Mandatory)] $Task)
    if (Test-TaskWorkflowActive -Task $Task) { throw "Task '$([string]$Task.taskId)' already has an active workflow." }
    $coordinatorPath = Resolve-EcosystemPath -Value ([string]$config.workflow.workspaceScheduling.coordinatorStatePath) -Config $config -CodexHome $CodexHome
    if (-not (Test-Path -LiteralPath $coordinatorPath -PathType Leaf)) { return }
    $coordinator = Get-Content -LiteralPath $coordinatorPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $activeLease = @($coordinator.leases | Where-Object { [string]$_.taskId -eq [string]$Task.taskId } | Select-Object -First 1)
    if ($activeLease.Count) { throw "Task '$([string]$Task.taskId)' still has an active workspace lease. Stop or finish it before starting a different controller." }
}
function Open-CompletedTaskRevisionForTargetedResume {
    param(
        [Parameter(Mandatory)][string] $TaskId,
        [Parameter(Mandatory)][string] $AgentId,
        [Parameter(Mandatory)] $Task,
        [Parameter(Mandatory)][string] $TaskConfigPath
    )

    $closureStatus = if ($Task.PSObject.Properties['closure'] -and $Task.closure) { [string]$Task.closure.status } else { '' }
    if ([string]$Task.status -ne 'completed' -and $closureStatus -ne 'completed') {
        return [pscustomobject][ordered]@{ Task=$Task; Reopen=$null }
    }
    $revisionAgents = @('requirements_analyst','developer','reviewer','review_verifier','pipeline_monitor','knowledge_keeper')
    if ($AgentId -notin $revisionAgents) {
        throw "Completed task '$TaskId' cannot reopen from agent '$AgentId'. Reopen it from a delivery agent first."
    }
    Assert-TaskControllerIsIdle -Task $Task
    $currentRevision = if ($Task.PSObject.Properties['revision']) { [int]$Task.revision } else { 1 }
    $reopenParameters = @{
        TaskId=$TaskId
        Reason="Process pending comments addressed to '$AgentId' after revision $currentRevision was completed."
        ResumeFrom=$AgentId
        ExpectedRevision=$currentRevision
        ConfigPath=$TaskConfigPath
        CodexHome=$CodexHome
    }
    if ($Task.PSObject.Properties['executionRunId'] -and -not [string]::IsNullOrWhiteSpace([string]$Task.executionRunId)) { $reopenParameters.ExpectedRunId = [string]$Task.executionRunId }
    if ($Task.PSObject.Properties['workspaceLeaseId'] -and -not [string]::IsNullOrWhiteSpace([string]$Task.workspaceLeaseId)) { $reopenParameters.ExpectedLeaseId = [string]$Task.workspaceLeaseId }
    $reopen = & (Join-Path $PSScriptRoot 'Reopen-AgentTask.ps1') @reopenParameters
    $reopenedTask = Get-Content -LiteralPath (Join-Path $stateRoot "tasks\$TaskId\task.json") -Raw -Encoding UTF8 | ConvertFrom-Json
    return [pscustomobject][ordered]@{ Task=$reopenedTask; Reopen=$reopen }
}
function Start-TargetedAgentResume {
    param(
        [Parameter(Mandatory)][string] $TaskId,
        [Parameter(Mandatory)][string] $AgentId,
        [Parameter(Mandatory)] $Task,
        [Parameter(Mandatory)][string] $Instruction,
        [bool] $ElevatedApproved = $false
    )

    if (Test-Path -LiteralPath (Join-Path $stateRoot "operator/ownership/$TaskId.json")) { throw 'Continue a managed task through its owner.' }
    $launchConfig = & (Join-Path $PSScriptRoot 'Resolve-TaskLaunchConfig.ps1') -TaskId $TaskId -HostConfigPath $ConfigPath -CodexHome $CodexHome
    $revisionTransition = Open-CompletedTaskRevisionForTargetedResume -TaskId $TaskId -AgentId $AgentId -Task $Task -TaskConfigPath ([string]$launchConfig.ConfigPath)
    $Task = $revisionTransition.Task
    Assert-TaskControllerIsIdle -Task $Task
    $repositoryIds = @(Get-RequestedRepositoryIds -Source $Task -Required)
    $parameters = @{
        Mode=[string]$Task.mode; TaskSelector=[string]$Task.selector; TaskId=$TaskId
        RepositoryIds=$repositoryIds; TargetAgentId=$AgentId
        UserInstruction=$Instruction
        Resume=$true; ContinueChain=$true; ConfigPath=[string]$launchConfig.ConfigPath; CodexHome=$CodexHome
    }
    if ($ElevatedApproved) { $parameters.ElevatedApproved = $true }
    $run = Start-ScriptRunspace -ScriptPath (Join-Path $PSScriptRoot 'Start-DevelopmentWorkflow.ps1') -TaskId $TaskId -Parameters $parameters
    & (Join-Path $PSScriptRoot 'Set-AgentTaskStatus.ps1') -TaskId $TaskId -AgentId $AgentId -AgentStatus pending -Stage targeted_agent_scheduled -Message "Targeted restart scheduled for '$AgentId'; workspace lease selection will set the task to running or queued." -Actor user -ConfigPath ([string]$launchConfig.ConfigPath) -CodexHome $CodexHome | Out-Null
    & (Join-Path $PSScriptRoot 'Add-TaskEvent.ps1') -TaskId $TaskId -Actor user -Type workflow-status -Summary "Targeted restart requested for '$AgentId'." -TargetAgentId $AgentId -Artifact (Join-Path $stateRoot "tasks\$TaskId\task.json") -ConfigPath ([string]$launchConfig.ConfigPath) -CodexHome $CodexHome | Out-Null
    $executionMode = if ($ElevatedApproved -or [bool]$launchConfig.Config.runtime.elevatedFallback.useByDefault) { 'elevated-approved' } else { 'sandboxed' }
    $reopened = $null -ne $revisionTransition.Reopen
    $revision = if ($Task.PSObject.Properties['revision']) { [int]$Task.revision } else { 1 }
    $message = if ($reopened) { "Task reopened as revision $revision and '$AgentId' was scheduled with its downstream chain." } else { "Only '$AgentId' was scheduled; it will run when this task owns the workspace lease." }
    return [pscustomobject][ordered]@{ status='scheduled'; taskId=$TaskId; agentId=$AgentId; processId=$PID; runId=$run.runId; executionMode=$executionMode; pendingAgents=@($AgentId); reopened=$reopened; revision=$revision; message=$message }
}
function Stop-TaskScriptRunspaces {
    param([Parameter(Mandatory)][string] $TaskId)
    $stoppedRunIds = [Collections.Generic.List[string]]::new()
    for ($index = $scriptRuns.Count - 1; $index -ge 0; $index--) {
        $run = $scriptRuns[$index]
        if ([string]$run.taskId -ne $TaskId -or $run.Async.IsCompleted) { continue }
        try { $run.PowerShell.Stop() } catch { }
        try { $null = $run.PowerShell.EndInvoke($run.Async) } catch { }
        $stoppedRunIds.Add([string]$run.runId)
        $run.PowerShell.Dispose()
        $scriptRuns.RemoveAt($index)
    }
    return @($stoppedRunIds)
}

function Stop-ValidatedWorkflowProcessTree {
    param([Parameter(Mandatory)][int] $WorkflowProcessId, [Parameter(Mandatory)][string] $TaskId)
    if ($WorkflowProcessId -le 0 -or $WorkflowProcessId -eq $PID) { return @() }
    $rootProcess = Get-CimInstance Win32_Process -Filter "ProcessId=$WorkflowProcessId" -ErrorAction SilentlyContinue
    if (-not $rootProcess) { return @() }
    $commandText = [string]$rootProcess.CommandLine
    $decodedCommand = ''
    $encodedMatch = [regex]::Match($commandText, '(?i)-EncodedCommand\s+([A-Za-z0-9+/=]+)')
    if ($encodedMatch.Success) {
        try { $decodedCommand = [Text.Encoding]::Unicode.GetString([Convert]::FromBase64String($encodedMatch.Groups[1].Value)) } catch { }
    }
    $validationText = $commandText + [Environment]::NewLine + $decodedCommand
    if ($validationText -notmatch [regex]::Escape('Start-DevelopmentWorkflow.ps1') -or $validationText -notmatch [regex]::Escape($TaskId)) {
        throw "Process $WorkflowProcessId is not the validated workflow owner for task '$TaskId'."
    }
    $allProcesses = @(Get-CimInstance Win32_Process)
    $processIds = [Collections.Generic.List[int]]::new()
    $processIds.Add($WorkflowProcessId)
    for ($cursor = 0; $cursor -lt $processIds.Count; $cursor++) {
        $parentId = $processIds[$cursor]
        foreach ($child in @($allProcesses | Where-Object { [int]$_.ParentProcessId -eq $parentId })) {
            $childId = [int]$child.ProcessId
            if (-not $processIds.Contains($childId)) { $processIds.Add($childId) }
        }
    }
    $stoppedIds = [Collections.Generic.List[int]]::new()
    for ($index = $processIds.Count - 1; $index -ge 0; $index--) {
        $processIdToStop = $processIds[$index]
        if (Get-Process -Id $processIdToStop -ErrorAction SilentlyContinue) {
            Stop-Process -Id $processIdToStop -Force -ErrorAction SilentlyContinue
            $stoppedIds.Add($processIdToStop)
        }
    }
    return @($stoppedIds)
}

function Resolve-RequestedTaskId {
    param([string] $Mode, [string] $TaskSelector, [string] $TaskId)
    if ($TaskId) {
        if ($TaskId -notmatch '^[A-Za-z0-9._-]+$') { throw 'Task ID contains unsupported characters.' }
        return $TaskId
    }
    if ($Mode -eq 'manual') {
        $match = [regex]::Match($TaskSelector, '[0-9]+')
        if ($match.Success) { return "task-$($match.Value)" }
        return 'task-' + (Get-Date -Format 'yyyyMMdd-HHmmss')
    }
    return 'automate-' + (Get-Date -Format 'yyyyMMdd-HHmmss')
}

$listener = [Net.HttpListener]::new()
$listener.Prefixes.Add($prefix)
$listener.Start()
$url = "${prefix}?token=$token"
Write-Output "Development Agent Desk: $url"
if (-not $NoOpen -and [bool]$config.ui.openBrowser) { Start-Process $url | Out-Null }

$handled = 0
$pendingContext = $null
try {
    while ($listener.IsListening) {
        Complete-InsightRequests
        Clear-CompletedScriptRunspaces
        if ($MaxRequests -gt 0 -and $handled -ge $MaxRequests) {
            if ($insightRuns.Count -eq 0) { break }
            [Threading.Thread]::Sleep(50)
            continue
        }
        if ($null -eq $pendingContext) { $pendingContext = $listener.GetContextAsync() }
        if (-not $pendingContext.Wait(50)) { continue }
        $context = $pendingContext.GetAwaiter().GetResult()
        $pendingContext = $null
        $handled++
        $request = $context.Request
        $response = $context.Response
        try {
            $path = $request.Url.AbsolutePath
            if ($path -eq '/health') {
                Send-Json -Response $response -Value @{ status='ok' }
                continue
            }
            if ($path.StartsWith('/api/')) {
                if ($request.Headers['X-Ecosystem-Token'] -ne $token) {
                    Send-Json -Response $response -Value @{ error='Invalid dashboard session token.' } -StatusCode 403
                    continue
                }
                if ($request.HttpMethod -eq 'GET' -and $path -eq '/api/config') {
                    $safeProjects = @($config.projects | Where-Object { $_.enabled } | ForEach-Object {
                        [pscustomobject]@{ id=[string]$_.id; name=[string]$_.name; repositoryIds=@($_.repositoryIds) }
                    })
                    $safeRepositories = @($config.repositories | Where-Object { $_.enabled } | ForEach-Object {
                        [pscustomobject]@{ id=[string]$_.id; provider=[string]$_.provider; repository=[string]$_.repository; localWorkspace=[string]$_.localWorkspace }
                    })
                    $safeAgents = @(Get-EcosystemWorkflowAgents -Config $config | ForEach-Object { [pscustomobject]@{ id=[string]$_.id; name=[string]$_.name; provider=[string]$_.provider; description=[string]$_.description; responsibilities=@($_.responsibilities); requiredArtifacts=@($_.requiredArtifacts) } })
                    $safeProviders = @($config.providerRouting.providers.PSObject.Properties.Name)
                    Send-Json -Response $response -Value @{ mode=[string]$config.operation.mode; projects=$safeProjects; repositories=$safeRepositories; agents=$safeAgents; providers=$safeProviders; taskRefreshSeconds=[int]$config.ui.taskRefreshSeconds; agentLogRefreshSeconds=[int]$config.ui.agentLogRefreshSeconds; diffContextLines=[int]$config.ui.diffContextLines; diffMaxBytes=[int]$config.ui.diffMaxBytes }
                    continue
                }
                if ($request.HttpMethod -eq 'GET' -and $path -eq '/api/tasks/assigned') {
                    $result = & (Join-Path $PSScriptRoot 'Get-AssignedTaskContext.ps1') -ConfigPath $ConfigPath -CodexHome $CodexHome
                    Send-Json -Response $response -Value @{ workItems=@($result.WorkItems) }
                    continue
                }
                if ($request.HttpMethod -eq 'GET' -and $path -eq '/api/obsidian') {
                    $vaultInfo=& (Join-Path $PSScriptRoot 'Get-ObsidianStatus.ps1') -StateRoot $stateRoot -StorageMode $config.knowledge.storageMode
                    if($vaultInfo -is [Collections.IDictionary]){$vaultInfo.storageMode=$config.knowledge.storageMode}
                    else{$vaultInfo|Add-Member -NotePropertyName storageMode -NotePropertyValue $config.knowledge.storageMode}
                    Send-Json -Response $response -Value $vaultInfo
                    continue
                }
                if ($request.HttpMethod -eq 'GET' -and $path -eq '/api/tasks') {
                    $taskParameters = @{ ConfigPath=$ConfigPath; IncludeCompleted=($request.QueryString['includeCompleted'] -eq 'true'); Summary=$true }
                    if (-not [string]::IsNullOrWhiteSpace($CodexHome)) { $taskParameters.CodexHome = $CodexHome }
                    $result = & (Join-Path $PSScriptRoot 'Get-AgentTasks.ps1') @taskParameters
                    Send-Json -Response $response -Value @{ tasks=@($result.Tasks); scheduler=$result.Scheduler; generatedAtUtc=[string]$result.GeneratedAtUtc }
                    continue
                }
                if ($request.HttpMethod -eq 'GET' -and $path -eq '/api/wiki-media') {
                    $media=& (Join-Path $PSScriptRoot 'Get-Wiki.ps1') -ConfigPath $ConfigPath -CodexHome $CodexHome -MediaId ([string]$request.QueryString['id'])
                    $response.Headers['X-Content-Type-Options']='nosniff'
                    $response.Headers['Cache-Control']='no-store'
                    Send-Bytes -Response $response -Bytes $media.Bytes -ContentType $media.ContentType
                    continue
                }
                if ($request.HttpMethod -eq 'GET' -and $path -eq '/api/wiki') {
                    $wikiParameters=@{ConfigPath=$ConfigPath;CodexHome=$CodexHome}
                    foreach ($field in @('ProjectId','Id')) {
                        $value=[string]$request.QueryString[$field]
                        if ($value) { $wikiParameters[$field]=$value }
                    }
                    $result=& (Join-Path $PSScriptRoot 'Get-Wiki.ps1') @wikiParameters
                    Send-Json -Response $response -Value $result
                    continue
                }
                if ($request.HttpMethod -eq 'GET' -and $path -eq '/api/knowledge') {
                    $catalogParameters=@{ConfigPath=$ConfigPath;CodexHome=$CodexHome}
                    foreach ($field in @('ProjectId','Query','Category','Freshness','Status','Kind','View','Id','Version','Offset','Limit')) {
                        $value=[string]$request.QueryString[$field]
                        if ($value) { $catalogParameters[$field]=$value }
                    }
                    $catalogParameters.Tags=@($request.QueryString.GetValues('tag') | Where-Object { $_ })
                    $result=& (Join-Path $PSScriptRoot 'Get-KnowledgeCatalog.ps1') @catalogParameters
                    Send-Json -Response $response -Value $result
                    continue
                }
                if ($request.HttpMethod -eq 'GET' -and $path -eq '/api/insights') {
                    $insightParameters = @{ ConfigPath=$ConfigPath; CodexHome=$CodexHome }
                    $requestedProjectId = [string]$request.QueryString['projectId']
                    if ($requestedProjectId) {
                        if ($requestedProjectId -notmatch '^[a-z0-9][a-z0-9-]*$') { throw 'Project ID contains unsupported characters.' }
                        $insightProject = @($config.projects | Where-Object { [string]$_.id -eq $requestedProjectId -and [bool]$_.enabled })
                        if ($insightProject.Count -ne 1) { throw 'Project is not enabled or does not exist.' }
                        $insightParameters.ProjectId = [string]$insightProject[0].id
                    }
                    $requestedSection = ([string]$request.QueryString['section']).ToLowerInvariant()
                    if ($requestedSection -and $requestedSection -ne 'all') {
                        if ($requestedSection -notin @('overview','tokens','skills','knowledge','mcp','errors','outcomes')) {
                            Send-Json -Response $response -Value @{ error='Unknown analytics section.' } -StatusCode 400
                            continue
                        }
                        $insightParameters.Section = $requestedSection
                    }
                    Start-InsightRequest -Parameters $insightParameters -Response $response
                    continue
                }
                if ($request.HttpMethod -eq 'GET' -and $path -eq '/api/external-reviews') {
                    $monitorDataRoot = Resolve-EcosystemPath -Value ([string]$config.review.monitorDataRoot) -Config $config -CodexHome $CodexHome
                    $reviewRoot = [IO.Path]::GetFullPath((Join-Path $monitorDataRoot 'reports'))
                    $snapshot = Join-Path $monitorDataRoot 'active-assigned-reviews.json'
                    $monitor = if (Test-Path -LiteralPath $snapshot -PathType Leaf) {
                        Get-Content -LiteralPath $snapshot -Raw -Encoding UTF8 | ConvertFrom-Json
                    }
                    $activePullRequests = [Collections.Generic.List[object]]::new()
                    foreach ($pr in @(Get-ObjectPropertyValue $monitor 'reviews')) {
                        if (-not $pr) { continue }
                        $repoId = [string]$pr.repositoryId
                        $repo = $config.repositories | Where-Object { $_.enabled -and $_.id -eq $repoId } | Select-Object -First 1
                        if (-not $repo) { continue }
                        $reportUrl = $null
                        $html = [string](Get-ObjectPropertyValue $pr 'htmlPath')
                        if ($html -and [IO.Path]::IsPathRooted($html) -and [IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($html)) -eq $reviewRoot -and
                            $html.EndsWith('.html') -and (Test-Path -LiteralPath $html -PathType Leaf)) {
                            $reportUrl = '/external-review-report/' + [Uri]::EscapeDataString([IO.Path]::GetFileName($html))
                        }
                        $activePullRequests.Add([pscustomobject]@{
                            repositoryId=$repoId; repositoryName=[string]$repo.repository; provider=[string]$pr.provider
                            pullRequestId=[string]$pr.pullRequestId; title=[string]$pr.title; author=[string](Get-ObjectPropertyValue $pr 'author')
                            pullRequestUrl=[string]$pr.url; sourceCommit=[string](Get-ObjectPropertyValue $pr 'sourceCommit')
                            reviewStatus=[string]$pr.reviewState; reportUrl=$reportUrl
                        })
                    }
                    $lastRuns = foreach ($mode in @('daily','poll')) {
                        $resultFile = Join-Path $stateRoot "health/scheduled-review-$mode.json"
                        if (Test-Path -LiteralPath $resultFile) {
                            $run = Get-Content -LiteralPath $resultFile -Raw -Encoding UTF8 | ConvertFrom-Json
                            [pscustomobject]@{mode=$mode;status=$run.status;at=$run.checkedAtUtc;summary=Get-ObjectPropertyValue (Get-ObjectPropertyValue $run 'error') 'summary'}
                        }
                    }
                    Send-Json -Response $response -Value @{
                        activePullRequests=$activePullRequests.ToArray(); generatedAtUtc=Get-ObjectPropertyValue $monitor 'generatedAtUtc'
                        status=if($monitor){$monitor.status}else{'not-yet-scanned'}
                        errors=@(Get-ObjectPropertyValue $monitor 'errors' | Where-Object { $_ })
                        runs=@($lastRuns); intervalMinutes=[int]$config.operation.automate.pollIntervalMinutes
                    }
                    continue
                }
                if ($request.HttpMethod -eq 'GET' -and $path -match '^/api/external-reviews/([^/]+)$') {
                    $reportName = [Uri]::UnescapeDataString($Matches[1])
                    if ([IO.Path]::GetFileName($reportName) -ne $reportName -or [IO.Path]::GetExtension($reportName).ToLowerInvariant() -notin @('.md','.json','.txt','.log')) { throw 'Review report name is not allowed.' }
                    $reviewRoot = [IO.Path]::GetFullPath((Join-Path (Resolve-EcosystemPath -Value ([string]$config.review.monitorDataRoot) -Config $config -CodexHome $CodexHome) 'reports'))
                    $reportPath = [IO.Path]::GetFullPath((Join-Path $reviewRoot $reportName))
                    if ([IO.Path]::GetDirectoryName($reportPath) -ne $reviewRoot -or -not (Test-Path -LiteralPath $reportPath -PathType Leaf)) { Send-Json -Response $response -Value @{ error='Review report was not found.' } -StatusCode 404; continue }
                    $info = Get-Item -LiteralPath $reportPath
                    $maxBytes = 1048576
                    $text = [IO.File]::ReadAllText($reportPath, [Text.Encoding]::UTF8)
                    if ((New-Object Text.UTF8Encoding($false)).GetByteCount($text) -gt $maxBytes) { $text = $text.Substring(0, [Math]::Min($text.Length, $maxBytes)) + [Environment]::NewLine + '[report truncated]' }
                    Send-Json -Response $response -Value @{ report=@{ name=$info.Name; content=$text; length=[long]$info.Length; lastWriteTimeUtc=$info.LastWriteTimeUtc.ToString('o') } }
                    continue
                }
                if ($request.HttpMethod -eq 'GET' -and $path -match '^/api/tasks/([^/]+)/agents/([^/]+)/log$') {
                    $requestedTaskId = [Uri]::UnescapeDataString($Matches[1])
                    $requestedAgentId = [Uri]::UnescapeDataString($Matches[2])
                    if ($requestedTaskId -notmatch '^[A-Za-z0-9._-]+$') { throw 'Task ID contains unsupported characters.' }
                    if (-not @($config.agents | Where-Object { [string]$_.id -eq $requestedAgentId }).Count) {
                        Send-Json -Response $response -Value @{ error='Agent was not found.' } -StatusCode 404
                        continue
                    }
                    $activityParameters = @{ TaskId=$requestedTaskId; AgentId=$requestedAgentId; Tail=200; ConfigPath=$ConfigPath }
                    if (-not [string]::IsNullOrWhiteSpace($CodexHome)) { $activityParameters.CodexHome = $CodexHome }
                    $result = & (Join-Path $PSScriptRoot 'Get-AgentActivity.ps1') @activityParameters
                    Send-Json -Response $response -Value @{
                        taskId=[string]$result.TaskId
                        agentId=[string]$result.AgentId
                        status=[string]$result.Status
                        generatedAtUtc=[string]$result.GeneratedAtUtc
                        entries=@($result.Entries)
                    }
                    continue
                }
                if ($request.HttpMethod -eq 'GET' -and $path -match '^/api/tasks/([^/]+)/diff$') {
                    $requestedTaskId = [Uri]::UnescapeDataString($Matches[1])
                    if ($requestedTaskId -notmatch '^[A-Za-z0-9._-]+$') { throw 'Task ID contains unsupported characters.' }
                    $repositoryId = [string]$request.QueryString['repositoryId']
                    $filePath = [string]$request.QueryString['filePath']
                    $diffScope = [string]$request.QueryString['scope']
                    if ([string]::IsNullOrWhiteSpace($diffScope)) { $diffScope = 'reviewed-commit' }
                    if ($repositoryId -and $repositoryId -notmatch '^[a-z0-9][a-z0-9-]*$') { throw 'Repository ID contains unsupported characters.' }
                    if ($filePath.Length -gt 4096 -or $filePath.IndexOf([char]0) -ge 0) { throw 'Diff file path contains unsupported characters.' }
                    if ($diffScope -notin @('reviewed-commit','all-task-changes')) { throw 'Diff scope is not supported.' }
                    $diffParameters = @{ TaskId=$requestedTaskId; Scope=$diffScope; ConfigPath=$ConfigPath; CodexHome=$CodexHome }
                    if ($repositoryId) { $diffParameters.RepositoryId = $repositoryId }
                    if ($filePath) { $diffParameters.FilePath = $filePath }
                    $diffResult = & (Join-Path $PSScriptRoot 'Get-TaskDiff.ps1') @diffParameters
                    Send-Json -Response $response -Value @{ diff=$diffResult }
                    continue
                }
                if ($request.HttpMethod -eq 'GET' -and $path -match '^/api/tasks/([^/]+)/artifacts/([^/]+)$') {
                    $requestedTaskId = [Uri]::UnescapeDataString($Matches[1])
                    $artifactName = [Uri]::UnescapeDataString($Matches[2])
                    if ($requestedTaskId -notmatch '^[A-Za-z0-9._-]+$') { throw 'Task ID contains unsupported characters.' }
                    if ([string]::IsNullOrWhiteSpace($artifactName) -or [IO.Path]::GetFileName($artifactName) -ne $artifactName -or $artifactName -match '[\\/]') {
                        throw 'Artifact name contains unsupported characters.'
                    }
                    $taskRoot = [IO.Path]::GetFullPath((Join-Path $stateRoot "tasks\$requestedTaskId"))
                    if (-not (Test-Path -LiteralPath (Join-Path $taskRoot 'task.json') -PathType Leaf)) {
                        Send-Json -Response $response -Value @{ error='Task was not found.' } -StatusCode 404
                        continue
                    }
                    $artifactPath = [IO.Path]::GetFullPath((Join-Path $taskRoot $artifactName))
                    if ([IO.Path]::GetDirectoryName($artifactPath) -ne $taskRoot -or -not (Test-Path -LiteralPath $artifactPath -PathType Leaf)) {
                        Send-Json -Response $response -Value @{ error='Artifact was not found.' } -StatusCode 404
                        continue
                    }
                    $allowedExtensions = @('.json','.jsonl','.md','.txt','.log','.toml','.yaml','.yml','.xml','.html','.csv')
                    $extension = [IO.Path]::GetExtension($artifactPath).ToLowerInvariant()
                    if ($extension -notin $allowedExtensions) {
                        Send-Json -Response $response -Value @{ error='This artifact type cannot be previewed safely.' } -StatusCode 415
                        continue
                    }
                    $artifactInfo = Get-Item -LiteralPath $artifactPath
                    $maximumPreviewBytes = 1048576
                    $previewLength = [Math]::Min([long]$artifactInfo.Length, [long]$maximumPreviewBytes)
                    $bytes = New-Object byte[] ([int]$previewLength)
                    $stream = [IO.File]::OpenRead($artifactPath)
                    try { $readLength = $stream.Read($bytes, 0, $bytes.Length) } finally { $stream.Dispose() }
                    $content = (New-Object Text.UTF8Encoding($false, $false)).GetString($bytes, 0, $readLength)
                    $artifactSha256 = Get-EcosystemFileSha256 -Path $artifactPath
                    Send-Json -Response $response -Value @{ artifact=@{ name=$artifactInfo.Name; content=$content; length=[long]$artifactInfo.Length; sha256=$artifactSha256; truncated=([long]$artifactInfo.Length -gt $maximumPreviewBytes); lastWriteTimeUtc=$artifactInfo.LastWriteTimeUtc.ToString('o') } }
                    continue
                }
                if ($request.HttpMethod -eq 'GET' -and $path -match '^/api/tasks/([^/]+)$') {
                    $requestedTaskId = [Uri]::UnescapeDataString($Matches[1])
                    if ($requestedTaskId -notmatch '^[A-Za-z0-9._-]+$') { throw 'Task ID contains unsupported characters.' }
                    $taskParameters = @{ TaskId=$requestedTaskId; IncludeCompleted=$true; ConfigPath=$ConfigPath }
                    if (-not [string]::IsNullOrWhiteSpace($CodexHome)) { $taskParameters.CodexHome = $CodexHome }
                    $result = & (Join-Path $PSScriptRoot 'Get-AgentTasks.ps1') @taskParameters
                    if (-not @($result.Tasks).Count) {
                        Send-Json -Response $response -Value @{ error='Task was not found.' } -StatusCode 404
                    }
                    else {
                        Send-Json -Response $response -Value @{ task=@($result.Tasks)[0]; generatedAtUtc=$result.GeneratedAtUtc }
                    }
                    continue
                }
                if ($request.HttpMethod -ne 'POST') {
                    Send-Json -Response $response -Value @{ error='Method not allowed.' } -StatusCode 405
                    continue
                }
                $body = Read-JsonBody -Request $request
                if ($path -eq '/api/task-control') {
                    $reply = & (Join-Path $PSScriptRoot 'Invoke-TaskControl.ps1') -Request $body -ConfigPath $ConfigPath -CodexHome $CodexHome
                    Send-Json -Response $response -Value $reply
                    continue
                }
                if ($path -match '^/api/tasks/([A-Za-z0-9._-]+)/(close|reopen|workflow/stop|workflow/elevated|agents/[^/]+/resume)$' -and
                    (Test-Path -LiteralPath (Join-Path $stateRoot "operator/ownership/$($Matches[1]).json"))) {
                    throw 'Use the managed task controls to preserve the active owner.'
                }
                if ($path -eq '/api/workflows/start') {
                    $mode = [string]$body.mode
                    if ($mode -notin @('manual','automate')) { throw 'Mode must be manual or automate.' }
                    if ($mode -eq 'manual' -and [string]::IsNullOrWhiteSpace([string]$body.taskSelector)) { throw 'Manual mode requires a task selector.' }
                    $repositoryIds = @(Get-RequestedRepositoryIds -Source $body -Required)
                    $resolvedTaskId = Resolve-RequestedTaskId -Mode $mode -TaskSelector ([string]$body.taskSelector) -TaskId ([string]$body.taskId)
                    $existingTaskPath = Join-Path $stateRoot "tasks\$resolvedTaskId\task.json"
                    $bound = Test-Path -LiteralPath (Join-Path $stateRoot "operator/ownership/$resolvedTaskId.json")
                    $resume = Test-Path -LiteralPath $existingTaskPath -PathType Leaf
                    if ((!$resume -or $bound) -and $mode -eq 'manual' -and (Get-ObjectPropertyValue -Source $body -Name 'requestId')) {
                        $operatorGoal = [string](Get-ObjectPropertyValue -Source $body -Name 'instruction')
                        if (!$operatorGoal) { $operatorGoal='Assess the selected task and clarify the requested outcome before making changes.' }
                        $transfer = @{action='start';mode='ecosystem';taskId=$resolvedTaskId;requestId=$body.requestId
                            projectId=$body.projectId;repositoryIds=$repositoryIds;selector=$body.taskSelector;taskName=$body.taskName;taskType=$body.taskType
                            handoff=@{goal=$operatorGoal;decisions=@();constraints=@();acceptance=@('Verify the requested outcome against confirmed requirements')
                                materials=@(@{source='dashboard selection';content=$body.taskSelector});permissions=@();deliverables=@()
                                questions=@();versions=@();results=@();failures=@()}}
                        $reply = & (Join-Path $PSScriptRoot 'Invoke-TaskControl.ps1') -Request $transfer -ConfigPath $ConfigPath -CodexHome $CodexHome
                        Send-Json -Response $response -Value $reply
                        continue
                    }
                    if ($bound) { throw 'Use task control for a managed workflow.' }
                    if ($resume) {
                        $existingTask = Get-Content -LiteralPath $existingTaskPath -Raw -Encoding UTF8 | ConvertFrom-Json
                        Assert-TaskViewIsCurrent -Task $existingTask -Body $body
                        if ([string]$existingTask.status -eq 'running' -and $existingTask.PSObject.Properties['workflowProcessId']) {
                            $runningProcess = Get-Process -Id ([int]$existingTask.workflowProcessId) -ErrorAction SilentlyContinue
                            if ($runningProcess) { throw "Task '$resolvedTaskId' already has a running workflow." }
                        }
                    }
                    $resumePlan = $null
                    $launchConfig = $null
                    if ($resume) {
                        $launchConfig = & (Join-Path $PSScriptRoot 'Resolve-TaskLaunchConfig.ps1') -TaskId $resolvedTaskId -HostConfigPath $ConfigPath -CodexHome $CodexHome
                        $repositories = @(Get-EnabledRepositories -Config $launchConfig.Config -RepositoryIds $repositoryIds)
                        $resumePlan = & (Join-Path $PSScriptRoot 'Get-AgentResumePlan.ps1') -TaskId $resolvedTaskId -ConfigPath ([string]$launchConfig.ConfigPath) -CodexHome $CodexHome
                        if (-not [bool]$resumePlan.HasWork) {
                            Send-Json -Response $response -Value @{ status='already-complete'; taskId=$resolvedTaskId; resumed=$false; pendingAgents=@(); message='No unfinished agents remain. Nothing was restarted.' }
                            continue
                        }
                    }
                    else {
                        $repositories = @(Get-EnabledRepositories -Config $config -RepositoryIds $repositoryIds)
                    }
                    $taskName = [string](Get-ObjectPropertyValue -Source $body -Name 'taskName')
                    $taskType = [string](Get-ObjectPropertyValue -Source $body -Name 'taskType')
                    if ($taskName.Length -gt 512) { throw 'Task name is too long.' }
                    if ($taskType.Length -gt 128) { throw 'Task type is too long.' }
                    $workflowConfigPath = if ($launchConfig) { [string]$launchConfig.ConfigPath } else { $ConfigPath }
                    $workflowParameters = @{
                        Mode=$mode
                        TaskSelector=[string]$body.taskSelector
                        TaskName=$taskName
                        TaskType=$taskType
                        TaskId=$resolvedTaskId
                        ProjectId=[string]$body.projectId
                        RepositoryIds=$repositoryIds
                        UserInstruction=[string]$body.instruction
                        Resume=$resume
                        ConfigPath=$workflowConfigPath
                        CodexHome=$CodexHome
                    }
                    $elevatedRequested = [bool](Get-ObjectPropertyValue -Source $body -Name 'elevated')
                    $executionConfig = if ($launchConfig) { $launchConfig.Config } else { $config }
                    if ($elevatedRequested) {
                        if (-not [bool]$executionConfig.runtime.elevatedFallback.enabled) { throw 'Elevated workflow execution is not enabled.' }
                        $workflowParameters.ElevatedApproved = $true
                    }
                    $run = Start-ScriptRunspace -ScriptPath (Join-Path $PSScriptRoot 'Start-DevelopmentWorkflow.ps1') -TaskId $resolvedTaskId -Parameters $workflowParameters
                    $processId = $PID
                    $pendingAgents = if ($resumePlan) { @($resumePlan.UnfinishedAgentIds) } else { @() }
                    $startMessage = if ($resume) { "Checkpoint resume started only for: $($pendingAgents -join ', ')." } else { 'Workflow started in a tracked in-process runspace.' }
                    Send-Json -Response $response -Value @{ status='started'; taskId=$resolvedTaskId; resumed=$resume; processId=$processId; runId=$run.runId; executionMode=if ($elevatedRequested) { 'elevated-approved' } else { 'sandboxed' }; launchStrategy='in-process-runspace'; repositories=@($repositoryIds); pendingAgents=$pendingAgents; message=$startMessage }
                    continue
                }
                if ($path -match '^/api/tasks/([^/]+)/review-decisions$') {
                    $requestedTaskId = [Uri]::UnescapeDataString($Matches[1])
                    if ($requestedTaskId -notmatch '^[A-Za-z0-9._-]+$') { throw 'Task ID contains unsupported characters.' }
                    $findingId = [string](Get-ObjectPropertyValue -Source $body -Name 'findingId')
                    $decision = [string](Get-ObjectPropertyValue -Source $body -Name 'decision')
                    $note = [string](Get-ObjectPropertyValue -Source $body -Name 'note')
                    $expectedReviewedRevision = [string](Get-ObjectPropertyValue -Source $body -Name 'expectedReviewedRevision')
                    $expectedReviewArtifactSha256 = [string](Get-ObjectPropertyValue -Source $body -Name 'expectedReviewArtifactSha256')
                    if ($decision -notin @('approved','resume')) { throw 'Dashboard action is not supported.' }
                    if ($findingId -notmatch '^REV-[0-9]{3,}$') { throw 'Reviewer finding ID is invalid.' }
                    if ([string]::IsNullOrWhiteSpace($expectedReviewedRevision) -or $expectedReviewArtifactSha256 -notmatch '^[a-fA-F0-9]{64}$') { throw 'The reviewed revision and exact review artifact SHA-256 are required. Refresh and retry.' }
                    $taskPath = Join-Path $stateRoot "tasks\$requestedTaskId\task.json"
                    if (-not (Test-Path -LiteralPath $taskPath -PathType Leaf)) { throw 'Task was not found.' }
                    $persistedTask = Get-Content -LiteralPath $taskPath -Raw -Encoding UTF8 | ConvertFrom-Json
                    $launchConfig = & (Join-Path $PSScriptRoot 'Resolve-TaskLaunchConfig.ps1') -TaskId $requestedTaskId -HostConfigPath $ConfigPath -CodexHome $CodexHome
                    Assert-TaskViewIsCurrent -Task $persistedTask -Body $body
                    $taskRoot = Join-Path $stateRoot "tasks\$requestedTaskId"
                    $reviewPath = Join-Path $taskRoot 'review-result.json'
                    if (-not (Test-Path -LiteralPath $reviewPath -PathType Leaf)) { throw 'Review artifact was not found.' }
                    $review = Get-Content -LiteralPath $reviewPath -Raw -Encoding UTF8 | ConvertFrom-Json
                    $actualReviewArtifactSha256 = Get-EcosystemFileSha256 -Path $reviewPath
                    if ([string]$review.reviewedRevision -ne $expectedReviewedRevision -or $actualReviewArtifactSha256 -ne $expectedReviewArtifactSha256.ToLowerInvariant()) { throw 'The review changed after this dashboard view was loaded. Refresh and retry.' }
                    if (-not @($review.findings | Where-Object { [string]$_.id -eq $findingId }).Count) { throw 'Only a current product review finding can be approved for Developer.' }
                    $verificationPath = Join-Path $taskRoot 'review-verification.json'
                    if (-not (Test-Path -LiteralPath $verificationPath -PathType Leaf)) { throw 'Independent review verification is required.' }
                    $verification = Get-Content -LiteralPath $verificationPath -Raw -Encoding UTF8 | ConvertFrom-Json
                    & (Join-Path $PSScriptRoot 'Test-AgentOutcomeArtifact.ps1') -TaskId $requestedTaskId -AgentId review_verifier -ArtifactName 'review-verification.json' -Path $verificationPath -TaskRoot $taskRoot
                    $findingVerification = @($verification.findingVerifications | Where-Object { [string]$_.findingId -eq $findingId } | Select-Object -First 1)
                    if ([string]$verification.verificationStatus -ne 'passed' -or [string]$verification.reviewArtifactSha256 -ne $actualReviewArtifactSha256 -or -not $findingVerification -or [string]$findingVerification.verdict -notin @('confirmed','needs-human')) { throw 'The current verifier result does not permit Developer approval or retry.' }
                    if ($decision -eq 'approved') {
                        $recordedDecision = & (Join-Path $PSScriptRoot 'Set-ReviewDecision.ps1') -TaskId $requestedTaskId -FindingId $findingId -Decision approved -DecidedBy user -Note $note -ExpectedReviewedRevision $expectedReviewedRevision -ExpectedReviewArtifactSha256 $actualReviewArtifactSha256 -ConfigPath $ConfigPath -CodexHome $CodexHome
                    }
                    else {
                        $decisionsPath = Join-Path $taskRoot 'review-decisions.json'
                        $decisions = if (Test-Path -LiteralPath $decisionsPath) { @((Get-Content -LiteralPath $decisionsPath -Raw -Encoding UTF8 | ConvertFrom-Json).decisions) } else { @() }
                        $recordedDecision = @($decisions | Where-Object { [string]$_.findingId -eq $findingId -and [string]$_.reviewedRevision -eq $expectedReviewedRevision -and [string]$_.reviewArtifactSha256 -eq $actualReviewArtifactSha256 } | Select-Object -Last 1)
                        if (-not $recordedDecision.Count -or [string]$recordedDecision[0].decision -ne 'approved') { throw 'A current formal approval is required before Developer can be restarted.' }
                        $recordedDecision = $recordedDecision[0]
                    }
                    $persistedTask = Get-Content -LiteralPath $taskPath -Raw -Encoding UTF8 | ConvertFrom-Json
                    if (Test-TaskWorkflowActive -Task $persistedTask) {
                        $dispatch = [pscustomobject][ordered]@{ status='queued-for-checkpoint'; agentId='developer'; reason='The approval was recorded for this exact review artifact. The active workflow will consume it at the next checkpoint; no duplicate restart was created.' }
                    }
                    elseif ([bool]$launchConfig.Config.runtime.elevatedFallback.requiresDashboardApproval) {
                        $dispatch = [pscustomobject][ordered]@{ status='approval-required'; agentId='developer'; reason='The approval was recorded, but this execution policy requires separate dashboard approval before Developer can start.' }
                    }
                    elseif (Test-Path -LiteralPath (Join-Path $stateRoot "operator/ownership/$requestedTaskId.json")) {
                        $owner = Get-Content -LiteralPath (Join-Path $stateRoot "operator/ownership/$requestedTaskId.json") -Raw | ConvertFrom-Json
                        $approval = @{taskId=$requestedTaskId;action='followup';version=$owner.version
                            requestId="review-$findingId-$actualReviewArtifactSha256"
                            text="Process the formally approved finding $findingId for review $actualReviewArtifactSha256. Revalidate the saved approval before dispatch."}
                        $dispatch = & (Join-Path $PSScriptRoot 'Invoke-TaskControl.ps1') -Request $approval -ConfigPath $ConfigPath -CodexHome $CodexHome
                    }
                    else {
                        try {
                            $dispatch = Start-TargetedAgentResume -TaskId $requestedTaskId -AgentId developer -Task $persistedTask -Instruction "Process the explicit approved review finding '$findingId' bound to review revision '$expectedReviewedRevision' and artifact SHA-256 '$actualReviewArtifactSha256'."
                        }
                        catch {
                            $dispatch = [pscustomobject][ordered]@{ status='failed'; agentId='developer'; reason="Approval is saved, but Developer could not be scheduled: $($_.Exception.Message) Refresh the task and retry Start Developer for approved fix." }
                        }
                    }
                    Send-Json -Response $response -Value @{ status='approved'; taskId=$requestedTaskId; decision=$recordedDecision; dispatch=$dispatch; message='The formal decision was recorded against the exact current review artifact.' }
                    continue
                }
                if ($path -match '^/api/tasks/([^/]+)/comments$') {
                    $requestedTaskId = [Uri]::UnescapeDataString($Matches[1])
                    if ($requestedTaskId -notmatch '^[A-Za-z0-9._-]+$') { throw 'Task ID contains unsupported characters.' }
                    $commentText = [string](Get-ObjectPropertyValue -Source $body -Name 'text')
                    $questionId = [string](Get-ObjectPropertyValue -Source $body -Name 'questionId')
                    $reviewFindingId = [string](Get-ObjectPropertyValue -Source $body -Name 'reviewFindingId')
                    $targetAgentId = [string](Get-ObjectPropertyValue -Source $body -Name 'targetAgentId')
                    $commentKind = [string](Get-ObjectPropertyValue -Source $body -Name 'commentKind')
                    $parentReviewQuestionId = [string](Get-ObjectPropertyValue -Source $body -Name 'parentReviewQuestionId')
                    $requestId = [string](Get-ObjectPropertyValue -Source $body -Name 'requestId')
                    if (!$reviewFindingId -and !$commentKind -and (Test-Path -LiteralPath (Join-Path $stateRoot "operator/ownership/$requestedTaskId.json"))) {
                        $inputCommand = @{action=if ($questionId) {'answer'} else {'followup'};taskId=$requestedTaskId;text=$commentText
                            requestId=$requestId;version=$body.version;revision=$body.revision;questionId=$questionId}
                        $reply = & (Join-Path $PSScriptRoot 'Invoke-TaskControl.ps1') -Request $inputCommand -ConfigPath $ConfigPath -CodexHome $CodexHome
                        Send-Json -Response $response -Value $reply
                        continue
                    }
                    $commentParameters = @{ TaskId=$requestedTaskId; Text=$commentText; Author='user'; ConfigPath=$ConfigPath }
                    if (-not [string]::IsNullOrWhiteSpace($requestId)) { $commentParameters.RequestId = $requestId }
                    if (-not [string]::IsNullOrWhiteSpace($questionId)) { $commentParameters.QuestionId = $questionId }
                    if (-not [string]::IsNullOrWhiteSpace($reviewFindingId)) { $commentParameters.ReviewFindingId = $reviewFindingId }
                    if (-not [string]::IsNullOrWhiteSpace($targetAgentId)) { $commentParameters.TargetAgentId = $targetAgentId }
                    if (-not [string]::IsNullOrWhiteSpace($commentKind)) { $commentParameters.CommentKind = $commentKind }
                    if (-not [string]::IsNullOrWhiteSpace($parentReviewQuestionId)) { $commentParameters.ParentReviewQuestionId = $parentReviewQuestionId }
                    if (-not [string]::IsNullOrWhiteSpace($CodexHome)) { $commentParameters.CodexHome = $CodexHome }
                    $comment = & (Join-Path $PSScriptRoot 'Add-TaskComment.ps1') @commentParameters
                    $dispatch = [pscustomobject][ordered]@{ status='not-requested'; agentId=$null; reason='The comment was not explicitly addressed to an agent.' }
                    $explicitAgentComment = -not [string]::IsNullOrWhiteSpace($targetAgentId) -or -not [string]::IsNullOrWhiteSpace($questionId)
                    $resolvedTargetAgentId = [string]$comment.TargetAgentId
                    if ($explicitAgentComment -and -not [string]::IsNullOrWhiteSpace($resolvedTargetAgentId)) {
                        $taskPath = Join-Path $stateRoot "tasks\$requestedTaskId\task.json"
                        $persistedTask = Get-Content -LiteralPath $taskPath -Raw -Encoding UTF8 | ConvertFrom-Json
                        if (Test-TaskWorkflowActive -Task $persistedTask) {
                            $dispatch = [pscustomobject][ordered]@{ status='queued-for-checkpoint'; agentId=$resolvedTargetAgentId; reason='A workflow is already active. The comment will be consumed as part of the next comment batch; no duplicate restart was created.' }
                        }
                        else {
                            $dispatch = [pscustomobject][ordered]@{ status='idle-awaiting-approval'; agentId=$resolvedTargetAgentId; reason="Agent '$resolvedTargetAgentId' is idle. The dashboard may request explicit approval to start one elevated targeted run now." }
                        }
                    }
                    $commentMessage = if ([string]$dispatch.status -in @('idle-awaiting-approval','queued-for-checkpoint')) { [string]$dispatch.reason } elseif ($comment.QuestionId) { 'Answer saved and linked to the selected question.' } elseif ([string]$comment.RoutingStatus -eq 'pending-orchestrator') { 'Comment saved for Orchestrator classification at the next workflow checkpoint.' } else { 'Comment saved.' }
                    Send-Json -Response $response -Value @{ status='saved'; comment=$comment; dispatch=$dispatch; message=$commentMessage }
                    continue
                }
                if ($path -match '^/api/tasks/([^/]+)/agents/([^/]+)/resume$') {
                    $requestedTaskId = [Uri]::UnescapeDataString($Matches[1])
                    $requestedAgentId = [Uri]::UnescapeDataString($Matches[2])
                    if ($requestedTaskId -notmatch '^[A-Za-z0-9._-]+$') { throw 'Task ID contains unsupported characters.' }
                    $taskPath = Join-Path $stateRoot "tasks\$requestedTaskId\task.json"
                    if (-not (Test-Path -LiteralPath $taskPath -PathType Leaf)) { throw 'Task was not found.' }
                    $persistedTask = Get-Content -LiteralPath $taskPath -Raw -Encoding UTF8 | ConvertFrom-Json
                    $launchConfig = & (Join-Path $PSScriptRoot 'Resolve-TaskLaunchConfig.ps1') -TaskId $requestedTaskId -HostConfigPath $ConfigPath -CodexHome $CodexHome
                    if (-not @($launchConfig.Config.agents | Where-Object { [string]$_.id -eq $requestedAgentId }).Count) { throw 'Agent was not found.' }
                    Assert-TaskViewIsCurrent -Task $persistedTask -Body $body
                    if ([string]$persistedTask.status -eq 'running') { throw "Stop task '$requestedTaskId' before restarting one agent." }
                    $elevated = [bool]$body.elevated
                    if ($elevated -and -not [bool]$launchConfig.Config.runtime.elevatedFallback.enabled) { throw 'Elevated workflow execution is not enabled.' }
                    $dispatch = Start-TargetedAgentResume -TaskId $requestedTaskId -AgentId $requestedAgentId -Task $persistedTask -Instruction "Restart only agent '$requestedAgentId'. Process its unacknowledged targeted and general comments; preserve completed upstream agents." -ElevatedApproved:$elevated
                    Send-Json -Response $response -Value $dispatch
                    continue
                }
                if ($path -match '^/api/tasks/([^/]+)/agents/([^/]+)/provider$') {
                    $requestedTaskId = [Uri]::UnescapeDataString($Matches[1])
                    $requestedAgentId = [Uri]::UnescapeDataString($Matches[2])
                    $requestedProvider = [string](Get-ObjectPropertyValue -Source $body -Name 'provider')
                    if ($requestedTaskId -notmatch '^[A-Za-z0-9._-]+$') { throw 'Task ID contains unsupported characters.' }
                    $taskPath = Join-Path $stateRoot "tasks\$requestedTaskId\task.json"
                    if (-not (Test-Path -LiteralPath $taskPath -PathType Leaf)) { throw 'Task was not found.' }
                    $persistedTask = Get-Content -LiteralPath $taskPath -Raw -Encoding UTF8 | ConvertFrom-Json
                    $launchConfig = & (Join-Path $PSScriptRoot 'Resolve-TaskLaunchConfig.ps1') -TaskId $requestedTaskId -HostConfigPath $ConfigPath -CodexHome $CodexHome
                    if (-not @($launchConfig.Config.agents | Where-Object { [string]$_.id -eq $requestedAgentId }).Count) { throw 'Agent was not found.' }
                    if ($requestedProvider -notin @($launchConfig.Config.providerRouting.providers.PSObject.Properties.Name)) { throw 'Provider was not found.' }
                    Assert-TaskViewIsCurrent -Task $persistedTask -Body $body
                    if ([string]$persistedTask.status -eq 'running') { throw "Stop task '$requestedTaskId' before switching one agent." }
                    $switchResult=& (Join-Path $PSScriptRoot 'Switch-TaskAgentProvider.ps1') -TaskId $requestedTaskId -AgentId $requestedAgentId -Provider $requestedProvider -ConfigPath ([string]$launchConfig.ConfigPath) -CodexHome $CodexHome
                    $dispatch=$null
                    if ([bool](Get-ObjectPropertyValue -Source $body -Name 'resume')) {
                        $persistedTask = Get-Content -LiteralPath $taskPath -Raw -Encoding UTF8 | ConvertFrom-Json
                        $elevated = [bool](Get-ObjectPropertyValue -Source $body -Name 'elevated')
                        if ($elevated -and -not [bool]$launchConfig.Config.runtime.elevatedFallback.enabled) { throw 'Elevated workflow execution is not enabled.' }
                        $dispatch=Start-TargetedAgentResume -TaskId $requestedTaskId -AgentId $requestedAgentId -Task $persistedTask -Instruction "Restart only agent '$requestedAgentId' using provider '$requestedProvider'. Preserve completed upstream agents and artifacts." -ElevatedApproved:$elevated
                    }
                    Send-Json -Response $response -Value @{ status=if($dispatch){'scheduled'}else{'switched'}; switch=$switchResult; dispatch=$dispatch; message="Agent '$requestedAgentId' now uses '$requestedProvider' for this task." }
                    continue
                }
                if ($path -match '^/api/tasks/([^/]+)/close$') {
                    $requestedTaskId = [Uri]::UnescapeDataString($Matches[1])
                    if ($requestedTaskId -notmatch '^[A-Za-z0-9._-]+$') { throw 'Task ID contains unsupported characters.' }
                    $reason = [string](Get-ObjectPropertyValue -Source $body -Name 'reason')
                    if ([string]::IsNullOrWhiteSpace($reason) -or $reason.Trim().Length -lt 5) { throw 'A closure reason of at least 5 characters is required.' }
                    $taskPath = Join-Path $stateRoot "tasks\$requestedTaskId\task.json"
                    if (-not (Test-Path -LiteralPath $taskPath -PathType Leaf)) { throw 'Task was not found.' }
                    $launchConfig = & (Join-Path $PSScriptRoot 'Resolve-TaskLaunchConfig.ps1') -TaskId $requestedTaskId -HostConfigPath $ConfigPath -CodexHome $CodexHome
                    $closure = & (Join-Path $PSScriptRoot 'Request-TaskClosure.ps1') -TaskId $requestedTaskId -Reason $reason -Kind manual -ConfigPath ([string]$launchConfig.ConfigPath) -CodexHome $CodexHome
                    $persistedTask = Get-Content -LiteralPath $taskPath -Raw -Encoding UTF8 | ConvertFrom-Json
                    $repositoryIds = @(Get-RequestedRepositoryIds -Source $persistedTask -Required)
                    $parameters = @{
                        Mode=[string]$persistedTask.mode; TaskSelector=[string]$persistedTask.selector; TaskId=$requestedTaskId
                        RepositoryIds=$repositoryIds; TargetAgentId='knowledge_keeper'
                        UserInstruction='Process the explicit manual closure request. Update verified knowledge and publish the final task summary; do not restart delivery agents.'
                        Resume=$true; ElevatedApproved=$true; ConfigPath=[string]$launchConfig.ConfigPath; CodexHome=$CodexHome
                    }
                    $run = Start-ScriptRunspace -ScriptPath (Join-Path $PSScriptRoot 'Start-DevelopmentWorkflow.ps1') -TaskId $requestedTaskId -Parameters $parameters
                    Send-Json -Response $response -Value @{ status='started'; taskId=$requestedTaskId; closure=$closure; runId=$run.runId; executionMode='elevated-approved'; targetAgentId='knowledge_keeper'; message='Manual closure saved. Knowledge Keeper is updating evidence-backed knowledge and the final task summary.' }
                    continue
                }
                if ($path -match '^/api/tasks/([^/]+)/reopen$') {
                    $requestedTaskId = [Uri]::UnescapeDataString($Matches[1])
                    if ($requestedTaskId -notmatch '^[A-Za-z0-9._-]+$') { throw 'Task ID contains unsupported characters.' }
                    $reason = [string](Get-ObjectPropertyValue -Source $body -Name 'reason')
                    $resumeFrom = [string](Get-ObjectPropertyValue -Source $body -Name 'resumeFrom')
                    if ($resumeFrom -notin @('requirements_analyst','developer')) { throw 'Reopen target must be Requirements Analyst or Developer.' }
                    if ([string]::IsNullOrWhiteSpace($reason) -or $reason.Trim().Length -lt 5) { throw 'A reopen reason of at least 5 characters is required.' }
                    $taskPath = Join-Path $stateRoot "tasks\$requestedTaskId\task.json"
                    if (-not (Test-Path -LiteralPath $taskPath -PathType Leaf)) { throw 'Task was not found.' }
                    $persistedTask = Get-Content -LiteralPath $taskPath -Raw -Encoding UTF8 | ConvertFrom-Json
                    $launchConfig = & (Join-Path $PSScriptRoot 'Resolve-TaskLaunchConfig.ps1') -TaskId $requestedTaskId -HostConfigPath $ConfigPath -CodexHome $CodexHome
                    Assert-TaskViewIsCurrent -Task $persistedTask -Body $body
                    if ([string]$persistedTask.status -ne 'completed') { throw 'Only a completed task can be reopened.' }
                    Assert-TaskControllerIsIdle -Task $persistedTask
                    $reopenParameters = @{ TaskId=$requestedTaskId; Reason=$reason; ResumeFrom=$resumeFrom; ExpectedRevision=[int](Get-ObjectPropertyValue -Source $body -Name 'expectedRevision'); ConfigPath=[string]$launchConfig.ConfigPath; CodexHome=$CodexHome }
                    $expectedRunId = [string](Get-ObjectPropertyValue -Source $body -Name 'runId')
                    $expectedLeaseId = [string](Get-ObjectPropertyValue -Source $body -Name 'leaseId')
                    if ($expectedRunId) { $reopenParameters.ExpectedRunId = $expectedRunId }
                    if ($expectedLeaseId) { $reopenParameters.ExpectedLeaseId = $expectedLeaseId }
                    $reopen = & (Join-Path $PSScriptRoot 'Reopen-AgentTask.ps1') @reopenParameters
                    $persistedTask = Get-Content -LiteralPath $taskPath -Raw -Encoding UTF8 | ConvertFrom-Json
                    $run = Start-ScriptRunspace -ScriptPath (Join-Path $PSScriptRoot 'Start-DevelopmentWorkflow.ps1') -TaskId $requestedTaskId -Parameters @{
                        Mode=[string]$persistedTask.mode; TaskSelector=[string]$persistedTask.selector; TaskId=$requestedTaskId; RepositoryIds=@($persistedTask.repositoryIds)
                        UserInstruction="Task revision $([int]$persistedTask.revision) was reopened: $reason"; Resume=$true; TargetAgentId=$resumeFrom
                        ElevatedApproved=$true; ContinueChain=$true; ConfigPath=[string]$launchConfig.ConfigPath; CodexHome=$CodexHome
                    }
                    Send-Json -Response $response -Value @{ status='started'; taskId=$requestedTaskId; revision=$reopen.Revision; resumeFrom=$resumeFrom; runId=$run.runId; message="Task reopened as revision $($reopen.Revision). '$resumeFrom' and its downstream chain were scheduled." }
                    continue
                }
                if ($path -match '^/api/tasks/([^/]+)/workflow/stop$') {
                    $requestedTaskId = [Uri]::UnescapeDataString($Matches[1])
                    if ($requestedTaskId -notmatch '^[A-Za-z0-9._-]+$') { throw 'Task ID contains unsupported characters.' }
                    $taskPath = Join-Path $stateRoot "tasks\$requestedTaskId\task.json"
                    if (-not (Test-Path -LiteralPath $taskPath -PathType Leaf)) { throw 'Task was not found.' }
                    $persistedTask = Get-Content -LiteralPath $taskPath -Raw -Encoding UTF8 | ConvertFrom-Json
                    $requestedRunId = [string](Get-ObjectPropertyValue -Source $body -Name 'runId')
                    $requestedLeaseId = [string](Get-ObjectPropertyValue -Source $body -Name 'leaseId')
                    $requestedRevision = Get-ObjectPropertyValue -Source $body -Name 'revision'
                    if ($persistedTask.PSObject.Properties['executionRunId'] -and $requestedRunId -ne [string]$persistedTask.executionRunId) { throw 'The task run changed after this dashboard view was loaded. Refresh before stopping it.' }
                    if ($persistedTask.PSObject.Properties['workspaceLeaseId'] -and $requestedLeaseId -ne [string]$persistedTask.workspaceLeaseId) { throw 'The task workspace lease changed after this dashboard view was loaded. Refresh before stopping it.' }
                    if ($null -ne $requestedRevision -and $persistedTask.PSObject.Properties['revision'] -and [int]$requestedRevision -ne [int]$persistedTask.revision) { throw 'The task revision changed after this dashboard view was loaded. Refresh before stopping it.' }
                    $stoppedRunIds = @(Stop-TaskScriptRunspaces -TaskId $requestedTaskId)
                    $stoppedProcessIds = @()
                    if ($persistedTask.PSObject.Properties['workflowProcessId']) {
                        $stoppedProcessIds = @(Stop-ValidatedWorkflowProcessTree -WorkflowProcessId ([int]$persistedTask.workflowProcessId) -TaskId $requestedTaskId)
                    }
                    foreach ($agent in @($config.agents)) {
                        $agentId = [string]$agent.id
                        if ($persistedTask.PSObject.Properties['agentStatuses'] -and $persistedTask.agentStatuses.PSObject.Properties[$agentId] -and [string]$persistedTask.agentStatuses.$agentId.status -eq 'running') {
                            & (Join-Path $PSScriptRoot 'Set-AgentTaskStatus.ps1') -TaskId $requestedTaskId -AgentId $agentId -AgentStatus waiting -Stage stopped_by_user -Message 'Execution was stopped by the user; persisted results were preserved.' -Actor user -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
                        }
                    }
                    & (Join-Path $PSScriptRoot 'Set-AgentTaskStatus.ps1') -TaskId $requestedTaskId -Status interrupted -Stage stopped_by_user -Message 'Workflow stopped by the user. Resume continues from the persisted checkpoint.' -Actor user -ClearProcessId -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
                    if ($persistedTask.PSObject.Properties['workspaceLeaseId']) {
                        try { & (Join-Path $PSScriptRoot 'Release-TaskWorkspaceLease.ps1') -TaskId $requestedTaskId -LeaseId ([string]$persistedTask.workspaceLeaseId) -Reason 'stopped-by-user' -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null } catch { Write-Warning "Task lease was already released or could not be released after stop: $($_.Exception.Message)" }
                    }
                    Send-Json -Response $response -Value @{ status='stopped'; taskId=$requestedTaskId; stoppedProcessIds=@($stoppedProcessIds); stoppedRunIds=@($stoppedRunIds); message='Workflow execution stopped; task history and completed results were preserved.' }
                    continue
                }
                if ($path -match '^/api/tasks/([^/]+)/workflow/elevated$') {
                    $requestedTaskId = [Uri]::UnescapeDataString($Matches[1])
                    if ($requestedTaskId -notmatch '^[A-Za-z0-9._-]+$') { throw 'Task ID contains unsupported characters.' }
                    $taskPath = Join-Path $stateRoot "tasks\$requestedTaskId\task.json"
                    if (-not (Test-Path -LiteralPath $taskPath -PathType Leaf)) { throw 'Task was not found.' }
                    $persistedTask = Get-Content -LiteralPath $taskPath -Raw -Encoding UTF8 | ConvertFrom-Json
                    $launchConfig = & (Join-Path $PSScriptRoot 'Resolve-TaskLaunchConfig.ps1') -TaskId $requestedTaskId -HostConfigPath $ConfigPath -CodexHome $CodexHome
                    if (-not [bool]$launchConfig.Config.runtime.elevatedFallback.enabled) { throw 'Elevated workflow execution is not enabled.' }
                    Assert-TaskViewIsCurrent -Task $persistedTask -Body $body
                    if ([string]$persistedTask.status -eq 'running' -and $persistedTask.PSObject.Properties['workflowProcessId']) {
                        $runningProcess = Get-Process -Id ([int]$persistedTask.workflowProcessId) -ErrorAction SilentlyContinue
                        if ($runningProcess) { throw "Task '$requestedTaskId' already has a running workflow." }
                    }
                    $repositoryIds = @(Get-RequestedRepositoryIds -Source $persistedTask -Required)
                    $repositories = @(Get-EnabledRepositories -Config $launchConfig.Config -RepositoryIds $repositoryIds)
                    $resumePlan = & (Join-Path $PSScriptRoot 'Get-AgentResumePlan.ps1') -TaskId $requestedTaskId -ConfigPath ([string]$launchConfig.ConfigPath) -CodexHome $CodexHome
                    if (-not [bool]$resumePlan.HasWork) {
                        Send-Json -Response $response -Value @{ status='already-complete'; taskId=$requestedTaskId; pendingAgents=@(); message='No unfinished agents remain. Nothing was restarted.' }
                        continue
                    }
                    if ([string]$launchConfig.Config.runtime.elevatedFallback.launchStrategy -ne 'in-process-runspace') { throw 'Unsupported elevated workflow launch strategy.' }
                    & (Join-Path $PSScriptRoot 'Add-TaskEvent.ps1') -TaskId $requestedTaskId -Actor user -Type workflow-status -Summary 'Elevated workflow resume requested from the dashboard.' -Artifact $taskPath -TargetAgentId orchestrator -ConfigPath ([string]$launchConfig.ConfigPath) -CodexHome $CodexHome | Out-Null
                    $run = Start-ScriptRunspace -ScriptPath (Join-Path $PSScriptRoot 'Start-DevelopmentWorkflow.ps1') -TaskId $requestedTaskId -Parameters @{
                        Mode=[string]$persistedTask.mode; TaskSelector=[string]$persistedTask.selector; TaskId=$requestedTaskId
                        RepositoryIds=$repositoryIds
                        UserInstruction='Resume after an OS-level execution denial. Process all unacknowledged comments before the next handoff.'
                        Resume=$true; ElevatedApproved=$true; ConfigPath=[string]$launchConfig.ConfigPath; CodexHome=$CodexHome
                    }
                    Send-Json -Response $response -Value @{ status='started'; taskId=$requestedTaskId; processId=$PID; runId=$run.runId; executionMode='elevated-approved'; launchStrategy='in-process-runspace'; pendingAgents=@($resumePlan.UnfinishedAgentIds); message="Elevated checkpoint resume started only for: $(@($resumePlan.UnfinishedAgentIds) -join ', ')." }
                    continue
                }
                if ($path -eq '/api/health-checks/run') {
                    $healthParameters = @{ Repair=$true; ConfigPath=$ConfigPath }
                    if (-not [string]::IsNullOrWhiteSpace([string]$body.taskId)) { $healthParameters.TaskId = [string]$body.taskId }
                    if (-not [string]::IsNullOrWhiteSpace($CodexHome)) { $healthParameters.CodexHome = $CodexHome }
                    $healthResult = & (Join-Path $PSScriptRoot 'Invoke-EcosystemHealthCheck.ps1') @healthParameters
                    Send-Json -Response $response -Value @{ status='completed'; result=$healthResult.Result; resultPath=$healthResult.ResultPath }
                    continue
                }
                if ($path -match '^/api/tasks/([^/]+)/health-recovery/elevated$') {
                    $requestedTaskId = [Uri]::UnescapeDataString($Matches[1])
                    if ($requestedTaskId -notmatch '^[A-Za-z0-9._-]+$') { throw 'Task ID contains unsupported characters.' }
                    $taskRoot = Join-Path $stateRoot "tasks\$requestedTaskId"
                    if (-not (Test-Path -LiteralPath (Join-Path $taskRoot 'task.json') -PathType Leaf)) { throw 'Task was not found.' }
                    $launchConfig = & (Join-Path $PSScriptRoot 'Resolve-TaskLaunchConfig.ps1') -TaskId $requestedTaskId -HostConfigPath $ConfigPath -CodexHome $CodexHome
                    if (-not [bool]$launchConfig.Config.health.automaticRecovery.elevatedFallback.enabled) { throw 'Elevated recovery is not enabled.' }
                    $failurePath = Get-ChildItem -LiteralPath $taskRoot -Filter 'agent-failure-*.json' -File | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1 -ExpandProperty FullName
                    if (-not $failurePath) { throw 'No failure artifact is available for elevated recovery.' }
                    $failure = Get-Content -LiteralPath $failurePath -Raw -Encoding UTF8 | ConvertFrom-Json
                    $recoveryEvidencePath = $null
                    $compatibilityEvidencePath = Join-Path $taskRoot 'health-check-result.json'
                    if (Test-Path -LiteralPath $compatibilityEvidencePath -PathType Leaf) {
                        try {
                            $compatibilityEvidence = Get-Content -LiteralPath $compatibilityEvidencePath -Raw -Encoding UTF8 | ConvertFrom-Json
                            $compatibilityReady = @($compatibilityEvidence.checks | Where-Object {
                                [string]$_.id -eq 'os-policy-compatibility' -and [string]$_.status -eq 'repaired'
                            }).Count -gt 0
                            $failureText = @([string]$failure.summary, [string]$failure.diagnostic) -join [Environment]::NewLine
                            if ($compatibilityReady -and $failureText -match 'CreateProcessWithLogonW|Windows sandbox|error\s*1260') {
                                $recoveryEvidencePath = $compatibilityEvidencePath
                            }
                        }
                        catch { }
                    }
                    $attemptsPath = Join-Path $taskRoot 'health-recovery-attempts.jsonl'
                    if (-not $recoveryEvidencePath -and (Test-Path -LiteralPath $attemptsPath -PathType Leaf)) {
                        foreach ($line in @(Get-Content -LiteralPath $attemptsPath -Encoding UTF8)) {
                            if ([string]::IsNullOrWhiteSpace($line)) { continue }
                            try {
                                $record = $line | ConvertFrom-Json
                                if ($record.failureSignature -eq $failure.failureSignature -and $record.type -eq 'recovery-completed' -and [string]$record.status -eq 'repaired') {
                                    $candidateEvidencePath = if ($record.PSObject.Properties['resultPath']) { [string]$record.resultPath } else { Join-Path $taskRoot 'health-recovery-result.json' }
                                    if (Test-Path -LiteralPath $candidateEvidencePath -PathType Leaf) { $recoveryEvidencePath = $candidateEvidencePath }
                                    break
                                }
                            }
                            catch { }
                        }
                    }
                    if ($recoveryEvidencePath) {
                        $run = Start-ScriptRunspace -ScriptPath (Join-Path $PSScriptRoot 'Start-HealthTargetedResume.ps1') -TaskId $requestedTaskId -Parameters @{ TaskId=$requestedTaskId; FailurePath=$failurePath; RecoveryEvidencePath=$recoveryEvidencePath; ElevatedApproved=$true; ConfigPath=[string]$launchConfig.ConfigPath; CodexHome=$CodexHome }
                        Send-Json -Response $response -Value @{ status='started'; taskId=$requestedTaskId; processId=$PID; runId=$run.runId; targetAgentId=[string]$failure.agentId; message="Validated repair is ready. Health Check started only '$([string]$failure.agentId)' in the approved elevated profile." }
                        continue
                    }
                    $run = Start-ScriptRunspace -ScriptPath (Join-Path $PSScriptRoot 'Start-AgentHealthRecovery.ps1') -TaskId $requestedTaskId -Parameters @{ TaskId=$requestedTaskId; FailurePath=$failurePath; ElevatedApproved=$true; ConfigPath=[string]$launchConfig.ConfigPath; CodexHome=$CodexHome }
                    Send-Json -Response $response -Value @{ status='started'; taskId=$requestedTaskId; processId=$PID; runId=$run.runId; targetAgentId=[string]$failure.agentId; message="One elevated Health Check repair attempt was approved, including preservation-aware work over the current ecosystem worktree. After validation it will restart only '$([string]$failure.agentId)'." }
                    continue
                }
                if ($path -eq '/api/reviewer-notes') {
                    $repositoryIds = @(Get-RequestedRepositoryIds -Source $body -Required)
                    $repositories = @(Get-EnabledRepositories -Config $config -RepositoryIds $repositoryIds)
                    $notes = foreach ($repositoryId in $repositoryIds) {
                        $noteParameters = @{
                            Text = [string]$body.text
                            RepositoryId = $repositoryId
                            PullRequestId = [int]$body.pullRequestId
                            ConfigPath = $ConfigPath
                        }
                        if (-not [string]::IsNullOrWhiteSpace([string]$body.taskId)) { $noteParameters.TaskId = [string]$body.taskId }
                        if (-not [string]::IsNullOrWhiteSpace($CodexHome)) { $noteParameters.CodexHome = $CodexHome }
                        & (Join-Path $PSScriptRoot 'Add-ReviewerNote.ps1') @noteParameters
                    }
                    Send-Json -Response $response -Value @{ status='saved'; notes=@($notes); repositories=@($repositoryIds) }
                    continue
                }
                if ($path -eq '/api/reviews/start') {
                    $repositoryIds = @(Get-RequestedRepositoryIds -Source $body -Required)
                    $repositories = @(Get-EnabledRepositories -Config $config -RepositoryIds $repositoryIds)
                    $runs = foreach ($repositoryId in $repositoryIds) {
                        Start-ScriptRunspace -ScriptPath (Join-Path $PSScriptRoot 'Invoke-EnhancedReview.ps1') -TaskId ([string]$body.taskId) -Parameters @{
                            RepositoryId=$repositoryId
                            TaskId=[string]$body.taskId
                            ConfigPath=$ConfigPath
                            CodexHome=$CodexHome
                        }
                    }
                    Send-Json -Response $response -Value @{ status='started'; processIds=@($PID); runIds=@($runs | ForEach-Object { $_.runId }); launchStrategy='in-process-runspace'; repositories=@($repositoryIds); message='A tracked review runspace was started for each selected repository.' }
                    continue
                }
                Send-Json -Response $response -Value @{ error='API route not found.' } -StatusCode 404
                continue
            }

            if ($request.HttpMethod -eq 'GET' -and $path -match '^/external-review-report/([^/]+)$') {
                $reportName = [Uri]::UnescapeDataString($Matches[1])
                if ([IO.Path]::GetFileName($reportName) -ne $reportName -or [IO.Path]::GetExtension($reportName).ToLowerInvariant() -ne '.html') { throw 'HTML review report name is not allowed.' }
                $reviewRoot = [IO.Path]::GetFullPath((Join-Path (Resolve-EcosystemPath -Value ([string]$config.review.monitorDataRoot) -Config $config -CodexHome $CodexHome) 'reports'))
                $reportPath = [IO.Path]::GetFullPath((Join-Path $reviewRoot $reportName))
                if ([IO.Path]::GetDirectoryName($reportPath) -ne $reviewRoot -or -not (Test-Path -LiteralPath $reportPath -PathType Leaf)) { Send-Json -Response $response -Value @{ error='HTML review report was not found.' } -StatusCode 404; continue }
                # The review server owns /api/findings, /api/action and the review
                # token. Keep the two applications on their own loopback origins.
                $reportHtml = [IO.File]::ReadAllText($reportPath)
                if ($reportHtml.Contains("data-csrf='__CODEX_REVIEW_CSRF__'")) {
                    $reviewBase = "http://127.0.0.1:$ReviewDashboardPort"
                    $encodedName = [Uri]::EscapeDataString($reportName)
                    $available = $false
                    if ($ReviewDashboardPort -ne $port) {
                        try {
                            $health = Invoke-RestMethod -Uri "$reviewBase/health?report=$encodedName" -MaximumRedirection 0 -TimeoutSec 2 -ErrorAction Stop
                            $available = $health.service -eq 'codex-pr-review-dashboard' -and $health.status -eq 'ok' -and $health.reportAvailable -eq $true
                        } catch { $available = $false }
                    }
                    if ($available) {
                        $response.StatusCode = 302
                        $response.RedirectLocation = "$reviewBase/review/$encodedName"
                        $response.Headers['Cache-Control'] = 'no-store'
                        $response.Headers['Referrer-Policy'] = 'no-referrer'
                        $response.Close()
                        continue
                    }
                    $uiScript = Join-Path $root 'plugins/development-agent-ecosystem/skills/azure-pr-review-monitor/scripts/review_report_ui.ps1'
                    $reportHtml = & $uiScript -Html $reportHtml
                }
                $bytes = [Text.Encoding]::UTF8.GetBytes($reportHtml)
                $response.StatusCode = 200
                $response.ContentType = 'text/html; charset=utf-8'
                $response.ContentLength64 = $bytes.Length
                $response.Headers['Cache-Control'] = 'no-store'
                $response.Headers['X-Content-Type-Options'] = 'nosniff'
                $response.Headers['X-Frame-Options'] = 'DENY'
                $response.Headers['Referrer-Policy'] = 'no-referrer'
                $response.Headers['Content-Security-Policy'] = "default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; connect-src 'none'; img-src data:; frame-ancestors 'none'; base-uri 'none'"
                $response.OutputStream.Write($bytes, 0, $bytes.Length)
                $response.OutputStream.Close()
                continue
            }

            $file = switch ($path) {
                '/' { Join-Path $dashboardRoot 'index.html' }
                '/index.html' { Join-Path $dashboardRoot 'index.html' }
                '/knowledge' { Join-Path $dashboardRoot 'knowledge.html' }
                '/knowledge.html' { Join-Path $dashboardRoot 'knowledge.html' }
                '/knowledge.css' { Join-Path $dashboardRoot 'knowledge.css' }
                '/knowledge.js' { Join-Path $dashboardRoot 'knowledge.js' }
                '/wiki' { Join-Path $dashboardRoot 'wiki.html' }
                '/wiki.html' { Join-Path $dashboardRoot 'wiki.html' }
                '/wiki.css' { Join-Path $dashboardRoot 'wiki.css' }
                '/wiki.js' { Join-Path $dashboardRoot 'wiki.js' }
                '/wiki-markdown.js' { Join-Path $dashboardRoot 'wiki-markdown.js' }
                '/analytics' { Join-Path $dashboardRoot 'analytics.html' }
                '/analytics.html' { Join-Path $dashboardRoot 'analytics.html' }
                '/analytics.css' { Join-Path $dashboardRoot 'analytics.css' }
                '/analytics.js' { Join-Path $dashboardRoot 'analytics.js' }
                '/api-client.js' { Join-Path $dashboardRoot 'api-client.js' }
                '/styles.css' { Join-Path $dashboardRoot 'styles.css' }
                '/app.js' { Join-Path $dashboardRoot 'app.js' }
                default { $null }
            }
            if (-not $file) {
                Send-Json -Response $response -Value @{ error='Not found.' } -StatusCode 404
                continue
            }
            $contentType = if ($file.EndsWith('.css')) { 'text/css; charset=utf-8' } elseif ($file.EndsWith('.js')) { 'application/javascript; charset=utf-8' } else { 'text/html; charset=utf-8' }
            $content = [IO.File]::ReadAllText($file, [Text.Encoding]::UTF8)
            if ($file.EndsWith('.html')) { $content = $content.Replace('__SESSION_TOKEN__', $token) }
            Send-Bytes -Response $response -Bytes ((New-Object Text.UTF8Encoding($false)).GetBytes($content)) -ContentType $contentType
        }
        catch {
            $requestError = $_.Exception.Message
            try {
                if ($null -ne $response -and $response.OutputStream.CanWrite) {
                    Send-Json -Response $response -Value @{ error=$requestError } -StatusCode 500
                }
            }
            catch {
                # A client can disconnect, or the response can already be submitted,
                # while a route is writing its body. Failure to emit the fallback
                # response must not terminate the dashboard listener.
                try { $response.Abort() } catch { }
            }
        }
    }
}
finally {
    foreach ($run in @($insightRuns.Values)) {
        try { $run.PowerShell.Stop() } catch { }
        $run.PowerShell.Dispose()
        foreach ($waitingResponse in $run.Responses) { try { $waitingResponse.Abort() } catch { } }
    }
    foreach ($run in @($scriptRuns)) {
        try { $run.PowerShell.Stop() } catch { }
        $run.PowerShell.Dispose()
    }
    $listener.Stop()
    $listener.Close()
}
