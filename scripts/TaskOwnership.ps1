# Shared by the operator adapters, the dashboard and the trusted workflow host.
function Get-OwnershipPath {
    param($Root, [string]$Id)
    if ($Id -cnotmatch '^[a-zA-Z0-9_-][a-zA-Z0-9._-]{0,126}(?<!\.)$' -or
        $Id -match '^(con|prn|aux|nul|com\d|lpt\d)(\.|$)') { throw 'Invalid task identity.' }
    Join-Path $Root "operator/ownership/$Id.json"
}

function Read-Ownership {
    param($Path)
    if (Test-Path -LiteralPath $Path -PathType Leaf) {
        [IO.File]::ReadAllText($Path) | ConvertFrom-Json -AsHashtable
    }
}

function Save-Ownership {
    param($Path, $Record)
    Write-Utf8NoBomAtomic -Path $Path -Content (ConvertTo-Json -InputObject $Record -Depth 40 -Compress)
}

function Test-WorkerProcess {
    param($Record)
    if (!$Record.workerPid) { return $false }
    $worker = Get-Process -Id $Record.workerPid -ErrorAction SilentlyContinue
    return ($null -ne $worker -and [string]$worker.StartTime.ToUniversalTime().Ticks -eq $Record.workerStart)
}

function Read-ControlLedger {
    param($TaskRoot)
    $ledger = Join-Path $TaskRoot 'task-ledger.jsonl'
    if (Test-Path -LiteralPath $ledger) {
        $lines = Invoke-EcosystemFileLock -LockPath ($ledger + '.append.lock') -Action {
            [IO.File]::ReadAllLines($ledger)
        }
        foreach ($line in $lines) {
            if ($line -and $line -match '"(task-reopened|workflow-status|routing-decision|agent-result|agent-failure|question-opened|question-resolved)"') {
                $line | ConvertFrom-Json -AsHashtable
            }
        }
    }
}

