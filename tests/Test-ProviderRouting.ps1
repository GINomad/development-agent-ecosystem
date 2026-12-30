[CmdletBinding()]
param(
    [string] $ConfigPath=(Join-Path (Split-Path -Parent $PSScriptRoot) 'config\agents.json'),
    [string] $OutputRoot=(Join-Path (Split-Path -Parent $PSScriptRoot) '.test-output\provider-routing'),
    [string] $CodexHome
)

Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
$OutputRoot=Join-Path $OutputRoot ('run-'+[guid]::NewGuid().ToString('N'))
Import-Module (Join-Path $root 'scripts\AgentEcosystem.psm1') -Force
New-Item -ItemType Directory -Path $OutputRoot -Force|Out-Null
$testConfigPath=Join-Path $OutputRoot 'agents.json'
$inputConfigSha256=(Get-FileHash -LiteralPath $ConfigPath -Algorithm SHA256).Hash
$config=Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8|ConvertFrom-Json
$config.runtime.stateRoot=Join-Path $OutputRoot 'state'
$config.providerRouting.limitFallback.enabled=$true
$fallbackDriver=if(Resolve-CodexCliPath){'codex'}else{'copilot'}
$config.providerRouting.limitFallback.provider=$fallbackDriver
foreach($role in $config.agents){$role.provider='claude'}
$config.providerRouting.providers.copilot.models.standard.model='test-standard'
$syntheticClaudeAgentIds=@('orchestrator','knowledge_keeper','requirements_analyst','developer','reviewer','review_verifier','pipeline_monitor')
foreach($agent in @($config.agents|Where-Object{[string]$_.id -in $syntheticClaudeAgentIds})){$agent.provider='claude'}
$hostCli=(Get-Command powershell.exe -ErrorAction Stop).Source
$config.providerRouting.providers.copilot.command=$hostCli
$config.providerRouting.providers.claude.command=$hostCli
Write-Utf8NoBom -Path $testConfigPath -Content (($config|ConvertTo-Json -Depth 100)+[Environment]::NewLine)

