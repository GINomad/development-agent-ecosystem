[CmdletBinding()]
param(
    [string] $OutputRoot=(Join-Path ([IO.Path]::GetTempPath()) ('artifact-guard-'+[guid]::NewGuid().ToString('N'))),
    [ValidateSet('distinct','repeated','interleaved','unrelated','terminal','recovered','stale','product')][string] $Emit
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if ($Emit) {
    if ($Emit -in @('terminal','recovered','stale','product')) {
        '{"type":"turn.started"}'
        '{"type":"error","message":"Reconnecting after a stream connection failed"}'
        if ($Emit -in @('terminal','recovered')) {
            '{"type":"turn.failed","error":{"message":"stream connection failed"}}'
            if ($Emit -eq 'terminal') { exit 1 }
            '{"type":"turn.started"}'
        }
        if ($Emit -eq 'product') { '{"type":"turn.failed","error":{"message":"Invalid input"}}'; exit 2 }
        '{"type":"turn.completed"}'
        return
    }
    $names=@('input/private-example.json','analysis.json','agent-checkpoints/private-example.json')
    if ($Emit -eq 'repeated') { $names=@($names[0],'.\INPUT\private-example.json','input//private-example.json') }
    if ($Emit -eq 'interleaved') { $names=@($names[0],$names[1],$names[0],$names[2],$names[0],$names[2]) }
    $message=if ($Emit -eq 'unrelated') { 'Mcp error: -32603: Session call budget exceeded.' } else { 'Mcp error: -32603: Artifact is not public for this role.' }
    $i=0
    foreach ($name in $names) {
        $i++
        $tool=if ($Emit -eq 'repeated' -and $i -eq 2) { 'get_artifact_summary' } else { 'read_artifact_evidence' }
        @{type='item.completed';item=@{type='mcp_tool_call';server='ecosystem-read';tool=$tool;status='failed';id="item-$i"
          arguments=@{name=$name;startLine=$i;maxLines=$i};error=@{message=$message}}} | ConvertTo-Json -Compress -Depth 6
        if ($Emit -eq 'repeated') { Start-Sleep -Milliseconds 180 }
    }
    if ($Emit -eq 'repeated') { Start-Sleep -Seconds 5 }
    return
}

$root=Split-Path -Parent $PSScriptRoot
$runner=Join-Path $root 'scripts/Invoke-GuardedCodex.ps1'
[IO.Directory]::CreateDirectory($OutputRoot) | Out-Null
# Exercise the exact live reader with a deterministic mid-write snapshot.
$runnerAst=[Management.Automation.Language.Parser]::ParseFile($runner,[ref]$null,[ref]$null)
$readerAst=$runnerAst.Find({param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Get-CompleteRedirectLine'},$true)
. ([scriptblock]::Create($readerAst.Extent.Text))
$sample=Join-Path $OutputRoot 'split-record.jsonl'
[IO.File]::WriteAllText($sample,'{"type":"item.')
if (@(Get-CompleteRedirectLine $sample).Count) { throw 'Read an incomplete first record.' }
[IO.File]::AppendAllText($sample,'completed"}' + "`r`n" + '{"type":"turn.')
$records=@(Get-CompleteRedirectLine $sample)
if ($records.Count -ne 1 -or $records[0] -cne '{"type":"item.completed"}') { throw 'Advanced past a partial record.' }
[IO.File]::AppendAllText($sample,'failed"}' + "`n")
$records=@(Get-CompleteRedirectLine $sample)
if ($records.Count -ne 2 -or $records[1] -cne '{"type":"turn.failed"}') { throw 'Lost a record split across polls.' }

foreach ($scenario in @('distinct','repeated','interleaved','unrelated')) {
    $guardPath=Join-Path $OutputRoot "$scenario-guard.json"
    $poll=if ($scenario -eq 'repeated') { 100 } else { 1000 }
    $result=& $runner -FilePath (Get-Process -Id $PID).Path -Arguments @('-NoProfile','-NonInteractive','-File',$PSCommandPath,'-Emit',$scenario) -Prompt '' -WorkingDirectory $root -LogPath (Join-Path $OutputRoot "$scenario.jsonl") -GuardArtifactPath $guardPath -MaxIdenticalFailures 3 -MaxRunMinutes 1 -PollMilliseconds $poll
    if ($scenario -eq 'distinct') {
        if ($result.guardTriggered -or $result.exitCode -ne 0 -or $result.identicalFailureCount -ne 1) { throw 'Three different denied artifacts were mistaken for identical requests.' }
    } elseif (-not $result.guardTriggered -or $result.exitCode -ne 1 -or $result.identicalFailureCount -ne 3) {
        throw "The original retry threshold did not hold for $scenario."
    }
    if ($scenario -eq 'unrelated') {
        if ($result.failureKind -ne 'execution-failure') { throw 'A server-wide failure became source-specific.' }
    } elseif ($result.failureKind -ne 'mcp-artifact-denied' -or (Get-Content -LiteralPath $guardPath -Raw) -match 'private-example|analysis\.json|agent-checkpoints|startLine|maxLines') {
        throw 'Artifact denials must be classified without persisting argument values in guard evidence.'
    }
}
foreach ($scenario in @('terminal','recovered','stale','product')) {
    $log=Join-Path $OutputRoot "$scenario.jsonl"
    if ($scenario -eq 'stale') { [IO.File]::WriteAllText($log,'{"type":"turn.failed","error":{"message":"stream connection failed"}}'+[Environment]::NewLine) }
    $result=& $runner -FilePath (Get-Process -Id $PID).Path -Arguments @('-NoProfile','-NonInteractive','-File',$PSCommandPath,'-Emit',$scenario) -Prompt '' -WorkingDirectory $root -LogPath $log -GuardArtifactPath (Join-Path $OutputRoot "$scenario-guard.json") -PollMilliseconds 100 -MaxRunMinutes 1
    if ($scenario -eq 'terminal') {
        if (-not $result.guardTriggered -or $result.failureKind -ne 'provider-transport' -or $result.exitCode -ne 1) { throw 'Terminal Codex transport failure was missed.' }
    } elseif ($result.guardTriggered -or $result.failureKind -eq 'provider-transport' -or ($scenario -eq 'product' -and $result.exitCode -ne 2) -or ($scenario -ne 'product' -and $result.exitCode -ne 0)) {
        throw "Misclassified a prior attempt, recovered transport, or non-transport failure in $scenario."
    }
}
# Evaluate the actual prompt branch against the same session shape as the launcher.
$ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'scripts/Start-DevelopmentWorkflow.ps1'),[ref]$null,[ref]$null)
$branch=$ast.Find({param($node) $node -is [Management.Automation.Language.IfStatementAst] -and $node.Clauses[0].Item1.Extent.Text -match '\$mcpSession\.Session\.allowedTools.*read_artifact_evidence'},$true)
if (-not $branch) { throw 'The launcher does not use signed session artifact permissions.' }
$apply=[scriptblock]::Create($branch.Extent.Text)
$mcpSession=@{Session=@{allowedTools=@('read_artifact_evidence');publicArtifacts=@('visible.json')}}
$prompt=''
. $apply
if (-not $prompt.Contains('["visible.json"]')) { throw 'The launch prompt omitted the allowed artifact.' }
$mcpSession.Session.publicArtifacts=@()
$prompt=''
. $apply
if (-not $prompt.Contains('[]')) { throw 'The launch prompt omitted the empty allowlist.' }
$mcpSession.Session.allowedTools=@('get_task_state')
$prompt=''
. $apply
if ($prompt) { throw 'A role without artifact tools received an artifact prompt.' }
[pscustomobject]@{Status='passed';Checks=14;OutputRoot=$OutputRoot}
