[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9._-]+$')][string] $TaskId,
    [Parameter(Mandatory)][ValidatePattern('^[a-z][a-z0-9_]*$')][string] $AgentId,
    [Parameter(Mandatory)][string] $ArtifactName,
    [Parameter(Mandatory)][string] $Path,
    [Parameter(Mandatory)][string] $TaskRoot,
    [switch] $ValidatePublication,
    [string] $ConfigPath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'config\agents.json'),
    [string] $CodexHome
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $PSScriptRoot 'AgentEcosystem.psm1') -Force

function Get-CountPairs {
    param([AllowNull()][string] $Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return @() }
    @([regex]::Matches($Text, '(?i)\b(?<passed>\d+)\s*/\s*(?<total>\d+)\b') | ForEach-Object {
        [pscustomobject]@{ Passed = [int]$_.Groups['passed'].Value; Total = [int]$_.Groups['total'].Value }
    })
}

function ConvertTo-CountValue {
    param([Parameter(Mandatory)][string] $Token)
    $words = @{ zero=0; one=1; two=2; three=3; four=4; five=5; six=6; seven=7; eight=8; nine=9; ten=10 }
    $normalized = $Token.ToLowerInvariant()
    if ($words.ContainsKey($normalized)) { return [int]$words[$normalized] }
    [int]$normalized
}

function Get-AheadCounts {
    param([AllowNull()][string] $Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return @() }
    @([regex]::Matches($Text, '(?i)\b(?<count>zero|one|two|three|four|five|six|seven|eight|nine|ten|\d+)\s+local\s+commits?\s+ahead\b') | ForEach-Object {
        ConvertTo-CountValue -Token $_.Groups['count'].Value
    })
}

function Invoke-GitReadOnly {
    param([Parameter(Mandatory)][string] $Workspace, [Parameter(Mandatory)][string[]] $Arguments)
    $output = @(& git -C $Workspace @Arguments 2>&1)
    if ($LASTEXITCODE -ne 0) { throw "Outcome validation git $($Arguments -join ' ') failed: $($output -join [Environment]::NewLine)" }
    @($output | ForEach-Object { [string]$_ })
}

function Assert-RequiredProperties {
    param(
        [Parameter(Mandatory)] $Document,
        [Parameter(Mandatory)][string[]] $Names,
        [Parameter(Mandatory)][string] $Label
    )
    foreach ($name in $Names) {
        if (-not $Document.PSObject.Properties[$name]) { throw "$Label is missing '$name'." }
    }
}

function Test-NonEmptyStringArray {
    param($Value)
    $items = @($Value | Where-Object { $null -ne $_ })
    return $items.Count -gt 0 -and @($items | Where-Object { [string]::IsNullOrWhiteSpace([string]$_) }).Count -eq 0
}

$reviewDimensions = @('requirements','correctness','security','regression','testing','maintainability','performance','concurrency','configuration-deployment','documentation','dependency-injection','data-access','type-layout','disposable-ownership')

function Assert-DocumentationUpdates {
    param(
        [Parameter(Mandatory)] $Presentation,
        [Parameter(Mandatory)][string] $UpdatesPropertyName,
        [Parameter(Mandatory)][string] $Label
    )

    Assert-RequiredProperties -Document $Presentation -Names @('title','overview',$UpdatesPropertyName) -Label $Label
    if ([string]::IsNullOrWhiteSpace([string]$Presentation.title) -or [string]::IsNullOrWhiteSpace([string]$Presentation.overview)) {
        throw "$Label requires a title and overview written for people."
    }
    $updates = @($Presentation.$UpdatesPropertyName | Where-Object { $null -ne $_ })
    $ids = [Collections.Generic.List[string]]::new()
    foreach ($update in $updates) {
        Assert-RequiredProperties -Document $update -Names @('knowledgeId','title','description','applicability','status') -Label "$Label documentation item"
        foreach ($propertyName in @('knowledgeId','title','description','applicability','status')) {
            if ([string]::IsNullOrWhiteSpace([string]$update.$propertyName)) { throw "$Label documentation item has an empty '$propertyName'." }
        }
        if ([string]$update.status -notin @('verified','superseded')) { throw "$Label documentation item '$([string]$update.knowledgeId)' has an unsupported status." }
        $ids.Add([string]$update.knowledgeId)
    }
    if (@($ids | Select-Object -Unique).Count -ne $ids.Count) { throw "$Label contains duplicate documented knowledge IDs." }
    return @($updates)
}

function Assert-ExactKnowledgeIds {
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]] $Expected,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]] $Actual,
        [Parameter(Mandatory)][string] $Label
    )

    if (@($Actual | Select-Object -Unique).Count -ne $Actual.Count -or $Actual.Count -ne $Expected.Count -or @($Expected | Where-Object { $_ -notin $Actual }).Count) {
        throw "$Label must document every verified or superseded knowledge entry exactly once and no proposed entries."
    }
}

function Get-EligibleKnowledgeEntries {
    param(
        [Parameter(Mandatory)] $Knowledge,
        [Parameter(Mandatory)][string] $Label
    )

    $entries = @($Knowledge.entries | Where-Object { $null -ne $_ })
    $ids = @($entries | ForEach-Object { [string]$_.id })
    if (@($ids | Where-Object { [string]::IsNullOrWhiteSpace($_) }).Count -or @($ids | Select-Object -Unique).Count -ne $ids.Count) {
        throw "$Label knowledge entry IDs must be non-empty and unique."
    }
    foreach ($entry in $entries) {
        if ([string]$entry.status -notin @('verified','proposed','superseded')) { throw "$Label knowledge entry '$([string]$entry.id)' has an unsupported status." }
    }
    return @($entries | Where-Object { [string]$_.status -in @('verified','superseded') })
}

