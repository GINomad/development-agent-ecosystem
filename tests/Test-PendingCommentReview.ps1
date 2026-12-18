[CmdletBinding()]
param(
    [string] $Root = (Split-Path -Parent $PSScriptRoot),
    [string] $OutputRoot = (Join-Path ([IO.Path]::GetTempPath()) ('review-queue-' + [guid]::NewGuid().ToString('N')))
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
# Exercise the real collector after discovery, with no network or user state.
$collector = Get-Content -LiteralPath (Join-Path $Root 'scripts/Get-ActivePullRequestComments.ps1') -Raw
$save = [scriptblock]::Create($collector.Substring($collector.IndexOf('$previousRecords = @()')))
[void][IO.Directory]::CreateDirectory($OutputRoot)
function Write-Utf8NoBom($Path, $Content) { [IO.File]::WriteAllText($Path, $Content) }
$path = $digest = 'fixture'
$contextPath = Join-Path $OutputRoot 'context.json'
$commentStatePath = Join-Path $OutputRoot 'seen.json'
$pendingPath = Join-Path $OutputRoot 'pending.json'
$repositories = @(@{id='sample'})
$prCount = $commentCount = 2
$errors = @()
$prContexts = @(1..2 | ForEach-Object {
    [pscustomobject]@{key="azure/sample/$_"; repositoryId='sample'; pullRequestId=$_; digest="digest-$_"; sourceCommit='same'}
})
$initial = & $save
if ($initial.PendingReviewKeys.Count -ne 2) { throw 'New PRs were missed.' }
$doc = Get-Content $pendingPath -Raw | ConvertFrom-Json
$doc.items[1].status = 'requires-human-intervention'
$doc | ConvertTo-Json -Depth 6 | Set-Content $pendingPath
$retry = & $save
if ($retry.Changed -or ($retry.PendingReviewKeys -join ',') -ne 'azure/sample/1') { throw 'Incorrect interrupted review retry.' }
$saved = $prContexts
$errors = @(@{repositoryId='sample'})
$prContexts = @()
$failed = & $save
if ($failed.PendingReviewKeys.Count -or (Get-Content $pendingPath -Raw | ConvertFrom-Json).items.Count -ne 2) { throw 'Lost work during discovery failure.' }
$errors = @()
$prContexts = $saved
$restored = & $save
if ($restored.Changed -or ($restored.PendingReviewKeys -join ',') -ne 'azure/sample/1') { throw 'Discovery recovery replayed held work.' }
$doc.items = @($doc.items[1])
$doc | ConvertTo-Json -Depth 6 | Set-Content $pendingPath
$prContexts[1].digest = 'new-comment'
$changed = & $save
if (($changed.PendingReviewKeys -join ',') -ne 'azure/sample/2') { throw 'Fresh input must only force its own PR.' }
$prContexts = @()
$closed = & $save
if ($closed.PendingReviewKeys.Count -or (Get-Content $pendingPath -Raw | ConvertFrom-Json).items.Count) { throw 'Closed PR remains pending.' }
$wrapper = Get-Content -LiteralPath (Join-Path $Root 'scripts/Invoke-EnhancedReview.ps1') -Raw
if (!$wrapper.Contains('$comments.PendingReviewKeys') -or !$wrapper.Contains('ForceReviewKey=$forceKeys')) {
    throw 'The review wrapper does not forward per-PR pending keys.'
}
