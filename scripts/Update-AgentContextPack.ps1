[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9._-]+$')][string] $TaskId,
    [Parameter(Mandatory)][ValidatePattern('^[a-z][a-z0-9_]*$')][string] $RecipientAgentId,
    [string[]] $ArtifactNames = @(),
    [ValidatePattern('^[A-Za-z0-9._-]{12,128}$')][string] $AttemptId,
    [string] $RunId,
    [string] $LeaseId,
    [string] $ConfigPath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'config\agents.json'),
    [string] $CodexHome
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'AgentEcosystem.psm1') -Force
$config = Get-EcosystemConfig -ConfigPath $ConfigPath -CodexHome $CodexHome
$agent = @($config.agents | Where-Object { [string]$_.id -eq $RecipientAgentId }) | Select-Object -First 1
if (-not $agent) { throw "Unknown context-pack recipient '$RecipientAgentId'." }
$stateRoot = Get-EcosystemStateRoot -Config $config -CodexHome $CodexHome
$taskRoot = Join-Path $stateRoot "tasks\$TaskId"
$taskPath = Join-Path $taskRoot 'task.json'
if (-not (Test-Path -LiteralPath $taskPath -PathType Leaf)) { throw "Task '$TaskId' was not found." }

$contextPath = Join-Path $taskRoot 'context-pack.json'
$knowledgeUsageWriter = Join-Path $PSScriptRoot 'Write-KnowledgeAccessMetric.ps1'
$contextPackId = if (Test-Path -LiteralPath $contextPath -PathType Leaf) { Get-EcosystemFileSha256 -Path $contextPath } else { $null }

function Write-KnowledgeUsage {
    param(
        [Parameter(Mandatory)][ValidateSet('skill','knowledge','repository-map','artifact','context-pack')][string] $SourceKind,
        [Parameter(Mandatory)][ValidateSet('selected','read','used','reused','rebuilt','full-scan','fallback')][string] $AccessMode,
        [Parameter(Mandatory)][string] $SourceId,
        [string] $SourceLocation,
        [string] $SourceRevision,
        [string] $RepositoryId,
        [bool] $CacheHit = $false,
        [ValidateSet('observed','declared','verified')][string] $EvidenceKind = 'observed',
        [string] $Detail
    )
    & $knowledgeUsageWriter -TaskRoot $taskRoot -TaskId $TaskId -AttemptId $AttemptId -RunId $RunId -LeaseId $LeaseId -AgentId $RecipientAgentId -SourceKind $SourceKind -AccessMode $AccessMode -SourceId $SourceId -SourceLocation $SourceLocation -SourceRevision $SourceRevision -ContextPackId $contextPackId -RepositoryId $RepositoryId -CacheHit:$CacheHit -EvidenceKind $EvidenceKind -Detail $Detail | Out-Null
}
$existing = $null
if (Test-Path -LiteralPath $contextPath -PathType Leaf) {
    try { $existing = Get-Content -LiteralPath $contextPath -Raw -Encoding UTF8 | ConvertFrom-Json }
    catch { $existing = $null }
}
$existingSummaries = @{}
if ($existing -and $existing.PSObject.Properties['artifactSummaries']) {
    foreach ($item in @($existing.artifactSummaries)) {
        if ($item.PSObject.Properties['name'] -and $item.PSObject.Properties['sha256']) {
            $existingSummaries[[string]$item.name] = $item
        }
    }
}

