[CmdletBinding()]
param([Parameter(Mandatory)][string]$StateRoot,[ValidateSet('folders','obsidian')][string]$StorageMode='obsidian')
$ErrorActionPreference='Stop'
$homeRoot=Join-Path $StateRoot $(if($StorageMode -eq 'folders'){'knowledge-files'}else{'obsidian'})
$settings=Join-Path $homeRoot 'enabled.json'
$metricsPath=Join-Path $homeRoot 'metrics.json'
try {
    if (-not (Test-Path -LiteralPath $settings) -and -not (Test-Path -LiteralPath $metricsPath)) { return @{status='disabled'} }
    if (-not (Test-Path -LiteralPath $metricsPath)) { return @{status='waiting'} }
    $info=Get-Content -LiteralPath $metricsPath -Raw -Encoding UTF8 | ConvertFrom-Json
    # Only return aggregate metrics. Do not expose local paths, exception text or note content.
    $result=$info | Select-Object status,publishedAtUtc,checkedAtUtc,durationMilliseconds,wikiPages,wikiSources,wikiLinks,catalogEntries,catalogVerified,catalogSourceLinks,pendingWikiRefresh,successfulRuns,projectMaps
    $index=Join-Path $StateRoot 'knowledge-catalog/index.json'
    if ($result.status -ne 'failed') {
        $manifest=Join-Path $homeRoot 'Agent Knowledge/Published/.mcp-index.json'
        if (-not $info.mcpIndexHash -or -not (Test-Path -LiteralPath $manifest) -or (Get-FileHash -LiteralPath $manifest).Hash -ne $info.mcpIndexHash -or -not (Test-Path -LiteralPath (Join-Path $homeRoot 'Agent Knowledge/Published/Catalog.md')) -or ([bool]$info.catalogHash -ne (Test-Path -LiteralPath $index)) -or ($info.catalogHash -and (Get-FileHash -LiteralPath $index).Hash -ne $info.catalogHash)) { $result.status='sync pending' }
        elseif (-not $result.checkedAtUtc -or ([datetime]::UtcNow-([datetime]$result.checkedAtUtc).ToUniversalTime()).TotalMinutes -gt 90) { $result.status='check overdue' }
    }
    return $result
} catch { return @{status='unavailable'} }
