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
Assert-True ($runner.Contains('$startInfo.StandardInputEncoding = [Text.UTF8Encoding]::new($false)')) 'Review prompt must be UTF-8 without a BOM on OEM code pages.'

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
$probeShell=(Get-Command pwsh.exe -CommandType Application | Select-Object -First 1).Source
$probeScript='[Console]::Error.WriteLine("WARNING: synthetic CLI message"); [Console]::Out.WriteLine(''{"ok":true}'')'
$probeResponse=Invoke-AgentJson -FilePath $probeShell -Arguments @('-NoProfile','-NonInteractive','-EncodedCommand',[Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($probeScript)))
Assert-True ($probeResponse.ok -eq $true) 'Native stderr contaminated the review JSON response.'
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
    $fixture = Join-Path $PSScriptRoot 'New-ReviewVaultFixture.ps1'
    $fixtureArgs = @{Root=$temporaryRoot;ConfigPath=$ConfigPath;CodexHome=$CodexHome}
    $empty = & $fixture @fixtureArgs -EntryNames @()
    $packArgs = @{
        RepositoryId='azure-planningspace-planningspace';PullRequestId=9999;SourceCommit='abcdef0123456789abcdef0123456789abcdef01'
        AutoSelectVerified=$true;OutputPath=$contextPath;ConfigPath=$empty.ConfigPath;CodexHome=$CodexHome
    }
    $validatorArgs = @{Path=$contextPath;EcosystemRoot=$temporaryRoot;ExpectedKey='azure-devops/azure-planningspace-planningspace/9999'}
    $pack = & $contextPackerPath @packArgs
    Assert-True ($pack.Status -eq 'no-applicable-knowledge' -and -not (Test-Path $contextPath)) 'Fresh catalog should allow review without inventing evidence.'
    $data = & $fixture @fixtureArgs -EntryNames @('synthetic','other','exact','same')
    $pack = & $contextPackerPath @packArgs -ChangedFiles 'src\exact.cs'
    Assert-True ($pack.SourceCount -eq 3) 'Auto-selected context contains the wrong number of verified records.'
    Assert-True ((Get-Content $contextPath -Raw) -notmatch 'Use this test evidence') 'Review packs must not cache reusable copies of knowledge.'
    [IO.File]::WriteAllText((Join-Path $data.StateRoot 'knowledge-catalog/records/exact.json'),'legacy fallback must never be used')
    $validated = & $contextValidatorPath @validatorArgs
    Assert-True (($validated.sources.knowledgeId -join ',') -eq 'exact,same,synthetic') 'Prefer matching paths, then repository and shared context without unrelated services.'
    Assert-True ($validated.sources[0].kind -eq 'mcp-obsidian' -and $validated.content -match 'Use this test evidence for exact') 'Validated evidence must come from the MCP vault reader.'
    $note = Join-Path $data.StateRoot "obsidian/Agent Knowledge/Published/Catalog/$($data.Entries[2].id).md"
    [IO.File]::AppendAllText($note, 'tampered')
    $rejected = $false
    try { & $contextValidatorPath @validatorArgs | Out-Null } catch { $rejected = $_.Exception.Message -match 'revision changed|hash mismatch' }
    Assert-True $rejected 'Changed notes must invalidate earlier review packs.'
}
finally {
    if (Test-Path -LiteralPath $temporaryRoot) { Remove-Item -LiteralPath $temporaryRoot -Recurse -Force }
}

[pscustomobject]@{ Status='passed'; Checks=@('optional-cli-path','active-review-dashboard-state','verified-project-knowledge-context') }
