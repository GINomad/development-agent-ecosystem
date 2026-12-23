[CmdletBinding()]
param(
    [string] $ConfigPath = (Join-Path $PSScriptRoot '../config/agents.json'),
    [string] $CodexHome
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $root 'scripts/AgentEcosystem.psm1') -Force
. (Join-Path $root 'scripts/McpKnowledge.ps1')
$config = Get-EcosystemConfig -ConfigPath $ConfigPath -CodexHome $CodexHome
$names = @('humanizer', 'humanizer-ru')
$manifest = Get-Content (Join-Path $root 'config/portable-files.json') -Raw | ConvertFrom-Json
$expected = @{}
foreach ($name in $names) {
    $directory = Join-Path $root "plugins/development-agent-ecosystem/skills/$name"
    $expected[$name] = Get-EcosystemFileSha256 -Path (Join-Path $directory 'SKILL.md')
    foreach ($asset in 'SKILL.md', 'LICENSE', 'references/patterns.md') {
        $copy = Join-Path $root ".github/skills/$name/$asset"
        if ("$name/$asset" -notin $manifest -or
            (Get-EcosystemFileSha256 -Path $copy) -ne (Get-EcosystemFileSha256 -Path (Join-Path $directory $asset))) {
            throw "Missing or inconsistent portable asset for $name/$asset."
        }
    }
}

foreach ($role in $config.agents) {
    $catalog = @(Get-McpKnowledgeSources -Config $config -AgentId $role.id -SkillsOnly -CodexHome $CodexHome)
    $profile = New-AgentToml -Agent $role -Config $config -CodexHome $CodexHome
    foreach ($name in $names) {
        $matchesByName = @($catalog | Where-Object { $_.id -like "skill/$name/*" })
        if ($matchesByName.Count -ne 1 -or $matchesByName[0].sha256 -ne $expected[$name]) {
            throw "Expected one shared $name in the $($role.id) catalog."
        }
        $skillPath = $matchesByName[0].path
        if (-not $profile.Contains(('`' + $name + '`')) -or -not $profile.Contains((ConvertTo-TomlString $skillPath))) {
            throw "Missing $name instructions or registration in the $($role.id) profile."
        }
    }
}

foreach ($id in 'wiki_curator', 'reviewer') {
    $snapshot = @(Get-McpSharedRoleSkills -Config $config -AgentId $id -CodexHome $CodexHome)
    foreach ($name in $names) {
        $bound = @($snapshot | Where-Object Name -eq $name)
        if ($bound.Count -ne 1 -or $bound[0].Sha256 -ne $expected[$name]) {
            throw "Background $id did not receive the shared $name."
        }
    }
}

[pscustomobject]@{ Passed = $true; Roles = $config.agents.Count; Skills = $names; BackgroundRoles = 2 }
