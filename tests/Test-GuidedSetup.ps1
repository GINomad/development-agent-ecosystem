#Requires -Version 7.0
[CmdletBinding()]
param([string]$OutputRoot=[IO.Path]::GetTempPath())
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
$run=Join-Path $OutputRoot ('first-project-'+[guid]::NewGuid().ToString('N').Substring(0,8))
[void][IO.Directory]::CreateDirectory($run)
$path=Join-Path $run 'instance.json'
$homePath=Join-Path $run 'profile'
$config=Get-Content (Join-Path $root 'config/agents.json') -Raw|ConvertFrom-Json
$config.runtime.stateRoot=Join-Path $run 'state'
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
if('library' -notin $map.projects.projectId -or 'planning-space' -in $map.projects.projectId){throw 'New project mapped to a template project.'}
foreach($provider in 'claude','copilot','codex'){
    $destination=Join-Path $run $provider
    $install=Join-Path $root 'scripts/Install-ChatOnlyAgents.ps1'
    $preview=& $install @inputs -Provider $provider -DestinationRoot $destination -Preview
    if(-not $preview.Written.Count -or (Test-Path $destination)){throw 'Preview changed the target.'}
    $installed=& $install @inputs -Provider $provider -DestinationRoot $destination
    $check=& (Join-Path $root 'scripts/Test-DeveloperSetup.ps1') @inputs -ChatOnly -ChatProvider $provider -ChatInstallRoot $destination
    if($installed.Written.Count -ne $preview.Written.Count -or ($check.Checks|Where-Object Check -eq 'Standalone agents and skills').Status -ne 'PASS'){throw "Incomplete $provider standalone setup."}
}
[pscustomobject]@{Passed=$true;Instance=$path;Output=$run}
