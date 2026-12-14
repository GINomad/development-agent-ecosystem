[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$TaskRoot,
    [Parameter(Mandatory)][string]$EventId,
    [Parameter(Mandatory)][string]$ConfirmedBy,
    [Parameter(Mandatory)][string]$ThreadId,
    [Parameter(Mandatory)][string]$ArtifactId
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$events=@(Get-Content -LiteralPath (Join-Path $TaskRoot 'task-ledger.jsonl') -Encoding UTF8 |
    Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json } |
    Where-Object { $_.PSObject.Properties['eventId'] -and $_.eventId -eq $EventId })
if ($events.Count -ne 1 -or $ConfirmedBy -ne 'user' -or $events[0].actor -ne 'user' -or $events[0].type -ne 'user-comment') {
    throw 'Chat knowledge requires a unique user comment authored by the user.'
}
$line='(?im)^\s*(?:Confirm knowledge:|Подтверждаю знание[: ]*)\s*codex://threads/'+[regex]::Escape($ThreadId)+'\s+'+[regex]::Escape($ArtifactId)+'\s*$'
if ($events[0].summary -notmatch $line -or @($events[0].evidence) -notcontains "chat-thread:$ThreadId" -or
    @($events[0].evidence) -notcontains "chat-artifact:$ArtifactId") {
    throw 'The confirmation must name this exact chat thread and artifact.'
}
