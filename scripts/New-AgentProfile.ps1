#Requires -Version 7.4
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][ValidateSet('codex','claude','copilot','adapter')][string]$Provider,
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Model,
    [hashtable]$TierModels=@{},
    [string]$SourcePath=(Join-Path $PSScriptRoot '../config/agents.json'),
    [string]$Destination=(Join-Path $PSScriptRoot '../config/agents.local.json'),
    [string]$AdapterPath,[string]$AdapterSha256,
    [ValidateSet('obsidian','folders')][string]$Storage='obsidian',
    [switch]$Wiki,[switch]$Review,[switch]$Recovery,[switch]$NoProject
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module (Join-Path $PSScriptRoot 'AgentEcosystem.psm1') -Force
$target=[IO.Path]::GetFullPath($Destination)
if($target -notmatch '\.local\.json$' -or (Test-Path -LiteralPath $target)){throw 'Choose a new *.local.json destination. Existing profiles are preserved.'}
$config=Get-Content -LiteralPath $SourcePath -Raw|ConvertFrom-Json -Depth 100
# The public example belongs to regression tests. Never install its bindings.
$template=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../config/agents.json'))
$fromTemplate=[IO.Path]::GetFullPath($SourcePath) -eq $template
if($NoProject -and -not $fromTemplate -and @($config.projects).Count){throw 'Omit -SourcePath for an empty installation. Preserve configured projects.'}
if($fromTemplate -or $NoProject -or @($config.projects).Count -eq 0){
    if(-not $fromTemplate -and @($config.repositories).Count){throw 'Assign each repository to a project before installation.'}
    if($Wiki -or $Review -or $Recovery){throw 'Enable background services when connecting the first project.'}
    $config.projects=@()
    $config.repositories=@()
    $config.taskSources=@()
    $config.operation.mode='manual'
    $config.workflow.workspaceScheduling.workspaceRoot='${STATE_ROOT}/workspaces'
    $config.credentialProfiles=@($config.credentialProfiles|Where-Object id -eq 'local-git')
    $config.knowledge.seedSources=@()
    $config.knowledge.versionedRoots=@($config.knowledge.technicalRoot)
    $config.knowledge.wiki.chatArtifacts.projects=@()
    $config.pipeline.repositories=@()
    $config.pipeline.policy.mode='disabled'
    $config.pipeline.policy.configurationStatus='disabled'
    $config.pipeline.enabled=$false
    $config.pipeline.delivery.autoPushAfterCleanReview=$false
    $config.pipeline.pullRequests.enabled=$false
    $config.pipeline.postPush.enabled=$false
    $config.pipeline.postPush.autoQueueApprovedBuilds=$false
}
$tiers=@('routine','standard','complex','critical')
if(@($TierModels.Keys|Where-Object {$_ -notin $tiers}).Count){throw 'Unknown model tier.'}
foreach($value in @($Model)+@($TierModels.Values)){
    if($value -isnot [string] -or $value -notmatch '^[a-zA-Z0-9][a-zA-Z0-9_.:/@+-]{0,159}$' -or $value -eq 'choose-at-setup'){throw 'Choose an available model ID for each selected tier.'}
}
$needAdapter=$Provider -eq 'adapter' -or ($Provider -ne 'codex' -and ($Wiki -or $Review -or $Recovery))
$catalog=$config.providerRouting.providers
$selected=[ordered]@{}
if($Provider -ne 'adapter'){$selected[$Provider]=$catalog.$Provider}
if($needAdapter){
    if(-not $AdapterPath -or $AdapterSha256 -notmatch '^[0-9a-f]{64}$'){throw 'Select a trusted adapter file and confirm its SHA-256 for the requested runner or background services.'}
    $file=Get-Item -LiteralPath $AdapterPath -Force
    if($file.Extension -ne '.cjs' -or $file.FullName -notmatch '^[a-z]:\\' -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) -or (Get-FileHash -LiteralPath $file.FullName).Hash -ne $AdapterSha256){throw 'Adapter must be a reviewed local CommonJS module with a matching digest.'}
    $selected.adapter=[pscustomobject]@{command=$file.FullName;sha256=$AdapterSha256.ToLowerInvariant();supportsMcp=$true;supportsReasoningEffort=$false;models=[pscustomobject]@{}}
}
foreach($tier in @($config.modelRouting.tiers)){
    $id=$tier.id
    $tier.model=if($TierModels.ContainsKey($id)){$TierModels[$id]}else{$Model}
    foreach($driver in $selected.Values){
        $setting=[pscustomobject]@{model=$tier.model;reasoningEffort=if($driver.supportsReasoningEffort){$tier.reasoningEffort}else{'none'}}
        $driver.models|Add-Member -NotePropertyName $id -NotePropertyValue $setting -Force
    }
}
$config.providerRouting.providers=[pscustomobject]$selected
$config.providerRouting.defaultProvider=$Provider
$config.providerRouting.limitFallback.enabled=$false
$config.providerRouting.limitFallback.provider=$Provider
foreach($role in @($config.agents)){
    $policy=@($config.modelRouting.rolePolicies|Where-Object agentId -eq $role.id)[0]
    $role.provider=$Provider
    $role.model=$selected[$Provider].models.($policy.defaultTier).model
    $role.PSObject.Properties.Remove('pinnedCodexModel')
}
$config.runtime.agentInstallRoot=if($Provider -eq 'codex'){'${CODEX_HOME}/agents'}else{'${STATE_ROOT}/agents'}
$config.knowledge.storageMode=$Storage
$config.knowledge.wiki.enabled=[bool]$Wiki
$config.knowledge.wiki.chatArtifacts.enabled=$false
$config.review.monitorEnabled=[bool]$Review
$config.health.automaticRecovery.enabled=[bool]$Recovery
$config.health.automaticRecovery.pushVerifiedRepairs=$false
$config.health.automaticRecovery.mergeVerifiedRepairsToMain=$false
if($Provider -ne 'codex' -and $config.knowledge.wiki.PSObject.Properties['useElevatedFallback']){$config.knowledge.wiki.useElevatedFallback=$false}
$serialized=($config|ConvertTo-Json -Depth 100)+[Environment]::NewLine
$schema=Join-Path $PSScriptRoot '../config/schemas/agents.schema.json'
if(-not (Test-Json -Json $serialized -SchemaFile $schema)){throw 'Generated configuration failed validation.'}
if($PSCmdlet.ShouldProcess($target,'Create a local provider profile without contacting a model')){
    $stream=[IO.File]::Open($target,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
    try{$bytes=[Text.Encoding]::UTF8.GetBytes($serialized);$stream.Write($bytes,0,$bytes.Length)}finally{$stream.Dispose()}
}
[pscustomobject]@{Provider=$Provider;Models=$selected[$Provider].models;Path=$target;Wiki=[bool]$Wiki;Review=[bool]$Review;Recovery=[bool]$Recovery;Storage=$Storage;Created=(Test-Path -LiteralPath $target)}
