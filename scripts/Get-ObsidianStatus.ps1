[CmdletBinding()]
param([Parameter(Mandatory)][string]$StateRoot)
$ErrorActionPreference='Stop'
$homeRoot=Join-Path $StateRoot 'obsidian'
$settings=Join-Path $homeRoot 'enabled.json'
$metricsPath=Join-Path $homeRoot 'metrics.json'
try {
    if (-not (Test-Path -LiteralPath $settings) -or -not (Get-Content -LiteralPath $settings -Raw -Encoding UTF8|ConvertFrom-Json).enabled) { return @{status='disabled'} }
    if (-not (Test-Path -LiteralPath $metricsPath)) { return @{status='waiting'} }
    $info=Get-Content -LiteralPath $metricsPath -Raw -Encoding UTF8 | ConvertFrom-Json
    # Only return aggregate metrics. Do not expose local paths, exception text or note content.
    $result=$info | Select-Object status,publishedAtUtc,checkedAtUtc,durationMilliseconds,wikiPages,wikiSources,wikiLinks,catalogEntries,catalogVerified,catalogSourceLinks,pendingWikiRefresh,successfulRuns
    $index=Join-Path $StateRoot 'knowledge-catalog/index.json'
    if ($result.status -ne 'failed') {
        if (-not (Test-Path -LiteralPath (Join-Path $homeRoot 'Agent Knowledge/Published/Catalog.md')) -or ([bool]$info.catalogHash -ne (Test-Path -LiteralPath $index)) -or ($info.catalogHash -and (Get-FileHash -LiteralPath $index).Hash -ne $info.catalogHash)) { $result.status='sync pending' }
        elseif (-not $result.checkedAtUtc -or ([datetime]::UtcNow-([datetime]$result.checkedAtUtc).ToUniversalTime()).TotalMinutes -gt 90) { $result.status='check overdue' }
    }
    return $result
} catch { return @{status='unavailable'} }
