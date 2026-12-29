#Requires -Version 7.0
[CmdletBinding()]
param(
    [string] $ConfigPath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'config\agents.json'),
    [string] $CodexHome,
    [switch] $MigrateScheduledTasks,
    [switch] $SkipPlugin,
    [switch] $SkipObsidian,
    [switch] $SkipDashboard,
    [switch] $ConfirmMcpRegistration,
    [switch] $EnableChatKnowledge,
    [switch] $InteractiveProviderSetup,
    [switch] $ChatOnly,
    [ValidateSet('codex','copilot','claude','gemini')][string] $ChatProvider,
    [string] $ChatInstallRoot,
    [string] $Client,
    [string] $ValidationOutputRoot
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'AgentEcosystem.psm1') -Force
$ConfigPath = Resolve-EcosystemConfigPath -ConfigPath $ConfigPath
$root = Get-EcosystemRoot
$config = Get-EcosystemConfig -ConfigPath $ConfigPath -CodexHome $CodexHome
if(-not $Client){
    if($ChatOnly -and $ChatProvider){$Client=$ChatProvider}
    elseif($ChatOnly){
        $detected=& (Join-Path $PSScriptRoot 'Initialize-SetupEnvironment.ps1') -Standalone
        if($detected.NeedsClient){throw 'Confirm the target chat client with -Client.'}
        $Client=$detected.Client
    }
    elseif($config.providerRouting.defaultProvider -eq 'codex'){$Client='codex'}
    else{$Client=$config.providerRouting.defaultProvider}
}
$portableChat=$Client -ne 'codex'
if($ChatOnly -and ($Client -notin @('codex','copilot','claude','gemini'))){
    if(-not $ChatInstallRoot -or $EnableChatKnowledge){throw 'Supply a standalone directory. MCP requires the complete host.'}
    $portable=& node (Join-Path $PSScriptRoot 'Install-PortableAgent.cjs') $Client $ChatInstallRoot --install
    if($LASTEXITCODE){throw 'Portable skill installation failed.'}
    $result=$portable|ConvertFrom-Json
    return [pscustomobject]@{Installed=$true;Ready=$result.verified;Diagnostics=$result}
}
if($ChatOnly){
    $ChatProvider=$Client
    if($EnableChatKnowledge){throw 'Use the full installation for the published knowledge library.'}
    $parameters=@{Provider=$ChatProvider;ConfigPath=$ConfigPath;CodexHome=$CodexHome}
    if($ChatInstallRoot){$parameters.DestinationRoot=$ChatInstallRoot}
    $standalone=& (Join-Path $PSScriptRoot 'Install-ChatOnlyAgents.ps1') @parameters
    $check=& (Join-Path $PSScriptRoot 'Test-DeveloperSetup.ps1') -ChatOnly -ChatProvider $ChatProvider -ChatInstallRoot $ChatInstallRoot -ConfigPath $ConfigPath -CodexHome $CodexHome
    $standalone|Add-Member -NotePropertyName Diagnostics -NotePropertyValue $check
    $standalone|Add-Member -NotePropertyName Ready -NotePropertyValue $check.Passed
    return $standalone
}

