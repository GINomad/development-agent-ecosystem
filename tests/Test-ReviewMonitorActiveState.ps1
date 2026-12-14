[CmdletBinding()]
param(
    [string] $ConfigPath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'config\agents.json'),
    [string] $CodexHome
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$runnerPath = Join-Path $root 'plugins\development-agent-ecosystem\skills\azure-pr-review-monitor\scripts\run_pr_review_monitor.ps1'
$agentConfigPath = Join-Path $root 'plugins\development-agent-ecosystem\skills\azure-pr-review-monitor\scripts\agent_config.ps1'
$providerCommonPath = Join-Path $root 'plugins\development-agent-ecosystem\skills\azure-pr-review-monitor\scripts\providers\provider_common.ps1'
$githubProviderPath = Join-Path $root 'plugins\development-agent-ecosystem\skills\azure-pr-review-monitor\scripts\providers\github.ps1'
$azureProviderPath = Join-Path $root 'plugins\development-agent-ecosystem\skills\azure-pr-review-monitor\scripts\providers\azure_devops.ps1'
$contextPackerPath = Join-Path $root 'scripts\New-PrReviewContextPack.ps1'
$contextValidatorPath = Join-Path $root 'plugins\development-agent-ecosystem\skills\azure-pr-review-monitor\scripts\assert_verified_review_context.ps1'
$commentsPath = Join-Path $root 'scripts\Get-ActivePullRequestComments.ps1'
$wrapperPath = Join-Path $root 'scripts\Invoke-EnhancedReview.ps1'

function Assert-True {
    param([bool] $Condition, [string] $Message)
    if (-not $Condition) { throw $Message }
}

$runner = Get-Content -LiteralPath $runnerPath -Raw -Encoding UTF8
Assert-True ($runner -match 'active-assigned-reviews\.json') 'Review runner does not publish active assigned review state.'
Assert-True ($runner -match "schemaVersion='1.0.0'") 'Active review state has no schema version.'
Assert-True ($runner -match 'sourceCommit' -and $runner -match 'htmlPath' -and $runner -match 'errors') 'Active review state omits required dashboard fields.'
Assert-True ($runner -match 'AutoSelectVerified') 'Scheduled review does not select verified project knowledge.'
Assert-True ($runner -match 'SurveyedRepositoryIds' -and $runner -match 'sourceCommit') 'Review cleanup or report links are not bound to the current PR survey and commit.'
$comments = Get-Content -LiteralPath $commentsPath -Raw -Encoding UTF8
Assert-True ($comments -match '\$errors' -and $comments -match 'repositoryId') 'Discussion collection does not preserve per-repository errors.'
$wrapper = Get-Content -LiteralPath $wrapperPath -Raw -Encoding UTF8
Assert-True ($wrapper -match 'scheduled-review-history\.jsonl' -and $wrapper -match 'dryRun' -and $wrapper -match 'ThrowOnFailure') 'Scheduled review history or failure semantics are incomplete.'

. $agentConfigPath
. $providerCommonPath
. $githubProviderPath
. $azureProviderPath
$noCliProfile = [pscustomobject]@{ id='github-default'; provider='github'; mode='gh-cli' }
Assert-True (-not [string]::IsNullOrWhiteSpace((Get-GitHubCliPath -Profile $noCliProfile))) 'GitHub CLI discovery fails when cliPath is omitted.'
$noCliAzureProfile = [pscustomobject]@{ id='azure-default'; provider='azure-devops'; mode='azure-cli' }
Assert-True (-not [string]::IsNullOrWhiteSpace((Get-AzureCliPath -Profile $noCliAzureProfile))) 'Azure CLI discovery fails when cliPath is omitted.'

