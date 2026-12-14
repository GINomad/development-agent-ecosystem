[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$TaskRoot,
    [Parameter(Mandatory)][string]$TaskId,
    [Parameter(Mandatory)]$Entry
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$proof=$Entry.chatEvidence
$link=[string]$proof.sourceUrl
$uri=$null
if (-not [uri]::TryCreate($link,[UriKind]::Absolute,[ref]$uri) -or $uri.Scheme -ne 'https' -or
    -not $uri.Host -or $uri.UserInfo -or $link -match '[\s<>()\\]' -or $uri.AbsolutePath -eq '/' -or
    $link -match '(?i)[?&](access_token|token|key|api_key|sig|signature|password|secret)=') {
    throw 'Use an HTTPS permalink to the message without credentials or temporary access tokens.'
}
if ($proof.confirmedBy -cne 'user' -or $Entry.source -cne $link -or
    @($Entry.discussionIds) -cnotcontains $proof.confirmationEvidenceId -or
    [string]::IsNullOrWhiteSpace($Entry.statement) -or $Entry.statement -match '[\r\n]') {
    throw 'Correspondence must identify the user confirmation, source and exact statement.'
}
$task=Get-Content -LiteralPath (Join-Path $TaskRoot 'task.json') -Raw -Encoding UTF8 | ConvertFrom-Json
if ($task.taskId -ne $TaskId -or -not $task.projectId) { throw 'Missing correspondence task binding.' }
$events=@(Get-Content -LiteralPath (Join-Path $TaskRoot 'task-ledger.jsonl') -Encoding UTF8 |
    Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json } |
    Where-Object { $_.PSObject.Properties['eventId'] -and $_.eventId -ceq $proof.confirmationEvidenceId })
if ($events.Count -ne 1 -or $events[0].type -cne 'user-comment' -or $events[0].actor -cne 'user' -or
    ([datetimeoffset]$events[0].timestampUtc).UtcDateTime -ne ([datetimeoffset]$proof.confirmedAtUtc).UtcDateTime) {
    throw 'Correspondence confirmation requires one dated user comment on this task.'
}
$body=$events[0].summary.Trim()
$expected=$link+' | '+$Entry.statement
if ($body -cne ('Confirm knowledge: '+$expected) -and $body -cne ('Подтверждаю знание: '+$expected)) {
    throw 'The message link and verified statement must match the user confirmation verbatim.'
}