if($ConfigPath -eq (Join-Path $root 'config/agents.json')){throw 'Generate a local profile with New-AgentProfile.ps1. Omit -SourcePath to install without projects.'}
$pipelinePolicySetup = & (Join-Path $PSScriptRoot 'Get-PipelinePolicySetup.ps1') -ConfigPath $ConfigPath -CodexHome $CodexHome
if ([bool]$pipelinePolicySetup.requiresDecision) {
    throw 'Pipeline policy is unconfigured. Choose disabled, observe-only, or guarded-delivery through the LLM setup interview before installation.'
}
if($EnableChatKnowledge -and -not $portableChat -and $SkipPlugin){throw 'Ordinary Codex chats require the ecosystem plugin. Omit -SkipPlugin.'}
if($InteractiveProviderSetup){
    if($ConfigPath -eq (Join-Path $root 'config/agents.json')){
        throw 'Create config/agents.local.json for this instance before saving provider selections.'
    }
    $rawConfig=Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8|ConvertFrom-Json
    $runners=@($rawConfig.providerRouting.providers.PSObject.Properties.Name)
    Write-Host ("Choose a configured runner for each agent. Press Enter to keep the current value. Available runners include "+($runners -join ', '))
    foreach($agent in @($rawConfig.agents)){
        $current=[string]$agent.provider
        $choice=(Read-Host ("{0} [{1}]" -f [string]$agent.name,$current)).Trim().ToLowerInvariant()
        if(-not $choice){$choice=$current}
        if($choice -notin $runners){throw "Unconfigured provider '$choice' for agent '$($agent.id)'."}
        $level=@($rawConfig.modelRouting.rolePolicies|Where-Object agentId -eq $agent.id)[0].defaultTier
        if($choice -ne $current){$agent.model=$rawConfig.providerRouting.providers.$choice.models.$level.model}
        $agent.provider=$choice
    }
    $policy=$rawConfig.providerRouting.limitFallback
    $previous=if($policy.enabled){$policy.provider}else{'off'}
    Write-Host 'A usage limit can restart the affected role with another account. That provider will receive its task context and may bill you.'
    $answer=(Read-Host ("Automatic switch on usage limit [off, {0}]. Enter keeps {1}" -f ($runners -join ', '),$previous)).Trim().ToLowerInvariant()
    if($answer -eq 'off'){$policy.enabled=$false}
    elseif($answer){
        if($answer -notin $runners){throw 'Use Set-ProviderFallback.ps1 to configure this runner before installation.'}
        $policy.provider=$answer
        $policy.enabled=$true
    }
    $selection=& (Join-Path $PSScriptRoot 'Test-RunnerConfiguration.ps1') -Config $rawConfig
    Write-Utf8NoBomAtomic -Path $ConfigPath -Content (($rawConfig|ConvertTo-Json -Depth 100)+[Environment]::NewLine)
    $config=Get-EcosystemConfig -ConfigPath $ConfigPath -CodexHome $CodexHome
    $auth=& (Join-Path $PSScriptRoot 'Get-AgentProviderAuth.ps1') -ConfigPath $ConfigPath -CodexHome $CodexHome
    foreach($provider in @($auth.providers|Where-Object{$_.provider -in $selection.Selected})){
        Write-Host ("{0}: installed={1}; auth={2}" -f $provider.provider,$provider.installed,$provider.authStatus)
        if($provider.provider -in @('copilot','claude') -and $provider.installed){
            $login=(Read-Host ("Start provider-owned login for {0}? [y/N]" -f $provider.provider)).Trim()
            if($login -match '^(?i:y|yes)$'){& (Join-Path $PSScriptRoot 'Start-AgentProviderLogin.ps1') -Provider ([string]$provider.provider) -ConfigPath $ConfigPath -CodexHome $CodexHome|Out-Null}
        }
    }
}