function Write-ControlEvent {
    param($Context, $Phase, $Message, $Next, $Agent = 'orchestrator', $Key = '')
    $evidence = @("phase:$Phase","next:$Next")
    if ($Key) { $evidence += "operation:$Key" }
    & (Join-Path $PSScriptRoot 'Add-TaskEvent.ps1') @Context -Actor orchestrator -Type workflow-status `
        -Summary $Message -TargetAgentId $Agent -Evidence $evidence | Out-Null
}

function Get-OrchestrationView {
    param($TaskRoot, $Owner, [string]$Cursor, [switch]$WithEvents)
    $seen = @{}
    $open = [ordered]@{}
    $stream = [Collections.Generic.List[object]]::new()
    $last = ''
    $found = !$Cursor
    $phase = 'intake'
    $next = 'Select the permitted workflow'
    $action = 'Accepting task'
    $agent = 'orchestrator'
    $started = $updated = $result = $waiting = $null
    $revision = 1
    foreach ($event in Read-ControlLedger $TaskRoot) {
        $id = $event['eventId']
        if (!$id -or $seen.ContainsKey($id)) { continue }
        $seen[$id] = $true
        $when = ([datetime]$event['timestampUtc']).ToUniversalTime().ToString('o')
        if (!$started) { $started = $when }
        $question = $null
        $tag = [string](@($event['evidence'] -like 'phase:*') | Select-Object -First 1)
        if ($event.type -eq 'task-reopened') { $revision++; $open.Clear() }
        if ($tag -and $event.actor -eq 'orchestrator' -and $event.type -eq 'workflow-status') {
            $phase = $tag.Substring(6)
            $action = $event.summary
            $next = ([string](@($event['evidence'] -like 'next:*') | Select-Object -First 1)) -replace '^next:',''
            $agent = $event['targetAgentId']
            $waiting = if ($phase -eq 'waiting' -and $open.Count) { @($open.Values)[0].guidance.reason } elseif ($phase -in 'waiting','blocked','paused','queued','pausing') { $action } else { $null }
        } elseif ($event.type -eq 'routing-decision') {
            $agent = $event['targetAgentId']
            $phase = 'dispatch'
            $action = if ($agent) { "Assigning work to $agent" } else { 'Selecting the next permitted role' }
            $next = 'Check the outcome and required gates'
            $waiting = $null
        } elseif ($event.type -eq 'agent-result') {
            $phase = 'checking'
            $agent = $event.actor
            $result = "Received $agent outcome"
            $action = "Checking $agent outcome"
            $next = 'Evaluate the next permitted stage'
        } elseif ($event.type -eq 'agent-failure') {
            $phase = 'blocked'
            $agent = $event.actor
            $action = $waiting = "Failure reported by $agent"
            $next = 'Check recovery and outstanding work'
        } elseif ($event.type -eq 'question-opened') {
            $agent = $event.actor
            $phase = 'waiting'
            $question = $event['humanIntervention']
            if (!$question) {
                $question = @{request='Review the original question in task history';reason='Legacy input gate';options=@()}
            }
            foreach ($old in @($open.Keys)) { if ($open[$old].agent -eq $agent) { $open.Remove($old) } }
            $open[$id] = @{questionId=$id; agent=$agent; guidance=$question; revision=$revision}
            $action = 'Waiting for an operator decision'
            $waiting = $question.reason
            $next = "Resume $agent after an answer"
        } elseif ($event.type -eq 'question-resolved') {
            foreach ($ref in $event['evidence']) { $open.Remove($ref) }
            $action = 'Decision received'
            $phase = 'dispatch'
            $waiting = $null
            $next = 'Route the answer to its owner'
        } else { continue }
        $last = $id
        $updated = $when
        if ($found -and $WithEvents) {
            $stream.Add(@{eventId=$id;timestampUtc=$when;actor='orchestrator';phase=$phase;action=$action
                assignedTo=$agent;nextStep=$next;question=$question;waitingReason=$waiting;result=$result})
        }
        if ($id -eq $Cursor) { $found = $true }
    }
    if (!$found) { throw 'Unknown event cursor for this task.' }
    if (!$Owner) {
        $legacy = Read-Ownership (Join-Path $TaskRoot 'task.json')
        if ($legacy -and $legacy.status -eq 'completed') {
            $action='Workflow completed'
            $phase='completed'
            $waiting=$null
            $next='Inspect published results'
        }
    }
    $view = [ordered]@{phase=$phase;action=$action;assignedTo=$agent;startedAtUtc=$started;lastEventAtUtc=$updated
        result=$result;waitingReason=$waiting;nextStep=$next;cursor=$last;questions=@($open.Values)}
    if ($Owner) {
        $view.owner = $Owner.owner
        $view.version = $Owner.version
        $view.status = $Owner.status
        if ($Owner.status -eq 'completed') { $view.artifacts = $Owner.artifacts }
        if ($Owner.workerPid -and !(Test-WorkerProcess $Owner)) {
            $view.status='interrupted'
            $view.phase='blocked'
            $view.waitingReason='Worker exited before recording its final checkpoint'
            $view.nextStep='Resume this task from the durable request'
        }
        if ($WithEvents -and ($Owner.status -eq 'paused' -or $Owner.owner -eq 'chat')) { $view.checkpoint = $Owner.checkpoint }
    }
    if ($WithEvents) { $view.events = $stream.ToArray() }
    [pscustomobject]$view
}

function Start-OwnershipWorker {
    param($Record, $Path, $Profile, $ClientHome)
    if ($Record.owner -ne 'ecosystem' -or !$Record.pending.Count -or (Test-WorkerProcess $Record)) { return }
    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.WindowStyle = 'Hidden'
    foreach ($arg in @('-NoProfile','-NonInteractive','-File',(Join-Path $PSScriptRoot 'Start-TaskOwner.ps1'),
        '-TaskId',$Record.taskId,'-ConfigPath',[IO.Path]::GetFullPath($Profile))) { $start.ArgumentList.Add($arg) }
    if ($ClientHome) { $start.ArgumentList.Add('-CodexHome'); $start.ArgumentList.Add($ClientHome) }
    $worker = [Diagnostics.Process]::Start($start)
    $Record.workerPid = $worker.Id
    $Record['workerStart'] = [string]$worker.StartTime.ToUniversalTime().Ticks
    Save-Ownership $Path $Record
    $worker.Dispose()
}
