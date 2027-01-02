# Only the workflow host assembles deliverables. No commands come from a chat.
function Invoke-DeliveryGit {
    param($Directory, [string[]]$Arguments)
    $PSNativeCommandUseErrorActionPreference = $false
    $output = @(& git -C $Directory @Arguments 2>&1)
    if ($LASTEXITCODE -and $Arguments[0] -eq 'ls-remote') {
        # Raw Git diagnostics may contain credentials or private URLs.
        $failure = [InvalidOperationException]::new("Delivery check failed at git ls-remote (exit $LASTEXITCODE).")
        $failure.Data['deliveryRemoteUnavailable'] = $true
        throw $failure
    }
    if ($LASTEXITCODE) { throw "Delivery check failed at git $($Arguments[0])." }
    $output
}

function Get-DeliveryWorkspaces {
    param($Context, $Settings)
    $baseRoot = Resolve-EcosystemPath -Value $Settings.workflow.workspaceScheduling.workspaceRoot -Config $Settings -CodexHome $Context.CodexHome
    $baseRoot = [IO.Path]::GetFullPath($baseRoot)
    foreach ($workspace in & (Join-Path $PSScriptRoot 'Resolve-TaskWorkspace.ps1') @Context -AllowReleased) {
        $directory = $workspace.Path
        $repo = $Settings.repositories | Where-Object { $_.enabled -and $_.id -eq $workspace.RepositoryId } | Select-Object -First 1
        $layout = Get-TaskWorkspaceLayout -WorkspaceRoot $baseRoot -TaskId $Context.TaskId -RepositoryId $workspace.RepositoryId -RunId $workspace.RunId
        if (!$repo -or $directory -cne $layout.ClonePath -or
            (Get-Item -LiteralPath (Split-Path $directory)).Attributes -band [IO.FileAttributes]::ReparsePoint -or
            (Get-Item -LiteralPath $directory).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Untrusted workspace.' }
        $origin = Invoke-DeliveryGit $directory @('remote','get-url','origin')
        if ((Get-SetupRemoteIdentity $origin) -cne (Get-SetupRemoteIdentity $repo.url)) { throw 'Origin changed.' }
        @{repository=$repo;directory=$directory}
    }
}

function Get-DeliveryBases {
    param($Context, $Settings)
    foreach ($workspace in Get-DeliveryWorkspaces $Context $Settings) {
        $directory = $workspace.directory
        $repo = $workspace.repository
        $branch = if ($repo.PSObject.Properties['baseBranch'] -and $repo.baseBranch) { $repo.baseBranch } else { $Settings.runtime.defaultBaseBranch }
        $ref = "refs/heads/$branch"
        Invoke-DeliveryGit $directory @('check-ref-format',$ref) | Out-Null
        $remote = Invoke-DeliveryGit $directory @('ls-remote','--exit-code','--refs','origin',$ref)
        $base,$name = $remote -split "\s+"
        if ($name -cne $ref -or $base -notmatch '^(?:[a-f0-9]{40}|[a-f0-9]{64})$') { throw 'Missing base branch.' }
        @{repository=$repo.id; directory=$directory; base=$base}
    }
}

function Get-DeliveryPins {
    param($Context, $Settings)
    foreach ($resolved in Get-DeliveryBases $Context $Settings) {
        $directory = $resolved.directory
        $base = $resolved.base
        if (Invoke-DeliveryGit $directory @('status','--porcelain','--untracked-files=normal')) { throw 'Uncommitted workspace changes.' }
        $head = Invoke-DeliveryGit $directory @('rev-parse','HEAD')
        $tree = Invoke-DeliveryGit $directory @('rev-parse','HEAD^{tree}')
        & git -C $directory merge-base --is-ancestor $base $head 2>$null
        if ($LASTEXITCODE) { throw 'Integration required.' }
        [ordered]@{repository=$resolved.repository;base=$base;head=$head;tree=$tree}
    }
}

function Resolve-RemoteCheckFailure {
    param($Folder, $Document, $Owner, $Context, $Settings)
    # Earlier hosts blamed a completed coordinator for a nested preflight.
    # A subsequent diagnostic has its own run ID. Bind to the actual failure
    # event on this revision, never to a message from the operator or a role.
    $reason = 'Delivery check failed at git ls-remote.'
    if ($Document.status -notin 'failed','interrupted' -or $Document['workflowProcessId'] -or
        $Document.agentStatuses.orchestrator.status -ne 'failed' -or
        $Document.agentStatuses.orchestrator.message -cne $reason -or
        $Document.agentStatuses.health_check.status -ne 'completed' -or
        ($Document.agentStatuses.Keys | Where-Object {
            $_ -ne 'orchestrator' -and $Document.agentStatuses[$_].status -in 'running','failed','waiting'
        })) { return $false }
    $current = Get-LatestActiveFailure $Folder $Document
    if (!$current) { return $false }
    $failure = $current.Failure
    if ($failure.agentId -ne 'orchestrator' -or $failure['executionAgentId'] -ne 'orchestrator' -or
        $failure['summary'] -cne $reason -or !$failure['executionRunId'] -or !$failure['executionAttemptId']) { return $false }
    try { $detail = $failure.diagnostic | ConvertFrom-Json -AsHashtable -ErrorAction Stop } catch { return $false }
    if (!$detail -or [IO.Path]::GetFileName($detail['scriptName']) -ne 'VerifiedDelivery.ps1' -or
        $detail['scriptStackTrace'] -notmatch 'Invoke-DeliveryGit\b' -or $detail['scriptStackTrace'] -notmatch 'Get-DeliveryPins\b' -or
        $detail['scriptStackTrace'] -notmatch 'Continue-AgentChain\.ps1\b') { return $false }
    $last = Read-ControlLedger $Folder | Where-Object {
        $_.type -in 'task-reopened','agent-failure' -or ($_.type -eq 'agent-result' -and $_.actor -ne 'health_check')
    } | Select-Object -Last 1
    if (!$last -or $last.type -ne 'agent-failure' -or $last.actor -ne 'orchestrator' -or
        $last.taskId -cne $Document.taskId -or $last.artifact -cne $current.Path -or
        "execution-run:$($failure.executionRunId)" -notin $last.evidence -or
        "execution-attempt:$($failure.executionAttemptId)" -notin $last.evidence) { return $false }

    $snapshot = Get-Content -LiteralPath (Join-Path $Folder 'task.json') -Raw | ConvertFrom-Json
    if ($snapshot.updatedAtUtc -ne $Document.updatedAtUtc -or $snapshot.revision -ne $Document.revision -or
        (Get-OrchestrationView $Folder $Owner '').questions.Count) { return $false }
    $bases = @(Get-DeliveryBases $Context $Settings)
    if (!$bases.Count -or (Compare-Object @($Document.repositoryIds) @($bases.repository) -CaseSensitive)) {
        throw 'Untrusted workspace.'
    }
    $latest = Get-LatestActiveFailure $Folder $Document
    if (!$latest -or $latest.Path -cne $current.Path -or (Get-OrchestrationView $Folder $Owner '').questions.Count) {
        throw 'Delivery checkpoint changed.'
    }
    $message = 'Remote branch check passed. Resume coordination and repeat all remaining delivery checks.'
    $updated = & (Join-Path $PSScriptRoot 'Set-AgentTaskStatus.ps1') @Context -AgentId orchestrator -AgentStatus pending `
        -ExpectedTaskState $snapshot -Stage delivery_remote_restored -Message $message
    if ($updated.Status -eq 'task-changed') { throw 'Delivery checkpoint changed.' }
    Write-ControlEvent $Context dispatch $message 'Check pending roles and current review evidence' orchestrator
    return $true
}

function Get-DeliveryFingerprint {
    param([array]$Pins)
    if (!$Pins.Count) { throw 'Missing integration pins.' }
    $bytes = [Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $Pins -Compress))
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes))
}

function Save-RoleVerification {
    param($TaskRoot, $Role, $Generation, $Pins, $Before, $Attempt)
    $stamp = Get-DeliveryFingerprint $Pins
    if ($stamp -ne $Before) { throw 'Integration required.' }
    $file = if ($Role -eq 'reviewer') { 'review-result.json' } else { 'review-verification.json' }
    $artifact = Join-Path $TaskRoot $file
    $outcome = Read-ControlLedger $TaskRoot | Where-Object {
        $_.actor -eq $Role -and $_.type -eq 'agent-result' -and "execution-attempt:$Attempt" -in $_.evidence
    } | Select-Object -Last 1
    if (!$outcome) { throw 'Missing current role outcome.' }
    $reviewPath = Join-Path $TaskRoot 'review-result.json'
    $source = Read-Ownership $reviewPath
    foreach ($pin in $Pins) {
        $scope = @($source.reviewScope.repositories | Where-Object repositoryId -eq $pin.repository)
        if ($scope.Count -ne 1 -or ($scope[0].baseRevision -replace '^git:','') -ne $pin.base -or
            ($scope[0].targetRevision -replace '^git:','') -ne $pin.head) {
            throw 'Fresh review required for the current base and HEAD.'
        }
    }
    if ($Role -eq 'review_verifier') {
        $reviewProof = Read-Ownership (Join-Path $TaskRoot 'verified-reviewer.json')
        $checked = Read-Ownership $artifact
        $reviewHash = (Get-FileHash -LiteralPath $reviewPath).Hash
        if (!$reviewProof -or $reviewProof.generation -ne $Generation -or $reviewProof.fingerprint -ne $stamp -or
            $reviewProof.attempt -eq $Attempt -or $reviewProof.eventId -eq $outcome.eventId -or
            $reviewProof.sha256 -ne $reviewHash -or $checked.reviewArtifactSha256 -ne $reviewHash -or
            $checked.verificationStatus -ne 'passed' -or $source.reviewedRevision -ne $checked.reviewedRevision) {
            throw 'Fresh independent verification of the current review is required.'
        }
    }
    $proof = @{fingerprint=$stamp;generation=$Generation;attempt=$Attempt;eventId=$outcome.eventId;sha256=(Get-FileHash -LiteralPath $artifact).Hash}
    Save-Ownership (Join-Path $TaskRoot "verified-$Role.json") $proof
}

function Get-BoundDeliveryReview {
    param($TaskRoot, $Generation, $Pins)
    $stamp = Get-DeliveryFingerprint $Pins
    $review = Read-Ownership (Join-Path $TaskRoot 'verified-reviewer.json')
    $verification = Read-Ownership (Join-Path $TaskRoot 'verified-review_verifier.json')
    foreach ($proof in $review,$verification) {
        if (!$proof -or $proof.generation -ne $Generation -or $proof.fingerprint -ne $stamp) { throw 'Fresh review required.' }
    }
    $reviewPath = Join-Path $TaskRoot 'review-result.json'
    $verificationPath = Join-Path $TaskRoot 'review-verification.json'
    $checked = Read-Ownership $verificationPath
    $source = Read-Ownership $reviewPath
    if ($review.attempt -eq $verification.attempt -or $review.eventId -eq $verification.eventId -or
        (Get-FileHash -LiteralPath $reviewPath).Hash -ne $review.sha256 -or
        (Get-FileHash -LiteralPath $verificationPath).Hash -ne $verification.sha256 -or
        $checked.reviewArtifactSha256 -ne $review.sha256 -or $checked.verificationStatus -ne 'passed' -or
        $source.reviewedRevision -ne $checked.reviewedRevision -or ($Pins.Count -eq 1 -and $Pins[0].head -ne (($checked.reviewedRevision -replace '^git:','') -split ';')[0])) {
        throw 'Fresh review required.'
    }
    @{source=$source;checked=$checked;review=$review;verification=$verification}
}

function Assert-DeliveryProof {
    param($TaskRoot, $Generation, $Pins)
    $boundReview = Get-BoundDeliveryReview $TaskRoot $Generation $Pins
    $source = $boundReview.source
    $checked = $boundReview.checked
    foreach ($dimension in 'testing','regression') {
        $coverage = @($checked.coverageVerification | Where-Object dimension -eq $dimension)
        if ($coverage.Count -ne 1 -or $coverage[0].verdict -ne 'confirmed' -or !$coverage[0].evidence.Count -or
            $coverage[0].claimedStatus -notin 'covered','not-applicable') { throw 'Independent coverage is incomplete.' }
    }
    foreach ($pin in $Pins) {
        $scope = @($source.reviewScope.repositories | Where-Object repositoryId -eq $pin.repository)
        if ($scope.Count -ne 1 -or ($scope[0].baseRevision -replace '^git:','') -ne $pin.base -or
            ($scope[0].targetRevision -replace '^git:','') -ne $pin.head) { throw 'Fresh review required.' }
        $gate = & (Join-Path $PSScriptRoot 'Test-PrePushReviewCoverage.ps1') -Review ([pscustomobject]$source) -Verification ([pscustomobject]$checked) -RepositoryId $pin.repository
        if (!$gate.Allowed) { throw 'Independent coverage is incomplete.' }
    }
}

function Test-DeliveryPatch {
    param($Directory, $Pin, $Patch)
    # A fresh temporary Git index cannot modify the operator's checkout.
    $oldIndex = $env:GIT_INDEX_FILE
    $index = "$Patch.index"
    try {
        $env:GIT_INDEX_FILE = $index
        Invoke-DeliveryGit $Directory @('read-tree',$Pin.base) | Out-Null
        Invoke-DeliveryGit $Directory @('apply','--cached','--allow-empty','--whitespace=nowarn',$Patch) | Out-Null
        if ((Invoke-DeliveryGit $Directory @('write-tree')) -ne $Pin.tree) { throw 'Patch application mismatch.' }
        Invoke-DeliveryGit $Directory @('apply','--cached','--allow-empty','--reverse','--whitespace=nowarn',$Patch) | Out-Null
        if ((Invoke-DeliveryGit $Directory @('write-tree')) -ne (Invoke-DeliveryGit $Directory @('rev-parse',($Pin.base+'^{tree}')))) {
            throw 'Patch rollback mismatch.'
        }
    } finally {
        $env:GIT_INDEX_FILE = $oldIndex
        if (Test-Path -LiteralPath $index) { [IO.File]::Delete($index) }
    }
}

function New-VerifiedPackage {
    param($Directory, $Pin, $Destination, $Formats, $SourceHandoff)
    [void][IO.Directory]::CreateDirectory($Destination)
    $patch = Join-Path $Destination 'changes.patch'
    Invoke-DeliveryGit $Directory @('diff','--binary','--full-index','--no-renames','--no-ext-diff','--no-textconv',
        '--src-prefix=a/','--dst-prefix=b/',"--output=$patch",$Pin.base,$Pin.head,'--') | Out-Null
    Test-DeliveryPatch $Directory $Pin $patch
    $files = @($patch)
    $digest = (Get-FileHash -LiteralPath $patch).Hash
    if ('replit' -in $Formats) {
        $prompt = Join-Path $Destination 'Replit.md'
        $instructions = if ($SourceHandoff) {
            New-SourceInstructions $SourceHandoff $digest
        } else {
            @"
Work in an isolated clean copy at $($Pin.base). Keep unrelated changes intact.
Verify changes.patch has SHA-256 $digest. Stop on any mismatch.
Run git apply --check changes.patch and git apply --index changes.patch.
Confirm git write-tree prints $($Pin.tree). Run the project's documented clean build,
tests and acceptance scenarios. Report failures and do not publish or deploy.
To undo in this clean copy, first check git apply --reverse --check changes.patch,
then run git apply --reverse --index changes.patch. Stop on conflicts.
"@
        }
        [IO.File]::WriteAllText($prompt, $instructions)
        $files += $prompt
    }
    if ('zip' -in $Formats) {
        $archive = Join-Path $Destination $(if ($SourceHandoff) { 'reviewed-source.zip' } else { 'delivery.zip' })
        $zip = [IO.Compression.ZipFile]::Open($archive,'Create')
        try {
            foreach ($file in $files) {
                [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip,$file,[IO.Path]::GetFileName($file)) | Out-Null
            }
        } finally { $zip.Dispose() }
        $zip = [IO.Compression.ZipFile]::OpenRead($archive)
        try {
            if ($zip.Entries.Count -ne $files.Count) { throw 'Unexpected archive contents.' }
            foreach ($file in $files) {
                $entry = $zip.GetEntry([IO.Path]::GetFileName($file))
                $stream = $entry.Open()
                try { $hash = (Get-FileHash -InputStream $stream).Hash } finally { $stream.Dispose() }
                if ($hash -ne (Get-FileHash -LiteralPath $file).Hash) { throw 'Archive entry mismatch.' }
            }
        } finally { $zip.Dispose() }
        $files += $archive
    }
    foreach ($file in $files) {
        @{uri=([uri]$file).AbsoluteUri;sha256=(Get-FileHash -LiteralPath $file).Hash;repository=$Pin.repository}
    }
}
