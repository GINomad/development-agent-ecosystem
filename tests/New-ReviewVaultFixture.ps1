[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Root,
    [Parameter(Mandatory)][string]$ConfigPath,
    [string[]]$EntryNames = @('synthetic'),
    [string]$CodexHome
)
$ErrorActionPreference = 'Stop'
$config = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
$config.runtime.stateRoot = Join-Path $Root 'state'
$config.knowledge.wiki.outputRoot = Join-Path $Root 'state/wiki'
$catalog = Join-Path $Root 'state/knowledge-catalog'
[IO.Directory]::CreateDirectory((Join-Path $catalog 'records')) | Out-Null
[IO.Directory]::CreateDirectory((Join-Path $Root 'config')) | Out-Null
$fixtureConfig = Join-Path $Root 'config/agents.json'
[IO.File]::WriteAllText($fixtureConfig, ($config | ConvertTo-Json -Depth 80))
$entries = @(foreach ($name in $EntryNames) {
    $id = 'kn-' + [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($name))).Substring(0,24).ToLowerInvariant()
    $bindings = @(if ($name -in @('other','exact','same')) {
        $target = if ($name -eq 'other') { 'azure-planningspace-ps-excel-agent' } else { 'azure-planningspace-planningspace' }
        @{repositoryId=$target;path="src/$name.cs";revision='abcdef01'}
    })
    $record = [ordered]@{
        id=$id;projectId='planning-space';knowledgeId=$name;version=1;fingerprint=('a'*64);title="Synthetic $name"
        freshness='unvalidated';updatedAtUtc='2026-01-01T00:00:00Z';status='verified';recordPath="records/$name.json"
        sourceBindings=$bindings;provenance=@();tags=@('test');kind='entry';description='Fixture';applicability='Tests only'
    }
    $body = @{} + $record
    $body.content = "Use this test evidence for $name."
    [IO.File]::WriteAllText((Join-Path $catalog $record.recordPath), ($body | ConvertTo-Json -Depth 6))
    $record
})
[IO.File]::WriteAllText((Join-Path $catalog 'index.json'), (@{generatedAtUtc=[datetime]::UtcNow.ToString('o');entries=$entries} | ConvertTo-Json -Depth 10))
& (Join-Path $PSScriptRoot '../scripts/Export-ObsidianVault.ps1') -ConfigPath $fixtureConfig -CodexHome $CodexHome | Out-Null
[pscustomobject]@{ ConfigPath=$fixtureConfig; Entries=$entries; StateRoot=$config.runtime.stateRoot }
