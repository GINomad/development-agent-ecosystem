# A historical source handoff is a separate Orchestrator output. It cannot
# complete a task, create release evidence, update a branch or run product tests.
function Get-SourceReview($Folder,$Context,$Settings,$Owner) {
    $task = Read-Ownership (Join-Path $Folder 'task.json')
    if (!$task -or $task.taskId -cne $Context.TaskId -or $Owner.owner -ne 'ecosystem' -or
        $task.status -notin 'interrupted','failed' -or $task['workflowProcessId'] -or
        $task.repositoryIds.Count -ne 1 -or (Get-OrchestrationView $Folder $Owner '').questions.Count) {
        throw 'Source handoff requires a stopped managed task with no open decisions.'
    }
    foreach ($role in 'developer','reviewer','review_verifier') {
        if ($task.agentStatuses[$role].status -ne 'completed') { throw 'Incomplete source review.' }
    }
    $coordinator = Read-Ownership (Resolve-EcosystemPath -Value $Settings.workflow.workspaceScheduling.coordinatorStatePath -Config $Settings -CodexHome $Context.CodexHome)
    if ($coordinator -and @($coordinator.leases | Where-Object taskId -eq $task.taskId).Count) { throw 'Active workspace lease.' }
    $route = Get-Content -LiteralPath (Join-Path $Folder $Settings.workflow.orchestration.routingArtifact) -Tail 1 | ConvertFrom-Json
    $policy = $Settings.workflow.orchestration.executionModes.($route.executionMode)
    if (!$policy.codeChangesAllowed -or 'reviewer' -notin $policy.agentSequence -or 'review_verifier' -notin $policy.agentSequence) {
        throw 'Source handoff requires a reviewed code route.'
    }
    foreach ($name in 'review-result.json','review-verification.json','verified-reviewer.json','verified-review_verifier.json') {
        if ([IO.File]::GetAttributes((Join-Path $Folder $name)) -band [IO.FileAttributes]::ReparsePoint) { throw 'Linked review evidence.' }
    }
    $review = Read-Ownership (Join-Path $Folder 'review-result.json')
    $receipt = Read-Ownership (Join-Path $Folder 'verified-reviewer.json')
    if ($review.reviewScope.mode -ne 'full-task-diff' -or $review.reviewScope.repositories.Count -ne 1 -or
        $review.taskId -cne $task.taskId -or $receipt.generation -lt 1 -or $receipt.generation -gt $Owner.generation) {
        throw 'A full review on this task is required.'
    }
    $scope = $review.reviewScope.repositories[0]
    $base = $scope.baseRevision -replace '^git:',''
    $head = $scope.targetRevision -replace '^git:',''
    $work = @(Get-DeliveryWorkspaces $Context $Settings)
    if ($work.Count -ne 1 -or $scope.repositoryId -cne $task.repositoryIds[0] -or $work[0].repository.id -cne $scope.repositoryId -or
        $base -cnotmatch '^[a-f0-9]{40}([a-f0-9]{24})?$' -or $head -cnotmatch '^[a-f0-9]{40}([a-f0-9]{24})?$' -or $head -eq $base) {
        throw 'Invalid reviewed source boundary.'
    }
    $directory = $work[0].directory
    if ((Invoke-DeliveryGit $directory @('rev-parse','HEAD')) -cne $head -or
        (Invoke-DeliveryGit $directory @('status','--porcelain','--untracked-files=normal'))) { throw 'Reviewed checkout changed.' }
    Invoke-DeliveryGit $directory @('merge-base','--is-ancestor',$base,$head) | Out-Null
    $pin = [ordered]@{repository=$scope.repositoryId;base=$base;head=$head;tree=(Invoke-DeliveryGit $directory @('rev-parse','HEAD^{tree}'))}
    # Later operator messages may request files without changing the reviewed
    # commits. Pin both original receipts, then bind the new request separately.
    $proof = Get-BoundDeliveryReview $Folder $receipt.generation @($pin)
    $review = $proof.source
    $check = $proof.checked
    if ($check.taskId -cne $task.taskId -or $check.scopeVerification.verdict -ne 'confirmed' -or
        $receipt.sha256 -ne $proof.review.sha256 -or $review.reviewScope.repositories[0].repositoryId -cne $pin.repository -or
        ($review.reviewScope.repositories[0].baseRevision -replace '^git:','') -cne $base -or
        ($review.reviewScope.repositories[0].targetRevision -replace '^git:','') -cne $head -or
        $review.findings.Count -or $review.agentProcessFindings.Count -or $review.heldScopeViolations.Count -or
        $check.findingVerifications.Count -or $review.findingLifecycle.Count -ne $check.lifecycleVerifications.Count) {
        throw 'Unresolved findings or unconfirmed scope.'
    }
    foreach ($item in $review.findingLifecycle) {
        $verified = @($check.lifecycleVerifications | Where-Object findingId -eq $item.findingId)
        if ($item.status -ne 'resolved' -or $verified.Count -ne 1 -or $verified[0].claimedStatus -ne 'resolved' -or
            $verified[0].verdict -ne 'confirmed') { throw 'Unresolved review history.' }
    }
    $outcomes = @{}
    foreach ($event in Read-ControlLedger $Folder) {
        if ($event.type -eq 'task-reopened' -or ($event.type -eq 'agent-result' -and $event.actor -eq 'developer')) { $outcomes.Clear() }
        if ($event.type -eq 'agent-result' -and $event.actor -in 'reviewer','review_verifier') {
            $outcomes[$event.actor] = $event
        }
    }
    foreach ($role in 'reviewer','review_verifier') {
        $event = $outcomes[$role]
        $bound = if ($role -eq 'reviewer') { $proof.review } else { $proof.verification }
        if (!$event -or $event.taskId -cne $task.taskId -or $event.eventId -cne $bound.eventId -or
            "execution-attempt:$($bound.attempt)" -notin $event.evidence) { throw 'Review was superseded.' }
    }
    $dimensions = @{}
    foreach ($entry in $review.reviewCoverage) {
        $verified = @($check.coverageVerification | Where-Object dimension -eq $entry.dimension)
        if ($dimensions.Contains($entry.dimension) -or $verified.Count -ne 1 -or $verified[0].verdict -ne 'confirmed' -or
            $verified[0].claimedStatus -ne $entry.status -or !$verified[0].evidence.Count -or
            $entry.status -notin 'blocked','covered','not-applicable','pending-downstream') { throw 'Unconfirmed coverage statement.' }
        $dimensions[$entry.dimension] = $entry.status
    }
    if (!$dimensions.testing -or !$dimensions.regression -or $dimensions.Count -ne $check.coverageVerification.Count) {
        throw 'Missing coverage statements.'
    }
    $open = @($dimensions.Keys | Where-Object { $dimensions[$_] -in 'blocked','pending-downstream' } | Sort-Object)
    $binding = [ordered]@{taskId=$task.taskId;revision=$task.revision;generation=$Owner.generation;reviewGeneration=$receipt.generation
        reviewerEvent=$proof.review.eventId;verifierEvent=$proof.verification.eventId
        repository=$pin.repository;base=$base;head=$head;tree=$pin.tree;reviewHash=$proof.review.sha256;verificationHash=$proof.verification.sha256
        openDimensions=$open;resolvedFindings=$check.lifecycleVerifications.Count}
    @{binding=$binding;pin=$pin;directory=$directory;confirmation=(Get-DeliveryFingerprint @($binding))}
}