if($portableChat -and $EnableChatKnowledge -and -not $ChatInstallRoot){throw 'Choose an empty portable profile directory before registration.'}
$runnerCheck=& (Join-Path $PSScriptRoot 'Test-RunnerConfiguration.ps1') -Config $config
$codexSelected='codex' -in $runnerCheck.Selected
if((($EnableChatKnowledge -and -not $portableChat) -or $codexSelected) -and -not (Resolve-CodexCliPath)){
    throw 'Install the explicitly selected Codex runner or chat integration.'
}
$originalHome=$env:CODEX_HOME
try {
if($CodexHome){$env:CODEX_HOME=Get-DefaultCodexHome -Override $CodexHome}
$knowledge = @(foreach ($project in @($config.projects | Where-Object enabled)) {
    & (Join-Path $PSScriptRoot 'Import-InitialKnowledge.ps1') -ProjectId $project.id -ConfigPath $ConfigPath -CodexHome $CodexHome
})
$catalog = & (Join-Path $PSScriptRoot 'Update-KnowledgeCatalog.ps1') -ConfigPath $ConfigPath -CodexHome $CodexHome
$agents = if($codexSelected){& (Join-Path $PSScriptRoot 'Sync-AgentDefinitions.ps1') -ConfigPath $ConfigPath -CodexHome $CodexHome -Install}else{[pscustomobject]@{Installed=$false;OutputDirectory=$null;AgentFiles=@();Reason='No agent is assigned to Codex.'}}
$review = if($config.review.monitorEnabled){
    & (Join-Path $PSScriptRoot 'Sync-ReviewMonitorConfig.ps1') -ConfigPath $ConfigPath -CodexHome $CodexHome
}
$mcpHealth = & (Join-Path $PSScriptRoot 'Test-McpServerHealth.ps1') -ConfigPath $ConfigPath -CodexHome $CodexHome
if (-not [bool]$mcpHealth.Healthy) { throw "Configured local MCP server is unhealthy: $($mcpHealth.Reason)" }
$registeredMcp=@()
if($codexSelected -or ($EnableChatKnowledge -and -not $portableChat)){
    $codexCliPath=Resolve-CodexCliPath
    if(-not $codexCliPath){throw 'Codex CLI was not found for agents assigned to Codex.'}
    try{$mcpInventory=& $codexCliPath mcp list --json 2>$null;if($LASTEXITCODE -ne 0 -or -not $mcpInventory){throw 'empty inventory'};$mcpInventory=$mcpInventory|ConvertFrom-Json;$registeredMcp=if($mcpInventory.PSObject.Properties['servers']){@($mcpInventory.servers)}else{@($mcpInventory)}}catch{throw 'Codex MCP inventory cannot be verified for agents assigned to Codex; installation is denied.'}
    if ($ConfirmMcpRegistration -and $codexSelected) {
        $local = @($registeredMcp | Where-Object { [string]$_.name -eq 'ecosystem-read' })
        if (-not $local.Count) {
            $localScript = Resolve-EcosystemPath -Value ([string]$config.mcp.localServer.arguments[-1]) -Config $config -CodexHome $CodexHome
            & $codexCliPath mcp add ecosystem-read -- powershell -NoProfile -File $localScript
            if ($LASTEXITCODE -ne 0) { throw 'Unable to register local ecosystem-read MCP server.' }
            try{$mcpInventory=& $codexCliPath mcp list --json 2>$null;if($LASTEXITCODE -ne 0 -or -not $mcpInventory){throw 'empty inventory'};$mcpInventory=$mcpInventory|ConvertFrom-Json;$registeredMcp=if($mcpInventory.PSObject.Properties['servers']){@($mcpInventory.servers)}else{@($mcpInventory)}}catch{throw 'Codex MCP inventory cannot be verified after local registration.'}
        }
    }
    foreach($external in @($config.mcp.servers)){if(-not @($registeredMcp|Where-Object{[string]$_.name -eq [string]$external.name}).Count){throw "Configured external MCP server '$($external.name)' is not registered in Codex."}}
}
$validationParameters=@{ConfigPath=$ConfigPath;CodexHome=$CodexHome}
if($ValidationOutputRoot){$validationParameters.OutputRoot=$ValidationOutputRoot}
$tests = @(& (Join-Path $PSScriptRoot 'Invoke-SetupDiagnostics.ps1') @validationParameters -Regression)
if ($tests.Count -ne 1 -or -not [bool]$tests[0].Passed) { throw 'Complete ecosystem validation did not return exactly one Passed=true result.' }
$tests = $tests[0]
$guards=& (Join-Path $PSScriptRoot 'Install-PublicationGuards.ps1')
if(-not $guards.Enabled){throw 'Missing publication protection.'}

$pluginResult = $null
if ((-not $SkipPlugin -and $codexSelected) -or ($EnableChatKnowledge -and -not $portableChat)) {
    $marketplaceResponse = & $codexCliPath plugin marketplace list --json | ConvertFrom-Json
    if($LASTEXITCODE){throw 'Unable to inspect plugin marketplaces.'}
    $marketplaces = @($marketplaceResponse.marketplaces)
    if(@($marketplaces|Where-Object {$_.name -eq 'personal' -and [IO.Path]::GetFullPath([string]$_.root) -ne [IO.Path]::GetFullPath($root)}).Count){throw 'Existing personal marketplace points to a different checkout. Preserving it.'}
    if (-not @($marketplaces | Where-Object { $_.name -eq 'personal' -and [IO.Path]::GetFullPath([string]$_.root) -eq [IO.Path]::GetFullPath($root) }).Count) {
        & $codexCliPath plugin marketplace add $root --json | Out-Null
        if ($LASTEXITCODE -ne 0) { throw 'Unable to add the local personal plugin marketplace.' }
    }
    $pluginList = & $codexCliPath plugin list --marketplace personal --json | ConvertFrom-Json
    if($LASTEXITCODE){throw 'Unable to inspect installed plugins.'}
    $installedPlugin = @($pluginList.installed | Where-Object { $_.pluginId -eq 'development-agent-ecosystem@personal' }) | Select-Object -First 1
    $sourcePlugin = Get-Content -LiteralPath (Join-Path $root 'plugins/development-agent-ecosystem/.codex-plugin/plugin.json') -Raw | ConvertFrom-Json
    if ($installedPlugin -and [string]$installedPlugin.version -eq [string]$sourcePlugin.version) {
        $pluginResult = $installedPlugin
    }
    else {
        & $codexCliPath plugin add 'development-agent-ecosystem@personal' --json | Out-Null
        if ($LASTEXITCODE -ne 0) { throw 'Unable to install development-agent-ecosystem plugin.' }
        $pluginResult=(& $codexCliPath plugin list --marketplace personal --json | ConvertFrom-Json).installed | Where-Object pluginId -eq 'development-agent-ecosystem@personal' | Select-Object -First 1
    }
    if(-not $pluginResult -or -not $pluginResult.enabled -or $pluginResult.version -ne $sourcePlugin.version){throw 'Expected enabled ecosystem plugin version is unavailable.'}
}

$chatKnowledge=$null
if($portableChat -and ($ChatInstallRoot -or $EnableChatKnowledge)){
    $portableArgs=@($Client,$ChatInstallRoot,'--install','--upgrade')
    $connection=if($EnableChatKnowledge){'--mcp'}else{'--host'}
    $portableArgs+=@($connection,$ConfigPath,(Join-Path $PSHOME 'pwsh.exe'))
    $portable=& node (Join-Path $PSScriptRoot 'Install-PortableAgent.cjs') @portableArgs
    if($LASTEXITCODE){throw 'Portable profile installation failed.'}
    $chatKnowledge=$portable|ConvertFrom-Json
}elseif($EnableChatKnowledge){
    $chatKnowledge=& (Join-Path $PSScriptRoot 'Install-ChatKnowledge.ps1') -CodexPath $codexCliPath -CodexHome $CodexHome -ConfigPath $ConfigPath
    $overview=& (Join-Path $PSScriptRoot 'Invoke-EcosystemChat.ps1') -Tool get_overview -ConfigPath $ConfigPath|ConvertFrom-Json
    if('find-project-knowledge' -notin $overview.skills){throw 'Missing ordinary chat skill.'}
    $registeredMcp=& $codexCliPath mcp list --json | ConvertFrom-Json
    if($LASTEXITCODE){throw 'MCP registration check failed.'}
    if($registeredMcp.PSObject.Properties['servers']){$registeredMcp=$registeredMcp.servers}
    if(-not @($registeredMcp|Where-Object {$_.name -eq 'ecosystem-chat' -and $_.enabled}).Count){throw 'Missing chat registration.'}
}
$routing=$null
if(-not $portableChat -and ($codexSelected -or $EnableChatKnowledge)){
    $routing=& (Join-Path $PSScriptRoot 'Install-ChatRouting.ps1') -ConfigPath $ConfigPath -CodexHome $CodexHome
}
$obsidian = $null
if (-not $SkipObsidian -and $config.knowledge.storageMode -eq 'obsidian') {
    $obsidian = & (Join-Path $PSScriptRoot 'Install-Obsidian.ps1') -ConfigPath $ConfigPath -CodexHome $CodexHome
}
$scheduleResult = $null
if ($MigrateScheduledTasks) {
    $scheduleResult = & (Join-Path $PSScriptRoot 'Install-EcosystemScheduledTasks.ps1') -Action Install -ConfigPath $ConfigPath -CodexHome $CodexHome
}

$dashboard=$null
if(-not $SkipDashboard){
    $dashboard=& (Join-Path $PSScriptRoot 'Confirm-SetupDashboard.ps1') -ConfigPath $ConfigPath -CodexHome $CodexHome -StartIfMissing
}
$selfTest=& (Join-Path $PSScriptRoot 'Invoke-SetupDiagnostics.ps1') @validationParameters
$checks=@{ConfigPath=$ConfigPath;CodexHome=$CodexHome;CheckDashboard=(-not $SkipDashboard);CheckChatKnowledge=[bool]$EnableChatKnowledge;PortableChatRoot=$(if($portableChat){$ChatInstallRoot})
    CheckSchedules=[bool]$MigrateScheduledTasks;CheckObsidian=($null -ne $obsidian);SkipPlugin=[bool]$SkipPlugin}
$report=& (Join-Path $PSScriptRoot 'Test-DeveloperSetup.ps1') @checks
if(-not $report.Passed){
    $failed=@($report.Checks|Where-Object Status -eq 'FAIL'|ForEach-Object Check)
    if('Published library' -in $failed){$catalog=& (Join-Path $PSScriptRoot 'Update-KnowledgeCatalog.ps1') -ConfigPath $ConfigPath -CodexHome $CodexHome}
    if('Review Monitor' -in $failed -and $config.review.monitorEnabled){$review=& (Join-Path $PSScriptRoot 'Sync-ReviewMonitorConfig.ps1') -ConfigPath $ConfigPath -CodexHome $CodexHome}
    if('Codex definitions' -in $failed -and $codexSelected){$agents=& (Join-Path $PSScriptRoot 'Sync-AgentDefinitions.ps1') -ConfigPath $ConfigPath -CodexHome $CodexHome -Install}
    $report=& (Join-Path $PSScriptRoot 'Test-DeveloperSetup.ps1') @checks
}
$ready=$tests.Passed -and $tests.CleanedUp -and $selfTest.Passed -and $selfTest.CleanedUp -and $report.Passed
[pscustomobject]@{
    Installed = $true
    Ready = $ready
    AwaitingProject = (@($config.projects).Count -eq 0)
    Message = if(-not $ready){'Setup requires attention. Review the failed checks before use.'}elseif($portableChat -and $EnableChatKnowledge){'Local host ready. Import the generated MCP descriptor in the selected client and verify a live read.'}else{'Ready for use. Local diagnostics passed and test data was removed.'}
    Diagnostics = $report
    Dashboard = $dashboard
    PublicationGuards = $guards
    SelfTest = $selfTest
    StorageMode = $config.knowledge.storageMode
    ChatRouting = $routing
    RunnerCheck = $runnerCheck
    ImportChatProfile = ($portableChat -and $EnableChatKnowledge)
    RepositoryRoot = $root
    AgentInstallRoot = $agents.OutputDirectory
    Knowledge = $knowledge
    Catalog = $catalog
    Review = $review
    McpHealth = $mcpHealth
    RegisteredMcp = $registeredMcp
    Tests = $tests
    Plugin = $pluginResult
    Schedule = $scheduleResult
    Obsidian = $obsidian
    ChatKnowledge = $chatKnowledge
    DashboardCommand = "pwsh -ExecutionPolicy Bypass -File `"$(Join-Path $PSScriptRoot 'Start-AgentDashboard.ps1')`""
}
}finally{$env:CODEX_HOME=$originalHome}
