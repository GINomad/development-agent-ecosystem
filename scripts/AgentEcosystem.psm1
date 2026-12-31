Set-StrictMode -Version Latest

function Get-EcosystemRoot {
    return (Split-Path -Parent $PSScriptRoot)
}

function Get-DefaultCodexHome {
    param([string] $Override)
    if ($Override) { return [IO.Path]::GetFullPath($Override) }
    if ($env:CODEX_HOME) { return [IO.Path]::GetFullPath($env:CODEX_HOME) }
    return [IO.Path]::GetFullPath((Join-Path $HOME '.codex'))
}

function Resolve-CodexCliPath {
    $command = Get-Command codex.exe, codex -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($command -and (Test-Path -LiteralPath $command.Source -PathType Leaf)) { return [IO.Path]::GetFullPath([string]$command.Source) }

    $extensionRoots = @(
        (Join-Path ([string]$env:USERPROFILE) '.vscode\extensions'),
        (Join-Path ([string]$env:USERPROFILE) '.vscode-insiders\extensions')
    )
    foreach ($root in $extensionRoots) {
        if (-not (Test-Path -LiteralPath $root -PathType Container)) { continue }
        $candidates = @(Get-ChildItem -Path (Join-Path $root 'openai.chatgpt-*-win32-*\bin\*\codex.exe') -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTimeUtc -Descending)
        if ($candidates.Count) { return [IO.Path]::GetFullPath([string]$candidates[0].FullName) }
    }
    return $null
}

function Resolve-RipgrepPath {
    $command = Get-Command rg.exe, rg -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($command -and (Test-Path -LiteralPath $command.Source -PathType Leaf)) { return [IO.Path]::GetFullPath([string]$command.Source) }

    # Scheduled hosts do not inherit Codex's application-specific PATH.
    # Reuse an installed tool instead of depending on a versioned global PATH entry.
    $codexPath = Resolve-CodexCliPath
    if ($codexPath) {
        $sibling = Join-Path (Split-Path -Parent $codexPath) 'rg.exe'
        if (Test-Path -LiteralPath $sibling -PathType Leaf) { return [IO.Path]::GetFullPath($sibling) }
    }
    if (-not [string]::IsNullOrWhiteSpace([string]$env:LOCALAPPDATA)) {
        $binRoot = Join-Path $env:LOCALAPPDATA 'OpenAI/Codex/bin'
        if (Test-Path -LiteralPath $binRoot -PathType Container) {
            $candidates = @(Get-ChildItem -Path (Join-Path $binRoot '*/rg.exe') -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTimeUtc -Descending)
            if ($candidates.Count) { return [IO.Path]::GetFullPath([string]$candidates[0].FullName) }
        }
    }
    return $null
}

function Expand-EcosystemValue {
    param(
        [Parameter(Mandatory)][string] $Value,
        [Parameter(Mandatory)][string] $RepositoryRoot,
        [Parameter(Mandatory)][string] $CodexHome,
        [string] $StateRoot
    )
    $expanded = $Value
    $expanded = $expanded.Replace('${REPO_ROOT}', $RepositoryRoot)
    $expanded = $expanded.Replace('${CODEX_HOME}', $CodexHome)
    $expanded = $expanded.Replace('${LOCALAPPDATA}', [string]$env:LOCALAPPDATA)
    if ($StateRoot) { $expanded = $expanded.Replace('${STATE_ROOT}', $StateRoot) }
    return [Environment]::ExpandEnvironmentVariables($expanded)
}

function Resolve-EcosystemConfigPath {
    param([Parameter(Mandatory)][string] $ConfigPath)
    $full = [IO.Path]::GetFullPath($ConfigPath)
    $canonical = [IO.Path]::GetFullPath((Join-Path (Get-EcosystemRoot) 'config/agents.json'))
    $local = Join-Path (Get-EcosystemRoot) 'config/agents.local.json'
    if ($full.Equals($canonical, [StringComparison]::OrdinalIgnoreCase) -and (Test-Path -LiteralPath $local -PathType Leaf)) { return $local }
    return $full
}

function Get-EcosystemConfig {
    param(
        [string] $ConfigPath = (Join-Path (Get-EcosystemRoot) 'config\agents.json'),
        [string] $CodexHome
    )
    $ConfigPath = Resolve-EcosystemConfigPath -ConfigPath $ConfigPath
    if (-not (Test-Path -LiteralPath $ConfigPath -PathType Leaf)) {
        throw "Configuration file was not found: $ConfigPath"
    }
    try { $config = Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json }
    catch { throw "Configuration is not valid JSON: $($_.Exception.Message)" }
    if (!$config.workflow.orchestration.PSObject.Properties['taskControl']) {
        $config.workflow.orchestration | Add-Member -NotePropertyName taskControl -NotePropertyValue 'single-owner-v1'
    }
    if ($config.workflow.orchestration.taskControl -cne 'single-owner-v1') { throw 'Unsupported operator protocol.' }
    $recovery = $config.health.automaticRecovery
    if (!$recovery.PSObject.Properties['revalidateInstalledRepair']) {
        $recovery | Add-Member -NotePropertyName revalidateInstalledRepair -NotePropertyValue $true
    } elseif ($recovery.revalidateInstalledRepair -isnot [bool]) {
        throw 'health.automaticRecovery.revalidateInstalledRepair must be a boolean.'
    }
    if(-not $config.knowledge.PSObject.Properties['storageMode']){
        $config.knowledge | Add-Member -NotePropertyName storageMode -NotePropertyValue 'obsidian'
    }elseif($config.knowledge.storageMode -isnot [string] -or $config.knowledge.storageMode -cnotin @('obsidian','folders')){
        throw 'knowledge.storageMode must be obsidian or folders.'
    }
    if(-not $config.review.PSObject.Properties['monitorEnabled']){
        $config.review | Add-Member -NotePropertyName monitorEnabled -NotePropertyValue $true
    }elseif($config.review.monitorEnabled -isnot [bool]){throw 'review.monitorEnabled must be a boolean.'}
    # Existing task snapshots predate Wiki and must keep their original role set.
    if (-not $config.knowledge.PSObject.Properties['wiki']) {
        $config.knowledge | Add-Member -NotePropertyName wiki -NotePropertyValue ([pscustomobject]@{enabled=$false;dayOfWeek='Friday';localTime='18:00';timeZone='Europe/Kyiv';outputRoot='${STATE_ROOT}/wiki';maxRunMinutes=240;agentId='wiki_curator';windowsSandboxImplementation='configured'})
    }
    foreach ($agent in @($config.agents)) {
        if (-not $agent.PSObject.Properties['executionScope']) {
            $scope = if ([string]$agent.id -eq 'wiki_curator') { 'background' } else { 'workflow' }
            $agent | Add-Member -NotePropertyName executionScope -NotePropertyValue $scope
        }
    }
    Assert-EcosystemConfig -Config $config -ConfigPath $ConfigPath -CodexHome $CodexHome
    return $config
}

function Get-EcosystemStateRoot {
    param([Parameter(Mandatory)] $Config, [string] $CodexHome)
    $repositoryRoot = Get-EcosystemRoot
    $resolvedCodexHome = Get-DefaultCodexHome -Override $CodexHome
    $value = Expand-EcosystemValue -Value ([string]$Config.runtime.stateRoot) -RepositoryRoot $repositoryRoot -CodexHome $resolvedCodexHome
    return [IO.Path]::GetFullPath(($value -replace '/', [IO.Path]::DirectorySeparatorChar))
}

function Get-EcosystemWorkflowAgents {
    param([Parameter(Mandatory)] $Config)
    return @($Config.agents | Where-Object { [string]$_.executionScope -eq 'workflow' })
}

function Resolve-EcosystemPath {
    param(
        [Parameter(Mandatory)][string] $Value,
        [Parameter(Mandatory)] $Config,
        [string] $CodexHome
    )
    $repositoryRoot = Get-EcosystemRoot
    $resolvedCodexHome = Get-DefaultCodexHome -Override $CodexHome
    $stateRoot = Get-EcosystemStateRoot -Config $Config -CodexHome $resolvedCodexHome
    $expanded = Expand-EcosystemValue -Value $Value -RepositoryRoot $repositoryRoot -CodexHome $resolvedCodexHome -StateRoot $stateRoot
    return [IO.Path]::GetFullPath(($expanded -replace '/', [IO.Path]::DirectorySeparatorChar))
}