if ($ArtifactName -eq 'requirements-analysis.json') {
    if ($AgentId -ne 'requirements_analyst') { throw 'Only Requirements Analyst may publish requirements-analysis.json.' }
    $requirements = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($requirements.PSObject.Properties['practiceVersion'] -and [string]$requirements.practiceVersion -notin @('legacy','spec-practices-1.0.0')) { throw 'Unsupported requirements practiceVersion.' }
    $practiceTaskPath = Join-Path $TaskRoot 'task.json'
    if (Test-Path -LiteralPath $practiceTaskPath -PathType Leaf) {
        $practiceTask = Get-Content -LiteralPath $practiceTaskPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($practiceTask.PSObject.Properties['practiceVersion'] -and
            (-not $requirements.PSObject.Properties['practiceVersion'] -or [string]$requirements.practiceVersion -cne [string]$practiceTask.practiceVersion)) {
            throw 'requirements-analysis.json practiceVersion must match the persisted task practiceVersion.'
        }
    }
    Assert-RequiredProperties -Document $requirements -Names @('taskId','requirements','verificationScenarios') -Label 'requirements-analysis.json'
    if ([string]$requirements.taskId -ne $TaskId) { throw "requirements-analysis.json must identify task '$TaskId'." }
    $requirementIds = @($requirements.requirements | ForEach-Object { [string]$_.id })
    $scenarioIds = @($requirements.verificationScenarios | ForEach-Object { [string]$_.id })
    if (-not $scenarioIds.Count -or @($scenarioIds | Where-Object { $_ -notmatch '^SCN-[A-Za-z0-9._-]+$' }).Count -or @($scenarioIds | Select-Object -Unique).Count -ne $scenarioIds.Count) { throw 'requirements-analysis.json requires unique stable SCN-* verification scenarios.' }
    foreach ($scenario in @($requirements.verificationScenarios)) {
        Assert-RequiredProperties -Document $scenario -Names @('requirementIds','acceptanceCriterion','preconditions','steps','expectedOutcome','evidenceRequired') -Label "verification scenario '$([string]$scenario.id)'"
        if (-not (Test-NonEmptyStringArray -Value $scenario.requirementIds) -or @($scenario.requirementIds | Where-Object { [string]$_ -notin $requirementIds }).Count -or -not (Test-NonEmptyStringArray -Value $scenario.steps) -or -not (Test-NonEmptyStringArray -Value $scenario.evidenceRequired)) { throw "Verification scenario '$([string]$scenario.id)' has incomplete or unknown requirement links." }
    }
    foreach ($requirement in @($requirements.requirements)) {
        Assert-RequiredProperties -Document $requirement -Names @('acceptanceScenarioIds') -Label "requirement '$([string]$requirement.id)'"
        $linked = @($requirement.acceptanceScenarioIds)
        if (-not $linked.Count -or @($linked | Where-Object { [string]$_ -notin $scenarioIds }).Count) { throw "Requirement '$([string]$requirement.id)' does not link only to known verification scenarios." }
    }
    if ($requirements.PSObject.Properties['ideaAssessment']) {
        $assessment = $requirements.ideaAssessment
        Assert-RequiredProperties -Document $assessment -Names @('problem','successCriteria','evidence','evidenceAgainst','alternatives','evidenceQuality','verdict','rationale','handoff') -Label 'ideaAssessment'
        foreach ($field in @('problem','rationale','handoff')) {
            if ([string]::IsNullOrWhiteSpace([string]$assessment.$field)) { throw "ideaAssessment requires $field." }
        }
        if (-not (Test-NonEmptyStringArray -Value $assessment.successCriteria) -or -not (Test-NonEmptyStringArray -Value $assessment.evidenceAgainst) -or @($assessment.alternatives).Count -lt 2 -or -not @($assessment.evidence).Count) { throw 'ideaAssessment requires success criteria, evidence against and at least two alternatives.' }
        if ([string]$assessment.verdict -notin @('go','needs-clarification','kill') -or [string]$assessment.evidenceQuality -notin @('adequate','weak','unknown')) { throw 'Invalid ideaAssessment verdict or evidence quality.' }
        foreach ($item in @($assessment.evidence)) {
            Assert-RequiredProperties -Document $item -Names @('source','observation','confidence') -Label 'ideaAssessment evidence'
            if ([string]::IsNullOrWhiteSpace([string]$item.source) -or [string]::IsNullOrWhiteSpace([string]$item.observation) -or [string]$item.confidence -notin @('observed','inference','assumption')) { throw 'Invalid ideaAssessment evidence.' }
        }
        foreach ($item in @($assessment.alternatives)) {
            Assert-RequiredProperties -Document $item -Names @('option','tradeoff','appetite') -Label 'ideaAssessment alternative'
            foreach ($field in @('option','tradeoff','appetite')) { if ([string]::IsNullOrWhiteSpace([string]$item.$field)) { throw "ideaAssessment alternative requires $field." } }
        }
        $routePath = Join-Path $TaskRoot 'workflow-routing.jsonl'
        if (-not (Test-Path -LiteralPath $routePath -PathType Leaf)) { throw 'ideaAssessment requires persisted research-only routing.' }
        $routes = @(Get-Content -LiteralPath $routePath -Encoding UTF8 | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json })
        if (-not $routes.Count -or -not $routes[-1].PSObject.Properties['executionMode'] -or [string]$routes[-1].executionMode -ne 'research-only') { throw 'ideaAssessment requires persisted research-only routing.' }
        Assert-RequiredProperties -Document $requirements -Names @('plan','humanReadable','questions') -Label 'ideaAssessment requirements'
        Assert-RequiredProperties -Document $requirements.humanReadable -Names @('implementationPlan') -Label 'ideaAssessment presentation'
        if (@($requirements.plan).Count -or @($requirements.humanReadable.implementationPlan).Count) { throw 'Research-only ideaAssessment cannot contain an implementation plan.' }
        if ([string]$assessment.verdict -eq 'go' -and ([string]$assessment.evidenceQuality -ne 'adequate' -or
            -not @($assessment.evidence | Where-Object { [string]$_.confidence -eq 'observed' }).Count -or
            @($requirements.requirements | Where-Object { [string]$_.status -eq 'held' }).Count -or
            @($requirements.questions | Where-Object { [string]$_.status -eq 'open' }).Count)) { throw 'A go verdict requires adequate observed evidence and no unresolved scope.' }
    }
    return
}