$expected=[ordered]@{}
foreach($role in $config.agents){$expected[$role.id]=$role.provider}
$taskId='provider-route-'+[guid]::NewGuid().ToString('N')
& (Join-Path $root 'scripts\New-AgentTask.ps1') -TaskId $taskId -TaskSelector 'Synthetic provider routing test.' -Mode manual -RepositoryIds azure-alpha-sample-client-agent -ConfigPath $testConfigPath|Out-Null
$taskRoot=Join-Path $config.runtime.stateRoot ('tasks\'+$taskId)
$developerProvider=[string]$expected.developer
$developerTier=$config.providerRouting.providers.$developerProvider.models.standard
$developerRoute=& (Join-Path $root 'scripts\Resolve-AgentProviderRoute.ps1') -TaskId $taskId -AgentId developer -Tier standard -ConfigPath $testConfigPath
if([string]$developerRoute.provider -ne $developerProvider -or [string]$developerRoute.model -ne [string]$developerTier.model -or [string]$developerRoute.reasoningEffort -ne [string]$developerTier.reasoningEffort){throw 'Developer provider tier mapping failed.'}
$reviewerRoute=& (Join-Path $root 'scripts\Resolve-AgentProviderRoute.ps1') -TaskId $taskId -AgentId reviewer -Tier complex -ConfigPath $testConfigPath
$reviewerProvider=[string]$expected.reviewer
$reviewerTier=$config.providerRouting.providers.$reviewerProvider.models.complex
if([string]$reviewerRoute.provider -ne $reviewerProvider -or [string]$reviewerRoute.model -ne [string]$reviewerTier.model -or [string]$reviewerRoute.reasoningEffort -ne [string]$reviewerTier.reasoningEffort){throw 'Reviewer provider tier mapping failed.'}
& (Join-Path $root 'scripts\Switch-TaskAgentProvider.ps1') -TaskId $taskId -AgentId developer -Provider copilot -ConfigPath $testConfigPath|Out-Null
$overrideRoute=& (Join-Path $root 'scripts\Resolve-AgentProviderRoute.ps1') -TaskId $taskId -AgentId developer -Tier standard -ConfigPath $testConfigPath
if([string]$overrideRoute.provider -ne 'copilot' -or [string]$overrideRoute.model -ne 'test-standard' -or [string]$overrideRoute.reasoningEffort -ne 'medium'){throw 'Task-scoped Copilot override or tier mapping failed.'}
$taskView=& (Join-Path $root 'scripts\Get-AgentTasks.ps1') -TaskId $taskId -IncludeCompleted -ConfigPath $testConfigPath
if([string]$taskView.Tasks[0].AgentStatuses.developer.provider -ne 'copilot'){throw 'Task view did not expose the effective provider override.'}
if($taskView.Tasks[0].AgentStatuses.PSObject.Properties['wiki_curator']){throw 'Background Wiki Curator was rendered as a task workflow agent.'}
$routingArtifact=Get-Content -LiteralPath (Join-Path $config.runtime.stateRoot "tasks\$taskId\provider-routing.json") -Raw -Encoding UTF8|ConvertFrom-Json
if(@($routingArtifact.decisions).Count -ne 3){throw 'Provider routing decisions were not persisted exactly once per changed route.'}
if(-not [bool]$config.providerRouting.limitFallback.enabled -or [string]$config.providerRouting.limitFallback.provider -ne $fallbackDriver){throw 'Fixture limit fallback was not enabled.'}

$workflow=Get-Content -LiteralPath (Join-Path $root 'scripts\Start-DevelopmentWorkflow.ps1') -Raw -Encoding UTF8
$copilot=Get-Content -LiteralPath (Join-Path $root 'scripts\Invoke-CopilotRole.ps1') -Raw -Encoding UTF8
$installer=Get-Content -LiteralPath (Join-Path $root 'scripts\Install-AgentEcosystem.ps1') -Raw -Encoding UTF8
$dashboard=Get-Content -LiteralPath (Join-Path $root 'dashboard\app.js') -Raw -Encoding UTF8
$dashboardHost=Get-Content -LiteralPath (Join-Path $root 'scripts\Start-AgentDashboard.ps1') -Raw -Encoding UTF8
$healthRecovery=Get-Content -LiteralPath (Join-Path $root 'scripts\Start-AgentHealthRecovery.ps1') -Raw -Encoding UTF8
foreach($token in @('configured providerRouting.limitFallback','status=repaired with requiresUserInput=false','do not request a provider administrator')){if($healthRecovery -notmatch [regex]::Escape($token)){throw "Health recovery prompt is missing configured provider-limit fallback precedence: '$token'."}}
$providerLimitClassifierSource=Get-Content -LiteralPath (Join-Path $root 'scripts\Test-ProviderLimitDiagnostic.ps1') -Raw -Encoding UTF8
if ($providerLimitClassifierSource -notmatch 'Get-ProviderFailureClassification.ps1') { throw 'Provider limit boundary no longer delegates to the shared classifier.' }
$providerLimitClassifierSource += Get-Content -LiteralPath (Join-Path $root 'scripts/Get-ProviderFailureClassification.ps1') -Raw -Encoding UTF8
foreach($token in @('Get-CodexMcpOverrides.ps1','additional-mcp-config','--mcp-config','--enable-mcp-server=','mcp get','McpServers','provider-limit-','AutomaticLimitFallback','provider_limit_fallback','individual spend limit','spend(?:ing)? limit')){if(($workflow+$copilot+$providerLimitClassifierSource) -notmatch [regex]::Escape($token)){throw "Provider runtime is missing '$token'."}}
foreach($token in @('$codexSelected','if($codexSelected)','-not $SkipPlugin -and $codexSelected')){if($installer -notmatch [regex]::Escape($token)){throw "Installer does not support a no-Codex role selection ('$token')."}}
foreach($token in @('agentProviderSelect','switchAgentProvider','Switch-TaskAgentProvider.ps1','/provider')){if(($dashboard+$dashboardHost) -notmatch [regex]::Escape($token)){throw "Dashboard provider switching is missing '$token'."}}

$providerLimitClassifier=Join-Path $root 'scripts\Test-ProviderLimitDiagnostic.ps1'
foreach($token in @('Test-ProviderLimitDiagnostic.ps1','individual spend limit','execution retry limit reached')){if(($workflow+$providerLimitClassifierSource) -notmatch [regex]::Escape($token)){throw "Provider-limit classifier integration is missing '$token'."}}
$providerExecutionResolver=Join-Path $root 'scripts\Resolve-ProviderExecutionFailure.ps1'
if($workflow -notmatch [regex]::Escape('Resolve-ProviderExecutionFailure.ps1')){throw 'Workflow does not delegate provider failure handling to the exit-aware resolver.'}
if([bool](& $providerLimitClassifier -Diagnostic 'Execution retry limit reached after 3 identical failures: Get-Help -Full -LiteralPath is invalid.')){throw 'Execution retry exhaustion was misclassified as a provider capacity limit.'}
if([bool](& $providerLimitClassifier -Diagnostic '{"taskId":"fixture","agentStatuses":{"developer":{"status":"failed"}},"message":"configured capacity is 2"}')){throw 'Serialized task state was misclassified as a provider capacity limit.'}
foreach($historicalDetail in @('prefix {"taskId":"fixture","agentStatuses":{"developer":{"status":"failed"}},"message":"configured capacity is 2"}','{"taskId":"fixture","agentStatuses":{"developer":{"status":"failed"}},"message":"configured capacity is 2"'.PadRight(2048,' '),'{"taskId":"first","agentStatuses":{}} {"taskId":"second","agentStatuses":{"developer":{"status":"failed"}},"message":"configured capacity is 2"}')){
    $successfulRun=& $providerExecutionResolver -ExitCode 0 -Provider codex -LogPath 'fixture.log' -FailureDetail $historicalDetail -Reason ''
    if([bool]$successfulRun.ShouldThrow -or [bool]$successfulRun.IsProviderLimit){throw 'Successful provider execution was classified from historical diagnostic text.'}
}
$limitedRun=& $providerExecutionResolver -ExitCode 1 -Provider codex -LogPath 'fixture.log' -FailureDetail 'Provider rate limit reached.' -Reason ''
if(-not [bool]$limitedRun.ShouldThrow -or -not [bool]$limitedRun.IsProviderLimit -or [string]$limitedRun.Message -ne 'Provider rate limit reached.'){throw 'A genuine non-zero provider quota failure was not retained for fallback classification.'}
if(-not [bool](& $providerLimitClassifier -Diagnostic 'Provider rate limit reached.')){throw 'Provider rate-limit diagnostic was not classified for configured fallback.'}
if(-not [bool](& $providerLimitClassifier -Diagnostic 'Individual spend limit reached.')){throw 'Provider spend-limit diagnostic was not classified for configured fallback.'}
Write-Utf8NoBom -Path (Join-Path $taskRoot 'context-pack.json') -Content (([ordered]@{
    taskId=$taskId
    recipient='reviewer'
    acceptedKnowledge=@()
    heldScope=@()
    openQuestions=@()
    engineeringGuidance=@{selectedSkills=@('reviewer')}
    artifactSummaries=@()
}|ConvertTo-Json -Depth 8)+[Environment]::NewLine)
$emptyMcpSession=& (Join-Path $root 'scripts\New-McpSession.ps1') -TaskId $taskId -AgentId reviewer -RunId 'run-provider-test' -LeaseId 'lease-provider-test' -TaskRoot $taskRoot -Workspaces @($root) -AllowedTools @() -Config $config -AttemptId 'attempt-provider-test'
if(@($emptyMcpSession.Session.allowedTools).Count){throw 'An external-only MCP policy was repopulated with local ecosystem-read tools.'}

foreach($provider in @('codex','copilot','claude','gemini')){
    $installParameters=@{Provider=$provider;DestinationRoot=(Join-Path $OutputRoot ('preview-'+$provider));ConfigPath=$testConfigPath}
    if($provider -ne 'codex'){$installParameters.Preview=$true}
    $preview=& (Join-Path $root 'scripts\Install-ChatOnlyAgents.ps1') @installParameters
    $guideName = switch ($provider) {
        'codex' { 'AGENTS.md' }
        'claude' { 'CLAUDE.md' }
        'gemini' { 'GEMINI.md' }
        'copilot' { 'copilot-instructions.md' }
    }
    $guidePath = Join-Path $preview.DestinationRoot $guideName
    $calculationSkill=Join-Path $preview.DestinationRoot 'skills/numerical-calculation-safety/SKILL.md'
    $assets=@($preview.Written)+@($preview.Unchanged)
    if (@($assets | Where-Object { $_ -eq $guidePath }).Count -ne 1) { throw "Missing or duplicate routing guide for '$provider'." }
    $roleAssets = @($assets | Where-Object { $_ -ne $guidePath })
    # Gemini installs the roles as skills without the five separate Analyst files.
    $expectedAssets = if ($provider -eq 'gemini') { 29 } else { 34 }
    if($roleAssets.Count -ne $expectedAssets -or $calculationSkill -notin $roleAssets -or [bool]$preview.DashboardInstalled){throw "Chat-only preview for '$provider' is incomplete."}
    foreach($name in 'humanizer','humanizer-ru'){
        foreach($file in 'SKILL.md','LICENSE','references/patterns.md'){
            if((Join-Path $preview.DestinationRoot "skills/$name/$file") -notin $assets){throw "Missing $name/$file in $provider."}
        }
    }
    if($provider -eq 'codex'){
        $codexAgent=Get-Content -LiteralPath (Join-Path $preview.DestinationRoot 'agents\development_implementer.toml') -Raw -Encoding UTF8
        if($codexAgent -notmatch 'standalone Codex agent-only mode' -or $codexAgent -match 'standalone GitHub Copilot'){throw 'Codex chat-only agent still depends on another provider profile.'}
        if(Test-Path -LiteralPath (Join-Path $preview.DestinationRoot 'agents\development_wiki_curator.toml')){throw 'Background Wiki Curator must not be installed as a chat-only Codex agent.'}
    }
}
$daily=& (Join-Path $root 'scripts\Invoke-DailyHealthIncidentScan.ps1') -ConfigPath $testConfigPath
if([string]$daily.status -ne 'no-incidents' -or $daily.reportPath){throw 'A clean daily health scan was not a true no-op.'}
$dailyLog=Join-Path $taskRoot 'workflow-copilot.jsonl'
Write-Utf8NoBom -Path $dailyLog -Content ((@{type='assistant.message';data=@{content='Successfully reviewed ordinary error-handling code.'}}|ConvertTo-Json -Compress)+[Environment]::NewLine)
$successfulTextScan=& (Join-Path $root 'scripts\Invoke-DailyHealthIncidentScan.ps1') -ConfigPath $testConfigPath
if([string]$successfulTextScan.status -ne 'no-incidents'){throw 'Successful assistant text produced a false-positive daily incident.'}
[IO.File]::AppendAllText($dailyLog,((@{type='session.error';data=@{message='Provider rate limit reached. Authorization: Bearer bearer-secret-value';context=@{apiKey='nested-secret-value';password='nested-password-value'}}}|ConvertTo-Json -Depth 8 -Compress)+[Environment]::NewLine),(New-Object Text.UTF8Encoding($false)))
$incidentScan=& (Join-Path $root 'scripts\Invoke-DailyHealthIncidentScan.ps1') -ConfigPath $testConfigPath
if([string]$incidentScan.status -ne 'incidents-found' -or [int]$incidentScan.incidentCount -ne 1 -or -not(Test-Path -LiteralPath $incidentScan.reportPath)){throw 'Structured provider failure was not captured by the daily incident scan.'}
$incidentReport=Get-Content -LiteralPath $incidentScan.reportPath -Raw -Encoding UTF8
foreach($secret in @('bearer-secret-value','nested-secret-value','nested-password-value')){if($incidentReport -match [regex]::Escape($secret)){throw "Daily incident report leaked '$secret'."}}
if($incidentReport -notmatch '\[redacted\]' -or $incidentReport -notmatch '"signature"\s*:\s*"[a-f0-9]{64}"'){throw 'Daily incident report lacks redacted, fingerprinted evidence.'}
if($incidentReport -match '"path"\s*:' -or $incidentReport -match [regex]::Escape([IO.Path]::GetFullPath($OutputRoot))){throw 'Daily incident report persisted an absolute local path.'}

$providerLimitPath=Join-Path $taskRoot 'provider-limit-developer.json'
Write-Utf8NoBom -Path $providerLimitPath -Content (([ordered]@{schemaVersion=2;taskId=$taskId;agentId='developer';provider='claude';category='usage-limit';fallbackProvider=$fallbackDriver;automaticFallback=$true}|ConvertTo-Json)+[Environment]::NewLine)
& (Join-Path $root 'scripts\Set-AgentTaskStatus.ps1') -TaskId $taskId -AgentId developer -AgentStatus running -Stage provider_test -ConfigPath $testConfigPath|Out-Null
$fallbackSwitch=& (Join-Path $root 'scripts\Switch-TaskAgentProvider.ps1') -TaskId $taskId -AgentId developer -Provider $fallbackDriver -AutomaticLimitFallback -ConfigPath $testConfigPath
if(-not [bool]$fallbackSwitch.automaticLimitFallback -or [string]$fallbackSwitch.provider -ne $fallbackDriver){throw 'Automatic provider-limit fallback did not switch the active role to the selected provider.'}
if(-not(Test-Path -LiteralPath $providerLimitPath -PathType Leaf)){throw 'Automatic provider-limit fallback removed its diagnostic artifact.'}
$fallbackRoute=& (Join-Path $root 'scripts\Resolve-AgentProviderRoute.ps1') -TaskId $taskId -AgentId developer -Tier standard -ConfigPath $testConfigPath
if([string]$fallbackRoute.provider -ne $fallbackDriver){throw 'Provider routing did not honor the configured fallback override.'}

$staleRouteTaskId='provider-route-stale-command-'+[guid]::NewGuid().ToString('N')
& (Join-Path $root 'scripts\New-AgentTask.ps1') -TaskId $staleRouteTaskId -TaskSelector 'Synthetic stale Codex executable route.' -Mode manual -RepositoryIds azure-alpha-sample-client-agent -ConfigPath $testConfigPath|Out-Null
$initialCodexRoute=& (Join-Path $root 'scripts\Resolve-AgentProviderRoute.ps1') -TaskId $staleRouteTaskId -AgentId health_check -Tier standard -ConfigPath $testConfigPath
if(-not(Test-Path -LiteralPath ([string]$initialCodexRoute.command) -PathType Leaf)){throw 'Initial Codex provider route did not resolve an executable.'}
$staleRoutePath=Join-Path $config.runtime.stateRoot "tasks\$staleRouteTaskId\provider-routing.json"
$staleRouteDocument=Get-Content -LiteralPath $staleRoutePath -Raw -Encoding UTF8|ConvertFrom-Json
$staleRouteDocument.decisions[-1].command=Join-Path $OutputRoot 'missing-codex.exe'
Write-Utf8NoBom -Path $staleRoutePath -Content (($staleRouteDocument|ConvertTo-Json -Depth 20)+[Environment]::NewLine)
$refreshedCodexRoute=& (Join-Path $root 'scripts\Resolve-AgentProviderRoute.ps1') -TaskId $staleRouteTaskId -AgentId health_check -Tier standard -ConfigPath $testConfigPath
$refreshedRouteDocument=Get-Content -LiteralPath $staleRoutePath -Raw -Encoding UTF8|ConvertFrom-Json
if($refreshedCodexRoute.PSObject.Properties['reused'] -or -not(Test-Path -LiteralPath ([string]$refreshedCodexRoute.command) -PathType Leaf) -or @($refreshedRouteDocument.decisions).Count -ne 2){throw 'Stale provider-route executable was reused instead of being refreshed.'}
if((Get-FileHash -LiteralPath $ConfigPath -Algorithm SHA256).Hash -ne $inputConfigSha256){throw 'Provider-routing fixture modified its input configuration.'}

[pscustomobject]@{Passed=$true;TaskId=$taskId;DefaultAssignments=$expected;InitialProvider=[string]$developerRoute.provider;OverrideProvider=[string]$overrideRoute.provider;ChatOnlyProviders=@('codex','copilot','claude');CleanDailyScan=[string]$daily.status;IncidentDailyScan=[string]$incidentScan.status}