function Test-EcosystemRootInsideProductWorkspace {
    param(
        [Parameter(Mandatory)][string] $Left,
        [Parameter(Mandatory)][string] $Right
    )
    $leftPath = [IO.Path]::GetFullPath($Left).TrimEnd([char[]]@('\','/'))
    $rightPath = [IO.Path]::GetFullPath($Right).TrimEnd([char[]]@('\','/'))
    $separator = [IO.Path]::DirectorySeparatorChar
    return $leftPath.Equals($rightPath, [StringComparison]::OrdinalIgnoreCase) -or
        $leftPath.StartsWith($rightPath + $separator, [StringComparison]::OrdinalIgnoreCase)
}

function Resolve-AgentWorkingDirectory {
    param(
        [Parameter(Mandatory)][string] $ProductWorkspace,
        [Parameter(Mandatory)][string] $AgentId,
        [string] $WorkflowExecutionMode
    )
    if ($AgentId -eq 'health_check' -and $WorkflowExecutionMode -eq 'ecosystem-repair') {
        return [IO.Path]::GetFullPath((Get-EcosystemRoot))
    }
    return [IO.Path]::GetFullPath($ProductWorkspace)
}

function Assert-EcosystemConfig {
    param(
        [Parameter(Mandatory)] $Config,
        [Parameter(Mandatory)][string] $ConfigPath,
        [string] $CodexHome
    )
    foreach ($property in @('schemaVersion','namespace','runtime','operation','workflow','modelRouting','providerRouting','ui','health','review','mcp','pipeline','credentialProfiles','repositories','projects','taskSources','knowledge','gates','agents')) {
        if (-not $Config.PSObject.Properties[$property]) { throw "Missing required configuration property '$property'." }
    }
    if ([string]$Config.operation.mode -notin @('manual','automate')) { throw "operation.mode must be 'manual' or 'automate'." }
    if ([string]$Config.mcp.defaultMode -notin @('disabled','allowlist')) { throw 'mcp.defaultMode is invalid.' }
    $mcpNames=@('ecosystem-read')+@($Config.mcp.servers|ForEach-Object{[string]$_.name})
    if (@($mcpNames|Select-Object -Unique).Count -ne $mcpNames.Count) { throw 'MCP server names must be unique.' }
    foreach($server in @($Config.mcp.servers)){if($server.PSObject.Properties['command'] -or $server.PSObject.Properties['arguments']){throw "External MCP server '$($server.name)' must reference an already registered server name, not a command."};if(-not @($server.allowedTools).Count -or @($server.allowedTools|Where-Object{$_ -notmatch '^(get|list|read|search)_' }).Count){throw "External MCP server '$($server.name)' must declare only read-only adapter tools."}}
    foreach($role in @($Config.mcp.rolePolicies.PSObject.Properties)){foreach($entry in @($role.Value)){if($entry -is [string]){throw "MCP role policy '$($role.Name)' must use a server/tools object."};$name=[string]$entry.server;if($name -notin $mcpNames){throw "MCP role policy '$($role.Name)' references unknown server '$name'."};if(-not $entry.PSObject.Properties['tools'] -or -not @($entry.tools).Count){throw "MCP role policy '$($role.Name)' must declare allowed tools."};$declared=if($name -eq 'ecosystem-read'){@($Config.mcp.localServer.enabledTools)}else{@(@($Config.mcp.servers|Where-Object{[string]$_.name -eq $name}|Select-Object -First 1).allowedTools)};if(@($entry.tools|Where-Object{$_ -notin $declared}).Count){throw "MCP role policy '$($role.Name)' enables an undeclared tool for '$name'."}}}
    if (-not [bool]$Config.workflow.orchestration.enabled -or [string]$Config.workflow.orchestration.agentId -ne 'orchestrator') { throw 'workflow.orchestration must enable the configured orchestrator.' }
    if (-not [bool]$Config.workflow.orchestration.outcomeDrivenTransitions -or [string]$Config.workflow.orchestration.transitionEntryPoint -ne '${REPO_ROOT}/scripts/Invoke-OrchestratorContinuation.ps1') { throw 'Every successful role outcome must return through the canonical Orchestrator transition entry point.' }
    if (-not [bool]$Config.workflow.orchestration.routeUntargetedComments -or -not [bool]$Config.workflow.orchestration.preserveExplicitTargets) { throw 'Workflow intake must route untargeted comments and preserve explicit targets.' }
    if (-not [bool]$Config.workflow.orchestration.forwardOutOfScopeComments -or -not [bool]$Config.workflow.orchestration.autoDispatchForwardedComments) { throw 'Out-of-scope agent comments must be forwarded to and automatically dispatched through Orchestrator.' }
    if ([IO.Path]::GetFileName([string]$Config.workflow.orchestration.routingArtifact) -ne [string]$Config.workflow.orchestration.routingArtifact) { throw 'workflow.orchestration.routingArtifact must be a direct task artifact.' }
    if (-not [bool]$Config.workflow.workspaceScheduling.enabled -or [int]$Config.workflow.workspaceScheduling.maxActiveTasks -lt 2 -or -not [bool]$Config.workflow.workspaceScheduling.queueWhenBusy) { throw 'Workspace scheduling must allow at least two independently leased tasks.' }
    if ([string]::IsNullOrWhiteSpace([string]$Config.workflow.workspaceScheduling.workspaceRoot)) { throw 'Workspace scheduling requires a clone workspace root.' }
    if ([int]$Config.workflow.workspaceScheduling.maxActiveAgentsPerTask -ne 1) { throw 'Workspace scheduling currently supports exactly one active agent per task.' }
    if ([int]$Config.workflow.workspaceScheduling.lockTimeoutSeconds -lt 5 -or [int]$Config.workflow.workspaceScheduling.lockTimeoutSeconds -gt 120) { throw 'Workspace scheduling lock timeout is outside the supported range.' }
    $leaseHeartbeatSeconds = [int]$Config.workflow.workspaceScheduling.leaseHeartbeatSeconds
    $staleLeaseGraceSeconds = [int]$Config.workflow.workspaceScheduling.staleLeaseGraceSeconds
    if ($leaseHeartbeatSeconds -lt 5 -or $leaseHeartbeatSeconds -gt 300) { throw 'Workspace lease heartbeat interval is outside the supported range.' }
    if ($staleLeaseGraceSeconds -lt ($leaseHeartbeatSeconds * 3) -or $staleLeaseGraceSeconds -gt 3600) { throw 'Workspace stale lease grace must be at least three heartbeat intervals and no more than one hour.' }
    if ([int]$Config.workflow.automaticContinuation.maxChainSteps -lt 1 -or [int]$Config.workflow.automaticContinuation.maxChainSteps -gt 32) { throw 'workflow.automaticContinuation.maxChainSteps is outside the supported range.' }
    if ([int]$Config.workflow.automaticContinuation.maxTransitionRepeats -ne 4) { throw 'workflow.automaticContinuation.maxTransitionRepeats must be exactly 4.' }
    if ([int]$Config.workflow.automaticContinuation.recoveryGraceSeconds -lt 30 -or [int]$Config.workflow.automaticContinuation.recoveryGraceSeconds -gt 600) { throw 'workflow.automaticContinuation.recoveryGraceSeconds is outside the supported range.' }
    if ([int]$Config.workflow.automaticContinuation.recoveryPollIntervalMinutes -lt 1 -or [int]$Config.workflow.automaticContinuation.recoveryPollIntervalMinutes -gt 60) { throw 'workflow.automaticContinuation.recoveryPollIntervalMinutes is outside the supported range.' }
    if ((@($Config.workflow.automaticContinuation.orderedAgentIds) -join '|') -ne 'requirements_analyst|developer|reviewer|review_verifier|pipeline_monitor|knowledge_keeper') { throw 'The automatic continuation order is invalid.' }
    if ([string]$Config.ui.listenAddress -ne '127.0.0.1') { throw 'The dashboard must listen on 127.0.0.1.' }
    if ([int]$Config.ui.port -lt 1024 -or [int]$Config.ui.port -gt 65535) { throw 'ui.port must be between 1024 and 65535.' }
    if ([int]$Config.ui.taskRefreshSeconds -lt 2 -or [int]$Config.ui.taskRefreshSeconds -gt 300) { throw 'ui.taskRefreshSeconds must be between 2 and 300.' }
    if ([int]$Config.ui.agentLogRefreshSeconds -lt 2 -or [int]$Config.ui.agentLogRefreshSeconds -gt 300) { throw 'ui.agentLogRefreshSeconds must be between 2 and 300.' }
    if ([int]$Config.runtime.executionGuard.maxIdenticalFailures -ne 3) { throw 'runtime.executionGuard.maxIdenticalFailures must be exactly 3.' }
    if ([int]$Config.runtime.executionGuard.maxRunMinutes -lt 5 -or [int]$Config.runtime.executionGuard.maxRunMinutes -gt 1440) { throw 'runtime.executionGuard.maxRunMinutes is outside the supported range.' }
    if (-not [bool]$Config.runtime.elevatedFallback.useByDefault -or [bool]$Config.runtime.elevatedFallback.requiresDashboardApproval -or [string]$Config.runtime.elevatedFallback.sandboxMode -ne 'danger-full-access') { throw 'Workflow host-compatible execution must be enabled by default under the standing user authorization.' }
    if (-not [bool]$Config.health.automaticRecovery.allowEcosystemSourceChanges -or -not [bool]$Config.health.automaticRecovery.preserveDirtyWorktreeChanges -or -not [bool]$Config.health.automaticRecovery.commitVerifiedRepairs -or -not $Config.health.automaticRecovery.PSObject.Properties['pushVerifiedRepairs'] -or $Config.health.automaticRecovery.pushVerifiedRepairs -isnot [bool] -or ($Config.health.automaticRecovery.PSObject.Properties['mergeVerifiedRepairsToMain'] -and $Config.health.automaticRecovery.mergeVerifiedRepairsToMain -isnot [bool]) -or ($Config.health.automaticRecovery.PSObject.Properties['targetBranch'] -and [string]$Config.health.automaticRecovery.targetBranch -ne 'main')) { throw 'Health recovery must preserve an existing dirty baseline and permit validated ecosystem-only source changes with a safe main-publication policy.' }
    if ([string]$Config.health.automaticRecovery.pushRemote -ne 'origin' -or [string]$Config.health.automaticRecovery.pushRemoteUrl -ne 'https://github.com/GINomad/development-agent-ecosystem.git') { throw 'Health recovery push destination must be the exact canonical ecosystem origin.' }
    if ([string]$Config.health.automaticRecovery.repairBranchPrefix -notmatch '^[A-Za-z0-9][A-Za-z0-9._/-]*[A-Za-z0-9]$') { throw 'Health recovery repair branch prefix is invalid.' }
    if ([bool]$Config.health.automaticRecovery.allowProductCodeChanges -or [bool]$Config.health.automaticRecovery.allowExternalWrites) { throw 'Health recovery must not modify product repositories or external systems.' }
    if (-not [bool]$Config.runtime.elevatedFallback.installCompatibleAgentsOnDetection -or [string]$Config.runtime.elevatedFallback.agentProfileSuffix -notmatch '^_[a-z0-9_]+$') { throw 'Host-compatible agent profile configuration is invalid.' }
    if ([string]$Config.runtime.elevatedFallback.launchStrategy -ne 'in-process-runspace') { throw 'Host-compatible workflows must use the in-process-runspace launch strategy.' }
    if (-not [bool]$Config.modelRouting.enabled -or [string]$Config.modelRouting.artifactName -ne 'model-routing.json') { throw 'Deterministic model routing must be enabled with the canonical task artifact.' }
    if (-not [bool]$Config.providerRouting.enabled -or [string]$Config.providerRouting.artifactName -ne 'provider-routing.json') { throw 'Provider routing must be enabled with the canonical task artifact.' }
    # Resolve only the runners selected for this installation. The public template has no implicit account.
    $drivers=$Config.providerRouting.providers
    $needed=@($Config.agents|ForEach-Object provider)+@($Config.providerRouting.defaultProvider)
    if($Config.providerRouting.limitFallback.enabled){
        if($Config.providerRouting.limitFallback.provider -eq 'auto'){throw 'Choose the fallback explicitly.'}
        $needed+=@($Config.providerRouting.limitFallback.provider)
    }
    foreach($driver in @($needed|Sort-Object -Unique)){
        if($driver -eq 'auto'){continue}
        if($driver -notin @('codex','copilot','claude','adapter') -or -not $drivers.PSObject.Properties[$driver]){throw "Unknown or unconfigured runner '$driver'."}
    }
    if($drivers.PSObject.Properties['adapter']){
        $bridge=$drivers.adapter
        if($bridge.sha256 -cnotmatch '^[a-f0-9]{64}$' -or $bridge.command -notmatch '^[a-z]:\\' -or $bridge.command -notmatch '\.cjs$'){throw 'Pin a trusted, absolute local adapter file.'}
    }
    if (-not [bool]$Config.health.dailyIncidentScan.enabled -or [string]$Config.health.dailyIncidentScan.localTime -notmatch '^(?:[01][0-9]|2[0-3]):[0-5][0-9]$') { throw 'Daily incident scan must be enabled with a local HH:mm time.' }
    if ([int]$Config.modelRouting.largeEvidenceCharacters -ge [int]$Config.modelRouting.maxEvidenceCharacters) { throw 'modelRouting.largeEvidenceCharacters must be lower than maxEvidenceCharacters.' }
    $modelTiers = @($Config.modelRouting.tiers | Sort-Object { [int]$_.rank })
    if ((@($modelTiers | ForEach-Object { [string]$_.id }) -join '|') -ne 'routine|standard|complex|critical' -or (@($modelTiers | ForEach-Object { [string][int]$_.rank }) -join '|') -ne '0|1|2|3') { throw 'Model-routing tiers must define ordered routine, standard, complex, and critical levels.' }
    if (@($modelTiers | Where-Object { [string]::IsNullOrWhiteSpace([string]$_.model) -or [string]$_.reasoningEffort -notin @('low','medium','high','xhigh','max') }).Count) { throw 'Every model-routing tier requires a supported model and reasoning effort.' }
    $compatibilityPrompt = Resolve-EcosystemPath -Value ([string]$Config.runtime.elevatedFallback.compatibilityPromptPath) -Config $Config -CodexHome $CodexHome
    if (-not (Test-Path -LiteralPath $compatibilityPrompt -PathType Leaf)) { throw "Host-compatible agent prompt is missing: $compatibilityPrompt" }
    if ([string]$Config.health.repairMode -ne 'safe-deterministic-only') { throw 'health.repairMode must be safe-deterministic-only.' }
    if ([string]$Config.health.dashboardHealthUrl -notmatch '^http://127\.0\.0\.1:[0-9]+/health$') { throw 'health.dashboardHealthUrl must use the loopback health endpoint.' }
    if ([string]$Config.knowledge.weeklyReport.localTime -notmatch '^(?:[01][0-9]|2[0-3]):[0-5][0-9]$') { throw 'knowledge.weeklyReport.localTime must use 24-hour HH:mm format.' }
    if ([string]$Config.knowledge.weeklyReport.dayOfWeek -notin @('Monday','Tuesday','Wednesday','Thursday','Friday','Saturday','Sunday')) { throw 'knowledge.weeklyReport.dayOfWeek is invalid.' }
    if ([int]$Config.knowledge.weeklyReport.lookbackDays -lt 1 -or [int]$Config.knowledge.weeklyReport.lookbackDays -gt 31) { throw 'knowledge.weeklyReport.lookbackDays must be between 1 and 31.' }
    if ($Config.knowledge.PSObject.Properties['wiki'] -and [bool]$Config.knowledge.wiki.enabled) {
        if ([string]$Config.knowledge.wiki.dayOfWeek -notin @('Monday','Tuesday','Wednesday','Thursday','Friday','Saturday','Sunday')) { throw 'knowledge.wiki.dayOfWeek is invalid.' }
        if ([string]$Config.knowledge.wiki.localTime -notmatch '^(?:[01][0-9]|2[0-3]):[0-5][0-9]$') { throw 'knowledge.wiki.localTime must use 24-hour HH:mm format.' }
        if ([string]$Config.knowledge.wiki.timeZone -ne 'Europe/Kyiv') { throw 'knowledge.wiki.timeZone must be Europe/Kyiv.' }
        if ($Config.knowledge.wiki.PSObject.Properties['windowsSandboxImplementation'] -and [string]$Config.knowledge.wiki.windowsSandboxImplementation -notin @('configured','mxc','elevated')) { throw 'knowledge.wiki.windowsSandboxImplementation must be configured, mxc, or elevated.' }
        if ($Config.knowledge.wiki.PSObject.Properties['useElevatedFallback'] -and $Config.knowledge.wiki.useElevatedFallback -isnot [bool]) { throw 'knowledge.wiki.useElevatedFallback must be a boolean explicit opt-in.' }
        if ([int]$Config.knowledge.wiki.maxRunMinutes -lt 5 -or [int]$Config.knowledge.wiki.maxRunMinutes -gt 1440) { throw 'knowledge.wiki.maxRunMinutes is outside the supported range.' }
    }
    $globalStandardsPath = Resolve-EcosystemPath -Value ([string]$Config.knowledge.globalStandardsPath) -Config $Config -CodexHome $CodexHome
    if (-not (Test-Path -LiteralPath $globalStandardsPath -PathType Leaf)) { throw "Global coding standards are missing: $globalStandardsPath" }
    $globalStandardsRoot = Split-Path -Parent $globalStandardsPath
    $versionedKnowledgeRoots = @($Config.knowledge.versionedRoots | ForEach-Object { Resolve-EcosystemPath -Value ([string]$_) -Config $Config -CodexHome $CodexHome })
    if (@($versionedKnowledgeRoots | Where-Object { $globalStandardsRoot.StartsWith(([IO.Path]::GetFullPath($_).TrimEnd('\') + '\'), [StringComparison]::OrdinalIgnoreCase) -or $globalStandardsRoot.Equals([IO.Path]::GetFullPath($_), [StringComparison]::OrdinalIgnoreCase) }).Count -eq 0) { throw 'Global coding standards must be inside a versioned knowledge root.' }
    if ([bool]$Config.health.automaticRecovery.allowProductCodeChanges) { throw 'Health automatic recovery must not modify product code.' }
    if ([bool]$Config.health.automaticRecovery.allowExternalWrites) { throw 'Health automatic recovery must not perform external writes.' }
    if ([string]$Config.health.automaticRecovery.sandboxMode -ne 'workspace-write') { throw 'Automatic Health recovery must use workspace-write.' }
    if ([string]$Config.health.automaticRecovery.elevatedFallback.sandboxMode -ne 'danger-full-access' -or -not [bool]$Config.health.automaticRecovery.elevatedFallback.useByDefault -or [bool]$Config.health.automaticRecovery.elevatedFallback.requiresDashboardApproval) { throw 'Host-compatible Health recovery must be enabled by default under the standing user authorization.' }
    $recovery = $Config.health.automaticRecovery
    foreach ($policy in @($recovery, $recovery.elevatedFallback, $recovery.targetedResume)) {
        if ($policy.maxAttemptsPerFailureSignature -notin @(0,1,2,3)) {
            throw 'Health repair and targeted resume limits must be between 0 and 3.'
        }
    }

    $profileIds = @{}
    foreach ($profile in @($Config.credentialProfiles)) {
        if (-not $profile.id -or $profileIds.ContainsKey([string]$profile.id)) { throw 'Credential profile IDs must be unique and non-empty.' }
        $profileIds[[string]$profile.id] = $profile
        if ($profile.PSObject.Properties['token'] -or $profile.PSObject.Properties['password'] -or $profile.PSObject.Properties['secret']) {
            throw "Credential profile '$($profile.id)' contains a forbidden plaintext credential field."
        }
    }
    $repositoryIds = @{}
    if(@($Config.projects).Count -eq 0 -and (
        @($Config.repositories).Count -or @($Config.taskSources).Count -or @($Config.pipeline.repositories).Count -or
        $Config.operation.mode -ne 'manual' -or $Config.pipeline.policy.mode -ne 'disabled' -or
        $Config.knowledge.wiki.enabled -or $Config.review.monitorEnabled -or $Config.health.automaticRecovery.enabled)){
        throw 'An empty installation requires manual mode, no project bindings and disabled delivery and background services.'
    }
    $ecosystemRoot = [IO.Path]::GetFullPath((Get-EcosystemRoot))
    foreach ($repository in @($Config.repositories)) {
        if (-not $repository.id -or $repositoryIds.ContainsKey([string]$repository.id)) { throw 'Repository IDs must be unique and non-empty.' }
        $repositoryIds[[string]$repository.id] = $true
        if ($repository.PSObject.Properties['baseBranch'] -and [string]::IsNullOrWhiteSpace([string]$repository.baseBranch)) { throw "Repository '$($repository.id)' baseBranch must not be blank when configured." }
        if ($repository.PSObject.Properties['workspaceCloneSource'] -and [string]::IsNullOrWhiteSpace([string]$repository.workspaceCloneSource)) { throw "Repository '$($repository.id)' workspaceCloneSource must not be blank when configured." }
        if ([string]::IsNullOrWhiteSpace([string]$repository.localWorkspace)) { throw "Repository '$($repository.id)' requires a product localWorkspace." }
        $productWorkspace = Resolve-EcosystemPath -Value ([string]$repository.localWorkspace) -Config $config -CodexHome $CodexHome
        if (Test-EcosystemRootInsideProductWorkspace -Left $ecosystemRoot -Right $productWorkspace) {
            throw "Ecosystem repository root must not overlap product localWorkspace '$($repository.id)': $productWorkspace"
        }
        if (-not $profileIds.ContainsKey([string]$repository.credentialProfile)) {
            throw "Repository '$($repository.id)' references missing credential profile '$($repository.credentialProfile)'."
        }
        if ($repository.provider -ne $profileIds[[string]$repository.credentialProfile].provider) {
            throw "Repository '$($repository.id)' and credential profile '$($repository.credentialProfile)' use different providers."
        }
        if ($repository.provider -in @('gitlab','json-feed')) {
            $profile=$profileIds[[string]$repository.credentialProfile]
            if($profile.mode -notin @('environment','none') -or ($profile.mode -eq 'environment' -and (-not $profile.PSObject.Properties['environmentVariable'] -or $profile.environmentVariable -notmatch '^[A-Za-z_][A-Za-z0-9_]*$'))){throw 'Configure a read-only review credential profile.'}
            if($repository.url -notmatch '^https://[^@/?#\s]+/[^?#\s]+$' -or ($repository.provider -eq 'json-feed' -and (-not $repository.PSObject.Properties['reviewApiUrl'] -or $repository.reviewApiUrl -notmatch '^https://[^@/?#\s]+/[^?#\s]+$'))){throw 'Use clean HTTPS repository and review API URLs.'}
            if($Config.review.monitorEnabled -and $repository.enabled -and $repository.reviewer -in @('@me','local-review','')){throw 'Enter the reviewer login for external review adapters.'}
        }
        if ([string]$repository.provider -eq 'local-git') {
            if ([string]$repository.credentialProfile -ne 'local-git' -or [string]$profileIds[[string]$repository.credentialProfile].mode -ne 'none') { throw "Local repository '$($repository.id)' must use the credential-free local-git profile." }
            if ([string]::IsNullOrWhiteSpace([string]$repository.url) -or -not [IO.Path]::IsPathRooted(([string]$repository.url -replace '/', [IO.Path]::DirectorySeparatorChar))) { throw "Local repository '$($repository.id)' requires an absolute filesystem URL." }
            $allowedModes = @($repository.allowedExecutionModes | ForEach-Object { [string]$_ })
            if ('local-poc-delivery' -notin $allowedModes -or $allowedModes -contains 'full-delivery' -or $allowedModes -contains 'implementation-only' -or $allowedModes -contains 'pipeline-only') { throw "Local repository '$($repository.id)' must allow local-poc-delivery and must not allow pipeline delivery modes." }
        }
    }
    $projectIds = @{}
    $repositoryOwners = @{}
    foreach ($project in @($Config.projects)) {
        $projectId = [string]$project.id
        if (-not $projectId -or $projectIds.ContainsKey($projectId)) { throw 'Project IDs must be unique and non-empty.' }
        $projectIds[$projectId] = $project
        foreach ($projectRepositoryId in @($project.repositoryIds)) {
            $value = [string]$projectRepositoryId
            if (-not $repositoryIds.ContainsKey($value)) { throw "Project '$projectId' references unknown repository '$value'." }
            if ($repositoryOwners.ContainsKey($value)) { throw "Repository '$value' belongs to more than one project." }
            $repositoryOwners[$value] = $projectId
        }
        if ([string]::IsNullOrWhiteSpace([string]$project.domainKnowledgeRoot)) { throw "Project '$projectId' requires a domainKnowledgeRoot." }
    }
    foreach ($configuredRepositoryId in @($repositoryIds.Keys)) {
        if (-not $repositoryOwners.ContainsKey($configuredRepositoryId)) { throw "Repository '$configuredRepositoryId' is not assigned to a project." }
    }
    foreach ($seed in @($Config.knowledge.seedSources)) {
        if (-not $projectIds.ContainsKey([string]$seed.projectId)) { throw "Knowledge seed '$($seed.id)' references unknown project '$($seed.projectId)'." }
    }
    $pipelinePolicyStatus = [string]$Config.pipeline.policy.configurationStatus
    $pipelinePolicyMode = [string]$Config.pipeline.policy.mode
    if ($pipelinePolicyStatus -eq 'disabled' -and $pipelinePolicyMode -ne 'disabled') { throw 'Disabled pipeline policy status requires mode=disabled.' }
    if ($pipelinePolicyStatus -eq 'configured' -and $pipelinePolicyMode -eq 'disabled') { throw 'Pipeline mode=disabled requires configurationStatus=disabled.' }
    if ($pipelinePolicyStatus -eq 'unconfigured' -and $pipelinePolicyMode -ne 'disabled') { throw 'An unconfigured pipeline policy must remain disabled until the developer chooses a mode.' }
    if ($pipelinePolicyMode -eq 'disabled' -and ([bool]$Config.pipeline.enabled -or [bool]$Config.pipeline.delivery.autoPushAfterCleanReview -or [bool]$Config.pipeline.pullRequests.enabled -or [bool]$Config.pipeline.postPush.enabled -or [bool]$Config.pipeline.postPush.autoQueueApprovedBuilds)) { throw 'Disabled or unconfigured pipeline policy requires every pipeline execution, delivery, PR, and queue switch to be false.' }
    if ($pipelinePolicyMode -eq 'observe-only' -and (-not [bool]$Config.pipeline.enabled -or [bool]$Config.pipeline.delivery.autoPushAfterCleanReview -or [bool]$Config.pipeline.postPush.autoQueueApprovedBuilds)) { throw 'Observe-only pipeline policy requires monitoring enabled with delivery and auto-queue disabled.' }
    if ($pipelinePolicyMode -eq 'guarded-delivery' -and (-not [bool]$Config.pipeline.enabled -or -not [bool]$Config.pipeline.postPush.enabled)) { throw 'Guarded-delivery pipeline policy requires pipeline and post-push monitoring enabled.' }
    if ([int]$Config.pipeline.postPush.maxRemediationCycles -lt 1 -or [int]$Config.pipeline.postPush.maxRemediationCycles -gt 3) { throw 'pipeline.postPush.maxRemediationCycles must be between 1 and 3.' }
    if ([bool]$Config.pipeline.delivery.allowForce -or [bool]$Config.pipeline.delivery.allowTags -or [string]$Config.pipeline.delivery.remote -ne 'origin') { throw 'Pipeline delivery permits only a normal branch push to origin.' }
    if (-not [bool]$Config.pipeline.delivery.requireCleanWorktree) { throw 'Pipeline delivery requires a clean worktree.' }
    if ([int]$Config.pipeline.postPush.failureLogTailLines -lt 20 -or [int]$Config.pipeline.postPush.failureLogTailLines -gt 500) { throw 'pipeline.postPush.failureLogTailLines is outside the supported range.' }
    if ([int]$Config.pipeline.postPush.failureLogMaxBytes -lt 4096 -or [int]$Config.pipeline.postPush.failureLogMaxBytes -gt 262144) { throw 'pipeline.postPush.failureLogMaxBytes is outside the supported range.' }
    $pipelineRepositoryIds = @{}
    foreach ($pipelineRepository in @($Config.pipeline.repositories)) {
        $pipelineRepositoryId = [string]$pipelineRepository.repositoryId
        if (-not $repositoryIds.ContainsKey($pipelineRepositoryId)) { throw "Pipeline configuration references unknown repository '$pipelineRepositoryId'." }
        if ($pipelineRepositoryIds.ContainsKey($pipelineRepositoryId)) { throw "Pipeline configuration repeats repository '$pipelineRepositoryId'." }
        $configuredRepository = @($Config.repositories | Where-Object { [string]$_.id -eq $pipelineRepositoryId }) | Select-Object -First 1
        $ci=if($pipelineRepository.PSObject.Properties['provider']){[string]$pipelineRepository.provider}else{'azure-devops'}
        if ($ci -eq 'azure-devops') {
            if ($configuredRepository.provider -ne 'azure-devops'){throw "Pipeline configuration for '$pipelineRepositoryId' requires an azure-devops repository or an explicit CI provider and pipeline links."}
        }else{
            if($ci -notin @('github-actions','gitlab','json-feed') -or -not $pipelineRepository.PSObject.Properties['pipelines'] -or -not @($pipelineRepository.pipelines).Count){throw "Missing CI provider or pipeline URLs for $pipelineRepositoryId."}
            if(@($pipelineRepository.autoQueueDefinitionIds).Count){throw 'Read-only providers cannot auto-queue builds.'}
            $ids=@{}
            foreach($item in $pipelineRepository.pipelines){
                if($ids.ContainsKey([string]$item.id) -or [int]$item.id -lt 1 -or [string]::IsNullOrWhiteSpace($item.name)){throw 'Invalid or duplicate pipeline definition.'}
                $ids[[string]$item.id]=$true
                if($item.url -notmatch '^https://[^@/?#\s]+/[^?#\s]+$' -or
                   ($ci -eq 'github-actions' -and $item.url -notmatch '^https://[^/]+/[\w.-]+/[\w.-]+/actions/workflows/[\w.-]+$') -or
                   ($ci -eq 'gitlab' -and $item.url -notmatch '/-/pipelines/?$') -or
                   ($ci -eq 'json-feed' -and (-not $item.PSObject.Properties['apiUrl'] -or $item.apiUrl -notmatch '^https://[^@/?#\s]+/[^?#\s]+$'))){throw "Invalid $ci pipeline URL. Use a clean HTTPS link and no inline credentials."}
            }
            if(@($pipelineRepository.definitionIds | Where-Object {-not $ids.ContainsKey([string]$_)}).Count){throw 'Missing pipeline URL for a selected definition.'}
        }
        $pipelineRepositoryIds[$pipelineRepositoryId] = $true
        $deploymentDefinitionIds = @($pipelineRepository.deploymentDefinitionIds)
        $autoQueueDefinitionIds = @($pipelineRepository.autoQueueDefinitionIds)
        if (@($autoQueueDefinitionIds | Where-Object { $_ -in $deploymentDefinitionIds }).Count) { throw "Pipeline configuration for '$pipelineRepositoryId' attempts to auto-queue a configured deployment definition." }
        if ($pipelinePolicyMode -ne 'guarded-delivery' -and $autoQueueDefinitionIds.Count) { throw "Pipeline mode '$pipelinePolicyMode' does not permit auto-queue definitions for '$pipelineRepositoryId'." }
        if (-not [bool]$Config.pipeline.postPush.autoQueueApprovedBuilds -and @($pipelineRepository.autoQueueDefinitionIds).Count) { throw 'Auto-queue definition IDs require pipeline.postPush.autoQueueApprovedBuilds=true.' }
        if (@($pipelineRepository.autoQueueDefinitionIds | Select-Object -Unique).Count -ne @($pipelineRepository.autoQueueDefinitionIds).Count) { throw "Pipeline auto-queue sequence for '$pipelineRepositoryId' contains duplicate definition IDs." }
    }
    $monitorSkillRoot = Resolve-EcosystemPath -Value ([string]$Config.pipeline.monitorSkillRoot) -Config $Config -CodexHome $CodexHome
    if (-not (Test-Path -LiteralPath $monitorSkillRoot -PathType Container)) { throw "Pipeline monitor skill root is missing: $monitorSkillRoot" }

    $agentIds = @{}
    $agentNames = @{}
    foreach ($agent in @($Config.agents)) {
        if (-not $agent.id -or $agentIds.ContainsKey([string]$agent.id)) { throw 'Agent IDs must be unique and non-empty.' }
        if (-not $agent.name -or $agentNames.ContainsKey([string]$agent.name)) { throw 'Agent names must be unique and non-empty.' }
        if ([string]$agent.executionScope -notin @('workflow','background')) { throw "Agent '$($agent.id)' has an invalid executionScope." }
        $agentIds[[string]$agent.id] = $true
        $agentNames[[string]$agent.name] = $true
    }
    foreach ($requiredId in @('orchestrator','knowledge_keeper','requirements_analyst','developer','reviewer','review_verifier','pipeline_monitor','health_check')) {
        if (-not $agentIds.ContainsKey($requiredId)) { throw "Required agent '$requiredId' is missing." }
    }
    if ($Config.knowledge.PSObject.Properties['wiki'] -and [bool]$Config.knowledge.wiki.enabled -and (-not $agentIds.ContainsKey([string]$Config.knowledge.wiki.agentId) -or [string]$Config.knowledge.wiki.agentId -ne 'wiki_curator')) { throw 'knowledge.wiki.agentId must reference wiki_curator.' }
    $pipelineOwners = [ordered]@{
        monitorAgentId = 'pipeline_monitor'
        productRemediationAgentId = 'developer'
        remediationReviewAgentId = 'reviewer'
        reviewVerificationAgentId = 'review_verifier'
        exceptionRoutingAgentId = 'orchestrator'
        ecosystemRecoveryAgentId = 'health_check'
        completionAgentId = 'knowledge_keeper'
    }
    foreach ($property in $pipelineOwners.Keys) {
        $configuredAgentId = [string]$Config.pipeline.ownership.$property
        if ($configuredAgentId -ne [string]$pipelineOwners[$property]) { throw "pipeline.ownership.$property must be '$($pipelineOwners[$property])'." }
        if (-not $agentIds.ContainsKey($configuredAgentId)) { throw "pipeline.ownership.$property references missing agent '$configuredAgentId'." }
    }
    $modelTierById = @{}
    foreach ($tier in $modelTiers) { $modelTierById[[string]$tier.id] = $tier }
    $rolePolicyIds = @{}
    foreach ($policy in @($Config.modelRouting.rolePolicies)) {
        $policyAgentId = [string]$policy.agentId
        if (-not $agentIds.ContainsKey($policyAgentId) -or $rolePolicyIds.ContainsKey($policyAgentId)) { throw "Invalid or duplicate model-routing role policy '$policyAgentId'." }
        $rolePolicyIds[$policyAgentId] = $true
        foreach ($tierId in @([string]$policy.minimumTier, [string]$policy.defaultTier, [string]$policy.maximumTier)) {
            if (-not $modelTierById.ContainsKey($tierId)) { throw "Model-routing policy '$policyAgentId' references unknown tier '$tierId'." }
        }
        $minimumRank = [int]$modelTierById[[string]$policy.minimumTier].rank
        $defaultRank = [int]$modelTierById[[string]$policy.defaultTier].rank
        $maximumRank = [int]$modelTierById[[string]$policy.maximumTier].rank
        if ($minimumRank -gt $defaultRank -or $defaultRank -gt $maximumRank) { throw "Model-routing policy tiers are out of order for '$policyAgentId'." }
        $configuredAgent = @($Config.agents | Where-Object { [string]$_.id -eq $policyAgentId }) | Select-Object -First 1
        $defaultTier = $modelTierById[[string]$policy.defaultTier]
        if ([string]$configuredAgent.model -ne [string]$defaultTier.model -or [string]$configuredAgent.reasoningEffort -ne [string]$defaultTier.reasoningEffort) { throw "Agent '$policyAgentId' defaults must match its model-routing default tier." }
    }
    if ($rolePolicyIds.Count -ne $agentIds.Count) { throw 'Every configured agent must have exactly one model-routing role policy.' }
    if (-not $agentIds.ContainsKey([string]$Config.workflow.orchestration.fallbackAgentId)) { throw 'The orchestration fallback agent is not configured.' }
    foreach ($dispatchAgentId in @($Config.workflow.orchestration.dispatchPriority)) {
        if ($dispatchAgentId -eq 'orchestrator' -or -not $agentIds.ContainsKey([string]$dispatchAgentId)) { throw "Invalid orchestration dispatch agent '$dispatchAgentId'." }
    }
    foreach ($agent in @($Config.agents)) {
        foreach ($handoff in @($agent.handoffs)) {
            if (-not $agentIds.ContainsKey([string]$handoff)) { throw "Agent '$($agent.id)' references missing handoff '$handoff'." }
        }
        foreach ($pathValue in @($agent.promptPaths) + @($agent.skillPaths)) {
            $resolved = Resolve-EcosystemPath -Value ([string]$pathValue) -Config $Config -CodexHome $CodexHome
            if (-not (Test-Path -LiteralPath $resolved -PathType Leaf)) {
                throw "Agent '$($agent.id)' references a missing file: $resolved"
            }
        }
    }
}

function ConvertTo-TomlString {
    param([AllowEmptyString()][string] $Value)
    $slash = [string][char]92
    $quote = [string][char]34
    $escaped = $Value.Replace($slash, $slash + $slash).Replace($quote, $slash + $quote)
    $escaped = $escaped.Replace("`r", $slash + 'r').Replace("`n", $slash + 'n').Replace("`t", $slash + 't')
    return $quote + $escaped + $quote
}

function Get-SetupRemoteIdentity([string]$Url){
    # HTTPS credential helpers can add a login to a remote. The host,
    # non-default port, case-sensitive project and repository must still match.
    if($Url -match '^https://'){
        $remote=[uri]$Url
        if($remote.Query -or $remote.Fragment -or $remote.UserInfo.Contains(':')){throw 'Use a credential-free HTTPS remote.'}
        $Url='https://'+$remote.Authority+$remote.AbsolutePath
    }
    $Url.TrimEnd('/') -replace '\.git$',''
}

function New-AgentToml {
    param(
        [Parameter(Mandatory)] $Agent,
        [Parameter(Mandatory)] $Config,
        [string] $CodexHome
    )
    $promptSections = [Collections.Generic.List[string]]::new()
    foreach ($pathValue in @($Agent.promptPaths)) {
        $path = Resolve-EcosystemPath -Value ([string]$pathValue) -Config $Config -CodexHome $CodexHome
        $promptSections.Add("Source: $path`n$((Get-Content -LiteralPath $path -Raw).Trim())")
    }
    $handoffs = @($Agent.handoffs) -join ', '
    $artifacts = @($Agent.requiredArtifacts) -join ', '
    $responsibilities = @($Agent.responsibilities | ForEach-Object { "- $([string]$_)" }) -join "`n"
    $promptSections.Add("Configured responsibilities:`n$responsibilities`n`nConfigured handoffs: $handoffs`nRequired artifacts: $artifacts")

    $lines = [Collections.Generic.List[string]]::new()
    $lines.Add('# Generated by development-agent-ecosystem. Edit config/agents.json and prompt files, not this file.')
    $lines.Add("name = $(ConvertTo-TomlString ([string]$Agent.name))")
    $lines.Add("description = $(ConvertTo-TomlString ([string]$Agent.description))")
    if ($Agent.PSObject.Properties['model'] -and $Agent.model) {
        $lines.Add("model = $(ConvertTo-TomlString ([string]$Agent.model))")
    }
    $lines.Add("model_reasoning_effort = $(ConvertTo-TomlString ([string]$Agent.reasoningEffort))")
    $lines.Add("sandbox_mode = $(ConvertTo-TomlString ([string]$Agent.sandboxMode))")
    $lines.Add("developer_instructions = $(ConvertTo-TomlString ($promptSections -join "`n`n"))")
    $projectSkills = @(& (Join-Path (Get-EcosystemRoot) 'scripts/Get-ProjectSkillPaths.ps1') -Config $Config -AgentId ([string]$Agent.id) -AllProjects -CodexHome $CodexHome)
    foreach ($pathValue in @($Agent.skillPaths) + $projectSkills) {
        $path = Resolve-EcosystemPath -Value ([string]$pathValue) -Config $Config -CodexHome $CodexHome
        $lines.Add('')
        $lines.Add('[[skills.config]]')
        $lines.Add("path = $(ConvertTo-TomlString $path)")
        $lines.Add('enabled = true')
    }
    return ($lines -join [Environment]::NewLine) + [Environment]::NewLine
}

function Write-Utf8NoBom {
    param([Parameter(Mandatory)][string] $Path, [Parameter(Mandatory)][string] $Content)
    $fullPath = [IO.Path]::GetFullPath($Path)
    $parent = [IO.Path]::GetDirectoryName($fullPath)
    if ([string]::IsNullOrWhiteSpace($parent)) { throw "UTF-8 write target has no parent directory: $Path" }
    [IO.Directory]::CreateDirectory((ConvertTo-EcosystemIoPath -Path $parent)) | Out-Null
    [IO.File]::WriteAllText((ConvertTo-EcosystemIoPath -Path $fullPath), $Content, (New-Object Text.UTF8Encoding($false)))
}

function ConvertTo-EcosystemIoPath {
    param([Parameter(Mandatory)][string] $Path)

    # Inspect the supplied name before GetFullPath can normalize trailing dots
    # or spaces into a different ordinary Win32 path.
    $specialInput = $Path.Replace('/', '\')
    $literalInput = $specialInput -match '[. ](?:\\|$)' -or $specialInput -match '(?i)(?:^|\\)(?:con|conin\$|conout\$|prn|aux|nul|com[1-9\u00b9\u00b2\u00b3]|lpt[1-9\u00b9\u00b2\u00b3])(?:\..*)?(?:\\|$)'
    $fullPath = [IO.Path]::GetFullPath($Path)
    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT -or $fullPath.StartsWith('\\?\', [StringComparison]::Ordinal)) {
        return $fullPath
    }
    # Windows PowerShell 5.1 cannot reliably use the extended-path prefix for
    # ordinary short paths in every host. Keep it for paths that need it and
    # for names whose ordinary Win32 interpretation could alias another path.
    $preserveLiteralName = $literalInput -or $fullPath -match '[. ](?:\\|$)' -or $fullPath -match '(?i)(?:^|\\)(?:con|conin\$|conout\$|prn|aux|nul|com[1-9\u00b9\u00b2\u00b3]|lpt[1-9\u00b9\u00b2\u00b3])(?:\..*)?(?:\\|$)'
    if ($fullPath.Length -lt 248 -and -not $preserveLiteralName) { return $fullPath }
    if ($fullPath.StartsWith('\\', [StringComparison]::Ordinal)) {
        return '\\?\UNC\' + $fullPath.Substring(2)
    }
    return '\\?\' + $fullPath
}

function Get-EcosystemRelativePath {
    param(
        [Parameter(Mandatory)][string] $BasePath,
        [Parameter(Mandatory)][string] $Path
    )

    $baseFullPath = [IO.Path]::GetFullPath($BasePath).TrimEnd([char[]]@('\','/')) + [IO.Path]::DirectorySeparatorChar
    $targetFullPath = [IO.Path]::GetFullPath($Path)
    $getRelativePath = [IO.Path].GetMethod('GetRelativePath', [type[]]@([string],[string]))
    if ($null -ne $getRelativePath) {
        return [string]$getRelativePath.Invoke($null, @($baseFullPath, $targetFullPath))
    }

    # System.IO.Path.GetRelativePath is unavailable on .NET Framework hosts
    # used by Windows PowerShell 5.1. URI relative resolution preserves spaces
    # and Unicode while remaining independent of the current working directory.
    $baseUri = [Uri]::new($baseFullPath)
    $targetUri = [Uri]::new($targetFullPath)
    if ($baseUri.Scheme -ne $targetUri.Scheme -or $baseUri.Host -ne $targetUri.Host) { return $targetFullPath }
    return [Uri]::UnescapeDataString($baseUri.MakeRelativeUri($targetUri).ToString()).Replace('/', [IO.Path]::DirectorySeparatorChar)
}

function Get-EcosystemFileSha256 {
    param([Parameter(Mandatory)][string] $Path)
    $stream = [IO.File]::Open((ConvertTo-EcosystemIoPath -Path $Path), [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    $algorithm = [Security.Cryptography.SHA256]::Create()
    try { $hash = $algorithm.ComputeHash($stream) }
    finally {
        $algorithm.Dispose()
        $stream.Dispose()
    }
    return ([BitConverter]::ToString($hash) -replace '-', '').ToLowerInvariant()
}
function Read-TaskStateWithRetry {
    param(
        [Parameter(Mandatory)][string]$Path,
        [string]$MissingMessage,
        [ValidateRange(1,10)][int]$MaximumAttempts=5,
        [switch]$AsHashtable,
        [switch]$AllowMissing
    )
    # File.Replace on Windows can make a preflight Test-Path return false.
    # Open directly so missing files and sharing violations enter the same retry.
    for ($attempt=1; $attempt -le $MaximumAttempts; $attempt++) {
        try {
            $text = [IO.File]::ReadAllText((ConvertTo-EcosystemIoPath -Path $Path), [Text.Encoding]::UTF8)
            if ($AsHashtable) {
                $record = $text | ConvertFrom-Json -AsHashtable -NoEnumerate -ErrorAction Stop
                if ($record -isnot [Collections.IDictionary]) { throw 'Expected a JSON object for task state.' }
                return $record
            }
            return ($text | ConvertFrom-Json -ErrorAction Stop)
        }
        catch [System.IO.IOException] {
            $cause = $_.Exception.GetBaseException()
            $missing = $cause -is [IO.FileNotFoundException] -or $cause -is [IO.DirectoryNotFoundException]
            # Optional records often do not exist. A sharing violation must never look like an absent owner.
            if ($AllowMissing -and $missing -and $attempt -eq 1) { return }
            if ($attempt -eq $MaximumAttempts) {
                if ($MissingMessage -and $missing) { throw $MissingMessage }
                throw
            }
            Start-Sleep -Milliseconds (50 * $attempt)
        }
    }
}

function Test-TaskTransitionSnapshot {
    param([Parameter(Mandatory)]$Expected, [Parameter(Mandatory)]$Current)
    # Heartbeats alone must not invalidate an in-flight one-shot query.
    foreach ($key in @('taskId','status','currentStage','revision','executionRunId','workspaceLeaseId','workflowAttemptId','updatedAtUtc','closure','agentStatuses')) {
        $before = $Expected.PSObject.Properties[$key]
        $after = $Current.PSObject.Properties[$key]
        if ([bool]$before -ne [bool]$after) { return $false }
        if ($before -and ($before.Value | ConvertTo-Json -Depth 20 -Compress) -cne ($after.Value | ConvertTo-Json -Depth 20 -Compress)) { return $false }
    }
    return $true
}

function Write-Utf8NoBomAtomic {
    param([Parameter(Mandatory)][string] $Path, [Parameter(Mandatory)][string] $Content)
    $fullPath = [IO.Path]::GetFullPath($Path)
    $parent = [IO.Path]::GetDirectoryName($fullPath)
    if ([string]::IsNullOrWhiteSpace($parent)) { throw "Atomic write target has no parent directory: $Path" }
    [IO.Directory]::CreateDirectory((ConvertTo-EcosystemIoPath -Path $parent)) | Out-Null
    # Do not repeat the target leaf in transient names. Deep task-state paths can
    # otherwise exceed MAX_PATH under supported Windows PowerShell 5.1 hosts.
    $transientId = [guid]::NewGuid().ToString('N').Substring(0,16)
    $temporaryPath = Join-Path $parent ("~$transientId.tmp")
    $backupPath = Join-Path $parent ("~$transientId.bak")
    $ioPath = ConvertTo-EcosystemIoPath -Path $fullPath
    $ioTemporaryPath = ConvertTo-EcosystemIoPath -Path $temporaryPath
    $ioBackupPath = ConvertTo-EcosystemIoPath -Path $backupPath
    try {
        [IO.File]::WriteAllText($ioTemporaryPath, $Content, (New-Object Text.UTF8Encoding($false)))
        # Task-state readers can legitimately hold a handle while an agent exits or
        # a health-recovery snapshot is collected.  Retry for the same bounded
        # interval used by the ecosystem's file-lock helper instead of treating a
        # short sharing violation as a terminal workflow failure.
        $deadline = [DateTime]::UtcNow.AddSeconds(30)
        while ($true) {
            try {
                if ([IO.File]::Exists($ioPath)) { [IO.File]::Replace($ioTemporaryPath, $ioPath, $ioBackupPath, $true) }
                else { [IO.File]::Move($ioTemporaryPath, $ioPath) }
                break
            }
            catch [IO.IOException] {
                if ([DateTime]::UtcNow -ge $deadline) { throw }
                Start-Sleep -Milliseconds 75
            }
        }
    }
    finally {
        foreach ($transientPath in @($ioTemporaryPath, $ioBackupPath)) {
            try { if ([IO.File]::Exists($transientPath)) { [IO.File]::Delete($transientPath) } } catch { }
        }
    }
}

function Invoke-EcosystemFileLock {
    param(
        [Parameter(Mandatory)][string] $LockPath,
        [Parameter(Mandatory)][scriptblock] $Action,
        [int] $TimeoutSeconds = 30,
        [string] $MetricsPath,
        [string] $CorrelationId
    )
    $waitTimer = [Diagnostics.Stopwatch]::StartNew()
    $holdTimer = [Diagnostics.Stopwatch]::new()
    $lockStatus = 'timed-out'
    $parent = Split-Path -Parent $LockPath
    New-Item -ItemType Directory -Path $parent -Force | Out-Null
    $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
    $stream = $null
    while (-not $stream -and [DateTime]::UtcNow -lt $deadline) {
        try { $stream = [IO.File]::Open($LockPath, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None) }
        catch [IO.IOException] { Start-Sleep -Milliseconds 75 }
    }
    $waitTimer.Stop()
    try {
        if (-not $stream) { throw [IO.IOException]::new("Timed out waiting for exclusive lock '$LockPath'.") }
        $holdTimer.Start()
        $lockStatus = 'action-failed'
        & $Action
        $lockStatus = 'completed'
    }
    finally {
        $holdTimer.Stop()
        if ($stream) { $stream.Dispose() }
        # Emit only after releasing the target lock; diagnostics never acquire another
        # workflow lock or replace the original error/result.
        if ($MetricsPath) {
            $metricLock = $null
            try {
                $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $MetricsPath))
                $metricLock = [IO.File]::Open(($MetricsPath + '.metrics.lock'),[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
                $metric = [ordered]@{schemaVersion=1;eventId=[guid]::NewGuid().ToString('N');eventType='lock-acquisition';timestampUtc=[DateTime]::UtcNow.ToString('o');correlationId=$CorrelationId;lockName=[IO.Path]::GetFileName($LockPath);waitMs=$waitTimer.Elapsed.TotalMilliseconds;holdMs=$holdTimer.Elapsed.TotalMilliseconds;status=$lockStatus}
                [IO.File]::AppendAllText($MetricsPath,(($metric|ConvertTo-Json -Compress)+[Environment]::NewLine),[Text.UTF8Encoding]::new($false))
            } catch { }
            finally { if ($metricLock) { $metricLock.Dispose() } }
        }
    }
}

function Add-EcosystemUtf8Line {
    param(
        [Parameter(Mandatory)][string] $Path,
        [Parameter(Mandatory)][AllowEmptyString()][string] $Line,
        [int] $TimeoutSeconds = 30
    )
    # Workflow output is written by the runner, its guarded child, and recovery
    # hosts.  Keep a sibling lock so those independent processes cannot race the
    # short exclusive handle opened by AppendAllText on Windows.
    Invoke-EcosystemFileLock -LockPath ($Path + '.append.lock') -TimeoutSeconds $TimeoutSeconds -Action {
        $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
        while ($true) {
            try {
                [IO.File]::AppendAllText($Path, $Line + [Environment]::NewLine, (New-Object Text.UTF8Encoding($false)))
                break
            }
            catch [IO.IOException] {
                if ([DateTime]::UtcNow -ge $deadline) { throw }
                Start-Sleep -Milliseconds 75
            }
        }
    } | Out-Null
}

function New-WorkspaceLeaseHeartbeatAction {
    param(
        [Parameter(Mandatory)][string] $HeartbeatScriptPath,
        [Parameter(Mandatory)][string] $TaskId,
        [Parameter(Mandatory)][string] $RunId,
        [Parameter(Mandatory)][string] $LeaseId,
        [Parameter(Mandatory)][string] $ConfigPath,
        [AllowEmptyString()][string] $CodexHome
    )
    return {
        try {
            & $HeartbeatScriptPath -TaskId $TaskId -RunId $RunId -LeaseId $LeaseId -ConfigPath $ConfigPath -CodexHome $CodexHome
        }
        catch [IO.IOException] {
            # A coordinator lock is held only while its owner updates small JSON
            # documents.  A periodic liveness signal must not terminate a live
            # agent solely because that short critical section was unavailable.
            # Other heartbeat failures (including ownership mismatches) remain
            # fatal and are never converted to a successful heartbeat.
            if ($_.Exception.Message -match "^Timed out waiting for exclusive lock '.+'\.$") {
                [pscustomobject]@{
                    Status = 'deferred-lock-contention'
                    TaskId = $TaskId
                    RunId = $RunId
                    LeaseId = $LeaseId
                    Detail = $_.Exception.Message
                }
                return
            }
            throw
        }
    }.GetNewClosure()
}

function Resolve-TaskWorkspaceLeaseContext {
    param(
        [Parameter(Mandatory)][string] $TaskId,
        [string] $ExpectedRunId,
        [string] $ExpectedLeaseId,
        [Parameter(Mandatory)] $Config,
        [string] $ConfigPath = (Join-Path (Get-EcosystemRoot) 'config\agents.json'),
        [string] $CodexHome,
        [switch] $RefreshHeartbeat
    )
    if ([bool]$ExpectedRunId -xor [bool]$ExpectedLeaseId) { throw 'ExpectedRunId and ExpectedLeaseId must be supplied together.' }
    $stateRoot = Get-EcosystemStateRoot -Config $Config -CodexHome $CodexHome
    $taskPath = Join-Path $stateRoot "tasks\$TaskId\task.json"
    $coordinatorPath = Resolve-EcosystemPath -Value ([string]$Config.workflow.workspaceScheduling.coordinatorStatePath) -Config $Config -CodexHome $CodexHome
    if (-not (Test-Path -LiteralPath $taskPath -PathType Leaf) -or -not (Test-Path -LiteralPath $coordinatorPath -PathType Leaf)) { return $null }
    $lease = Invoke-EcosystemFileLock -LockPath "$coordinatorPath.lock" -TimeoutSeconds ([int]$Config.workflow.workspaceScheduling.lockTimeoutSeconds) -Action {
        $task = Get-Content -LiteralPath $taskPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $coordinator = Get-Content -LiteralPath $coordinatorPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $matches = @($coordinator.leases | Where-Object {
            [string]$_.taskId -eq $TaskId -and [string]$_.lifecycle -eq 'active' -and
            (-not $ExpectedRunId -or ([string]$_.runId -eq $ExpectedRunId -and [string]$_.leaseId -eq $ExpectedLeaseId))
        })
        if ($matches.Count -ne 1) { return $null }
        $candidate = $matches[0]
        if ([string]$task.executionRunId -ne [string]$candidate.runId -or [string]$task.workspaceLeaseId -ne [string]$candidate.leaseId) { return $null }
        return $candidate
    }
    if ($lease -and $RefreshHeartbeat) {
        & (Join-Path (Get-EcosystemRoot) 'scripts\Update-TaskWorkspaceLeaseHeartbeat.ps1') -TaskId $TaskId -RunId ([string]$lease.runId) -LeaseId ([string]$lease.leaseId) -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
    }
    return $lease
}

function New-TaskBranchName {
    param(
        [Parameter(Mandatory)][string] $TaskName,
        [string] $TaskType
    )
    $normalizedName = $TaskName.Normalize([Text.NormalizationForm]::FormD)
    $characters = [Text.StringBuilder]::new()
    foreach ($character in $normalizedName.ToCharArray()) {
        if ([Globalization.CharUnicodeInfo]::GetUnicodeCategory($character) -ne [Globalization.UnicodeCategory]::NonSpacingMark) { $null = $characters.Append($character) }
    }
    $slug = [regex]::Replace($characters.ToString().Normalize([Text.NormalizationForm]::FormC).ToLowerInvariant(), '[^\p{L}\p{Nd}]+', '-').Trim('-')
    if ([string]::IsNullOrWhiteSpace($slug)) { $slug = 'task' }
    if ($slug.Length -gt 80) { $slug = $slug.Substring(0, 80).TrimEnd('-') }
    $prefix = if ($TaskType -match '^(?i:bug|bugfix|defect)$') { 'bugfix' } else { 'features' }
    return "$prefix/$slug"
}

function Test-TaskBranchName {
    param([Parameter(Mandatory)][string] $BranchName)
    return $BranchName -match '^(?:features|bugfix)/[\p{L}\p{Nd}](?:[\p{L}\p{Nd}-]{0,78}[\p{L}\p{Nd}])?$'
}

function Assert-TaskDeliveryBranch {
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string] $BranchName,
        [Parameter(Mandatory)][AllowEmptyString()][string] $ExpectedBranchName,
        [string[]] $ForbiddenBranches = @()
    )
    if ([string]::IsNullOrWhiteSpace($BranchName) -or $BranchName -in @($ForbiddenBranches)) { throw "Delivery is forbidden from branch '$BranchName'." }
    if ($BranchName -match '^agent/') { throw "Delivery is forbidden from internal workspace branch '$BranchName'. Migrate the task to its human-readable branch before delivery." }
    if (-not (Test-TaskBranchName -BranchName $ExpectedBranchName)) { throw "Task branch metadata '$ExpectedBranchName' is missing or invalid; migrate the legacy task before delivery." }
    if (-not (Test-TaskBranchName -BranchName $BranchName)) { throw "Delivery branch '$BranchName' must use features/<task-name> or bugfix/<bug-name>." }
    if ($BranchName -ne $ExpectedBranchName) { throw "Delivery branch '$BranchName' does not match the task-owned branch '$ExpectedBranchName'." }
}

function Get-TaskWorkspaceLayout {
    param(
        [Parameter(Mandatory)][string] $WorkspaceRoot,
        [Parameter(Mandatory)][string] $TaskId,
        [Parameter(Mandatory)][string] $RepositoryId,
        [Parameter(Mandatory)][string] $RunId,
        [string] $BranchName
    )
    if ($RunId.Length -lt 12) { throw 'Workspace run ID must contain at least 12 characters.' }
    function Get-StableSegment {
        param([Parameter(Mandatory)][string] $Value)
        $algorithm = [Security.Cryptography.SHA256]::Create()
        try { $hash = $algorithm.ComputeHash([Text.Encoding]::UTF8.GetBytes($Value)) }
        finally { $algorithm.Dispose() }
        return (([BitConverter]::ToString($hash) -replace '-', '').ToLowerInvariant().Substring(0, 16))
    }
    $taskKey = Get-StableSegment -Value $TaskId
    $repositoryKey = Get-StableSegment -Value $RepositoryId
    [pscustomobject][ordered]@{
        ClonePath = [IO.Path]::GetFullPath((Join-Path (Join-Path $WorkspaceRoot "task-$taskKey") "repo-$repositoryKey"))
        Branch = if ([string]::IsNullOrWhiteSpace($BranchName)) { "agent/$taskKey/$repositoryKey/$($RunId.Substring(0, 12))" } else { $BranchName }
        TaskKey = $taskKey
        RepositoryKey = $repositoryKey
    }
}
Export-ModuleMember -Function Get-SetupRemoteIdentity, Read-TaskStateWithRetry, Test-TaskTransitionSnapshot, ConvertTo-EcosystemIoPath, Resolve-EcosystemConfigPath, Get-EcosystemRoot, Get-DefaultCodexHome, Resolve-CodexCliPath, Resolve-RipgrepPath, Expand-EcosystemValue, Get-EcosystemConfig, Get-EcosystemStateRoot, Get-EcosystemWorkflowAgents, Resolve-EcosystemPath, Test-EcosystemRootInsideProductWorkspace, Resolve-AgentWorkingDirectory, Assert-EcosystemConfig, ConvertTo-TomlString, New-AgentToml, Write-Utf8NoBom, Get-EcosystemFileSha256, Write-Utf8NoBomAtomic, Get-EcosystemRelativePath, Invoke-EcosystemFileLock, Add-EcosystemUtf8Line, New-WorkspaceLeaseHeartbeatAction, Resolve-TaskWorkspaceLeaseContext, New-TaskBranchName, Test-TaskBranchName, Assert-TaskDeliveryBranch, Get-TaskWorkspaceLayout