# A failed access check must not turn into a successful empty review search.
& {
    $fixtureProfile = [pscustomobject]@{ id='fixture'; provider='github'; mode='gh-cli' }
    $fixtureRepo = [pscustomobject]@{ id='fixture'; provider='github'; url='https://github.com/example/project'; reviewer='local-review' }
    function Invoke-GitHubJson {
        param($Profile,$Arguments)
        if ($Arguments[0] -eq 'repo') { throw 'Fixture access denied' }
        throw 'Search executed before confirming access.'
    }
    $rejected=$false
    try { Get-GitHubProviderPullRequests -Repository $fixtureRepo -Profile $fixtureProfile | Out-Null }
    catch { $rejected=$_.Exception.Message -like '*Fixture access denied*' }
    Assert-True $rejected 'An inaccessible private repository looked empty.'
    function Invoke-GitHubJson {
        param($Profile,$Arguments)
        if ($Arguments[0] -eq 'repo') { return }
        if ($Arguments[0] -eq 'api') { return [pscustomobject]@{login='sample-owner'} }
        if ($Arguments -notcontains 'review-requested:sample-owner') { throw 'Unexpected reviewer filter.' }
        return @()
    }
    Get-GitHubProviderPullRequests -Repository $fixtureRepo -Profile $fixtureProfile | Out-Null
    Assert-True ($fixtureRepo.reviewer -eq 'sample-owner') 'Reviewer placeholder was not resolved to the signed-in user.'
}

& {
    function Get-GitHubReviewEnvironment { param($Profile) return @{GH_TOKEN=('fixture-'+$Profile.githubAccount)} }
    function Invoke-AgentNative {
        param($FilePath,$Arguments,$WorkingDirectory,$Environment)
        if ($Arguments -contains 'config') { return }
        Assert-True ($Environment.GH_TOKEN -eq ('fixture-'+$expectedLogin)) 'Git did not use the selected login.'
        Assert-True ($Arguments -contains 'credential.helper=' -and $Arguments -contains 'credential.https://github.com.helper=!gh auth git-credential') 'Global Git credentials may override the selected account.'
        Assert-True ($Arguments -contains 'https://github.com/example/project.git') 'Named login was not scoped to the selected repository.'
        Assert-True (-not ($Arguments -join ' ').Contains($Environment.GH_TOKEN)) 'Credential in Git command line.'
        $seen.Add($(if ($Arguments -contains 'clone'){'clone'}else{'fetch'}))
    }
    foreach ($expectedLogin in @('sample-a','sample-b')) {
        $seen=[Collections.Generic.List[string]]::new()
        Sync-GitHubProviderRepository -Repository ([pscustomobject]@{url='https://github.com/example/project'}) -Profile ([pscustomobject]@{githubAccount=$expectedLogin}) -PullRequest ([pscustomobject]@{pullRequestId=42;targetBranch='main'}) -RepositoryPath (Join-Path $root 'nonexistent-fixture-checkout')
        Assert-True (($seen -join ',') -eq 'clone,fetch') 'Named-account clone/fetch missing.'
    }
}

