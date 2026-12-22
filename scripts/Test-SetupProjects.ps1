#Requires -Version 7.4
# The caller owns and removes the fresh validation directory, including on failure.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$ConfigPath,[Parameter(Mandatory)][string]$OutputRoot,[string]$CodexHome)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module (Join-Path $PSScriptRoot 'AgentEcosystem.psm1') -Force
$config=Get-EcosystemConfig -ConfigPath $ConfigPath -CodexHome $CodexHome
$probe=Join-Path ([IO.Path]::GetFullPath($OutputRoot)) 'project-check'
$null=New-Item -ItemType Directory -Path $probe -ErrorAction Stop
$trial=@($config.projects).Count -eq 0
if($trial){
    $source=Join-Path $probe 'source'
    $hooks=Join-Path $probe 'no-hooks'
    $null=New-Item -ItemType Directory -Path $hooks
    & git init -q -b main --template= $source
    if($LASTEXITCODE){throw 'Cannot initialize diagnostic Git repository.'}
    & git -C $source -c core.hooksPath=$hooks -c user.name=Setup -c user.email=setup@example.invalid commit --no-gpg-sign --allow-empty -qm 'Setup fixture'
    if($LASTEXITCODE){throw 'Cannot initialize diagnostic Git history.'}
    $config.repositories=@([pscustomobject]@{
        id='setup-repo';provider='local-git';repository='setup-repo';enabled=$true
        baseBranch='main';url=$source;localWorkspace=$source;credentialProfile='local-git'
        reviewer='local-review';includeAuthors=@();excludeAuthors=@();allowedExecutionModes=@('local-poc-delivery','requirements-only')
    })
    $config.projects=@([pscustomobject]@{
        id='setup-project';name='Setup';enabled=$true;repositoryIds=@('setup-repo');domainKnowledgeRoot=(Join-Path $probe 'domain')
    })
}
# Keep actual ownership, repository identities and routing. Isolate every write.
$config.runtime.stateRoot=Join-Path $probe 'state'
$config.runtime.agentInstallRoot=Join-Path $probe 'agents'
$config.workflow.workspaceScheduling.workspaceRoot=Join-Path $probe 'workspaces'
$config.workflow.workspaceScheduling.coordinatorStatePath=Join-Path $probe 'coordinator.json'
$config.knowledge.seedSources=@()
$config.knowledge.wiki.outputRoot=Join-Path $probe 'wiki'
$config.knowledge.wiki.chatArtifacts.projects=@()
$config.knowledge.wiki.chatArtifacts.enabled=$false
$i=0
foreach($project in $config.projects){
    $project.domainKnowledgeRoot=Join-Path $probe "domain-$i"
    $i++
}
$config.knowledge.versionedRoots=@($config.knowledge.technicalRoot)+@($config.projects.domainKnowledgeRoot)
$path=Join-Path $probe 'profile.json'
[IO.File]::WriteAllText($path,($config|ConvertTo-Json -Depth 100))
$common=@{ConfigPath=$path;CodexHome=$CodexHome}
$checked=@(foreach($project in $config.projects|Where-Object enabled){
    $ids=@($config.repositories|Where-Object {$_.enabled -and $_.id -in $project.repositoryIds}|ForEach-Object id)
    if(-not $ids.Count){throw "Connect at least one enabled repository for $($project.id)."}
    $task='setup-'+[guid]::NewGuid().ToString('N').Substring(0,12)
    $plan=& (Join-Path $PSScriptRoot 'Start-DevelopmentWorkflow.ps1') @common -Mode manual -TaskId $task -ProjectId $project.id -RepositoryIds $ids -TaskSelector 'Check project routing without running a model.' -PrepareOnly
    $record=Get-Content -LiteralPath (Join-Path $plan.TaskRoot 'task.json') -Raw|ConvertFrom-Json
    if($record.projectId -ne $project.id -or $plan.WorkspaceLease.Status -ne 'would-admit' -or
        (Compare-Object $ids $plan.WorkspaceLease.Workspaces.RepositoryId) -or -not $plan.ProviderRoute -or -not $plan.ModelRoute){
        throw "Failed to prepare routing and workspaces for $($project.id)."
    }
    if($trial){
        $lease=& (Join-Path $PSScriptRoot 'Switch-TaskWorkspace.ps1') @common -TaskId $task
        try{
            if($lease.Status -ne 'active' -or $lease.Workspaces.Count -ne 1 -or
                (git -C $lease.Workspaces[0].Path rev-parse HEAD) -ne (git -C $source rev-parse HEAD)){
                throw 'The temporary task did not receive an isolated clone.'
            }
        }finally{
            $null=& (Join-Path $PSScriptRoot 'Release-TaskWorkspaceLease.ps1') @common -TaskId $task -LeaseId $lease.LeaseId
        }
    }
    [pscustomobject]@{ProjectId=$project.id;RepositoryIds=$ids}
})
if(-not $checked.Count){throw 'All configured projects are disabled.'}
[pscustomobject]@{Temporary=$trial;Projects=$checked;Passed=$true}
