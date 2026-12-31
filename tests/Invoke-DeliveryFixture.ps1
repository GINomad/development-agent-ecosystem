# Run only inside Test-TaskOwnership with its disposable local profile.
param($Run,$Root,$Inputs,$Config,$Control)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$source=Join-Path $Run 'library.git'
if ((Test-Path $source) -or $source -cne $Config.repositories[0].url -or (Split-Path -Leaf $Run) -notmatch '^owner-[a-f0-9]{8}$') { throw 'Expected a new fixture.' }
Import-Module (Join-Path $Root 'scripts/AgentEcosystem.psm1') -Force
. (Join-Path $Root 'scripts/TaskOwnership.ps1')
. (Join-Path $Root 'scripts/VerifiedDelivery.ps1')
$context=@{TaskId='plain';CodexHome=$Inputs.CodexHome;ConfigPath=$Inputs.ConfigPath}
$dir=Join-Path $Config.runtime.stateRoot 'tasks/plain'
$runId=[guid]::NewGuid().ToString('N')
$layout=Get-TaskWorkspaceLayout -WorkspaceRoot $Config.workflow.workspaceScheduling.workspaceRoot -TaskId plain -RepositoryId library-app -RunId $runId
$clone=$layout.ClonePath
function Invoke-FixtureCommit($Location,$Summary) {
    Invoke-DeliveryGit $Location @('add','-A') | Out-Null
    Invoke-DeliveryGit $Location @('-c','user.name=Fixture','-c','user.email=fixture@example.invalid','-c','commit.gpgSign=false','commit','-qm',$Summary) | Out-Null
}
git init --quiet -b main $source
if ($LASTEXITCODE) { throw 'Cannot initialize disposable Git.' }
Set-Content (Join-Path $source 'value') 'base'
Invoke-FixtureCommit $source 'Initialize disposable fixture'
git clone --no-hardlinks --quiet $source $clone
if ($LASTEXITCODE) { throw 'Cannot create disposable clone.' }
$manifests=Join-Path $dir 'workspaces'
[void][IO.Directory]::CreateDirectory($manifests)
Save-Ownership (Join-Path $manifests 'library-app.json') @{taskId='plain';repositoryId='library-app';clonePath=$clone;branch='feature'
    baseSha=(git -C $clone rev-parse HEAD);lifecycle='released';canonicalOrigin=$source;runId=$runId;leaseId=$runId}
git -C $clone switch -q -c feature
Set-Content (Join-Path $clone 'value') 'feature'
Invoke-FixtureCommit $clone 'Exercise local change'
$before=@(Get-DeliveryPins $context $Config)
Set-Content (Join-Path $source 'value') 'upstream'
Set-Content (Join-Path $source 'independent') 'preserve'
Invoke-FixtureCommit $source 'Advance base'
Assert-TestDenied { Get-DeliveryPins $context $Config }
git -C $clone fetch -q origin
git -C $clone -c user.name=Fixture -c user.email=fixture@example.invalid merge --no-commit origin/main 2>&1 | Out-Null
if (!$LASTEXITCODE -or !(git -C $clone ls-files -u)) { throw 'Expected integration conflict.' }
Set-Content (Join-Path $clone 'value') 'broken'
Invoke-FixtureCommit $clone 'Exercise failing integration'
function Test-Scenario {
    if ((Get-Content (Join-Path $clone 'value')) -ne 'upstream+feature' -or (Get-Content (Join-Path $clone 'independent')) -ne 'preserve') { throw 'Regression detected.' }
}
Assert-TestDenied { Test-Scenario }
Set-Content (Join-Path $clone 'value') 'upstream+feature'
[IO.File]::WriteAllBytes((Join-Path $clone 'binary'),[byte[]](0,255,128,1))
Invoke-FixtureCommit $clone 'Preserve both independent changes'
Test-Scenario
$pins=@(Get-DeliveryPins $context $Config)
$stamp=Get-DeliveryFingerprint $pins
if ($stamp -eq (Get-DeliveryFingerprint $before)) { throw 'Stale version accepted.' }
Assert-TestDenied { Assert-DeliveryProof $dir 1 $pins }
# Simulate only the agent outputs. The host still verifies distinct attempts and hashes.
Save-Ownership (Join-Path $dir 'review-result.json') @{reviewedRevision=$pins[0].head;reviewCoverage=@(@{dimension='testing';status='covered'})
    reviewScope=@{repositories=@(@{repositoryId='library-app';baseRevision=$pins[0].base;targetRevision=$pins[0].head})}}
Save-Ownership (Join-Path $dir 'review-verification.json') @{reviewedRevision=$pins[0].head;verificationStatus='passed'
    coverageVerification=@('testing','regression' | ForEach-Object { @{dimension=$_;claimedStatus='covered';verdict='confirmed';evidence=@('Scenario passed')} })
    reviewArtifactSha256=(Get-FileHash (Join-Path $dir 'review-result.json')).Hash}
