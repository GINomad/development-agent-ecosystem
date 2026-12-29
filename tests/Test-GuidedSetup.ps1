#Requires -Version 7.0
[CmdletBinding()]
param([string]$OutputRoot=[IO.Path]::GetTempPath())
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
$run=Join-Path $OutputRoot ('first-project-'+[guid]::NewGuid().ToString('N').Substring(0,8))
[void][IO.Directory]::CreateDirectory($run)
# The Windows Git hooks run under Windows PowerShell, not the current pwsh process.
if($IsWindows){
    $fixture=Join-Path $run 'privacy'
    git init --quiet $fixture
    if($LASTEXITCODE){throw 'Cannot prepare the local publication test.'}
    $tools=Join-Path $fixture 'scripts'
    [void][IO.Directory]::CreateDirectory($tools)
    $boundary=Join-Path $tools 'Test-PublicationBoundary.ps1'
    Copy-Item -LiteralPath (Join-Path $root 'scripts/Test-PublicationBoundary.ps1') -Destination $boundary
    Copy-Item -LiteralPath (Join-Path $root 'scripts/Test-PublicationContent.cjs') -Destination $tools
    $windowsShell=Join-Path $env:SystemRoot 'System32/WindowsPowerShell/v1.0/powershell.exe'
    & $windowsShell -NoProfile -ExecutionPolicy Bypass -File $boundary | Out-Null
    if($LASTEXITCODE){throw 'The Git hook rejected a clean index.'}
    $private=Join-Path $fixture 'knowledge/managed/projects/sample'
    [void][IO.Directory]::CreateDirectory($private)
    [IO.File]::WriteAllText((Join-Path $private 'SKILL.md'),'synthetic')
    git -C $fixture add --force -- knowledge/managed/projects/sample/SKILL.md
    if($LASTEXITCODE){throw 'Cannot stage the publication fixture.'}
    $rejected=@(& $windowsShell -NoProfile -ExecutionPolicy Bypass -File $boundary 2>&1)
    if(-not $LASTEXITCODE -or ($rejected -join ' ') -notmatch 'private project/runtime'){throw 'Git hook failed to reject a private skill.'}
}
$path=Join-Path $run 'instance.json'
$homePath=Join-Path $run 'profile'
$config=Get-Content (Join-Path $root 'config/agents.json') -Raw|ConvertFrom-Json
$config.runtime.stateRoot=Join-Path $run 'state'
if($config.workflow.workspaceScheduling.maxActiveTasks -ne 5 -or $config.knowledge.storageMode -ne 'obsidian'){throw 'Unexpected setup defaults.'}
$config.knowledge.storageMode='folders'
$config.knowledge.wiki.enabled=$false
$config.review.monitorEnabled=$false
$config.knowledge.seedSources=@()
$config.taskSources=@()
$config.pipeline.enabled=$false
$config.pipeline.policy.mode=$config.pipeline.policy.configurationStatus='disabled'
$config.pipeline.postPush.enabled=$config.pipeline.postPush.autoQueueApprovedBuilds=$false
$config.pipeline.delivery.autoPushAfterCleanReview=$config.pipeline.pullRequests.enabled=$false
$config.pipeline.repositories=@()
$config.operation.mode='manual'
$config.repositories=@($config.repositories|Where-Object provider -eq 'local-git'|Select-Object -First 1)
$config.repositories[0].id='library-app'
$config.repositories[0].localWorkspace=Join-Path $run 'reference'
$config.repositories[0].url=Join-Path $run 'library.git'
$config.projects=@([pscustomobject]@{id='library';name='My library';enabled=$true;repositoryIds=@('library-app');domainKnowledgeRoot=(Join-Path $run 'domain')})
$config.knowledge.technicalRoot=Join-Path $run 'global'
$config.knowledge.wiki.outputRoot=Join-Path $run 'wiki'
$config.review.monitorDataRoot=Join-Path $run 'monitor'
$config.review.generatedPromptRoot=Join-Path $run 'prompts'
[IO.File]::WriteAllText($path,($config|ConvertTo-Json -Depth 100))
$inputs=@{ConfigPath=$path;CodexHome=$homePath}
. (Join-Path $root 'scripts/McpKnowledge.ps1')
Import-Module (Join-Path $root 'scripts/AgentEcosystem.psm1') -Force
$instance=Get-EcosystemConfig @inputs
foreach($role in @('wiki_curator','reviewer')){
    $skills=@(Get-McpSharedRoleSkills -Config $instance -AgentId $role -CodexHome $homePath)
    if(-not $skills.Count -or @($skills|Where-Object {$_.Sha256 -notmatch '^[a-f0-9]{64}$'}).Count){throw "Missing $role skill snapshots."}
}
foreach($mode in 'Poll','Daily'){
    $result=& (Join-Path $root 'scripts/Invoke-EnhancedReview.ps1') @inputs -Mode $mode
    if($result.Status -ne 'disabled' -or (Test-Path $config.review.monitorDataRoot)){throw 'Opted-out review started.'}
}
$null=& (Join-Path $root 'scripts/Import-InitialKnowledge.ps1') @inputs -ProjectId library
$null=& (Join-Path $root 'scripts/Update-KnowledgeCatalog.ps1') @inputs
$map=& (Join-Path $root 'scripts/Invoke-EcosystemChat.ps1') -Tool get_overview -ConfigPath $path|ConvertFrom-Json
if('library' -notin $map.projects.projectId -or 'alpha' -in $map.projects.projectId){throw 'New project mapped to a template project.'}
if($map.storageMode -ne 'folders' -or (Test-Path (Join-Path $config.runtime.stateRoot 'obsidian'))){throw 'Folder mode used the wrong store.'}
$route=Join-Path $root 'scripts/Set-ChatExecutionMode.ps1'
if((& $route @inputs).Mode -ne 'ask'){throw 'Missing first-run question.'}
$null=& $route @inputs -Mode ecosystem
$null=& $route @inputs -ProjectId library -Mode chat
if((& $route @inputs -ProjectId library).Mode -ne 'ask' -or (& $route @inputs).Mode -ne 'ask'){throw 'Saved route bypassed explicit choice.'}
if((& $route @inputs -ProjectId library -Mode inherit).LegacyPreference -ne 'ecosystem'){throw 'Legacy setting lost.'}
$null=& $route @inputs -Mode ask
$installer=Join-Path $root 'scripts/Install-ChatRouting.ps1'
[void][IO.Directory]::CreateDirectory($homePath)
$guidePath=Join-Path $homePath 'AGENTS.md'
[IO.File]::WriteAllText($guidePath,"Keep me`n<!-- development-agent-ecosystem:routing:start -->`nOld default`n<!-- development-agent-ecosystem:routing:end -->")
$null=& $installer @inputs
$guide=[IO.File]::ReadAllText($guidePath)
if(!$guide.Contains('Keep me') -or $guide.Contains('Old default') -or !$guide.Contains('Как выполнить задачу') -or !$guide.Contains('Invoke-TaskControl.ps1')){throw 'Unsafe routing upgrade.'}
if(-not (& $installer @inputs).Current){throw 'Chat routing not idempotent.'}
# Exercise the exact comparison used by setup without touching operator remotes.
$plain=Get-SetupRemoteIdentity -Url 'https://example.test/team/app'
if((Get-SetupRemoteIdentity -Url 'https://user@example.test/team/app.git') -cne $plain -or
   (Get-SetupRemoteIdentity -Url 'https://example.test/team/other') -ceq $plain -or
   (Get-SetupRemoteIdentity -Url 'https://example.test:9443/team/app') -ceq $plain){throw 'Remote identity mismatch.'}
$preview=& (Join-Path $root 'scripts/Initialize-SetupEnvironment.ps1') -Client gemini -Standalone
if($preview.Client -ne 'gemini' -or 'gemini' -notin $preview.Packages.Executable -or 'codex' -in $preview.Packages.Executable){throw 'Incorrect host dependency selection.'}
foreach($provider in 'claude','copilot','codex','gemini'){
    $destination=Join-Path $run $provider
    $install=Join-Path $root 'scripts/Install-ChatOnlyAgents.ps1'
    $preview=& $install @inputs -Provider $provider -DestinationRoot $destination -Preview
    if(-not $preview.Written.Count -or (Test-Path $destination)){throw 'Preview changed the target.'}
    $installed=& $install @inputs -Provider $provider -DestinationRoot $destination
    $check=& (Join-Path $root 'scripts/Test-DeveloperSetup.ps1') @inputs -ChatOnly -ChatProvider $provider -ChatInstallRoot $destination
    if($installed.Written.Count -ne $preview.Written.Count -or ($check.Checks|Where-Object Check -eq 'Standalone agents and skills').Status -ne 'PASS'){throw "Incomplete $provider standalone setup."}
}
[pscustomobject]@{Passed=$true;Instance=$path;Output=$run}