Assert-True ($runner -match 'ArgumentList.Add\(\$ReviewModel\)' -and $runner -match 'Name codexModel') 'Reviewer model must override machine-specific CLI defaults.'
Assert-True ($runner -notmatch 'throw "Codex CLI failed.*stderrTask.Result') 'CLI failures must not persist the echoed review prompt.'
$temporaryRoot = Join-Path ([IO.Path]::GetTempPath()) ('review-monitor-test-' + [guid]::NewGuid().ToString('N'))
try {
    New-Item -ItemType Directory -Force -Path $temporaryRoot | Out-Null
    $contextPath = Join-Path $temporaryRoot 'verified-context.json'
    $priorLocalAppData = $env:LOCALAPPDATA
    try {
        # Use an isolated catalog even on machines that already have project knowledge.
        $env:LOCALAPPDATA = $temporaryRoot
        $catalogRoot=Join-Path $temporaryRoot 'Codex/development-agent-ecosystem/knowledge-catalog'
        $recordDir=Join-Path $catalogRoot 'records'
        New-Item -ItemType Directory -Force $recordDir|Out-Null
        $record=[ordered]@{id='kn-test';projectId='planning-space';knowledgeId='synthetic';version=1;fingerprint=('a'*64);title='Synthetic rule';freshness='unvalidated';updatedAtUtc='2026-01-01T00:00:00Z';status='verified';content='Use this test evidence.';recordPath='records/test.json'}
        [IO.File]::WriteAllText((Join-Path $recordDir 'test.json'),($record | ConvertTo-Json))
        [IO.File]::WriteAllText((Join-Path $catalogRoot 'index.json'),(@{entries=@($record)} | ConvertTo-Json -Depth 6))
        [IO.File]::WriteAllText((Join-Path $catalogRoot 'index.json'),'{"entries":[]}')
        $pack = & $contextPackerPath -RepositoryId 'azure-planningspace-planningspace' -PullRequestId 9999 -SourceCommit 'abcdef0123456789abcdef0123456789abcdef01' -AutoSelectVerified -OutputPath $contextPath -ConfigPath $ConfigPath -CodexHome $CodexHome
        Assert-True ($pack.Status -eq 'no-applicable-knowledge' -and -not (Test-Path $contextPath)) 'Fresh catalog should allow review without inventing evidence.'
        [IO.File]::WriteAllText((Join-Path $catalogRoot 'index.json'),(@{entries=@($record)} | ConvertTo-Json -Depth 6))
        $pack = & $contextPackerPath -RepositoryId 'azure-planningspace-planningspace' -PullRequestId 9999 -SourceCommit 'abcdef0123456789abcdef0123456789abcdef01' -AutoSelectVerified -OutputPath $contextPath -ConfigPath $ConfigPath -CodexHome $CodexHome
        Assert-True ($pack.SourceCount -gt 0) 'Auto-selected context contains no verified knowledge.'
        $validated = & $contextValidatorPath -Path $contextPath -EcosystemRoot $root -ExpectedKey 'azure-devops/azure-planningspace-planningspace/9999'
        Assert-True (@($validated.sources | Where-Object { $_.kind -eq 'catalog-record' }).Count -gt 0) 'Auto-selected context does not preserve verified catalog provenance.'
        $entries=@($record)
        foreach ($id in @('other','exact','same')) {
            $sample=$record | ConvertTo-Json | ConvertFrom-Json
            $sample.knowledgeId=$id
            $sample.id="kn-$id"
            $sample.recordPath="records/$id.json"
            $target=if ($id -eq 'other') {'azure-planningspace-ps-excel-agent'} else {'azure-planningspace-planningspace'}
            $sample|Add-Member -NotePropertyName sourceBindings -NotePropertyValue @(@{repositoryId=$target;path="src/$id.cs"})
            [IO.File]::WriteAllText((Join-Path $catalogRoot $sample.recordPath),($sample|ConvertTo-Json -Depth 6))
            $entries+=$sample
        }
        [IO.File]::WriteAllText((Join-Path $catalogRoot 'index.json'),(@{entries=$entries}|ConvertTo-Json -Depth 6))
        $pack=& $contextPackerPath -RepositoryId 'azure-planningspace-planningspace' -PullRequestId 9999 -SourceCommit 'abcdef0123456789abcdef0123456789abcdef01' -AutoSelectVerified -ChangedFiles 'src\exact.cs' -OutputPath $contextPath -ConfigPath $ConfigPath -CodexHome $CodexHome
        $validated=& $contextValidatorPath -Path $contextPath -EcosystemRoot $root -ExpectedKey 'azure-devops/azure-planningspace-planningspace/9999'
        Assert-True (($validated.sources.knowledgeId -join ',') -eq 'exact,same,synthetic') 'Prefer matching paths, then repository and shared context without unrelated services.'

    }
    finally { $env:LOCALAPPDATA = $priorLocalAppData }
}
finally {
    if (Test-Path -LiteralPath $temporaryRoot) { Remove-Item -LiteralPath $temporaryRoot -Recurse -Force }
}

[pscustomobject]@{ Status='passed'; Checks=@('optional-cli-path','active-review-dashboard-state','verified-project-knowledge-context') }
