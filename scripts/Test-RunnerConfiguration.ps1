[CmdletBinding()]
param([Parameter(Mandatory)]$Config)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$selected=@($Config.agents.provider|Sort-Object -Unique)
$needed=@()
$drivers=$Config.providerRouting.providers
# Settings editors inspect raw profiles before saving. Match Get-EcosystemConfig
# for profiles that predate the optional Review Monitor switch.
$reviewEnabled = -not $Config.review.PSObject.Properties['monitorEnabled'] -or $Config.review.monitorEnabled
foreach($role in $Config.agents){
    $id=$role.provider
    if($id -eq 'auto' -or -not $drivers.PSObject.Properties[$id]){
        throw "Select a runner and model for $($role.id) with New-AgentProfile.ps1 before installation."
    }
    if($role.model -eq 'choose-at-setup'){throw "Choose a model for $($role.id)."}
    if($role.id -eq 'wiki_curator'){
        if($Config.knowledge.wiki.enabled -and $id -ne 'codex'){$needed+=@('wiki','workspace-write','snapshot-only')}
        continue
    }
    if($role.id -eq 'reviewer' -and $reviewEnabled -and $id -ne 'codex'){$needed+=@('review','read-only','no-tools')}
    if($role.id -eq 'health_check' -and $Config.health.automaticRecovery.enabled -and $id -ne 'codex'){$needed+=@('health','workspace-write')}
    if($id -eq 'adapter'){$needed+=@('role','task-mcp','server-allowlist','workspace-write','read-only')}
}
if($Config.providerRouting.limitFallback.enabled){
    $target=$Config.providerRouting.limitFallback.provider
    if($target -eq 'auto' -or -not $drivers.PSObject.Properties[$target]){throw 'Select a configured fallback runner.'}
    $selected+=@($target)
    if($target -eq 'adapter'){$needed+=@('role','task-mcp','server-allowlist','workspace-write','read-only')}
}
if($needed.Count){
    if(-not $drivers.PSObject.Properties['adapter']){throw 'Select a compatible adapter for background jobs or turn off those optional services. No provider will be substituted.'}
    $selected+='adapter'
    $probe=& (Join-Path $PSScriptRoot 'Invoke-AgentAdapter.ps1') -Driver $drivers.adapter -Kind probe -Capabilities $needed
    if($probe.protocol -ne 1){throw 'Unsupported agent protocol.'}
}
foreach($provider in @($selected|Sort-Object -Unique)){
    foreach($tier in 'routine','standard','complex','critical'){
        if(-not $drivers.$provider.models.$tier.model -or $drivers.$provider.models.$tier.model -eq 'choose-at-setup'){throw "Confirm $provider model for $tier."}
    }
}
[pscustomobject]@{Passed=$true;Selected=@($selected|Sort-Object -Unique);Capabilities=@($needed|Sort-Object -Unique)}