foreach ($role in 'reviewer','review_verifier') {
    $attempt=[guid]::NewGuid().ToString('N')
    Add-EcosystemUtf8Line -Path (Join-Path $dir 'task-ledger.jsonl') -Line (@{type='agent-result';eventId=[guid]::NewGuid().ToString('N')
        taskId='plain';timestampUtc=[datetime]::UtcNow.ToString('o');actor=$role;evidence=@("execution-attempt:$attempt")} | ConvertTo-Json -Compress)
    Save-RoleVerification $dir $role 1 $pins $stamp $attempt
}
Assert-DeliveryProof $dir 1 $pins
Assert-TestDenied { Assert-DeliveryProof $dir 2 $pins }
Assert-TestDenied { Assert-DeliveryProof $dir 1 $before }
$task=Read-Ownership (Join-Path $dir 'task.json')
foreach ($role in $Config.workflow.orchestration.executionModes.'local-poc-delivery'.agentSequence) { $task.agentStatuses[$role].status='completed' }
foreach ($name in 'implementation-plan','developer-publication-evidence','implementation-result','knowledge-update','task-summary') {
    Save-Ownership (Join-Path $dir "$name.json") @{taskId='plain';status='completed'}
}
Save-Ownership (Join-Path $dir 'task.json') $task
Save-Ownership (Join-Path $dir 'workflow-routing.jsonl') @{executionMode='local-poc-delivery'}
$package=@{action='package';taskId='plain';version=3;requestId='additional-package';formats=@('zip','patch','replit')}
$null=& $Control @Inputs -Request $package
$null=& $Control @Inputs -Request $package
$final=Wait-TestTask plain completed 120
foreach ($name in 'delivery.zip','changes.patch','Replit.md','report.json') {
    $file=@($final.artifacts | Where-Object { $_.uri.EndsWith("/$name") })
    if ($file.Count -ne 1 -or (Get-FileHash -LiteralPath ([uri]$file[0].uri).LocalPath).Hash -ne $file[0].sha256) { throw "Incorrect verified file $name." }
}
if (@(Get-Content (Join-Path $dir 'calls')).Count -ne 1) { throw 'Packaging restarted implementation.' }
if (git -C $clone status --porcelain) { throw 'Package verification changed checkout.' }
$result=@{action='result';taskId='plain'}
$null=& $Control @Inputs -Request $result
$zip=$final.artifacts | Where-Object { $_.uri.EndsWith('/delivery.zip') }
[IO.File]::AppendAllText(([uri]$zip.uri).LocalPath,'tampered')
Assert-TestDenied { & $Control @Inputs -Request $result }

# Simulate a previous host which attributed a nested remote probe to the
# coordinator. Only a real read of the configured ref can clear that failure.
$owner = Read-Ownership (Get-OwnershipPath $Config.runtime.stateRoot plain)
$summary = 'Delivery check failed at git ls-remote.'
$diag = @{scriptName='VerifiedDelivery.ps1';scriptStackTrace='Invoke-DeliveryGit, Get-DeliveryPins, Continue-AgentChain.ps1'}
$attempt = [guid]::NewGuid().ToString('N')
$record = & "$Root/scripts/Write-AgentFailure.ps1" @context -AgentId orchestrator -Stage failed -Summary $summary `
    -ExecutionRunId $runId -ExecutionAttemptId $attempt -Diagnostic ($diag | ConvertTo-Json -Compress)
& "$Root/scripts/Set-AgentTaskStatus.ps1" @context -AgentId health_check -AgentStatus completed -Status interrupted -Stage targeted_agent_completed | Out-Null
$doc = Read-Ownership (Join-Path $dir 'task.json')
$original = Read-Ownership $record.FailurePath
$invalid = Read-Ownership $record.FailurePath
$invalid.executionAttemptId = [guid]::NewGuid().ToString('N')
Save-Ownership $record.FailurePath $invalid
if (Resolve-RemoteCheckFailure $dir $doc $owner $context $Config) { throw 'Mismatched attempt enabled resume.' }
$invalid.executionAttemptId = $attempt
$invalid.diagnostic = '{}'
Save-Ownership $record.FailurePath $invalid
if (Resolve-RemoteCheckFailure $dir $doc $owner $context $Config) { throw 'Missing stack enabled resume.' }
Save-Ownership $record.FailurePath $original
git -C $source branch -m unavailable
try {
    try {
        $null = Resolve-RemoteCheckFailure $dir $doc $owner $context $Config
        throw 'Missing remote ref did not block recovery.'
    } catch {
        if (!$_.Exception.Data['deliveryRemoteUnavailable'] -or
            $_.Exception.Message -cne 'Delivery check failed at git ls-remote (exit 2).') { throw }
    }
    if ((Read-Ownership (Join-Path $dir 'task.json')).agentStatuses.orchestrator.status -ne 'failed') {
        throw 'Failed remote probe changed coordinator state.'
    }
} finally { git -C $source branch -m main }
if (!(Resolve-RemoteCheckFailure $dir $doc $owner $context $Config)) { throw 'Confirmed remote was not recovered.' }
$after = Read-Ownership (Join-Path $dir 'task.json')
if ($after.agentStatuses.orchestrator.status -ne 'pending' -or $after.agentStatuses.reviewer.status -ne 'completed' -or
    (Resolve-RemoteCheckFailure $dir $after $owner $context $Config)) { throw 'Recovery replayed or lost completed work.' }
Assert-DeliveryProof $dir 1 @(Get-DeliveryPins $context $Config)
Assert-TestDenied { Assert-DeliveryProof $dir 2 $pins }