$selectedSkills = [Collections.Generic.List[string]]::new()
$sharedSkillSources = [Collections.Generic.List[object]]::new()
foreach ($skillPath in @($agent.skillPaths)) {
    $normalized = ([string]$skillPath).Replace('/', '\')
    $skillName = Split-Path -Leaf (Split-Path -Parent $normalized)
    if ($skillName -and -not $selectedSkills.Contains($skillName)) { $selectedSkills.Add($skillName) }
    $resolvedSkill = Resolve-EcosystemPath -Value ([string]$skillPath) -Config $config -CodexHome $CodexHome
    $sharedSkillSources.Add([ordered]@{kind='knowledge'; location=$resolvedSkill; revision=(Get-EcosystemFileSha256 -Path $resolvedSkill); reason='Configured shared skill; read only when relevant to this task.'})
    Write-KnowledgeUsage -SourceKind skill -AccessMode selected -SourceId $skillName -SourceLocation $resolvedSkill -SourceRevision (Get-EcosystemFileSha256 -Path $resolvedSkill) -Detail 'Configured shared skill selected for the context pack.'
}
$taskDocument = Get-Content -LiteralPath $taskPath -Raw -Encoding UTF8 | ConvertFrom-Json
$repositoryIds = if ($taskDocument.PSObject.Properties['repositoryIds']) { @($taskDocument.repositoryIds) } elseif ($taskDocument.PSObject.Properties['repositoryId']) { @($taskDocument.repositoryId) } else { @() }
$projectSkillSources = @(& (Join-Path $PSScriptRoot 'Get-ProjectSkillPaths.ps1') -Config $config -AgentId $RecipientAgentId -RepositoryIds $repositoryIds -CodexHome $CodexHome | ForEach-Object {
    $skillName = Split-Path -Leaf (Split-Path -Parent $_)
    if (-not $selectedSkills.Contains($skillName)) { $selectedSkills.Add($skillName) }
    [ordered]@{kind='knowledge'; location=[string]$_; revision=(Get-EcosystemFileSha256 -Path $_); reason='Local project skill matched to task repository scope; apply only its stated repository boundary.'}
    Write-KnowledgeUsage -SourceKind skill -AccessMode selected -SourceId $skillName -SourceLocation ([string]$_) -SourceRevision (Get-EcosystemFileSha256 -Path $_) -RepositoryId ($repositoryIds -join ',') -Detail 'Repository-scoped skill selected for the context pack.'
})
if (-not $selectedSkills.Count) { $selectedSkills.Add([string]$agent.id) }

$artifactSummaries = [Collections.Generic.List[object]]::new()
$artifactSources = [Collections.Generic.List[object]]::new()
foreach ($nameValue in @($ArtifactNames | Select-Object -Unique)) {
    $name = [string]$nameValue
    if ([string]::IsNullOrWhiteSpace($name)) { continue }
    if ([IO.Path]::GetFileName($name) -ne $name) { throw "Context artifact must be a direct task artifact: $name" }
    # context-pack.json is the envelope being written below, not an immutable
    # input artifact.  Including it would put an earlier checksum of this file
    # inside its next revision, which makes the recipient's pre-session
    # integrity validation fail before the provider can start.
    if ($name -eq 'context-pack.json') { continue }
    $path = Join-Path $taskRoot $name
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Context artifact '$name' is missing." }
    $file = Get-Item -LiteralPath $path
    $sha256 = Get-EcosystemFileSha256 -Path $path
    $priorSummary = if ($existingSummaries.ContainsKey($name) -and [string]$existingSummaries[$name].sha256 -eq $sha256) { $existingSummaries[$name] } else { $null }
    if ($priorSummary) {
        $summary = [string]$priorSummary.summary
        $updatedAtUtc = if ($priorSummary.updatedAtUtc -is [DateTime]) { ([DateTime]$priorSummary.updatedAtUtc).ToUniversalTime().ToString('o') } else { [string]$priorSummary.updatedAtUtc }
    }
    else {
        $summary = ''
        if ([IO.Path]::GetExtension($name).Equals('.json', [StringComparison]::OrdinalIgnoreCase)) {
            try {
                $document = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
                foreach ($propertyName in @('summary','objective','description','rootCause','nextAction')) {
                    if ($document.PSObject.Properties[$propertyName] -and -not [string]::IsNullOrWhiteSpace([string]$document.$propertyName)) {
                        $summary = [string]$document.$propertyName
                        break
                    }
                }
            }
            catch { throw "Context artifact '$name' is not valid JSON: $($_.Exception.Message)" }
        }
        if ([string]::IsNullOrWhiteSpace($summary)) { $summary = "Stable task artifact '$name' ($($file.Length) bytes)." }
        if ($summary.Length -gt 1000) { $summary = $summary.Substring(0, 1000) }
        $updatedAtUtc = $file.LastWriteTimeUtc.ToString('o')
    }
    $artifactSummaries.Add([pscustomobject][ordered]@{
        name = $name
        sha256 = $sha256
        summary = $summary
        updatedAtUtc = $updatedAtUtc
    })
    Write-KnowledgeUsage -SourceKind artifact -AccessMode $(if ($priorSummary) { 'reused' } else { 'read' }) -SourceId $name -SourceLocation $path -SourceRevision $sha256 -CacheHit:([bool]$priorSummary) -Detail $(if ($priorSummary) { 'Reused unchanged artifact summary.' } else { 'Read artifact to create a stable summary.' })
    $artifactSources.Add([pscustomobject][ordered]@{
        kind = 'history'
        location = $path
        revision = $sha256
        reason = "Stable artifact supplied to '$RecipientAgentId' without reopening unchanged content."
    })
}

$taskView = & (Join-Path $PSScriptRoot 'Get-AgentTasks.ps1') -TaskId $TaskId -ConfigPath $ConfigPath -CodexHome $CodexHome
$ledgerOpenQuestions = @($taskView.Tasks[0].openQuestions | ForEach-Object {
    if ($_.PSObject.Properties['question']) { [string]$_.question } elseif ($_.PSObject.Properties['summary']) { [string]$_.summary }
} | Where-Object { $_ })
$analysisOpenQuestions = [Collections.Generic.List[string]]::new()
$analysisHeldScope = [Collections.Generic.List[string]]::new()
$requirementsAnalysisPath = Join-Path $taskRoot 'requirements-analysis.json'
$analysisScopeIds = @()
if (Test-Path -LiteralPath $requirementsAnalysisPath -PathType Leaf) {
    try { $requirementsAnalysis = Get-Content -LiteralPath $requirementsAnalysisPath -Raw -Encoding UTF8 | ConvertFrom-Json }
    catch { throw "Requirements analysis context source is not valid JSON: $($_.Exception.Message)" }
    $analysisScopeIds = @(@($requirementsAnalysis.requirements | ForEach-Object { [string]$_.id }) + @($requirementsAnalysis.plan | ForEach-Object { [string]$_.id }) | Where-Object { $_ } | Select-Object -Unique)
    foreach ($requirement in @($requirementsAnalysis.requirements | Where-Object { [string]$_.status -eq 'held' })) {
        $id = [string]$requirement.id
        $text = if ($requirement.PSObject.Properties['text']) { [string]$requirement.text } else { '' }
        if ($id) {
            $heldRequirement = if ($text) { "${id}: $text" } else { $id }
            $analysisHeldScope.Add($heldRequirement)
        }
    }
    foreach ($planItem in @($requirementsAnalysis.plan | Where-Object { [string]$_.status -eq 'held' })) {
        $id = [string]$planItem.id
        if ($id) {
            $requirementIds = @($planItem.requirementIds | ForEach-Object { [string]$_ } | Where-Object { $_ })
            $heldPlan = if ($requirementIds.Count) { "$id (requirements: $($requirementIds -join ', '))" } else { $id }
            $analysisHeldScope.Add($heldPlan)
        }
    }
    foreach ($question in @($requirementsAnalysis.questions | Where-Object { [string]$_.status -eq 'open' })) {
        $id = [string]$question.id
        $text = [string]$question.question
        if ($id -and $text) { $analysisOpenQuestions.Add("${id}: $text") }
    }
}
$openQuestions = @($ledgerOpenQuestions + @($analysisOpenQuestions) | Select-Object -Unique)
$existingHeldScope = if ($existing -and $existing.PSObject.Properties['heldScope']) { @($existing.heldScope | ForEach-Object { [string]$_ }) } else { @() }
$manualHeldScope = @($existingHeldScope | Where-Object {
    $scopeIdMatch = [regex]::Match([string]$_, '^(?<id>[^:\s(]+)(?::|\s+\(|$)')
    -not $scopeIdMatch.Success -or $scopeIdMatch.Groups['id'].Value -notin $analysisScopeIds
})
$heldScope = @($manualHeldScope + @($analysisHeldScope) | Select-Object -Unique)
$detectedStack = if ($existing -and $existing.PSObject.Properties['engineeringGuidance']) { @($existing.engineeringGuidance.detectedStack | ForEach-Object { [string]$_ }) } else { @() }
# Do not propagate legacy filesystem pointers on resume. Skills are reselected
# below and account for their own project and role boundaries.
$acceptedKnowledge = @(if ($existing -and $existing.PSObject.Properties['acceptedKnowledge']) {
    $existing.acceptedKnowledge | Where-Object { $_ -and ($_.kind -ne 'knowledge' -or $_.location -cmatch '^entry/kn-[a-f0-9]{24}$') }
})
$preservedSources = @(if ($existing -and $existing.PSObject.Properties['sources']) {
    $existing.sources | Where-Object { $_ -and $_.kind -eq 'knowledge' -and $_.location -cmatch '^entry/kn-[a-f0-9]{24}$' }
})
$repositoryMaps = [Collections.Generic.List[object]]::new()
$repositoryMapSources = [Collections.Generic.List[object]]::new()
$repositoryMapRoot = Join-Path $stateRoot 'repository-maps'
try {
    $taskWorkspaces = @(& (Join-Path $PSScriptRoot 'Resolve-TaskWorkspace.ps1') -TaskId $TaskId -AllowReleased -ConfigPath $ConfigPath -CodexHome $CodexHome)
}
catch {
    $taskWorkspaces = @()
}
$graphMaps = [Collections.Generic.List[object]]::new()
$canPreview = $RunId -and $LeaseId -and $RecipientAgentId -in @('requirements_analyst','developer','reviewer','review_verifier','knowledge_keeper')
if ($taskWorkspaces.Count -and $RunId -and $LeaseId) {
    . (Join-Path $PSScriptRoot 'TaskCodeGraphScope.ps1')
    $null = Assert-TaskCodeGraphScope -Config $config -TaskRoot $taskRoot -Workspaces $taskWorkspaces -RunId $RunId -LeaseId $LeaseId -CodexHome $CodexHome
}
foreach ($taskWorkspace in $taskWorkspaces) {
    $repositoryId = [string]$taskWorkspace.RepositoryId
    $workspacePath = [string]$taskWorkspace.Path
    if (-not $repositoryId -or -not $workspacePath -or -not (Test-Path -LiteralPath $workspacePath -PathType Container)) { continue }
    $mapResult = & (Join-Path $PSScriptRoot 'Update-RepositoryKnowledgeMap.ps1') -RepositoryId $repositoryId -Workspace $workspacePath -OutputRoot $repositoryMapRoot
    $map = Get-Content -LiteralPath $mapResult.MapPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $mapSha = Get-EcosystemFileSha256 -Path $mapResult.MapPath
    $mapEntry = [ordered]@{
        repositoryId = $repositoryId
        path = [string]$mapResult.MapPath
        sha256 = $mapSha
        revision = [string]$map.revision
        sourceFingerprint = [string]$map.sourceFingerprint
        fileCount = [int]$map.summary.fileCount
        componentCount = [int]$map.summary.componentCount
        recommendedStart = @($map.recommendedStart | ForEach-Object { [string]$_ })
    }
    $graphMaps.Add($mapResult)
    $repositoryMaps.Add($mapEntry)
    Write-KnowledgeUsage -SourceKind repository-map -AccessMode $(if ($mapResult.Reused) { 'reused' } else { 'rebuilt' }) -SourceId $repositoryId -SourceLocation ([string]$mapResult.MapPath) -SourceRevision ([string]$map.sourceFingerprint) -RepositoryId $repositoryId -CacheHit:([bool]$mapResult.Reused) -Detail $(if ($mapResult.Reused) { 'Content-addressed repository map reused without rebuilding the index.' } else { 'Repository map built for a new revision or dirty-state fingerprint.' })
    $repositoryMapSources.Add([ordered]@{
        kind = 'code'
        location = [string]$mapResult.MapPath
        revision = $mapSha
        reason = "Revision-bound repository graph for targeted discovery in '$repositoryId'."
    })
}

# Keep code discovery separate from the durable, audited map. Use only inputs
# already visible to this recipient. Cache state must not change pack identity.
if ($canPreview -and $graphMaps.Count) {
    try {
        $hints = @([string]$taskDocument.selector)
        if ($taskDocument.PSObject.Properties['taskName']) { $hints += [string]$taskDocument.taskName }
        $hints += @($artifactSummaries | Where-Object {
            $RecipientAgentId -ne 'reviewer' -or $_.name -ne 'review-verification.json'
        } | ForEach-Object { $_.summary })
        $hint = $hints -join ' '
        $graphArgs = @{
            Workspaces=$taskWorkspaces; Maps=$graphMaps.ToArray(); Config=$config; CodexHome=$CodexHome; TaskRoot=$taskRoot; RunId=$RunId; LeaseId=$LeaseId
            Mode='preview'; ProjectScope=$true; Query=$hint.Substring(0,[Math]::Min(4096,$hint.Length)); Limit=3
            Depth=2
        }
        $graph = & (Join-Path $PSScriptRoot 'Invoke-RepositoryCodeGraph.ps1') @graphArgs
        foreach ($entry in $repositoryMaps) {
            $summary = @($graph.previews | Where-Object repositoryId -CEQ $entry.repositoryId)
            if ($summary.Count -ne 1) { throw 'Missing repository code graph preview.' }
            $entry.codeGraph = $summary[0] | Select-Object status,files,symbols,edges,skipped,ambiguous,matches,dependencies,dependents,tests,truncated
        }
        $repositoryMaps[0].codeGraph | Add-Member -NotePropertyName projectSources -NotePropertyValue @($graph.sources)
    } catch {
        # A missing optional index cannot stop delivery or grant a broader search.
        foreach ($entry in $repositoryMaps) { $entry.codeGraph = [ordered]@{ status='unavailable' } }
    }
}

$pack = [ordered]@{
    taskId = $TaskId
    recipient = $RecipientAgentId
    createdAtUtc = [DateTime]::UtcNow.ToString('o')
    sources = @($preservedSources) + @($sharedSkillSources) + @($projectSkillSources) + @($repositoryMapSources) + @($artifactSources)
    acceptedKnowledge = @($acceptedKnowledge)
    artifactSummaries = @($artifactSummaries)
    repositoryMaps = @($repositoryMaps)
    engineeringGuidance = [ordered]@{
        detectedStack = @($detectedStack)
        selectedSkills = @($selectedSkills)
        reason = "Configured skills for '$RecipientAgentId'; the trusted host did not infer additional stack knowledge."
    }
    openQuestions = @($openQuestions)
    heldScope = @($heldScope)
}

function ConvertTo-ContextPackIdentityJson {
    param([Parameter(Mandatory)] $Value)

    ([ordered]@{
        taskId = [string]$Value.taskId
        recipient = [string]$Value.recipient
        sources = @($Value.sources)
        acceptedKnowledge = @($Value.acceptedKnowledge)
        artifactSummaries = @($Value.artifactSummaries | ForEach-Object {
            [ordered]@{ name=[string]$_.name; sha256=[string]$_.sha256; summary=[string]$_.summary }
        })
        repositoryMaps = @($Value.repositoryMaps | ForEach-Object {
            $entry = [ordered]@{ repositoryId=[string]$_.repositoryId; sha256=[string]$_.sha256; revision=[string]$_.revision; sourceFingerprint=[string]$_.sourceFingerprint; recommendedStart=@($_.recommendedStart) }
            if ($_ -is [Collections.IDictionary] -and $_.Contains('codeGraph') -or $_.PSObject.Properties['codeGraph']) { $entry.codeGraph = $_.codeGraph }
            $entry
        })
        engineeringGuidance = $Value.engineeringGuidance
        openQuestions = @($Value.openQuestions)
        heldScope = @($Value.heldScope)
    } | ConvertTo-Json -Depth 20 -Compress)
}

# Old context packs without repository fingerprints must be rebuilt.
if ($existing -and $existing.PSObject.Properties['repositoryMaps'] -and $existing.PSObject.Properties['engineeringGuidance'] -and
    $existing.PSObject.Properties['artifactSummaries'] -and [string]$existing.recipient -eq $RecipientAgentId -and
    (ConvertTo-ContextPackIdentityJson -Value $existing) -eq (ConvertTo-ContextPackIdentityJson -Value ([pscustomobject]$pack))) {
    foreach ($expected in $artifactSummaries) {
        $actual = @($existing.artifactSummaries | Where-Object { [string]$_.name -eq [string]$expected.name }) | Select-Object -First 1
        if (-not $actual -or [string]$actual.sha256 -ne [string]$expected.sha256) { throw "Reused context pack fingerprint validation failed for '$([string]$expected.name)'." }
    }
    Write-KnowledgeUsage -SourceKind context-pack -AccessMode reused -SourceId 'context-pack' -SourceLocation $contextPath -SourceRevision (Get-EcosystemFileSha256 -Path $contextPath) -CacheHit:$true -Detail 'Context pack identity and all fingerprints were unchanged.'
    return [pscustomobject]@{ TaskId=$TaskId; RecipientAgentId=$RecipientAgentId; ContextPath=$contextPath; ArtifactCount=$artifactSummaries.Count; Reused=$true }
}

Write-Utf8NoBom -Path $contextPath -Content (($pack | ConvertTo-Json -Depth 20) + [Environment]::NewLine)

$validated = Get-Content -LiteralPath $contextPath -Raw -Encoding UTF8 | ConvertFrom-Json
if ([string]$validated.taskId -ne $TaskId -or [string]$validated.recipient -ne $RecipientAgentId) { throw 'Context pack identity validation failed.' }
if (-not $validated.PSObject.Properties['artifactSummaries'] -or -not $validated.PSObject.Properties['repositoryMaps'] -or -not $validated.PSObject.Properties['engineeringGuidance'] -or -not @($validated.engineeringGuidance.selectedSkills).Count) { throw 'Context pack required presentation, repository map, or skill fields are missing.' }
foreach ($expected in $artifactSummaries) {
    $actual = @($validated.artifactSummaries | Where-Object { [string]$_.name -eq [string]$expected.name }) | Select-Object -First 1
    if (-not $actual -or [string]$actual.sha256 -ne [string]$expected.sha256) { throw "Context pack fingerprint validation failed for '$([string]$expected.name)'." }
}
foreach ($expected in @($analysisOpenQuestions)) {
    if ($validated.openQuestions -notcontains $expected) { throw "Context pack omitted requirements-analysis open question '$expected'." }
}
foreach ($expected in @($analysisHeldScope)) {
    if ($validated.heldScope -notcontains $expected) { throw "Context pack omitted requirements-analysis held scope '$expected'." }
}
$contextEvidence = @($artifactSummaries | ForEach-Object { "artifact:$([string]$_.name):$([string]$_.sha256)" }) + @($repositoryMaps | ForEach-Object { "repository-map:$([string]$_.repositoryId):$([string]$_.sha256)" })
& (Join-Path $PSScriptRoot 'Add-TaskEvent.ps1') -TaskId $TaskId -Actor knowledge_keeper -Type context-issued -Summary "Validated context pack issued to '$RecipientAgentId' with $($artifactSummaries.Count) stable artifact summary item(s) and $($repositoryMaps.Count) repository map(s)." -Artifact $contextPath -Evidence $contextEvidence -TargetAgentId $RecipientAgentId -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
Write-KnowledgeUsage -SourceKind context-pack -AccessMode rebuilt -SourceId 'context-pack' -SourceLocation $contextPath -SourceRevision (Get-EcosystemFileSha256 -Path $contextPath) -CacheHit:$false -Detail 'Context pack rebuilt because one or more source fingerprints changed.'

[pscustomobject]@{ TaskId=$TaskId; RecipientAgentId=$RecipientAgentId; ContextPath=$contextPath; ArtifactCount=$artifactSummaries.Count; Reused=$false }
