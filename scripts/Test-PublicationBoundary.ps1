[CmdletBinding()]
param([string] $Root, [string] $Revision, [switch] $History, [string] $RemoteRef)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
# Windows PowerShell 5.1 can leave PSScriptRoot empty during -File parameter binding.
if (-not $PSBoundParameters.ContainsKey('Root')) { $Root = Split-Path -Parent $PSScriptRoot }
if (-not $Root) { throw 'Missing repository root.' }
$paths = @(if ($History) {
    if (-not $Revision) { throw 'History inspection requires an explicit revision.' }
    $historyObjects = @(& git -C $Root -c core.quotePath=false rev-list --objects $Revision)
    $fingerprintPath = Join-Path $Root 'knowledge/local/private-history-fingerprints.local.json'
    if (Test-Path -LiteralPath $fingerprintPath -PathType Leaf) {
        $blockedHashes = @{}
        foreach ($item in @(Get-Content -LiteralPath $fingerprintPath -Raw | ConvertFrom-Json)) { $blockedHashes[[string]$item.sha] = $true }
        $matches = @($historyObjects | Where-Object { $blockedHashes.ContainsKey(($_ -split ' ',2)[0]) })
        if ($matches.Count) { throw 'Publication history contains a known private blob.' }
    }
    $historyObjects | ForEach-Object { if ($_ -match '^[a-f0-9]{40} (.+)$') { $Matches[1] } }
} elseif ($Revision) { & git -C $Root -c core.quotePath=false ls-tree -r --name-only $Revision } else { & git -C $Root -c core.quotePath=false ls-files })
if ($LASTEXITCODE -ne 0) { throw 'Cannot inspect publication tree.' }
$privatePaths = @($paths | Where-Object {
    $_ -match '^(knowledge/(managed/(projects|sample-client-agent)|local)/|artifacts/)' -or
    $_ -match '\.local\.json$' -or $_ -eq 'implementation-plan.json' -or
    $_ -eq 'plugins/development-agent-ecosystem/skills/azure-pipeline-monitor/references/alpha.md'
})
# Check every reachable revision, including deleted knowledge and private skill directories.
$privatePaths+=@($paths|Where-Object {
    $_ -match '^work/[^/]+-knowledge\.md$' -or
    $_ -match '(^|/)skills/(sample|beta|alpha|sample-client|sample-interface|verify-insurance|verify-loan)([-_/]|$)'
})
if ($privatePaths.Count) { throw "Publication tree contains $($privatePaths.Count) private project/runtime paths. Remove them from the index while preserving local files." }
$mode = if ($History) { 'history' } elseif ($Revision) { 'revision' } else { 'index' }
$arguments = @((Join-Path $PSScriptRoot 'Test-PublicationContent.cjs'), $Root, $mode)
if ($Revision) { $arguments += $Revision }
if ($RemoteRef) { $arguments += $RemoteRef }
& node @arguments
if ($LASTEXITCODE -ne 0) { throw 'Publication content check failed. Remove private data or correct the inspection error.' }
[pscustomobject]@{Passed=$true; TrackedFiles=$paths.Count; PrivateFiles=0; Scope=if ($Revision) {$Revision} else {'index'}}
