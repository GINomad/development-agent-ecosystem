#Requires -Version 7.0
param([string]$OutputRoot=[IO.Path]::GetTempPath())
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
$work=Join-Path $OutputRoot ('adapters-'+[guid]::NewGuid().ToString('N').Substring(0,8))
[void][IO.Directory]::CreateDirectory($work)
$watch=Join-Path $root 'scripts/Watch-ExternalPipeline.ps1'
$prRoot=Join-Path $root 'plugins/development-agent-ecosystem/skills/azure-pr-review-monitor/scripts'
. (Join-Path $prRoot 'agent_config.ps1')
. (Join-Path $prRoot 'providers/provider_dispatch.ps1')
Import-Module (Join-Path $root 'scripts/AgentEcosystem.psm1') -Force
$sha1='a'*40
$sha2='b'*40
$mockState=@{mode='success';hits=0}
function Invoke-RestMethod {
    param($Uri,$Method,$Headers,$TimeoutSec,$MaximumRedirection,$ErrorAction)
    if($Method -ne 'Get' -or $MaximumRedirection -ne 0){throw 'Expected GET without redirects.'}
    $mockState.hits++
    $status=$mockState.mode
    $time='2026-02-01T10:20:30Z'
    if($Uri -like 'https://api.github.com/repos/team/repo/actions/workflows/build.yml/runs?branch=topic%2Fone&head_sha=*'){
        return [pscustomobject]@{workflow_runs=@([pscustomobject]@{id=4200000000;created_at=$time;head_sha=$sha1;head_repository=@{full_name='team/repo'};head_branch='topic/one';status='completed';conclusion=$status;html_url='https://github.com/team/repo/actions/runs/4200000000'})}
    }
    if($Uri -like 'https://git.example/api/v4/projects/team%2Frepo/pipelines?ref=topic%2Fone&sha=*'){
        return [pscustomobject]@{id=2;created_at=$time;sha=$sha1;ref='topic/one';status=$status;web_url='https://git.example/team/repo/-/pipelines/2'}
    }
    if($Uri -like 'https://ci.example/api?repositoryId=github-strive-lss-replit-v2&definitionId=*'){
        $runs=@(
            @{id=10;commit=$sha2;branch='topic/one';createdAtUtc=$time;status='success';url='https://ci.example/run/10'}
            @{id=9;commit=$sha1;branch='TOPIC/one';createdAtUtc=$time;status='success';url='https://ci.example/run/9'}
            @{id=7;commit=$sha1;branch='topic/one';createdAtUtc=$time;status='success';url='https://ci.example/run/7'}
            @{id=8;commit=$sha1;branch='topic/one';createdAtUtc=$time;status=$status;url='https://ci.example/run/8'}
        )
        return [pscustomobject]@{repositoryId='github-strive-lss-replit-v2';definitionId=33;runs=$runs}
    }
    if($Uri -like 'https://git.example/api/v4/projects/team%2Frepo/merge_requests/8/notes*'){
        return [pscustomobject]@{system=$false;id=10;author=@{username='expert'};created_at=$time;updated_at=$time;body='Check this input.'}
    }
    if($Uri -like 'https://git.example/api/v4/projects/team%2Frepo/merge_requests*'){
        return [pscustomobject]@{iid=8;title='Change';web_url='https://git.example/team/repo/-/merge_requests/8';state='opened';author=@{username='maker'};reviewers=@(@{username='expert'});sha=$sha1;source_branch='topic/one';target_branch='main';source_project_id=1;target_project_id=1;created_at=$time}
    }
    if($Uri -like 'https://git.example/api/v4/projects/team%2Frepo/repository/branches/main'){return @{commit=@{id=$sha2}}}
    if($Uri -like 'https://git.example/assigned?repositoryId=sample*'){
        $item=[pscustomobject]@{id=8;comments=@(@{id=10;author='expert';createdAtUtc=$time;updatedAtUtc=$time;body='Check this input.'});title='Change';url='https://git.example/team/repo/pr/8';author='maker';reviewers=@('expert');sourceBranch='topic/one';targetBranch='main';sourceCommit=$sha1;targetCommit=$sha2;status='open';createdAtUtc=$time}
        return [pscustomobject]@{repositoryId='sample';pullRequests=@($item)}
    }
    throw "Unexpected adapter query $Uri"
}
$settings=Get-Content (Join-Path $root 'config/agents.json') -Raw|ConvertFrom-Json
$cfg=Join-Path $work 'instance.json'
$settings.runtime.stateRoot=Join-Path $work 'state'
$def=[pscustomobject]@{id=33;name='Build';url='https://ci.example/jobs/build';apiUrl='https://ci.example/api'}
$policy=[pscustomobject]@{repositoryId='github-strive-lss-replit-v2';provider='json-feed';definitionIds=@(33);autoQueueDefinitionIds=@();deploymentDefinitionIds=@();pipelines=@($def)}
$settings.pipeline.repositories+=@($policy)
$parameters=@{Policy=$policy;RepositoryId=$policy.repositoryId;TaskId='sample';QueuedAfter=[datetime]'2026-02-01T10:00:00Z';Branch='topic/one';Commit=$sha1;ResultPath=(Join-Path $work 'result.json');DiscoveryTimeoutMinutes=0}
foreach($provider in 'json-feed','github-actions','gitlab'){
    $policy.provider=$provider
    if($provider -eq 'github-actions'){$def.url='https://github.com/team/repo/actions/workflows/build.yml'}
    if($provider -eq 'gitlab'){$def.url='https://git.example/team/repo/-/pipelines'}
    [IO.File]::WriteAllText($cfg,($settings|ConvertTo-Json -Depth 100))
    if(-not (Test-Json -Json (Get-Content $cfg -Raw) -SchemaFile (Join-Path $root 'config/schemas/agents.schema.json'))){throw 'Invalid example configuration.'}
    $null=Get-EcosystemConfig -ConfigPath $cfg
    foreach($mode in 'success','failed','pending','unknown'){
        $mockState.mode=$mode
        $result=& $watch @parameters
        if(($result.overallResult -eq 'succeeded') -ne ($mode -eq 'success') -or $result.queuedDefinitionIds.Count){throw "Incorrect CI status $mode / $provider."}
        if($mode -eq 'success' -and $provider -eq 'json-feed' -and $result.runs[0].id -ne 8){throw 'Unrelated run selected.'}
        $ok=Test-Json -Json (Get-Content $parameters.ResultPath -Raw) -SchemaFile (Join-Path $root 'config/schemas/pipeline-result.schema.json')
        if(-not $ok){throw 'Invalid pipeline result.'}
    }
}
$mockState.mode='success'
$parameters.QueuedAfter=[datetime]'2026-02-02T00:00:00Z'
if((& $watch @parameters).overallResult -ne 'no-run'){throw 'Stale run accepted.'}
$policy.autoQueueDefinitionIds=@(33)
[IO.File]::WriteAllText($cfg,($settings|ConvertTo-Json -Depth 100))
$blocked=$false
try{Get-EcosystemConfig -ConfigPath $cfg|Out-Null}catch{$blocked=$_.Exception.Message -like '*cannot auto-queue*'}
if(-not $blocked){throw 'External queue allowed.'}
foreach($provider in 'gitlab','json-feed'){
    $repo=[pscustomobject]@{provider=$provider;id='sample';repository='repo';url='https://git.example/team/repo.git';reviewApiUrl='https://git.example/assigned';reviewer='expert'}
    $profile=[pscustomobject]@{mode='none';provider=$provider}
    $assigned=@(Get-ProviderPullRequests $repo $profile)
    if($assigned.Count -ne 1 -or $assigned[0].sourceCommit -ne $sha1 -or $assigned[0].targetCommit -ne $sha2){throw 'Wrong assigned review.'}
    $repo.reviewer='other'
    if(@(Get-ProviderPullRequests $repo $profile).Count){throw 'Unassigned review included.'}
    if((Get-ProviderPullRequestStatus $repo $profile 8) -ne 'open'){throw 'Wrong pull request status.'}
}
# Exercise the scheduled discovery path including its derived configuration and comment collection.
foreach($provider in 'json-feed','gitlab'){
    $app=Get-Content (Join-Path $root 'config/agents.json') -Raw|ConvertFrom-Json
    $app.runtime.stateRoot=Join-Path $work $provider
    $app.credentialProfiles+=@([pscustomobject]@{id='sample';provider=$provider;mode='none'})
    $app.repositories+=@([pscustomobject]@{
        id='sample';provider=$provider;enabled=$true;repository='repo';url='https://git.example/team/repo.git'
        reviewApiUrl='https://git.example/assigned';reviewer='expert';credentialProfile='sample'
        localWorkspace=(Join-Path $work 'reference');includeAuthors=@();excludeAuthors=@()
    })
    $app.projects[0].repositoryIds+=@('sample')
    [IO.File]::WriteAllText($cfg,($app|ConvertTo-Json -Depth 100))
    $details=& (Join-Path $root 'scripts/Get-ActivePullRequestComments.ps1') -ConfigPath $cfg -RepositoryId sample
    if($details.Errors.Count -or $details.PullRequestCount -ne 1 -or $details.CommentCount -ne 1){throw "Missing review comments for $provider. $($details.Errors|ConvertTo-Json -Compress)"}
    $scan=& (Join-Path $root 'scripts/Invoke-EnhancedReview.ps1') -ConfigPath $cfg -RepositoryId sample -Mode Poll -DryRun -ThrowOnFailure
    if(($scan -join ' ') -notmatch "$provider PR 8"){throw "Scheduled discovery did not report $provider review."}
    $processor=Join-Path $prRoot 'process_review_findings.ps1'
    if($provider -notin ((Get-Command $processor).Parameters['Provider'].Attributes|Where-Object {$_ -is [Management.Automation.ValidateSetAttribute]}).ValidValues){throw "Reports cannot be created for $provider."}
}
[pscustomobject]@{Passed=$true;Requests=$mockState.hits}