function Get-SourceRequest($Command,$Plan) {
    if ($Command['decision'] -cne 'defer-to-replit' -or $Command['confirmation'] -cne $Plan.confirmation -or
        $Command['base'] -cne $Plan.pin.base -or $Command['head'] -cne $Plan.pin.head) { throw 'Preview this reviewed source again.' }
    $request = @{confirmation=$Plan.confirmation;binding=$Plan.binding;decision='defer-to-replit'}
    foreach ($field in 'scope','constraints','acceptance','deferredChecks') {
        $items = $Command[$field]
        if ($items -isnot [array] -or !$items.Count -or $items.Count -gt 32) { throw "Supply $field for the handoff." }
        foreach ($item in $items) {
            if ($item -isnot [string] -or !$item.Trim() -or $item.Length -gt 1500 -or $item -match '[\x00-\x1f]') { throw 'Invalid handoff item.' }
        }
        $request[$field] = $items
    }
    $request
}

function New-SourceInstructions($Request,$Digest) {
    $pin = $Request.binding
    $open = if ($pin.openDimensions.Count) { $pin.openDimensions -join ', ' } else { 'See the outstanding checks below.' }
    $sections = @(
        "# Replit | $($pin.taskId) | reviewed source"
        "Integrate the attached changes into the existing project and complete the remaining checks in Replit. Release approval is pending. Do not push, deploy or trigger live external actions."
        "## Scope"
        (($Request.scope | ForEach-Object { "- $_" }) -join "`n")
        "## Apply the reviewed changes"
        "1. Extract reviewed-source.zip outside the working tree. Preserve all local work. Record the target branch and commit, inspect overlapping changes and create an isolated integration branch."
        "2. Check changes.patch with sha256sum. The expected SHA-256 is $Digest. Stop on a mismatch. The reviewed range in $($pin.repository) is $($pin.base)..$($pin.head). Treat these commits as a snapshot. The target may have moved."
        "3. On the exact clean base, run git apply --check and git apply --index with the path to changes.patch. Confirm git write-tree returns $($pin.tree). Stop if this check fails. To undo in that clean copy only, check git apply --reverse --check before git apply --reverse --index using the same patch."
        "4. If the target differs, compare the patch with the target first. Preserve independent changes and skip equivalent edits. Prefer integrating the verified result from the exact base. If that base is unavailable, port the changes by intent, report the missing base and verify each affected area. Do not force the patch, reset the target or overwrite unrelated edits."
        "## Constraints"
        (($Request.constraints | ForEach-Object { "- $_" }) -join "`n")
        "## Checks to complete in Replit"
        "Open review coverage areas — $open"
        (($Request.deferredChecks | ForEach-Object { "- $_" }) -join "`n")
        "## Acceptance scenarios"
        (($Request.acceptance | ForEach-Object { "- $_" }) -join "`n")
        "Run the documented clean build and relevant regression suites. Use disposable test data and configured secrets only. Fix regressions introduced by this integration and rerun the affected checks. Report the target commit, changes, conflicts, exact commands, passing and failing counts, remaining blockers and rollback steps. Distinguish simulated checks from real requests. Leave unverified items open."
    )
    ($sections -join "`n`n") + "`n"
}

