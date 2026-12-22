[CmdletBinding()]
param([string] $Root = (Split-Path -Parent $PSScriptRoot))
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $Root 'scripts/AgentEcosystem.psm1') -Force
$config = Get-EcosystemConfig -ConfigPath (Join-Path $Root 'config/agents.json')
$skills = @('architecture-and-pattern-selection','design-patterns','develop-angular','api-and-interface-design','domain-modeling','architecture-decision-records','data-access-and-database-design','messaging-and-reliability','testing-and-observability','numerical-calculation-safety')
foreach ($id in @('requirements_analyst','developer','reviewer','review_verifier')) {
    $agent = @($config.agents | Where-Object { $_.id -eq $id })[0]
    $toml = New-AgentToml -Agent $agent -Config $config
    foreach ($name in $skills) {
        $relative = 'plugins/development-agent-ecosystem/skills/' + $name + '/SKILL.md'
        if (-not @($agent.skillPaths | Where-Object { $_.Replace('\','/').EndsWith($relative) }).Count) { throw "Missing shared skill $name for $id" }
        $resolved = Resolve-EcosystemPath -Value ('${REPO_ROOT}/' + $relative) -Config $config
        # Generation must expose the shared skill to the installed role too.
        if (-not $toml.Contains((ConvertTo-TomlString $resolved))) { throw "Generated role omits $name for $id" }
    }
}
$policyFiles = @{
    principles = Get-Content -LiteralPath (Join-Path $Root 'plugins/development-agent-ecosystem/skills/apply-engineering-principles/SKILL.md') -Raw -Encoding UTF8
    architecture = Get-Content -LiteralPath (Join-Path $Root 'plugins/development-agent-ecosystem/skills/architecture-and-pattern-selection/SKILL.md') -Raw -Encoding UTF8
    patterns = Get-Content -LiteralPath (Join-Path $Root 'plugins/development-agent-ecosystem/skills/design-patterns/SKILL.md') -Raw -Encoding UTF8
    analyst = Get-Content -LiteralPath (Join-Path $Root 'prompts/roles/requirements-analyst.md') -Raw -Encoding UTF8
    developer = Get-Content -LiteralPath (Join-Path $Root 'prompts/roles/developer.md') -Raw -Encoding UTF8
    reviewer = Get-Content -LiteralPath (Join-Path $Root 'prompts/roles/reviewer.md') -Raw -Encoding UTF8
    verifier = Get-Content -LiteralPath (Join-Path $Root 'prompts/roles/review-verifier.md') -Raw -Encoding UTF8
    implementation = Get-Content -LiteralPath (Join-Path $Root 'plugins/development-agent-ecosystem/skills/implement-approved-plan/SKILL.md') -Raw -Encoding UTF8
}
foreach ($content in @($policyFiles.principles, $policyFiles.architecture, $policyFiles.patterns)) {
    if ($content -notmatch 'suitable analogous first-party code' -or $content -notmatch 'no suitable analogue') { throw 'Repository-native analogy guidance is missing a concrete analogue-or-fallback rule.' }
}
if ($policyFiles.principles -notmatch 'Identity-scoped state and delegated reads' -or $policyFiles.principles -notmatch 'Aggregate diagnostic and operational data' -or $policyFiles.principles -notmatch 'External resource, polling, and delivery contracts' -or $policyFiles.principles -notmatch 'Customer-data capture and consent' -or $policyFiles.principles -notmatch 'independently authorized, tenant-bound consent grant' -or $policyFiles.principles -notmatch 'production code must never create a fake grant' -or $policyFiles.principles -notmatch 'one escaped path or URI segment' -or $policyFiles.principles -notmatch 'Set a controllable clock before constructing expiring fixtures') { throw 'Global engineering checks omit required isolation, resource, consent, timing, or delivery evidence.' }
$dotnetSkill = Get-Content -LiteralPath (Join-Path $Root 'plugins/development-agent-ecosystem/skills/develop-dotnet/SKILL.md') -Raw -Encoding UTF8
$reviewSkill = Get-Content -LiteralPath (Join-Path $Root 'plugins/development-agent-ecosystem/skills/review-against-requirements/SKILL.md') -Raw -Encoding UTF8
$verifierSkill = Get-Content -LiteralPath (Join-Path $Root 'plugins/development-agent-ecosystem/skills/verify-review-findings/SKILL.md') -Raw -Encoding UTF8
if ($dotnetSkill -notmatch 'tenant-bound consent grant' -or $dotnetSkill -notmatch 'atomic' -or $reviewSkill -notmatch 'documentation or PR-only claim' -or $reviewSkill -notmatch 'value-free audit evidence' -or $verifierSkill -notmatch 'logging-only assertion' -or $verifierSkill -notmatch 'production fake-grant path' -or $dotnetSkill -notmatch 'selected runtime output' -or $reviewSkill -notmatch 'real CI execution' -or $verifierSkill -notmatch 'traversal or separator input') { throw 'Development, review, and verification skills do not carry the required consent, resource, and delivery checks to the active roles.' }
foreach ($content in @($policyFiles.analyst, $policyFiles.developer, $policyFiles.implementation)) {
    if ($content -notmatch 'apply-engineering-principles, architecture-and-pattern-selection and design-patterns' -or $content -notmatch 'direct/simple' -or $content -notmatch 'no named pattern') { throw 'Analysis and implementation guidance does not require proportional use of all three engineering skills.' }
}
if ($policyFiles.principles -notmatch 'Explicit requirements, security, correctness, ownership and compatibility constraints prevail' -or $policyFiles.analyst -notmatch 'Do not add a routine approval gate' -or $policyFiles.developer -notmatch 'Do not add a routine approval gate') { throw 'Repository-native policy must preserve higher-priority constraints and simple-work autonomy.' }
foreach ($content in @($policyFiles.principles, $policyFiles.architecture, $policyFiles.patterns, $policyFiles.analyst, $policyFiles.developer, $policyFiles.implementation)) {
    if ($content -notmatch 'Open-AgentQuestion\.ps1' -or $content -notmatch 'complex-design|complex under|materially complex' -or $content -notmatch 'simple option') { throw 'Complex-design guidance must use the existing scoped human-input gate and present the simple option.' }
}
if ($policyFiles.principles -notmatch 'Do not require approval for a direct/simple' -or $policyFiles.reviewer -notmatch 'scoped human decision' -or $policyFiles.verifier -notmatch 'resolved `Open-AgentQuestion\.ps1` evidence') { throw 'Complex-design policy must retain simple-work autonomy and Reviewer/Verifier evidence.' }
# Check the actual distributed skills, including independent standalone copies.
$workChecks = [ordered]@{
    'apply-engineering-principles' = @('Input-driven resource exhaustion', 'Bound total work and memory', 'finite stop')
    'api-and-interface-design' = @('total request budget', 'direct library callers')
    'develop-dotnet' = @('default(T)', 'widen before multiplying', 'derived range', 'signed minima')
    'develop-javascript-typescript' = @('Number.isSafeInteger', 'before creating promises')
    'testing-and-observability' = @('combined budget', 'worst accepted cost', 'independent reference')
    'numerical-calculation-safety' = @('cumulative budget', 'signed exponent', 'higher-precision reference', 'zero call count')
    'review-against-requirements' = @('each affected caller', 'combined worst case')
    'verify-review-findings' = @('independently derive', 'different path or combination', 'rejection precedes costly work')
}
foreach ($skill in $workChecks.Keys) {
    $directories = @('plugins/development-agent-ecosystem/skills')
    if ($skill -ne 'review-against-requirements') { $directories += '.github/skills' }
    foreach ($directory in $directories) {
        $path = Join-Path $Root "$directory/$skill/SKILL.md"
        $content = Get-Content -LiteralPath $path -Raw -Encoding UTF8
        foreach ($check in $workChecks[$skill]) {
            if ($content -notmatch [regex]::Escape($check)) { throw "Missing resource check '$check' in $path" }
        }
    }
}
$practiceManifest = Get-Content -LiteralPath (Join-Path $Root 'plugins/development-agent-ecosystem/practice-bundle.json') -Raw -Encoding UTF8 | ConvertFrom-Json
foreach ($asset in @($practiceManifest.assets)) {
    $assetPath = Join-Path $Root ([string]$asset.path)
    if ((Get-FileHash -LiteralPath $assetPath -Algorithm SHA256).Hash.ToLowerInvariant() -cne [string]$asset.sha256) { throw "Pinned practice asset changed: $($asset.path)" }
}
$fixture = Join-Path $Root ('.test-output/project-skill-selection-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $fixture -Force | Out-Null
try {
    foreach ($projectId in @('a','b')) {
        $path = Join-Path $fixture ($projectId + '/skills/' + $projectId + '-domain/SKILL.md')
        Write-Utf8NoBom -Path $path -Content ("---`nname: " + $projectId + "-domain`ndescription: Synthetic local domain.`n---`n")
    }
    $fixtureConfig = $config | ConvertTo-Json -Depth 100 | ConvertFrom-Json
    $fixtureConfig.projects = @(
        [pscustomobject]@{id='a';enabled=$true;repositoryIds=@('repo-a');domainKnowledgeRoot=(Join-Path $fixture 'a')},
        [pscustomobject]@{id='b';enabled=$true;repositoryIds=@('repo-b');domainKnowledgeRoot=(Join-Path $fixture 'b')}
    )
    $resolver = Join-Path $Root 'scripts/Get-ProjectSkillPaths.ps1'
    $selected = @(& $resolver -Config $fixtureConfig -AgentId reviewer -RepositoryIds repo-a)
    if ($selected.Count -ne 1 -or $selected[0] -notlike '*a-domain*') { throw 'Local domain selection crossed repository boundaries.' }
    if (@(& $resolver -Config $fixtureConfig -AgentId reviewer -RepositoryIds missing).Count) { throw 'Unknown repositories received local skills.' }
    if (@(& $resolver -Config $fixtureConfig -AgentId pipeline_monitor -AllProjects).Count) { throw 'Unrelated role received domain skills.' }
    if (@(& $resolver -Config $fixtureConfig -AgentId requirements_analyst -AllProjects).Count -ne 2) { throw 'Local role installation omitted project skills.' }
    $fixtureConfig.projects[1].enabled = $false
    if (@(& $resolver -Config $fixtureConfig -AgentId developer -AllProjects).Count -ne 1) { throw 'Disabled project skills were exposed.' }
    # Exercise the real context issuer, including deterministic reuse and local
    # source changes. No product checkout or model is launched.
    # The operator can have just one project. The two-project isolation test
    # needs its own repository bindings regardless of the active profile.
    $contextConfig = Get-Content -LiteralPath (Join-Path $Root 'config/agents.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $contextConfig.runtime.stateRoot = Join-Path $fixture 'state'
    $contextConfig.taskSources = @()
    $contextConfig.knowledge.seedSources = @()
    $contextConfig.pipeline.repositories = @()
    $localRepo = $contextConfig.repositories | Where-Object provider -eq 'local-git' | Select-Object -First 1
    $contextConfig.repositories = @(foreach ($key in 'a','b') {
        $repo = $localRepo | ConvertTo-Json -Depth 20 | ConvertFrom-Json
        $repo.id = $repo.repository = "repo-$key"
        $repo.url = Join-Path $fixture "repo-$key.git"
        $repo.localWorkspace = Join-Path $fixture "checkout-$key"
        $repo
    })
    $contextConfig.projects = @(foreach ($key in 'a','b') {
        [pscustomobject]@{id=$key;name="Project $key";enabled=$true;repositoryIds=@("repo-$key");domainKnowledgeRoot=(Join-Path $fixture $key)}
    })
    $contextConfigPath = Join-Path $fixture 'agents.json'
    Write-Utf8NoBom -Path $contextConfigPath -Content ($contextConfig | ConvertTo-Json -Depth 100)
    Write-Utf8NoBom -Path (Join-Path $fixture 'agents.local.json') -Content 'Invalid adjacent local file must not override an explicit fixture.'
    if ((Resolve-EcosystemConfigPath -ConfigPath $contextConfigPath) -ne [IO.Path]::GetFullPath($contextConfigPath)) { throw 'Explicit configuration was silently replaced.' }
    $taskId = 'project-skills-' + [guid]::NewGuid().ToString('N')
    $task = & (Join-Path $Root 'scripts/New-AgentTask.ps1') -TaskId $taskId -TaskSelector synthetic-project-skills -Mode manual -RepositoryIds repo-a -ConfigPath $contextConfigPath
    & (Join-Path $Root 'scripts/Update-AgentContextPack.ps1') -TaskId $taskId -RecipientAgentId requirements_analyst -ConfigPath $contextConfigPath | Out-Null
    $packPath = Join-Path $task.TaskRoot 'context-pack.json'
    $pack = Get-Content -LiteralPath $packPath -Raw | ConvertFrom-Json
    $localSources = @($pack.sources | Where-Object { $_.reason -like 'Local project skill matched*' })
    if ($localSources.Count -ne 1 -or $localSources[0].location -notlike '*a-domain*' -or 'a-domain' -notin @($pack.engineeringGuidance.selectedSkills) -or 'b-domain' -in @($pack.engineeringGuidance.selectedSkills)) { throw 'Context issuer mixed local project skills.' }
    $firstHash = Get-EcosystemFileSha256 -Path $packPath
    & (Join-Path $Root 'scripts/Update-AgentContextPack.ps1') -TaskId $taskId -RecipientAgentId requirements_analyst -ConfigPath $contextConfigPath | Out-Null
    if ((Get-EcosystemFileSha256 -Path $packPath) -ne $firstHash) { throw 'Unchanged project context was not reused.' }
    # Existing task packs may still carry file pointers from earlier roles.
    $legacy = @{kind='knowledge';location='legacy/standards.md';revision='previous';reason='Previous file guidance'}
    $reference = @{kind='knowledge';location=('entry/kn-' + 'a'*24);revision='current';reason='Relevant rule'}
    $pack.sources += @($legacy,$reference)
    $pack.acceptedKnowledge = @($legacy,$reference)
    Write-Utf8NoBom -Path $packPath -Content ($pack | ConvertTo-Json -Depth 30)
    & (Join-Path $Root 'scripts/Update-AgentContextPack.ps1') -TaskId $taskId -RecipientAgentId requirements_analyst -ConfigPath $contextConfigPath | Out-Null
    $reissued = Get-Content -LiteralPath $packPath -Raw | ConvertFrom-Json
    if ($legacy.location -in $reissued.sources.location -or $reference.location -notin $reissued.sources.location -or
        $reissued.acceptedKnowledge.Count -ne 1 -or $reissued.acceptedKnowledge[0].location -ne $reference.location) {
        throw 'Context reissue must remove legacy knowledge paths and retain MCP entry references.'
    }
    $firstHash = Get-EcosystemFileSha256 -Path $packPath
    $localPath = Join-Path $fixture 'a/skills/a-domain/SKILL.md'
    Write-Utf8NoBom -Path $localPath -Content ((Get-Content -LiteralPath $localPath -Raw) + 'Updated verified synthetic rule.')
    & (Join-Path $Root 'scripts/Update-AgentContextPack.ps1') -TaskId $taskId -RecipientAgentId requirements_analyst -ConfigPath $contextConfigPath | Out-Null
    $changedPack = Get-Content -LiteralPath $packPath -Raw | ConvertFrom-Json
    $changedSource = @($changedPack.sources | Where-Object { $_.reason -like 'Local project skill matched*' })[0]
    if ($changedSource.revision -eq $localSources[0].revision -or $changedSource.revision -ne (Get-EcosystemFileSha256 -Path $localPath)) { throw 'Changed local rule did not invalidate its context fingerprint.' }
    $publicationRoot = Join-Path $fixture 'publication'
    New-Item -ItemType Directory -Path $publicationRoot -Force | Out-Null
    & git -C $publicationRoot init --quiet
    if ($LASTEXITCODE -ne 0) { throw 'Cannot initialize publication test.' }
    $privateFile = Join-Path $publicationRoot 'knowledge/managed/projects/synthetic/skills/domain/SKILL.md'
    Write-Utf8NoBom -Path $privateFile -Content 'synthetic private knowledge'
    & git -C $publicationRoot add -- knowledge
    if ($LASTEXITCODE -ne 0) { throw 'Cannot stage negative fixture.' }
    $rejected = $false
    try { & (Join-Path $Root 'scripts/Test-PublicationBoundary.ps1') -Root $publicationRoot | Out-Null } catch { $rejected = $_.Exception.Message -like 'Publication tree contains*' }
    if (-not $rejected) { throw 'Publication guard accepted private staged knowledge.' }
    & git -C $publicationRoot -c user.name=Fixture -c user.email=fixture@example.invalid commit --quiet -m synthetic-private-history
    if ($LASTEXITCODE -ne 0) { throw 'Cannot commit negative history fixture.' }
    & git -C $publicationRoot rm -r --cached --quiet knowledge
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $privateFile)) { throw 'Untracking did not preserve local knowledge.' }
    & (Join-Path $Root 'scripts/Test-PublicationBoundary.ps1') -Root $publicationRoot | Out-Null
    & git -C $publicationRoot -c user.name=Fixture -c user.email=fixture@example.invalid commit --quiet -m synthetic-current-tree-clean
    if ($LASTEXITCODE -ne 0) { throw 'Cannot commit clean-tip fixture.' }
    $historyRejected = $false
    try { & (Join-Path $Root 'scripts/Test-PublicationBoundary.ps1') -Root $publicationRoot -Revision HEAD -History | Out-Null } catch { $historyRejected = $_.Exception.Message -like 'Publication tree contains*' }
    if (-not $historyRejected) { throw 'A clean tip with private ancestors passed the history guard.' }
} finally {
    if ([IO.Path]::GetFullPath($fixture).StartsWith([IO.Path]::GetFullPath((Join-Path $Root '.test-output')) + [IO.Path]::DirectorySeparatorChar)) { Remove-Item -LiteralPath $fixture -Recurse -Force }
}
[pscustomobject]@{Passed=$true;SharedSkills=$skills.Count;Roles=4;ProjectIsolation=$true;PublicationNegativeControl=$true}
