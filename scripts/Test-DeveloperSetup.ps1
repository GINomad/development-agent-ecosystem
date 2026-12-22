#Requires -Version 7.0
# Local post-install checks. No model invocation, credential output, setup writes,
# pipeline queuing, review discovery or task execution.
[CmdletBinding()]
param(
    [string]$ConfigPath=(Join-Path $PSScriptRoot '../config/agents.json'),
    [string]$CodexHome,
    [switch]$ChatOnly,
    [ValidateSet('codex','copilot','claude','gemini')][string]$ChatProvider='codex',
    [string]$ChatInstallRoot,
    [switch]$CheckChatKnowledge,[string]$PortableChatRoot,
    [switch]$CheckSchedules,
    [switch]$CheckDashboard,
    [switch]$CheckObsidian,
    [switch]$SkipPlugin
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module (Join-Path $PSScriptRoot 'AgentEcosystem.psm1') -Force
$root=Get-EcosystemRoot
$ConfigPath=Resolve-EcosystemConfigPath $ConfigPath
$homeRoot=Get-DefaultCodexHome -Override $CodexHome
$checks=[Collections.Generic.List[object]]::new()
function Add-SetupResult($Name,$Status,$Detail){
    $checks.Add([pscustomobject]@{Check=$Name;Status=$Status;Detail=$Detail})
}
function Test-SetupStep($Name,[scriptblock]$Probe,[string]$Recovery){
    try{
        $detail=& $Probe
        Add-SetupResult $Name 'PASS' ($detail -join ' ')
    }catch{
        # Errors from provider tools can include local paths or credential data.
        Add-SetupResult $Name 'FAIL' $Recovery
    }
}
function Get-SetupReport {
    [pscustomobject]@{Passed=(@($checks|Where-Object Status -eq 'FAIL').Count -eq 0)
        Checks=$checks.ToArray();CheckedAtUtc=[DateTime]::UtcNow.ToString('o')
        Scope='Local checks only. Verify provider sign-in and remote permissions separately.'}
}
$previousHome=$env:CODEX_HOME
try{
    $env:CODEX_HOME=$homeRoot
    $common=@{ConfigPath=$ConfigPath;CodexHome=$homeRoot}
    try{$config=Get-EcosystemConfig @common}
    catch{Add-SetupResult Configuration FAIL 'Validate the selected configuration and project memberships with Get-EcosystemConfig.';return Get-SetupReport}
    $providers=if($ChatOnly){@($ChatProvider)}else{@($config.agents.provider|Sort-Object -Unique)}
    if(-not $ChatOnly -and $config.providerRouting.limitFallback.enabled){
        $providers=@($providers)+@($config.providerRouting.limitFallback.provider)
    }
    $codexRunner='codex' -in $providers
    if(-not $ChatOnly -and $CheckChatKnowledge -and -not $PortableChatRoot){$providers=@($providers)+@('codex')}
    foreach($provider in @($providers|Sort-Object -Unique)){
        Test-SetupStep "CLI / $provider" {
            if($provider -eq 'gemini'){
                $client=Get-Command gemini.exe,gemini.cmd,gemini -CommandType Application -ErrorAction SilentlyContinue|Select-Object -First 1
                if(-not $client){throw 'Missing Gemini CLI'}
                return 'Gemini CLI found. Confirm the selected account separately.'
            }
            $info=& (Join-Path $PSScriptRoot 'Get-AgentProviderAuth.ps1') @common -Provider $provider
            if(-not $info.providers[0].installed){throw 'Missing CLI'}
            'Executable found. Check the signed-in account separately.'
        } 'Install the selected CLI or use the editor-only instructions.'
    }
    if($ChatOnly){
        Test-SetupStep 'Standalone agents and skills' {
            $preview=@{Provider=$ChatProvider;Preview=$true}
            if($ChatInstallRoot){$preview.DestinationRoot=$ChatInstallRoot}
            $pack=& (Join-Path $PSScriptRoot 'Install-ChatOnlyAgents.ps1') @common @preview
            if($pack.Written.Count -or -not $pack.Unchanged.Count){throw 'Incomplete pack'}
            "$($pack.Unchanged.Count) matching files"
        } 'Repeat the standalone preview and resolve file conflicts without overwriting user files.'
        return Get-SetupReport
    }
    $projects=@($config.projects|Where-Object enabled)
    Test-SetupStep 'Project settings' {
        if($ConfigPath -eq (Join-Path $root 'config/agents.json')){throw 'Example configuration'}
        if(-not $projects.Count -and @($config.projects).Count){throw 'All configured projects are disabled'}
        $null=& (Join-Path $PSScriptRoot 'Test-RunnerConfiguration.ps1') -Config $config
        if((& (Join-Path $PSScriptRoot 'Get-PipelinePolicySetup.ps1') @common).requiresDecision){throw 'Pipeline mode required'}
        "$($projects.Count) enabled projects, $($config.agents.Count) roles, pipeline mode $($config.pipeline.policy.mode)"
    } 'Confirm the project selection, pipeline policy and runner capabilities in the local configuration.'
    foreach($project in $projects){
        $repos=@($config.repositories|Where-Object {$_.enabled -and $_.id -in $project.repositoryIds})
        if(-not $repos.Count){Add-SetupResult "Project / $($project.id)" FAIL 'Connect at least one enabled repository.'}
        foreach($repo in $repos){
            Test-SetupStep "Repository / $($repo.id)" {
                $path=Resolve-EcosystemPath -Value $repo.localWorkspace -Config $config -CodexHome $homeRoot
                $top=& git -C $path rev-parse --show-toplevel 2>$null
                if($LASTEXITCODE -or [IO.Path]::GetFullPath($top) -ne [IO.Path]::GetFullPath($path).TrimEnd('\','/')){throw 'Workspace mismatch'}
                if($repo.provider -ne 'local-git'){
                    $url=& git -C $path remote get-url origin 2>$null
                    if($LASTEXITCODE -or (Get-SetupRemoteIdentity $url) -cne (Get-SetupRemoteIdentity $repo.url)){throw 'Remote mismatch'}
                }
                'Reference checkout located'
            } 'Check the reference directory and canonical remote. Resolve equivalent SSH and HTTPS URLs with the developer.'
        }
    }
    Test-SetupStep 'Git publication guards' {
        $guard=& (Join-Path $PSScriptRoot 'Install-PublicationGuards.ps1') -WhatIf
        if(-not $guard.Enabled){throw 'Inactive hooks'}
        $null=& (Join-Path $PSScriptRoot 'Test-PublicationBoundary.ps1') -Root $root
        $null=& (Join-Path $PSScriptRoot 'Test-PublicationBoundary.ps1') -Root $root -Revision HEAD -History
        'Index and reachable history passed'
    } 'Review the affected paths and enable both repository-local privacy guards.'
    Test-SetupStep 'Task MCP' {
        $health=& (Join-Path $PSScriptRoot 'Test-McpServerHealth.ps1') @common
        if(-not $health.Healthy){throw 'Probe failed'}
        'ecosystem-read probe passed'
    } 'Check the local MCP command and script location.'
    if($codexRunner){
        Test-SetupStep 'Codex definitions' {
            $agentRoot=Resolve-EcosystemPath -Value $config.runtime.agentInstallRoot -Config $config -CodexHome $homeRoot
            foreach($role in $config.agents){
                $expected=New-AgentToml -Agent $role -Config $config -CodexHome $homeRoot
                if([IO.File]::ReadAllText((Join-Path $agentRoot ($role.name+'.toml'))).Replace([string][char]13,"") -cne $expected.Replace([string][char]13,"")){throw 'Agent differs'}
            }
            "$($config.agents.Count) current definitions"
        } 'Review local overrides and synchronize the generated definitions.'
        Test-SetupStep 'Codex MCP inventory' {
            $cli=Resolve-CodexCliPath
            $inventory=& $cli mcp list --json 2>$null|ConvertFrom-Json
            if($LASTEXITCODE -or -not $inventory){throw 'Missing inventory'}
            if($inventory.PSObject.Properties['servers']){$inventory=$inventory.servers}
            foreach($expected in (@('ecosystem-read')+@($config.mcp.servers|ForEach-Object name))){
                if(-not @($inventory|Where-Object {$_.name -eq $expected -and $_.enabled}).Count){throw 'Missing server'}
            }
            'Configured servers enabled'
        } 'Check the selected Codex profile and approved MCP registrations.'
    }
    if(($codexRunner -or ($CheckChatKnowledge -and -not $PortableChatRoot)) -and -not $SkipPlugin){
        Test-SetupStep 'Codex plugin' {
            $cli=Resolve-CodexCliPath
            $version=(Get-Content (Join-Path $root 'plugins/development-agent-ecosystem/.codex-plugin/plugin.json') -Raw|ConvertFrom-Json).version
            $installed=(& $cli plugin list --marketplace personal --json 2>$null|ConvertFrom-Json).installed
            if($LASTEXITCODE -or -not @($installed|Where-Object {$_.pluginId -eq 'development-agent-ecosystem@personal' -and $_.enabled -and $_.version -eq $version}).Count){throw 'Plugin unavailable'}
            "Enabled version $version"
        } 'Check the personal marketplace root and installed plugin version.'
    }
    Test-SetupStep 'Published library' {
        . (Join-Path $PSScriptRoot 'McpKnowledge.ps1')
        $snapshot=Get-McpVaultSnapshot -Config $config -CodexHome $homeRoot
        foreach($entry in $snapshot.entries){$null=Read-McpVaultRecord $snapshot $entry}
        "$($snapshot.storageMode) · $($snapshot.entries.Count) records verified, $($snapshot.topics.Count) guides"
    } 'Rebuild the knowledge catalog and check the publication receipt.'
    foreach($service in 'wiki_curator','reviewer'){
        $enabled=if($service -eq 'wiki_curator'){$config.knowledge.wiki.enabled}else{$config.review.monitorEnabled}
        $name=if($service -eq 'wiki_curator'){'Wiki Curator'}else{'Review Monitor'}
        if(-not $enabled){Add-SetupResult $name OFF 'Disabled in configuration';continue}
        Test-SetupStep $name {
            . (Join-Path $PSScriptRoot 'PrReviewKnowledge.ps1')
            $skills=@(Get-McpSharedRoleSkills -Config $config -AgentId $service -CodexHome $homeRoot)
            if($service -eq 'wiki_curator'){
                if('analyze-requirements' -notin $skills.Name -or 'keep-task-knowledge' -notin $skills.Name){throw 'Incomplete Wiki skills'}
                $snapshot=Get-McpVaultSnapshot -Config $config -CodexHome $homeRoot
                "$($skills.Count) shared skills and $($snapshot.entries.Count) published entries available"
            }else{
                if('review-against-requirements' -notin $skills.Name){throw 'Missing review skill'}
                $reviewRoot=Resolve-EcosystemPath -Value $config.review.monitorDataRoot -Config $config -CodexHome $homeRoot
                $derived=Get-Content (Join-Path $reviewRoot 'config.json') -Raw|ConvertFrom-Json
                if(Compare-Object @($derived.review.skillPaths) @($skills.Path)){throw 'Stale review skills'}
                $remote=@($config.repositories|Where-Object {$_.enabled -and $_.provider -ne 'local-git' -and $_.id -in @($projects|ForEach-Object repositoryIds)})
                if(-not $remote.Count){throw 'No remote repositories for review'}
                $covered=0
                foreach($repo in $remote){
                    $selection=Get-PrReviewKnowledge -Config $config -RepositoryId $repo.id -CodexHome $homeRoot
                    if($selection.OrderedIds.Count){
                        $null=Read-PrReviewKnowledge -Selection $selection -Id $selection.OrderedIds[0]
                        $covered++
                    }
                }
                "$($skills.Count) shared skills. Eligible MCP evidence in $covered of $($remote.Count) remote repositories"
            }
        } 'Check the service provider, role skills, published sources and derived configuration.'
    }
    if($CheckChatKnowledge){
        $chatLabel=if($PortableChatRoot){'Portable chat MCP descriptor'}else{'Ordinary Codex chats'}
        Test-SetupStep $chatLabel {
            if($PortableChatRoot){
                $descriptor=Get-Content (Join-Path $PortableChatRoot 'ecosystem-chat.json') -Raw|ConvertFrom-Json
                $server=$descriptor.mcpServers.'ecosystem-chat'
                if($server.command -ne (Join-Path $PSHOME 'pwsh.exe') -or $server.args[-1] -ne $ConfigPath -or $server.args[3] -ne (Join-Path $PSScriptRoot 'Start-EcosystemChatMcpServer.ps1')){throw 'Wrong portable server.'}
            }else{
                $setup=& (Join-Path $PSScriptRoot 'Install-ChatKnowledge.ps1') @common -WhatIf
                if(-not $setup.AlreadyRegistered -or -not $setup.InstructionsCurrent){throw 'Setup incomplete'}
            }
            $client=Join-Path $PSScriptRoot 'Invoke-EcosystemChat.ps1'
            $map=& $client -ConfigPath $ConfigPath -Tool get_overview|ConvertFrom-Json
            if('find-project-knowledge' -notin $map.skills -or @($projects|Where-Object {$_.id -notin @($map.projects|ForEach-Object sourceProjects)}).Count){throw 'Incomplete map'}
            $found=& $client -ConfigPath $ConfigPath -Tool find_guides -Arguments @{limit=1}|ConvertFrom-Json
            if($found.items.Count){
                $g=$found.items[0]
                $doc=& $client -ConfigPath $ConfigPath -Tool read_guide -Arguments @{projectId=$g.projectId;name=$g.name;revision=$g.revision}|ConvertFrom-Json
                if($doc.revision -ne $g.revision){throw 'Guide mismatch'}
            }
            foreach($group in $map.projects){
                if(-not $group.records){continue}
                $hits=& $client -ConfigPath $ConfigPath -Tool list_knowledge -Arguments @{projectId=$group.projectId;limit=1}|ConvertFrom-Json
                $r=$hits.items[0]
                $source=& $client -ConfigPath $ConfigPath -Tool read_knowledge -Arguments @{projectId=$r.projectId;name=$r.name;revision=$r.revision}|ConvertFrom-Json
                if($source.version -ne $r.version){throw 'Version mismatch'}
                break
            }
            "MCP discovery and available reads passed. $($found.total) guides"
        } 'Check the chat registration, user instructions and publication. Reopen the chat after registration.'
    }
    if($config.knowledge.storageMode -eq 'folders'){
        Add-SetupResult 'Obsidian desktop' OFF 'Local Markdown folders selected'
    }elseif($CheckObsidian){
        Test-SetupStep 'Obsidian desktop' {
            $state=Get-EcosystemStateRoot -Config $config -CodexHome $homeRoot
            $vault=Join-Path $state 'obsidian/Agent Knowledge'
            $settings=Get-Content (Join-Path $env:APPDATA 'obsidian/obsidian.json') -Raw | ConvertFrom-Json
            if(-not @($settings.vaults.PSObject.Properties|Where-Object {$_.Value.path -eq $vault}).Count){throw 'Vault missing'}
            'Agent Knowledge registered'
        } 'Use Open folder as vault for Agent Knowledge. Preserve existing vault registrations.'
    }
    if($CheckSchedules){
        foreach($job in @('PR Review Updates','PR Review Daily','PR Review Dashboard','Task PR Lifecycle','Continuation Recovery','Knowledge Weekly Report','Wiki Curator','Daily Incident Health Check')){
            Test-SetupStep "Schedule / $job" {
                $task=Get-ScheduledTask -TaskName ('Development Ecosystem - '+$job) -ErrorAction Stop
                if($job -eq 'Wiki Curator' -and [bool]$task.Settings.Enabled -ne [bool]$config.knowledge.wiki.enabled){throw 'Wiki schedule mismatch'}
                if($job -like 'PR Review *' -and [bool]$task.Settings.Enabled -ne [bool]$config.review.monitorEnabled){throw 'Review schedule mismatch'}
                if($task.Settings.Enabled -and $job -in @('Wiki Curator','PR Review Daily','PR Review Updates')){
                    $info=$task|Get-ScheduledTaskInfo -ErrorAction Stop
                    if($info.LastTaskResult -notin @(0,267009,267011)){throw 'Last scheduled run failed'}
                    if($info.LastTaskResult -eq 267011){return 'Registered. First run pending.'}
                }
                [string]$task.State
            } 'Compare the registered task, user and enablement with the approved schedule.'
        }
    }
    if($CheckDashboard){
        Test-SetupStep 'Agent Desk' {
            $dashboard=& (Join-Path $PSScriptRoot 'Confirm-SetupDashboard.ps1') @common
            if(-not $dashboard.Healthy){throw 'Dashboard unavailable'}
            'Health, page and JavaScript match the local installation'
        } 'Check the dashboard process and loopback port.'
    }
    Get-SetupReport
}finally{$env:CODEX_HOME=$previousHome}
