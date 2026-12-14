[CmdletBinding()]
param(
    [Parameter(Mandatory)][string] $TaskRoot,
    [Parameter(Mandatory)][ValidatePattern('^[a-z0-9._-]{12,128}$')][string] $RunId,
    [Parameter(Mandatory)][ValidatePattern('^[a-z0-9._-]{12,128}$')][string] $LeaseId,
    [Parameter(Mandatory)][scriptblock] $Heartbeat,
    [Parameter(Mandatory)][datetime] $DeadlineUtc,
    [ValidateRange(1,60)][int] $PollSeconds = 5
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
# Only the watcher from this exact controller can keep it alive. A stale
# file is inert because the OS releases its exclusive handle on process exit.
$path = Join-Path $TaskRoot "pipeline-watcher-$RunId-$LeaseId.lock"
$waited = $false
while ([IO.File]::Exists($path)) {
    try {
        $probe = [IO.File]::Open($path, 'Open', 'Read', 'None')
        $probe.Dispose()
        break
    }
    catch [IO.FileNotFoundException] { break }
    catch [IO.IOException] {
        if (($_.Exception.HResult -band 0xffff) -notin @(32,33,11)) { throw }
    }
    if ([datetime]::UtcNow -ge $DeadlineUtc) { throw 'Pipeline watcher exceeded its workflow deadline.' }
    $pulse = & $Heartbeat
    if ($pulse.Status -notin @('updated','deferred-lock-contention')) { throw 'Pipeline watcher no longer owns its task lease.' }
    $waited = $true
    Start-Sleep -Seconds $PollSeconds
}
return $waited