function Invoke-SourceHandoff($Folder,$Context,$Settings,$Owner,$Request) {
    $plan = Get-SourceReview $Folder $Context $Settings $Owner
    if ($Request.decision -cne 'defer-to-replit' -or $Request.confirmation -cne $plan.confirmation -or
        (Get-DeliveryFingerprint @($Request.binding)) -cne $plan.confirmation) { throw 'Source preview expired.' }
    $id = [guid]::NewGuid().ToString('N')
    $destination = Join-Path $Folder "source-handoffs/$id"
    foreach ($parent in $Folder,(Split-Path $destination),$destination) {
        [void][IO.Directory]::CreateDirectory($parent)
        if ([IO.File]::GetAttributes($parent) -band [IO.FileAttributes]::ReparsePoint) { throw 'Linked delivery directory.' }
    }
    $files = @(New-VerifiedPackage $plan.directory $plan.pin $destination @('zip','replit') $Request)
    $after = Get-SourceReview $Folder $Context $Settings $Owner
    if ($after.confirmation -cne $plan.confirmation) { throw 'Source preview expired.' }
    $receipt = @{id=$id;binding=$plan.binding;status='checks-deferred';releaseApproved=$false
        deferredChecks=$Request.deferredChecks;destination='Replit';createdAtUtc=[datetime]::UtcNow.ToString('o')
        artifacts=@($files | Where-Object { $_.uri -notmatch '/changes\.patch$' })}
    Assert-SourceArtifacts $Folder $receipt
    $receipt
}

function Assert-SourceArtifacts($Folder,$Receipt) {
    if ($Receipt.id -cnotmatch '^[a-f0-9]{32}$' -or $Receipt.artifacts.Count -ne 2 -or $Receipt.releaseApproved -ne $false) {
        throw 'Invalid handoff receipt.'
    }
    $directory = Join-Path $Folder "source-handoffs/$($Receipt.id)"
    foreach ($parent in $Folder,(Split-Path $directory),$directory) {
        if ([IO.File]::GetAttributes($parent) -band [IO.FileAttributes]::ReparsePoint) { throw 'Linked delivery directory.' }
    }
    foreach ($name in 'reviewed-source.zip','Replit.md') {
        $path = Join-Path $directory $name
        $file = @($Receipt.artifacts | Where-Object uri -CEQ ([uri]$path).AbsoluteUri)
        if ($file.Count -ne 1 -or [IO.File]::GetAttributes($path) -band [IO.FileAttributes]::ReparsePoint -or
            (Get-FileHash -LiteralPath $path).Hash -ne $file[0].sha256) { throw 'Source handoff integrity check failed.' }
    }
}
