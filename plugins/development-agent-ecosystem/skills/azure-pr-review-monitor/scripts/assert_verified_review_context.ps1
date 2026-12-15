[CmdletBinding()]
param(
    [Parameter(Mandatory)][string] $Path,
    [Parameter(Mandatory)][string] $EcosystemRoot,
    [string] $ExpectedKey
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (-not (Test-Path -LiteralPath (Join-Path $EcosystemRoot 'config\agents.json') -PathType Leaf)) { throw 'Verified review context requires canonical ecosystem configuration.' }
$configFile = Join-Path $EcosystemRoot 'config/agents.local.json'
if (-not (Test-Path -LiteralPath $configFile)) { $configFile=Join-Path $EcosystemRoot 'config/agents.json' }
. (Join-Path $PSScriptRoot '../../../../../scripts/PrReviewKnowledge.ps1')
$canonicalConfig = Get-EcosystemConfig -ConfigPath $configFile
if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "Verified review context pack was not found: $Path" }
$document = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
$entries = @($document.pullRequests)
if ($entries.Count -ne 1) { throw 'A verified review context pack must contain exactly one pull request entry.' }
$entry = $entries[0]
if (-not $entry.key -or -not $entry.digest -or -not $entry.sourceCommit -or -not $entry.content -or -not @($entry.sources).Count) { throw "Verified review context has an incomplete PR entry: $Path" }
if ($ExpectedKey -and -not [string]::Equals([string]$entry.key, $ExpectedKey, [StringComparison]::OrdinalIgnoreCase)) { throw "Verified review context has no entry for '$ExpectedKey'." }
$expectedDigest = [string]$entry.digest
$entry.PSObject.Properties.Remove('digest')
$sha = [Security.Cryptography.SHA256]::Create()
try {
    $canonical = $document | ConvertTo-Json -Depth 12
    $bytes = (New-Object Text.UTF8Encoding($false)).GetBytes($canonical)
    $actualDigest = ([BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-', '').ToLowerInvariant()
}
finally { $sha.Dispose() }
if (-not [string]::Equals($expectedDigest, $actualDigest, [StringComparison]::OrdinalIgnoreCase)) { throw "Verified review context digest mismatch: $Path" }
if ($document.version -ne 2) { throw 'Legacy review packs are unsupported. Regenerate the pack through MCP.' }
$selection = Get-PrReviewKnowledge -Config $canonicalConfig -RepositoryId $entry.repositoryId
if ($entry.projectId -ne $selection.Project.id -or $entry.repositoryUrl -ne $selection.Repository.url -or
    $entry.key -ne "$($selection.Repository.provider)/$($entry.repositoryId)/$($entry.pullRequestId)") {
    throw 'Review context does not match the repository project.'
}
$items = [Collections.Generic.List[object]]::new()
$totalBytes = 0
foreach ($source in $entry.sources) {
    $item = Read-PrReviewKnowledge -Selection $selection -Id $source.path
    if ($source.sha256 -cne $item.Source.sha256) { throw "Verified review context source hash mismatch: $($source.path)" }
    if (($source | ConvertTo-Json -Compress) -cne ($item.Source | ConvertTo-Json -Compress)) {
        throw "Verified review context metadata mismatch: $($source.path)"
    }
    $totalBytes += [Text.Encoding]::UTF8.GetByteCount($item.Content) + [int]($items.Count -gt 0)
    if ($totalBytes -gt 240KB) { throw 'Selected verified context exceeds the 240 KiB limit.' }
    $items.Add($item)
}
$reconstructed = Format-PrReviewKnowledge -Items $items.ToArray() -RelationNote $entry.relationNote
if (-not [string]::Equals([string]$entry.content,$reconstructed,[StringComparison]::Ordinal)) {
    throw "Verified review context content does not match verified source bytes: $Path"
}
$entry.content = Format-PrReviewKnowledge -Items $items.ToArray() -RelationNote $entry.relationNote -IncludeBody
$entry | Add-Member -NotePropertyName digest -NotePropertyValue $expectedDigest -Force
$entry