if ($ArtifactName -eq 'knowledge-update.json') {
    if ($AgentId -ne 'knowledge_keeper') { throw 'Only Knowledge Keeper may publish knowledge-update.json.' }
    $knowledge = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-RequiredProperties -Document $knowledge -Names @('taskId','entries','humanReadable') -Label 'knowledge-update.json'
    if ([string]$knowledge.taskId -ne $TaskId) { throw "knowledge-update.json must identify task '$TaskId'." }
    Assert-RequiredProperties -Document $knowledge.humanReadable -Names @('audience') -Label 'knowledge-update.json humanReadable'
    if ([string]::IsNullOrWhiteSpace([string]$knowledge.humanReadable.audience)) { throw 'knowledge-update.json humanReadable requires a reader audience.' }
    if ($knowledge.PSObject.Properties['schemaVersion']) {
        if ([string]$knowledge.schemaVersion -ne '2.0') { throw 'Unsupported knowledge-update schemaVersion.' }
        foreach ($entry in @($knowledge.entries)) {
            Assert-RequiredProperties -Document $entry -Names @('id','status','statement','source','revision','observedAtUtc','observedBy','targetPath','owner','sourceBindings','revalidation','title','description','applicability','category','tags','discussionIds') -Label 'Knowledge catalog entry'
            foreach ($field in @('title','description','applicability')) { if ([string]::IsNullOrWhiteSpace([string]$entry.$field)) { throw "Knowledge entry requires $field." } }
            if ([string]$entry.category -notin @('architecture & design','coding standards and practices','business')) { throw 'Unsupported knowledge category.' }
            if (@($entry.tags | Where-Object { [string]::IsNullOrWhiteSpace([string]$_) -or ([string]$_).Length -gt 80 }).Count -or @($entry.tags | Select-Object -Unique).Count -ne @($entry.tags).Count) { throw 'Knowledge tags must be unique non-empty strings of at most 80 characters.' }
            if ([string]::IsNullOrWhiteSpace([string]$entry.owner) -or -not @($entry.sourceBindings).Count) { throw 'Knowledge catalog entries require an owner and exact source bindings.' }
            foreach ($binding in @($entry.sourceBindings)) {
                Assert-RequiredProperties -Document $binding -Names @('repositoryId','path','revision') -Label 'Knowledge source binding'
                foreach ($field in @('repositoryId','path','revision')) { if ([string]::IsNullOrWhiteSpace([string]$binding.$field)) { throw 'Knowledge source bindings must be non-empty.' } }
            }
            Assert-RequiredProperties -Document $entry.revalidation -Names @('lastVerifiedAtUtc','triggers') -Label 'Knowledge revalidation'
            $chatMarkers = @(@([string]$entry.source) + @($entry.discussionIds) + @($entry.evidence) | Where-Object { [string]$_ -match '(?i)(^chat-|chat|conversation|correspondence)' })
            $chatEvidence = if ($entry.PSObject.Properties['chatEvidence']) { $entry.chatEvidence } else { $null }
            if ($chatEvidence -and $chatEvidence.confirmationType -eq 'confirmed-correspondence') {
                Assert-RequiredProperties -Document $chatEvidence -Names @('sourceUrl','confirmationType','confirmationEvidenceId','confirmedAtUtc','confirmedBy') -Label 'Correspondence evidence'
                & (Join-Path $PSScriptRoot 'Assert-CorrespondenceConfirmation.ps1') -TaskRoot $TaskRoot -Entry $entry -TaskId $TaskId
            }
            elseif ($chatEvidence) {
                Assert-RequiredProperties -Document $chatEvidence -Names @('artifactId','threadId','artifactSha256','artifactPath','sourceUrl','confirmationType','confirmationEvidenceId','confirmedAtUtc','confirmedBy') -Label 'Knowledge chat evidence'
                if ([string]$chatEvidence.artifactId -notmatch '^chat-[a-f0-9]{24}$' -or [string]$chatEvidence.threadId -notmatch '^[a-f0-9-]{36}$' -or [string]$chatEvidence.artifactSha256 -notmatch '^[a-f0-9]{64}$') { throw 'Knowledge chat evidence requires immutable artifact, thread, and content identities.' }
                if ([string]$chatEvidence.artifactPath -notmatch '^chat-evidence/chat-[a-f0-9]{24}\.json$' -or [string]$chatEvidence.artifactPath -notmatch [regex]::Escape([string]$chatEvidence.artifactId)) { throw 'Knowledge chat evidence requires a task-local artifact receipt for the declared chat artifact.' }
                if ([string]$chatEvidence.sourceUrl -ne ('codex://threads/'+[string]$chatEvidence.threadId) -or [string]$chatEvidence.confirmationType -notin @('confirmed-by-user') -or [string]::IsNullOrWhiteSpace([string]$chatEvidence.confirmationEvidenceId) -or [string]::IsNullOrWhiteSpace([string]$chatEvidence.confirmedBy)) { throw 'Knowledge chat evidence requires the canonical Codex thread link and accountable confirmation.' }
                $confirmedAt = [DateTimeOffset]::MinValue
                if (-not [DateTimeOffset]::TryParse([string]$chatEvidence.confirmedAtUtc,[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::AssumeUniversal,[ref]$confirmedAt)) { throw 'Knowledge chat evidence requires a valid confirmation timestamp.' }
                $taskPath=Join-Path $TaskRoot 'task.json';if(-not(Test-Path -LiteralPath $taskPath -PathType Leaf)){throw 'Knowledge chat evidence requires the task project binding.'}
                $task=Get-Content -LiteralPath $taskPath -Raw -Encoding UTF8|ConvertFrom-Json
                $receiptPath=[IO.Path]::GetFullPath((Join-Path $TaskRoot ([string]$chatEvidence.artifactPath)));$taskAbsolute=[IO.Path]::GetFullPath($TaskRoot).TrimEnd('\','/')
                if(-not$receiptPath.StartsWith($taskAbsolute+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)-or-not(Test-Path -LiteralPath $receiptPath -PathType Leaf)){throw 'Knowledge chat evidence receipt is missing or escapes the task.'}
                $receipt=Get-Content -LiteralPath $receiptPath -Raw -Encoding UTF8|ConvertFrom-Json
                $hash=[Security.Cryptography.SHA256]::Create();try{$textHash=([BitConverter]::ToString($hash.ComputeHash([Text.Encoding]::UTF8.GetBytes([string]$receipt.text)))).Replace('-','').ToLowerInvariant()}finally{$hash.Dispose()}
                if([string]$receipt.artifactId-ne[string]$chatEvidence.artifactId-or[string]$receipt.threadId-ne[string]$chatEvidence.threadId-or[string]$receipt.sha256-ne[string]$chatEvidence.artifactSha256-or$textHash-ne[string]$chatEvidence.artifactSha256-or[string]$receipt.projectId-ne[string]$task.projectId-or[string]$receipt.projectBinding.kind-ne'configured-project-chat-scope'){throw 'Knowledge chat evidence receipt does not match the project, immutable artifact identity, or content hash.'}
                & (Join-Path $PSScriptRoot 'Assert-ChatKnowledgeConfirmation.ps1') -TaskRoot $taskRoot -EventId $chatEvidence.confirmationEvidenceId -ConfirmedBy $chatEvidence.confirmedBy -ThreadId $chatEvidence.threadId -ArtifactId $chatEvidence.artifactId
            }
            if ([string]$entry.status -eq 'verified' -and $chatMarkers.Count -and -not $chatEvidence) { throw 'Verified knowledge derived from a chat or correspondence requires immutable chat evidence and an accountable confirmation.' }
        }
    }
    $eligible = @(Get-EligibleKnowledgeEntries -Knowledge $knowledge -Label 'knowledge-update.json')
    $documented = @(Assert-DocumentationUpdates -Presentation $knowledge.humanReadable -UpdatesPropertyName 'updates' -Label 'knowledge-update.json humanReadable')
    Assert-ExactKnowledgeIds -Expected @($eligible | ForEach-Object { [string]$_.id }) -Actual @($documented | ForEach-Object { [string]$_.knowledgeId }) -Label 'knowledge-update.json humanReadable'
    foreach ($update in $documented) {
        $entry = @($eligible | Where-Object { [string]$_.id -eq [string]$update.knowledgeId }) | Select-Object -First 1
        if ([string]$update.status -ne [string]$entry.status) { throw "Documented knowledge '$([string]$update.knowledgeId)' does not match its machine status." }
    }
    return
}

if ($ArtifactName -eq 'task-summary.json') {
    if ($AgentId -ne 'knowledge_keeper') { throw 'Only Knowledge Keeper may publish task-summary.json.' }
    $summary = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-RequiredProperties -Document $summary -Names @('taskId','status','completedAtUtc','repositories','outcomes','decisions','verification','knowledgeUpdates','artifacts','residualItems','humanReadable') -Label 'task-summary.json'
    if ([string]$summary.taskId -ne $TaskId -or [string]$summary.status -ne 'completed') { throw "task-summary.json must identify completed task '$TaskId'." }
    Assert-RequiredProperties -Document $summary.humanReadable -Names @('delivered','decisions','verification','knowledgeUpdates','residualItems') -Label 'task-summary.json humanReadable'
    foreach ($propertyName in @('delivered','decisions','verification','residualItems')) {
        if (@($summary.humanReadable.$propertyName | Where-Object { [string]::IsNullOrWhiteSpace([string]$_) }).Count) { throw "task-summary.json humanReadable '$propertyName' contains an empty item." }
    }
    $documented = @(Assert-DocumentationUpdates -Presentation $summary.humanReadable -UpdatesPropertyName 'knowledgeUpdates' -Label 'task-summary.json humanReadable')
    $machineIds = @($summary.knowledgeUpdates | ForEach-Object { [string]$_ })
    if (@($machineIds | Where-Object { [string]::IsNullOrWhiteSpace($_) }).Count) { throw 'task-summary.json knowledgeUpdates contains an empty ID.' }
    $knowledgePath = Join-Path $TaskRoot 'knowledge-update.json'
    if (-not $ValidatePublication) {
        $summaryDigest=Get-EcosystemFileSha256 -Path $Path
        $ledger=Join-Path $TaskRoot 'task-ledger.jsonl'
        $history=Join-Path $TaskRoot "summary-history/$summaryDigest"
        if ((Test-Path -LiteralPath $ledger) -and (Test-Path -LiteralPath $history)) {
            foreach ($line in [IO.File]::ReadLines($ledger)) {
                if (-not $line.Contains("task-summary-sha256:$summaryDigest")) { continue }
                $event=$line|ConvertFrom-Json
                if ($event.actor -ne 'knowledge_keeper' -or $event.type -ne 'agent-result' -or @($event.evidence) -notcontains "task-summary-sha256:$summaryDigest") { continue }
                $binding=@($event.evidence | Where-Object { $_ -match '^knowledge-update-sha256:[a-f0-9]{64}$' })
                if ($binding.Count -ne 1) { continue }
                $digest=$binding[0].Split(':')[1]
                $knowledgePath=Join-Path $history "$digest.json"
                if ((Get-EcosystemFileSha256 -Path $knowledgePath) -ne $digest) { throw 'Published knowledge snapshot hash mismatch.' }
                break
            }
        }
    }
    if (-not (Test-Path -LiteralPath $knowledgePath -PathType Leaf)) { throw 'task-summary.json requires knowledge-update.json for documentation verification.' }
    $knowledge = Get-Content -LiteralPath $knowledgePath -Raw -Encoding UTF8 | ConvertFrom-Json
    $eligible = @(Get-EligibleKnowledgeEntries -Knowledge $knowledge -Label 'task-summary.json')
    $eligibleIds = @($eligible | ForEach-Object { [string]$_.id })
    Assert-ExactKnowledgeIds -Expected $eligibleIds -Actual $machineIds -Label 'task-summary.json machine knowledgeUpdates'
    Assert-ExactKnowledgeIds -Expected $eligibleIds -Actual @($documented | ForEach-Object { [string]$_.knowledgeId }) -Label 'task-summary.json humanReadable'
    foreach ($update in $documented) {
        $entry = @($eligible | Where-Object { [string]$_.id -eq [string]$update.knowledgeId }) | Select-Object -First 1
        if ([string]$update.status -ne [string]$entry.status) { throw "Task-summary documentation '$([string]$update.knowledgeId)' does not match its machine status." }
    }
    return
}

if ($ArtifactName -eq 'review-result.json') {
    if ($AgentId -ne 'reviewer') { throw 'Only Reviewer may publish review-result.json.' }
    $review = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-RequiredProperties -Document $review -Names @('taskId','reviewedRevision','requirementsRevision','reviewScope','requirementTraceability','reviewCoverage','findings','heldScopeViolations','agentProcessFindings','findingLifecycle','summary') -Label 'review-result.json'
    if ([string]$review.taskId -ne $TaskId) { throw "review-result.json must identify task '$TaskId'." }
    if ([string]::IsNullOrWhiteSpace([string]$review.reviewedRevision) -or [string]::IsNullOrWhiteSpace([string]$review.requirementsRevision)) { throw 'Review revisions must be non-empty.' }
    if (-not @($review.requirementTraceability).Count) { throw 'review-result.json requires at least one requirementTraceability entry.' }
    $requirementsPath = Join-Path $TaskRoot 'requirements-analysis.json'
    if (Test-Path -LiteralPath $requirementsPath -PathType Leaf) {
        $requirements = Get-Content -LiteralPath $requirementsPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($requirements.PSObject.Properties['verificationScenarios']) {
            $scenarioIds = @($requirements.verificationScenarios | ForEach-Object { [string]$_.id })
            $reviewCommit = if ([string]$review.reviewedRevision -match '^(?:git:)?([0-9a-fA-F]{40,64})(?:;|$)') { $Matches[1] } else { [string]$review.reviewedRevision }
            $requirementIds = @($requirements.requirements | ForEach-Object { [string]$_.id })
            $traceRequirementIds = @($review.requirementTraceability | ForEach-Object { [string]$_.requirementId })
            if ($traceRequirementIds.Count -ne $requirementIds.Count -or @($traceRequirementIds | Select-Object -Unique).Count -ne $traceRequirementIds.Count -or @($requirementIds | Where-Object { $_ -notin $traceRequirementIds }).Count -or @($traceRequirementIds | Where-Object { $_ -notin $requirementIds }).Count) {
                throw 'review-result.json must contain exactly one traceability entry for every requirement.'
            }
            foreach ($trace in @($review.requirementTraceability)) {
                $requirementId = [string]$trace.requirementId
                $requirement = @($requirements.requirements | Where-Object { [string]$_.id -eq $requirementId }) | Select-Object -First 1
                $expectedScenarioIds = @($requirement.acceptanceScenarioIds | ForEach-Object { [string]$_ })
                if (@($expectedScenarioIds | Where-Object { $_ -notin $scenarioIds }).Count) { throw "Requirement '$requirementId' links an unknown acceptance scenario." }
                $scenarioResults = if ($trace.PSObject.Properties['scenarioResults']) { @($trace.scenarioResults) } else { @() }
                $actualScenarioIds = @($scenarioResults | ForEach-Object { [string]$_.scenarioId })
                if ($actualScenarioIds.Count -ne $expectedScenarioIds.Count -or @($actualScenarioIds | Select-Object -Unique).Count -ne $actualScenarioIds.Count -or @($expectedScenarioIds | Where-Object { $_ -notin $actualScenarioIds }).Count -or @($actualScenarioIds | Where-Object { $_ -notin $expectedScenarioIds }).Count) {
                    throw "Requirement trace '$requirementId' must verify each linked acceptance scenario exactly once."
                }
                foreach ($scenarioResult in $scenarioResults) {
                    Assert-RequiredProperties -Document $scenarioResult -Names @('scenarioId','verdict','evidence','commit') -Label "review scenario '$([string]$scenarioResult.scenarioId)' for requirement '$requirementId'"
                    if (-not (Test-NonEmptyStringArray -Value $scenarioResult.evidence) -or [string]$scenarioResult.commit -ne $reviewCommit) { throw "Review scenario '$([string]$scenarioResult.scenarioId)' for requirement '$requirementId' lacks evidence or is not bound to the reviewed commit." }
                }
            }
        }
    }

    Assert-RequiredProperties -Document $review.reviewScope -Names @('mode','repositories','notes') -Label 'reviewScope'
    $reviewScopeMode = [string]$review.reviewScope.mode
    if ($reviewScopeMode -notin @('full-task-diff','incremental') -or [string]::IsNullOrWhiteSpace([string]$review.reviewScope.notes)) { throw 'reviewScope requires a supported mode and notes.' }
    $repositoryScopes = @($review.reviewScope.repositories | Where-Object { $null -ne $_ })
    if (-not $repositoryScopes.Count) { throw 'reviewScope must identify at least one repository boundary.' }
    $scopeRepositoryIds = @($repositoryScopes | ForEach-Object { [string]$_.repositoryId })
    if (@($scopeRepositoryIds | Where-Object { [string]::IsNullOrWhiteSpace($_) }).Count -or @($scopeRepositoryIds | Select-Object -Unique).Count -ne $scopeRepositoryIds.Count) { throw 'reviewScope repository IDs must be non-empty and unique.' }
    foreach ($repositoryScope in $repositoryScopes) {
        Assert-RequiredProperties -Document $repositoryScope -Names @('repositoryId','baseRevision','targetRevision','changedFiles') -Label "reviewScope repository '$([string]$repositoryScope.repositoryId)'"
        if ([string]::IsNullOrWhiteSpace([string]$repositoryScope.baseRevision) -or [string]::IsNullOrWhiteSpace([string]$repositoryScope.targetRevision)) { throw "reviewScope repository '$([string]$repositoryScope.repositoryId)' requires exact base and target revisions." }
        $changedFiles = @($repositoryScope.changedFiles | ForEach-Object { [string]$_ })
        if (@($changedFiles | Where-Object { [string]::IsNullOrWhiteSpace($_) }).Count -or @($changedFiles | Select-Object -Unique).Count -ne $changedFiles.Count) { throw "reviewScope repository '$([string]$repositoryScope.repositoryId)' changedFiles must be non-empty strings without duplicates." }
    }
    $reviewedScopeCommit = $null
    if ([string]$review.reviewedRevision -match '^(?:git:)?([0-9a-fA-F]{40,64})(?:;|$)') { $reviewedScopeCommit = $Matches[1].ToLowerInvariant() }
    if ($repositoryScopes.Count -eq 1 -and $reviewedScopeCommit -and [string]$repositoryScopes[0].targetRevision -match '^[0-9a-fA-F]{40,64}$' -and $reviewedScopeCommit -ne ([string]$repositoryScopes[0].targetRevision).ToLowerInvariant()) { throw 'reviewScope target revision must match the exact reviewed revision.' }

    $coverage = @($review.reviewCoverage | Where-Object { $null -ne $_ })
    $coverageDimensions = @($coverage | ForEach-Object { [string]$_.dimension })
    if ($coverage.Count -ne $reviewDimensions.Count -or @($coverageDimensions | Select-Object -Unique).Count -ne $reviewDimensions.Count -or @($reviewDimensions | Where-Object { $_ -notin $coverageDimensions }).Count) {
        throw 'reviewCoverage must contain every configured review dimension exactly once.'
    }
    foreach ($entry in $coverage) {
        Assert-RequiredProperties -Document $entry -Names @('dimension','status','evidence','falsificationAttempts','notes') -Label "reviewCoverage '$([string]$entry.dimension)'"
        if ([string]$entry.status -notin @('covered','not-applicable','blocked','pending-downstream') -or -not (Test-NonEmptyStringArray -Value $entry.evidence) -or -not (Test-NonEmptyStringArray -Value $entry.falsificationAttempts) -or [string]::IsNullOrWhiteSpace([string]$entry.notes)) {
            throw "reviewCoverage '$([string]$entry.dimension)' lacks a supported status, evidence, falsification attempt, or notes."
        }
        if ([string]$entry.status -eq 'pending-downstream') {
            Assert-RequiredProperties -Document $entry -Names @('downstreamObligation') -Label "reviewCoverage '$([string]$entry.dimension)'"
            Assert-RequiredProperties -Document $entry.downstreamObligation -Names @('evidenceKind','phase','repositoryId','reviewedCommit','responsibleProducer','state') -Label "reviewCoverage '$([string]$entry.dimension)' downstream obligation"
            if ([string]$entry.dimension -ne 'configuration-deployment' -or [string]$entry.downstreamObligation.phase -ne 'post-push' -or [string]$entry.downstreamObligation.responsibleProducer -ne 'pipeline_monitor' -or [string]$entry.downstreamObligation.state -ne 'pending' -or [string]$entry.downstreamObligation.evidenceKind -notin @('ci-build','docker-build','signing') -or [string]$entry.downstreamObligation.reviewedCommit -notmatch '^[0-9a-fA-F]{40}$') { throw "reviewCoverage '$([string]$entry.dimension)' has an invalid pending downstream obligation." }
        }
        elseif ($entry.PSObject.Properties['downstreamObligation']) { throw "reviewCoverage '$([string]$entry.dimension)' may only include a downstream obligation when pending." }
    }

    $productFindings = @($review.findings | Where-Object { $null -ne $_ })
    $processFindings = @($review.agentProcessFindings | Where-Object { $null -ne $_ })
    $activeFindings = @($productFindings) + @($processFindings)
    $activeIds = @($activeFindings | ForEach-Object { [string]$_.id })
    if (@($activeIds | Where-Object { $_ -notmatch '^REV-[0-9]{3,}$' }).Count -or @($activeIds | Select-Object -Unique).Count -ne $activeIds.Count) {
        throw 'Active Reviewer finding IDs must be valid and unique across product and agent-process findings.'
    }
    foreach ($finding in $activeFindings) {
        Assert-RequiredProperties -Document $finding -Names @('id','severity','category','location','evidence','impact','correctionDirection','decisionStatus') -Label "finding '$([string]$finding.id)'"
        if ([string]$finding.decisionStatus -ne 'proposed') { throw "Finding '$([string]$finding.id)' must remain proposed." }
    }

    $currentReviewSha256 = Get-EcosystemFileSha256 -Path $Path
    $openDebtItems = @()
    $openDebtIds = @()
    $techDebtPath = Join-Path $TaskRoot 'tech-debt-items.json'
    if (Test-Path -LiteralPath $techDebtPath -PathType Leaf) {
        $techDebt = Get-Content -LiteralPath $techDebtPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ([string]$techDebt.taskId -ne $TaskId) { throw 'tech-debt-items.json belongs to another task.' }
        $openDebtItems = @($techDebt.items | Where-Object { [string]$_.status -eq 'open' })
        $openDebtIds = @($openDebtItems | ForEach-Object { [string]$_.sourceFindingId } | Select-Object -Unique)
        $priorBypassDebtIds = @($openDebtItems | Where-Object { -not $_.PSObject.Properties['reviewArtifactSha256'] -or [string]$_.reviewArtifactSha256 -ne $currentReviewSha256 } | ForEach-Object { [string]$_.sourceFindingId } | Select-Object -Unique)
        $incorrectlyActiveDebtIds = @($activeIds | Where-Object { $_ -in $priorBypassDebtIds })
        if ($incorrectlyActiveDebtIds.Count) { throw "Open bypass debt from a prior review must be omitted from active findings while remaining in findingLifecycle: $($incorrectlyActiveDebtIds -join ', ')." }
    }
    $currentOutstandingIds = @(@($activeIds) + @($openDebtIds))
    $currentOutstandingIds = @($currentOutstandingIds | Select-Object -Unique)

    $lifecycle = @($review.findingLifecycle | Where-Object { $null -ne $_ })
    $lifecycleIds = @($lifecycle | ForEach-Object { [string]$_.findingId })
    if (@($lifecycleIds | Where-Object { $_ -notmatch '^REV-[0-9]{3,}$' }).Count -or @($lifecycleIds | Select-Object -Unique).Count -ne $lifecycleIds.Count) { throw 'findingLifecycle IDs must be valid and unique.' }
    foreach ($record in $lifecycle) {
        Assert-RequiredProperties -Document $record -Names @('findingId','status','firstSeenRevision','lastObservedRevision','evidence') -Label "findingLifecycle '$([string]$record.findingId)'"
        $recordId = [string]$record.findingId
        $recordStatus = [string]$record.status
        if ($recordStatus -notin @('new','unchanged','resolved','regressed')) { throw "findingLifecycle '$recordId' has an unsupported status." }
        if ([string]::IsNullOrWhiteSpace([string]$record.firstSeenRevision) -or [string]::IsNullOrWhiteSpace([string]$record.lastObservedRevision) -or [string]::IsNullOrWhiteSpace([string]$record.evidence)) { throw "findingLifecycle '$recordId' requires first-seen, last-observed, and evidence values." }
        if ($recordStatus -eq 'new' -and [string]$record.firstSeenRevision -ne [string]$review.reviewedRevision) { throw "New lifecycle '$recordId' must first appear at the current reviewed revision." }
        if ($recordStatus -eq 'resolved') {
            if ($recordId -in $currentOutstandingIds -or -not $record.PSObject.Properties['resolvedRevision'] -or [string]::IsNullOrWhiteSpace([string]$record.resolvedRevision)) { throw "Resolved lifecycle '$recordId' must have neither an active finding nor open review debt and must identify its resolved revision." }
        }
        else {
            if ($recordId -notin $currentOutstandingIds) { throw "Outstanding lifecycle '$recordId' has neither a matching current finding nor open review debt." }
            if ([string]$record.lastObservedRevision -ne [string]$review.reviewedRevision) { throw "Outstanding lifecycle '$recordId' must be observed at the reviewed revision." }
        }
        if ($recordStatus -eq 'regressed' -and (-not $record.PSObject.Properties['previousResolutionRevision'] -or [string]::IsNullOrWhiteSpace([string]$record.previousResolutionRevision))) {
            throw "Regressed lifecycle '$recordId' must identify its previous resolution revision."
        }
    }
    foreach ($findingId in $currentOutstandingIds) {
        if (@($lifecycle | Where-Object { [string]$_.findingId -eq $findingId -and [string]$_.status -ne 'resolved' }).Count -ne 1) {
            throw "Active finding or open review debt '$findingId' requires exactly one non-resolved lifecycle record."
        }
    }

    $currentLifecycleById = @{}
    foreach ($record in $lifecycle) { $currentLifecycleById[[string]$record.findingId] = $record }
    $historyIndexPath = Join-Path $TaskRoot 'review-history-index.json'
    $priorReview = $null
    if (Test-Path -LiteralPath $historyIndexPath -PathType Leaf) {
        $historyIndex = Get-Content -LiteralPath $historyIndexPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ([string]$historyIndex.taskId -ne $TaskId) { throw 'review-history-index.json belongs to another task.' }
        $currentSha256 = $currentReviewSha256
        $priorSnapshot = @($historyIndex.snapshots | Where-Object { [string]$_.sha256 -ne $currentSha256 } | Sort-Object { [DateTime]$_.capturedAtUtc } -Descending) | Select-Object -First 1
        if ($priorSnapshot) {
            $priorPath = [IO.Path]::GetFullPath((Join-Path $TaskRoot ([string]$priorSnapshot.relativePath).Replace('/', '\')))
            $historyPrefix = [IO.Path]::GetFullPath((Join-Path $TaskRoot 'review-history')).TrimEnd('\') + '\'
            if (-not $priorPath.StartsWith($historyPrefix, [StringComparison]::OrdinalIgnoreCase) -or -not (Test-Path -LiteralPath $priorPath -PathType Leaf)) { throw 'Prior review snapshot path is invalid or missing.' }
            if ((Get-EcosystemFileSha256 -Path $priorPath) -ne [string]$priorSnapshot.sha256) { throw 'Prior review snapshot hash does not match its history index.' }
            $priorReview = Get-Content -LiteralPath $priorPath -Raw -Encoding UTF8 | ConvertFrom-Json
        }
    }
    if ($priorReview) {
        if ($reviewScopeMode -eq 'incremental') {
            Assert-RequiredProperties -Document $review.reviewScope -Names @('priorReviewArtifactSha256') -Label 'incremental reviewScope'
            if ([string]$review.reviewScope.priorReviewArtifactSha256 -ne [string]$priorSnapshot.sha256) { throw 'Incremental reviewScope must bind to the exact immediately preceding review artifact SHA-256.' }
            $snapshotsBySha256 = @{}
            foreach ($snapshot in @($historyIndex.snapshots)) {
                $snapshotSha256 = [string]$snapshot.sha256
                if ($snapshotSha256 -notmatch '^[0-9a-fA-F]{64}$' -or $snapshotsBySha256.ContainsKey($snapshotSha256)) {
                    throw 'Review history contains an invalid or duplicate snapshot SHA-256.'
                }
                $snapshotsBySha256[$snapshotSha256] = $snapshot
            }
            $chainSnapshot = $priorSnapshot
            $chainReview = $priorReview
            $visitedSnapshotSha256 = @{}
            while ($true) {
                $chainSha256 = [string]$chainSnapshot.sha256
                if ($visitedSnapshotSha256.ContainsKey($chainSha256)) { throw 'Incremental reviewScope contains a cyclic prior review chain.' }
                $visitedSnapshotSha256[$chainSha256] = $true
                if (-not $chainReview.PSObject.Properties['reviewScope']) { throw 'Incremental reviewScope requires a prior scope-aware full review chain.' }
                $chainMode = [string]$chainReview.reviewScope.mode
                if ($chainMode -eq 'full-task-diff') { break }
                if ($chainMode -ne 'incremental') { throw 'Incremental reviewScope requires a prior scope-aware full review chain.' }
                Assert-RequiredProperties -Document $chainReview.reviewScope -Names @('priorReviewArtifactSha256') -Label 'prior incremental reviewScope'
                $ancestorSha256 = [string]$chainReview.reviewScope.priorReviewArtifactSha256
                if ($ancestorSha256 -notmatch '^[0-9a-fA-F]{64}$' -or -not $snapshotsBySha256.ContainsKey($ancestorSha256)) {
                    throw 'Incremental reviewScope requires a complete SHA-256-linked prior full review chain.'
                }
                $chainSnapshot = $snapshotsBySha256[$ancestorSha256]
                $chainPath = [IO.Path]::GetFullPath((Join-Path $TaskRoot ([string]$chainSnapshot.relativePath).Replace('/', '\')))
                if (-not $chainPath.StartsWith($historyPrefix, [StringComparison]::OrdinalIgnoreCase) -or -not (Test-Path -LiteralPath $chainPath -PathType Leaf)) { throw 'Prior review snapshot path is invalid or missing.' }
                if ((Get-EcosystemFileSha256 -Path $chainPath) -ne [string]$chainSnapshot.sha256) { throw 'Prior review snapshot hash does not match its history index.' }
                $chainReview = Get-Content -LiteralPath $chainPath -Raw -Encoding UTF8 | ConvertFrom-Json
            }
            $priorVerificationPath = Join-Path $TaskRoot 'review-verification.json'
            if (-not (Test-Path -LiteralPath $priorVerificationPath -PathType Leaf)) { throw 'Incremental reviewScope requires an independently passed immediately prior review.' }
            $priorVerification = Get-Content -LiteralPath $priorVerificationPath -Raw -Encoding UTF8 | ConvertFrom-Json
            # The verifier artifact is necessarily for the immediately preceding review.  That
            # review's SHA-linked scope is what carries the independently reviewed full anchor.
            # Comparing the verifier directly to the older anchor makes a valid multi-step
            # incremental chain impossible to publish.
            if ([string]$priorVerification.verificationStatus -ne 'passed' -or [string]$priorVerification.reviewArtifactSha256 -ne [string]$priorSnapshot.sha256 -or [string]$priorVerification.reviewedRevision -ne [string]$priorReview.reviewedRevision) { throw 'Incremental reviewScope requires an independently passed immediately prior review bound to the exact preceding artifact.' }
            $priorRepositoryScopes = @($priorReview.reviewScope.repositories)
            $priorRepositoryIds = @($priorRepositoryScopes | ForEach-Object { [string]$_.repositoryId })
            $scopeRepositoryKey = @($scopeRepositoryIds | Sort-Object) -join '|'
            $priorRepositoryKey = @($priorRepositoryIds | Sort-Object) -join '|'
            if ($scopeRepositoryKey -ne $priorRepositoryKey) { throw 'Incremental reviewScope must preserve the prior review repository set.' }
            foreach ($repositoryScope in $repositoryScopes) {
                $priorRepositoryScope = @($priorRepositoryScopes | Where-Object { [string]$_.repositoryId -eq [string]$repositoryScope.repositoryId }) | Select-Object -First 1
                if (-not $priorRepositoryScope -or [string]$repositoryScope.baseRevision -ne [string]$priorRepositoryScope.baseRevision) { throw "Incremental reviewScope must preserve the prior base revision for repository '$([string]$repositoryScope.repositoryId)'." }
            }
        }
        $priorLifecycleById = @{}
        foreach ($record in @($priorReview.findingLifecycle)) { $priorLifecycleById[[string]$record.findingId] = $record }
        $priorOutstandingIds = @($priorReview.findingLifecycle | Where-Object { [string]$_.status -ne 'resolved' } | ForEach-Object { [string]$_.findingId })
        foreach ($findingId in $currentOutstandingIds) {
            $record = $currentLifecycleById[$findingId]
            if ($findingId -in $priorOutstandingIds) {
                $priorRecord = $priorLifecycleById[$findingId]
                if ([string]$record.status -ne 'unchanged') { throw "Finding '$findingId' was outstanding previously and must be marked unchanged." }
                if ([string]$record.firstSeenRevision -ne [string]$priorRecord.firstSeenRevision) { throw "Finding '$findingId' must preserve its first-seen revision while unchanged." }
            }
            if ($findingId -notin $priorOutstandingIds -and $priorLifecycleById.ContainsKey($findingId) -and [string]$priorLifecycleById[$findingId].status -eq 'resolved') {
                if ([string]$record.status -ne 'regressed' -or [string]$record.previousResolutionRevision -ne [string]$priorLifecycleById[$findingId].resolvedRevision -or [string]$record.firstSeenRevision -ne [string]$priorLifecycleById[$findingId].firstSeenRevision) { throw "Finding '$findingId' returned after resolution and must be marked regressed with its original first-seen and prior resolution revisions." }
            }
            elseif ($findingId -notin $priorOutstandingIds -and (-not $priorLifecycleById.ContainsKey($findingId) -or [string]$priorLifecycleById[$findingId].status -ne 'resolved') -and [string]$record.status -ne 'new') {
                throw "Finding '$findingId' has no prior active or resolved history and must be marked new."
            }
        }
        foreach ($findingId in $priorOutstandingIds | Where-Object { $_ -notin $currentOutstandingIds }) {
            $priorRecord = $priorLifecycleById[$findingId]
            if (-not $currentLifecycleById.ContainsKey($findingId) -or [string]$currentLifecycleById[$findingId].status -ne 'resolved' -or [string]$currentLifecycleById[$findingId].resolvedRevision -ne [string]$review.reviewedRevision -or [string]$currentLifecycleById[$findingId].firstSeenRevision -ne [string]$priorRecord.firstSeenRevision -or [string]$currentLifecycleById[$findingId].lastObservedRevision -ne [string]$priorRecord.lastObservedRevision) {
                throw "Previously outstanding finding '$findingId' must have a resolved lifecycle record at the current reviewed revision."
            }
        }
        foreach ($findingId in $currentLifecycleById.Keys | Where-Object { [string]$currentLifecycleById[$_].status -eq 'resolved' -and -not $priorLifecycleById.ContainsKey([string]$_) }) {
            throw "Resolved lifecycle '$findingId' has no prior finding history."
        }
        foreach ($findingId in $priorLifecycleById.Keys | Where-Object { [string]$priorLifecycleById[$_].status -eq 'resolved' -and $_ -notin $currentOutstandingIds }) {
            $priorRecord = $priorLifecycleById[$findingId]
            $currentRecord = if ($currentLifecycleById.ContainsKey([string]$findingId)) { $currentLifecycleById[[string]$findingId] } else { $null }
            if (-not $currentRecord -or [string]$currentRecord.status -ne 'resolved' -or [string]$currentRecord.firstSeenRevision -ne [string]$priorRecord.firstSeenRevision -or [string]$currentRecord.lastObservedRevision -ne [string]$priorRecord.lastObservedRevision -or [string]$currentRecord.resolvedRevision -ne [string]$priorRecord.resolvedRevision) { throw "Resolved finding history '$findingId' must be carried forward unchanged." }
        }
    }
    elseif ($reviewScopeMode -ne 'full-task-diff') {
        throw 'The first persisted review must use full-task-diff reviewScope.'
    }
    elseif (@($lifecycle | Where-Object { [string]$_.status -eq 'resolved' }).Count) {
        throw 'Resolved lifecycle records require a prior persisted review snapshot.'
    }
    elseif (@($lifecycle | Where-Object { [string]$_.status -ne 'new' }).Count) {
        throw 'The first persisted review must mark every active finding as new.'
    }
    return
}

if ($ArtifactName -eq 'review-verification.json') {
    if ($AgentId -ne 'review_verifier') { throw 'Only Review Verifier may publish review-verification.json.' }
    $verification = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-RequiredProperties -Document $verification -Names @('taskId','reviewedRevision','reviewArtifactSha256','verificationStatus','scopeVerification','coverageVerification','findingVerifications','lifecycleVerifications','summary') -Label 'review-verification.json'
    if ([string]$verification.taskId -ne $TaskId) { throw "review-verification.json must identify task '$TaskId'." }
    $reviewPath = Join-Path $TaskRoot 'review-result.json'
    if (-not (Test-Path -LiteralPath $reviewPath -PathType Leaf)) { throw 'review-verification.json requires review-result.json.' }
    $review = Get-Content -LiteralPath $reviewPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $reviewSha256 = Get-EcosystemFileSha256 -Path $reviewPath
    if ([string]$verification.reviewArtifactSha256 -ne $reviewSha256 -or [string]$verification.reviewedRevision -ne [string]$review.reviewedRevision) {
        throw 'review-verification.json is stale for the current review artifact or reviewed revision.'
    }

    Assert-RequiredProperties -Document $verification.scopeVerification -Names @('verdict','evidence','falsificationAttempts','notes') -Label 'scopeVerification'
    if ([string]$verification.scopeVerification.verdict -notin @('confirmed','rejected') -or -not (Test-NonEmptyStringArray -Value $verification.scopeVerification.evidence) -or -not (Test-NonEmptyStringArray -Value $verification.scopeVerification.falsificationAttempts) -or [string]::IsNullOrWhiteSpace([string]$verification.scopeVerification.notes)) { throw 'scopeVerification lacks a supported verdict or independent evidence.' }

    $coverageByDimension = @{}
    foreach ($entry in @($review.reviewCoverage)) { $coverageByDimension[[string]$entry.dimension] = $entry }
    $coverageVerification = @($verification.coverageVerification | Where-Object { $null -ne $_ })
    $verifiedDimensions = @($coverageVerification | ForEach-Object { [string]$_.dimension })
    if ($coverageVerification.Count -ne $reviewDimensions.Count -or @($verifiedDimensions | Select-Object -Unique).Count -ne $reviewDimensions.Count -or @($reviewDimensions | Where-Object { $_ -notin $verifiedDimensions }).Count) {
        throw 'coverageVerification must verify every reviewCoverage dimension exactly once.'
    }
    foreach ($entry in $coverageVerification) {
        Assert-RequiredProperties -Document $entry -Names @('dimension','claimedStatus','verdict','evidence','falsificationAttempts','notes') -Label "coverageVerification '$([string]$entry.dimension)'"
        $dimension = [string]$entry.dimension
        if (-not $coverageByDimension.ContainsKey($dimension) -or [string]$entry.claimedStatus -ne [string]$coverageByDimension[$dimension].status) { throw "coverageVerification '$dimension' does not match the Reviewer claim." }
        if ([string]$entry.verdict -notin @('confirmed','rejected') -or -not (Test-NonEmptyStringArray -Value $entry.evidence) -or -not (Test-NonEmptyStringArray -Value $entry.falsificationAttempts) -or [string]::IsNullOrWhiteSpace([string]$entry.notes)) { throw "coverageVerification '$dimension' lacks a supported verdict or independent evidence." }
        $claimedPending = [string]$entry.claimedStatus -eq 'pending-downstream'
        if ($claimedPending) {
            Assert-RequiredProperties -Document $entry -Names @('downstreamObligation') -Label "coverageVerification '$dimension'"
            $reviewObligation = $coverageByDimension[$dimension].downstreamObligation; $verificationObligation = $entry.downstreamObligation
            if ($null -eq $reviewObligation -or $null -eq $verificationObligation) { throw "coverageVerification '$dimension' must independently bind the exact pending downstream obligation." }
            Assert-RequiredProperties -Document $verificationObligation -Names @('evidenceKind','phase','repositoryId','reviewedCommit','responsibleProducer','state') -Label "coverageVerification '$dimension' downstream obligation"
            $mismatchedObligationFields = @('evidenceKind','phase','repositoryId','reviewedCommit','responsibleProducer','state') | Where-Object { [string]$reviewObligation.$_ -ne [string]$verificationObligation.$_ }
            if (@($mismatchedObligationFields).Count -gt 0) { throw "coverageVerification '$dimension' must independently bind the exact pending downstream obligation." }
        }
        elseif ($entry.PSObject.Properties['downstreamObligation']) { throw "coverageVerification '$dimension' may only include a downstream obligation for a pending claim." }
    }

    $productIds = @($review.findings | ForEach-Object { [string]$_.id })
    $processIds = @($review.agentProcessFindings | ForEach-Object { [string]$_.id })
    $activeIds = @($productIds) + @($processIds)
    $findingVerifications = @($verification.findingVerifications | Where-Object { $null -ne $_ })
    $verifiedFindingIds = @($findingVerifications | ForEach-Object { [string]$_.findingId })
    if (@($verifiedFindingIds | Select-Object -Unique).Count -ne $verifiedFindingIds.Count -or $verifiedFindingIds.Count -ne $activeIds.Count -or @($activeIds | Where-Object { $_ -notin $verifiedFindingIds }).Count) {
        throw 'findingVerifications must verify every active finding exactly once and no others.'
    }
    foreach ($entry in $findingVerifications) {
        Assert-RequiredProperties -Document $entry -Names @('findingId','findingKind','verdict','evidence','falsificationAttempts','notes') -Label "findingVerification '$([string]$entry.findingId)'"
        $findingId = [string]$entry.findingId
        $expectedKind = if ($findingId -in $productIds) { 'product' } else { 'agent-process' }
        if ([string]$entry.findingKind -ne $expectedKind -or [string]$entry.verdict -notin @('confirmed','rejected','needs-human') -or -not (Test-NonEmptyStringArray -Value $entry.evidence) -or -not (Test-NonEmptyStringArray -Value $entry.falsificationAttempts) -or [string]::IsNullOrWhiteSpace([string]$entry.notes)) {
            throw "findingVerification '$findingId' has an invalid kind, verdict, or evidence."
        }
    }

    $lifecycle = @($review.findingLifecycle)
    $lifecycleById = @{}
    foreach ($entry in $lifecycle) { $lifecycleById[[string]$entry.findingId] = $entry }
    $lifecycleVerifications = @($verification.lifecycleVerifications | Where-Object { $null -ne $_ })
    $verifiedLifecycleIds = @($lifecycleVerifications | ForEach-Object { [string]$_.findingId })
    if (@($verifiedLifecycleIds | Select-Object -Unique).Count -ne $verifiedLifecycleIds.Count -or $verifiedLifecycleIds.Count -ne $lifecycle.Count -or @($lifecycleById.Keys | Where-Object { $_ -notin $verifiedLifecycleIds }).Count) {
        throw 'lifecycleVerifications must verify every lifecycle record exactly once and no others.'
    }
    foreach ($entry in $lifecycleVerifications) {
        Assert-RequiredProperties -Document $entry -Names @('findingId','claimedStatus','verdict','evidence','notes') -Label "lifecycleVerification '$([string]$entry.findingId)'"
        $findingId = [string]$entry.findingId
        if (-not $lifecycleById.ContainsKey($findingId) -or [string]$entry.claimedStatus -ne [string]$lifecycleById[$findingId].status -or [string]$entry.verdict -notin @('confirmed','rejected') -or -not (Test-NonEmptyStringArray -Value $entry.evidence) -or [string]::IsNullOrWhiteSpace([string]$entry.notes)) {
            throw "lifecycleVerification '$findingId' does not match the Reviewer lifecycle claim."
        }
    }
    $requiresReviewRework = [string]$verification.scopeVerification.verdict -eq 'rejected' -or @($coverageVerification | Where-Object { [string]$_.verdict -eq 'rejected' }).Count -gt 0 -or @($lifecycleVerifications | Where-Object { [string]$_.verdict -eq 'rejected' }).Count -gt 0
    $expectedStatus = if ($requiresReviewRework) { 'review-rework-required' } else { 'passed' }
    if ([string]$verification.verificationStatus -ne $expectedStatus) { throw "review-verification.json status must be '$expectedStatus' for its coverage and lifecycle verdicts." }
    return
}

if ($ArtifactName -notin @('implementation-result.json','developer-publication-evidence.json')) { return }
$artifact = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
if ([string]$artifact.taskId -ne $TaskId) { throw "$ArtifactName must identify task '$TaskId'." }
if ($AgentId -ne 'developer') { return }
if ($ArtifactName -eq 'developer-publication-evidence.json') { return }

$requirementsPath = Join-Path $TaskRoot 'requirements-analysis.json'
if (Test-Path -LiteralPath $requirementsPath -PathType Leaf) {
    $requirements = Get-Content -LiteralPath $requirementsPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($requirements.PSObject.Properties['verificationScenarios']) {
        $readyRequirementIds = @($requirements.requirements | Where-Object { [string]$_.status -in @('ready','already-satisfied') } | ForEach-Object { [string]$_.id })
        $expectedScenarioIds = @($requirements.verificationScenarios | Where-Object { @($_.requirementIds | Where-Object { [string]$_ -in $readyRequirementIds }).Count } | ForEach-Object { [string]$_.id })
        $scenarioResults = if ($artifact.PSObject.Properties['scenarioResults']) { @($artifact.scenarioResults) } else { @() }
        $actualScenarioIds = @($scenarioResults | ForEach-Object { [string]$_.scenarioId })
        if ($actualScenarioIds.Count -ne $expectedScenarioIds.Count -or @($actualScenarioIds | Select-Object -Unique).Count -ne $actualScenarioIds.Count -or @($expectedScenarioIds | Where-Object { $_ -notin $actualScenarioIds }).Count) { throw 'implementation-result.json must report every ready acceptance scenario exactly once.' }
        foreach ($scenarioResult in $scenarioResults) {
            Assert-RequiredProperties -Document $scenarioResult -Names @('status','evidence','commit') -Label "implementation scenario '$([string]$scenarioResult.scenarioId)'"
            if (-not (Test-NonEmptyStringArray -Value $scenarioResult.evidence) -or [string]$scenarioResult.commit -ne [string]$artifact.headCommit) { throw "Implementation scenario '$([string]$scenarioResult.scenarioId)' lacks evidence or is not bound to the final commit." }
        }
    }
}

$tests = @($artifact.tests)
foreach ($test in $tests) {
    $resultPairs = @(Get-CountPairs -Text ([string]$test.result))
    $evidencePairs = @(Get-CountPairs -Text ([string]$test.evidence))
    if ($resultPairs.Count -and $evidencePairs.Count) {
        $expectedPair = "$($resultPairs[0].Passed)/$($resultPairs[0].Total)"
        $conflicts = @($evidencePairs | Where-Object { "$($_.Passed)/$($_.Total)" -ne $expectedPair })
        if ($conflicts.Count) { throw "implementation-result.json contains contradictory result/evidence counts for '$([string]$test.command)'." }
    }
}

$evidencePath = Join-Path $TaskRoot 'developer-publication-evidence.json'
if (-not (Test-Path -LiteralPath $evidencePath -PathType Leaf)) { throw 'Developer outcome publication requires developer-publication-evidence.json.' }
$publication = Get-Content -LiteralPath $evidencePath -Raw -Encoding UTF8 | ConvertFrom-Json
if ([string]$publication.taskId -ne $TaskId) { throw 'developer-publication-evidence.json identifies a different task.' }

$artifactCommit = if ($artifact.PSObject.Properties['commit']) { [string]$artifact.commit } elseif ($artifact.PSObject.Properties['headCommit']) { [string]$artifact.headCommit } else { '' }
if (-not $artifactCommit -or $artifactCommit -ne [string]$publication.headCommit) { throw 'Implementation result head commit contradicts final publication evidence.' }
if ([string]$artifact.branch -ne [string]$publication.branch) { throw 'Implementation result branch contradicts final publication evidence.' }
if (-not [bool]$publication.worktreeClean) { throw 'Developer outcome publication requires final evidence from a clean worktree.' }

$workspace = [string]$publication.workspace
if (-not (Test-Path -LiteralPath $workspace -PathType Container)) { throw "Publication evidence workspace does not exist: $workspace" }
$liveBranch = (Invoke-GitReadOnly -Workspace $workspace -Arguments @('rev-parse','--abbrev-ref','HEAD') | Select-Object -First 1).Trim()
$liveHead = (Invoke-GitReadOnly -Workspace $workspace -Arguments @('rev-parse','HEAD') | Select-Object -First 1).Trim()
$liveUpstream = (Invoke-GitReadOnly -Workspace $workspace -Arguments @('rev-parse','--abbrev-ref','--symbolic-full-name','@{upstream}') | Select-Object -First 1).Trim()
$taskWorkspaces = @(& (Join-Path $PSScriptRoot 'Resolve-TaskWorkspace.ps1') -TaskId $TaskId -AllowReleased -ConfigPath $ConfigPath -CodexHome $CodexHome)
# The next role reopens every manifest. Reject a side branch while the
# developer can still correct the handoff, before recording a successful result.
foreach ($checkout in $taskWorkspaces) {
    $checkedBranch = [string](Invoke-GitReadOnly -Workspace $checkout.Path -Arguments @('branch','--show-current') | Select-Object -First 1)
    if (-not $checkout.Branch -or $checkedBranch -cne [string]$checkout.Branch) {
        throw "Developer handoff blocked for '$($checkout.RepositoryId)': expected manifest branch '$($checkout.Branch)', found '$checkedBranch'. Preserve any follow-up branch and its commit, then return the clean clone to the manifest branch before publishing."
    }
    if ($checkout.Path -ne $workspace -and @(Invoke-GitReadOnly -Workspace $checkout.Path -Arguments @('status','--porcelain')).Count) {
        throw "Developer handoff blocked for '$($checkout.RepositoryId)': secondary workspace has uncommitted changes. Preserve the changes and finish the work before publishing."
    }
}
$taskWorkspace = @($taskWorkspaces | Where-Object { [IO.Path]::GetFullPath([string]$_.Path).TrimEnd('\') -eq [IO.Path]::GetFullPath($workspace).TrimEnd('\') }) | Select-Object -First 1
if (-not $taskWorkspace -or -not [string]$taskWorkspace.BaseSha) { throw 'Developer publication evidence requires the workspace manifest baseSha.' }
$taskBaseCommit = (Invoke-GitReadOnly -Workspace $workspace -Arguments @('rev-parse','--verify',("{0}^{{commit}}" -f [string]$taskWorkspace.BaseSha)) | Select-Object -First 1).Trim()
$liveTaskDivergence = (Invoke-GitReadOnly -Workspace $workspace -Arguments @('rev-list','--left-right','--count',"$taskBaseCommit...HEAD") | Select-Object -First 1).Trim()
$liveTaskParts = @($liveTaskDivergence -split '\s+' | Where-Object { $_ -ne '' })
$liveUpstreamDivergence = (Invoke-GitReadOnly -Workspace $workspace -Arguments @('rev-list','--left-right','--count',"$liveUpstream...HEAD") | Select-Object -First 1).Trim()
$liveUpstreamParts = @($liveUpstreamDivergence -split '\s+' | Where-Object { $_ -ne '' })
$liveStatus = @(Invoke-GitReadOnly -Workspace $workspace -Arguments @('status','--porcelain'))
if ($liveBranch -ne [string]$publication.branch -or $liveHead -ne [string]$publication.headCommit -or $liveUpstream -ne [string]$publication.upstream) { throw 'Developer publication evidence is stale for the live branch, head, or upstream.' }
if (-not $publication.branchDivergence.PSObject.Properties['baseRef'] -or [string]$publication.branchDivergence.baseRef -ne "manifest-baseSha:$taskBaseCommit" -or $liveTaskParts.Count -ne 2 -or [int]$liveTaskParts[0] -ne [int]$publication.branchDivergence.behindCount -or [int]$liveTaskParts[1] -ne [int]$publication.branchDivergence.aheadCount) { throw 'Developer publication evidence is stale for task manifest base divergence.' }
if (-not $publication.PSObject.Properties['upstreamDivergence'] -or $liveUpstreamParts.Count -ne 2 -or [int]$liveUpstreamParts[0] -ne [int]$publication.upstreamDivergence.behindCount -or [int]$liveUpstreamParts[1] -ne [int]$publication.upstreamDivergence.aheadCount) { throw 'Developer publication evidence is stale for upstream divergence.' }
if ($liveStatus.Count -ne 0) { throw 'Developer worktree changed after final publication evidence was generated.' }

$aheadCounts = [Collections.Generic.List[int]]::new()
if ($artifact.PSObject.Properties['commitState']) {
    foreach ($count in @(Get-AheadCounts -Text ([string]$artifact.commitState))) { $aheadCounts.Add([int]$count) }
}
foreach ($test in $tests) {
    foreach ($text in @([string]$test.result,[string]$test.evidence)) {
        foreach ($count in @(Get-AheadCounts -Text $text)) { $aheadCounts.Add([int]$count) }
    }
}
foreach ($count in $aheadCounts) {
    if ($count -ne [int]$publication.branchDivergence.aheadCount) { throw 'implementation-result.json contains contradictory branch-divergence evidence.' }
}

$gitTests = @($tests | Where-Object { [string]$_.command -match '(?i)\bgit\s+(?:status|rev-list)\b' })
foreach ($test in $gitTests) {
    if (-not $test.PSObject.Properties['publicationEvidenceId'] -or [string]$test.publicationEvidenceId -ne 'git-task-base-divergence') {
        throw 'Git publication test evidence must reference git-task-base-divergence.'
    }
}

foreach ($test in @($tests | Where-Object { [string]$_.command -match '(?i)\bInvoke-Pester\b' -and [string]$_.result -match '(?i)^passed\b' })) {
    if (-not $test.PSObject.Properties['publicationEvidenceId'] -or [string]::IsNullOrWhiteSpace([string]$test.publicationEvidenceId)) {
        throw "Passed Pester result '$([string]$test.command)' is missing publicationEvidenceId."
    }
    $record = @($publication.pester | Where-Object { [string]$_.evidenceId -eq [string]$test.publicationEvidenceId }) | Select-Object -First 1
    if (-not $record) { throw "Pester publication evidence '$([string]$test.publicationEvidenceId)' was not found." }
    if ([int]$record.failedCount -ne 0) { throw "Pester publication evidence '$([string]$record.evidenceId)' is not passing." }
    if ([string]$test.command -ne [string]$record.command) { throw "Pester command contradicts publication evidence '$([string]$record.evidenceId)'." }
    $expected = "$([int]$record.passedCount)/$([int]$record.totalCount)"
    $pairs = @(@(Get-CountPairs -Text ([string]$test.result)) + @(Get-CountPairs -Text ([string]$test.evidence)))
    if (-not $pairs.Count -or @($pairs | Where-Object { "$($_.Passed)/$($_.Total)" -ne $expected }).Count) {
        throw "Pester counts contradict final publication evidence '$([string]$record.evidenceId)'."
    }
}
