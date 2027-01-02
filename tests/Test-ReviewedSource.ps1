#Requires -Version 7.0
param([string]$OutputRoot=[IO.Path]::GetTempPath())
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot
$dir=Join-Path $OutputRoot ('source-'+[guid]::NewGuid().ToString('N').Substring(0,8))
Import-Module "$root/scripts/AgentEcosystem.psm1" -Force
. "$root/scripts/TaskOwnership.ps1"
. "$root/scripts/VerifiedDelivery.ps1"
$profile=Get-Content "$root/config/agents.json" -Raw | ConvertFrom-Json
$state=$profile.runtime.stateRoot=Join-Path $dir 'state'
$schedule=$profile.workflow.workspaceScheduling
$schedule.workspaceRoot=Join-Path $dir 'work'
$schedule.coordinatorStatePath=Join-Path $dir 'leases.json'
$repo=$profile.repositories | Where-Object id -eq 'alpha-demo-editor'
$repo.url=Join-Path $dir 'sample.git'
$repo.localWorkspace=Join-Path $dir 'reference'
$id='sample-source'
$inputs=@{ConfigPath=(Join-Path $dir 'config.json');CodexHome=$dir}
$ctx=@{TaskId=$id;ConfigPath=$inputs.ConfigPath;CodexHome=$dir}
Save-Ownership $inputs.ConfigPath $profile
$settings=Get-EcosystemConfig @inputs
$control=Join-Path $root 'scripts/Invoke-TaskControl.ps1'
$folder=Join-Path $state "tasks/$id"
$ownerPath=Get-OwnershipPath $state $id
$taskPath=Join-Path $folder 'task.json'
$runId=[guid]::NewGuid().ToString('N')
$clone=(Get-TaskWorkspaceLayout -WorkspaceRoot $schedule.workspaceRoot -TaskId $id -RepositoryId $repo.id -RunId $runId).ClonePath
function Add-FixtureRevision($Location,$Label) {
    Invoke-DeliveryGit $Location @('add','-A') | Out-Null
    Invoke-DeliveryGit $Location @('-c','user.name=Fixture','-c','user.email=fixture@example.invalid','-c','commit.gpgSign=false','commit','-qm',$Label) | Out-Null
}
function Assert-Refused([scriptblock]$Action) {
    try { & $Action | Out-Null } catch { return }
    throw 'Expected the source request to be rejected.'
}
Invoke-DeliveryGit $dir @('init','-q','-b','main',$repo.url) | Out-Null
Set-Content (Join-Path $repo.url 'sample') 'original'
Add-FixtureRevision $repo.url 'Base'
Invoke-DeliveryGit $dir @('clone','--no-hardlinks','-q',$repo.url,$clone) | Out-Null
$base=Invoke-DeliveryGit $clone @('rev-parse','HEAD')
Invoke-DeliveryGit $clone @('switch','-q','-c','change') | Out-Null
[IO.File]::WriteAllBytes((Join-Path $clone 'binary'),[byte[]](0,255,128,1))
Add-FixtureRevision $clone 'Review this change'
Save-Ownership (Join-Path $folder "workspaces/$($repo.id).json") @{taskId=$id;repositoryId=$repo.id;clonePath=$clone;branch='change'
    baseSha=$base;lifecycle='released';canonicalOrigin=$repo.url;runId=$runId;leaseId=$runId}
$task=@{taskId=$id;repositoryIds=@($repo.id);projectId='alpha';status='interrupted';revision=1;agentStatuses=@{
    orchestrator=@{status='failed'};developer=@{status='completed'};reviewer=@{status='completed'};review_verifier=@{status='completed'}}}
Save-Ownership $taskPath $task
Save-Ownership (Join-Path $folder 'workflow-routing.jsonl') @{executionMode='local-poc-delivery'}
Save-Ownership $ownerPath @{taskId=$id;version=2;status='blocked';workerPid=0;pending=@();active=$null;owner='ecosystem';generation=3;receipts=@{};formats=@();artifacts=@()}
$pins=@(Get-DeliveryPins $ctx $settings)
$head=$pins[0].head
$stamp=Get-DeliveryFingerprint $pins
$reviewPath=Join-Path $folder 'review-result.json'
$checkPath=Join-Path $folder 'review-verification.json'
$review=@{taskId=$id;reviewedRevision=$head;findings=@();agentProcessFindings=@();heldScopeViolations=@();findingLifecycle=@()
    reviewScope=@{mode='full-task-diff';repositories=@(@{repositoryId=$repo.id;baseRevision=$base;targetRevision=$head})}
    reviewCoverage=@('testing','regression' | ForEach-Object { @{dimension=$_;status='blocked'} })}
$check=@{taskId=$id;reviewedRevision=$head;verificationStatus='passed';findingVerifications=@();lifecycleVerifications=@()
    scopeVerification=@{verdict='confirmed'}
    coverageVerification=@('testing','regression' | ForEach-Object { @{dimension=$_;claimedStatus='blocked';verdict='confirmed';evidence=@('Needs target runtime')} })}
function Save-FixtureProof {
    Save-Ownership $reviewPath $review
    $check.reviewArtifactSha256=(Get-FileHash $reviewPath).Hash
    Save-Ownership $checkPath $check
    foreach ($role in 'reviewer','review_verifier') {
        $attempt=[guid]::NewGuid().ToString('N')
        Add-EcosystemUtf8Line -Path (Join-Path $folder 'task-ledger.jsonl') -Line (@{type='agent-result';eventId=[guid]::NewGuid().ToString('N')
            taskId=$id;timestampUtc=[datetime]::UtcNow.ToString('o');actor=$role;evidence=@("execution-attempt:$attempt")} | ConvertTo-Json -Compress)
        Save-RoleVerification $folder $role 1 $pins $stamp $attempt
    }
}
$request=@{action='package';purpose='reviewed-source';prepareOnly=$true;taskId=$id;formats=@('zip','replit');version=2;requestId='sample-preview'}
$review.findings=@(@{id='open'})
Save-FixtureProof
Assert-Refused { & $control @inputs -Request $request }
$review.findings=@()
$check.coverageVerification[0].verdict='rejected'
Save-FixtureProof
Assert-Refused { & $control @inputs -Request $request }
$check.coverageVerification[0].verdict='confirmed'
Save-FixtureProof
Assert-Refused { Assert-DeliveryProof $folder 1 $pins }
$preview=& $control @inputs -Request $request
if ($preview.binding.head -ne $head -or $preview.binding.openDimensions.Count -ne 2 -or (Test-Path "$folder/source-handoffs")) { throw 'Preview drift.' }
$request.prepareOnly=$false
$request.requestId='sample-package'
$request.scope=@('Example work')
$request.constraints=@('Keep independent changes')
$request.acceptance=@('Verify the sample')
$request.deferredChecks=@('Run the target tests')
$request.confirmation=$preview.confirmation
$request.head=$head
$request.base=$base
Assert-Refused { & $control @inputs -Request $request }
$request.decision='defer-to-replit'
$request.head=$base
Assert-Refused { & $control @inputs -Request $request }
$request.head=$head
$before=(Get-FileHash $taskPath).Hash
$extra=Join-Path $clone 'unexpected'
Set-Content $extra 'unreviewed'
Assert-Refused { & $control @inputs -Request $request }
[IO.File]::Delete($extra)
$reply=& $control @inputs -Request $request
$again=& $control @inputs -Request $request
if (!$reply.accepted -or $again.requestId -ne $reply.requestId) { throw 'Missing operator receipt.' }
$deadline=[datetime]::UtcNow.AddSeconds(120)
do {
    Start-Sleep -Milliseconds 300
    $owner=Read-Ownership $ownerPath
} while ($owner.status -in 'running','queued' -and [datetime]::UtcNow -lt $deadline)
$result=@{action='result';taskId=$id}
$view=(& $control @inputs -Request $result).orchestration
if (!$view.PSObject.Properties['sourceHandoff']) {throw "No handoff. $($view.status) $($view.action) $($view.nextStep)"}
$receipt=$view.sourceHandoff
if ($view.status -ne 'blocked' -or $receipt.releaseApproved -or $receipt.artifacts.Count -ne 2 -or $owner.artifacts.Count -or
    (Get-FileHash $taskPath).Hash -ne $before -or $owner.generation -ne 3 -or $receipt.binding.reviewGeneration -ne 1 -or
    @(Get-ChildItem "$folder/source-handoffs" -Directory).Count -ne 1 -or (git -C $clone status --porcelain)) {throw 'Source handoff changed state.'}
Assert-Refused { Assert-DeliveryProof $folder 1 $pins }
$output=Join-Path $folder "source-handoffs/$($receipt.id)"
$prompt=Get-Content "$output/Replit.md" -Raw
foreach ($required in $base,$head,$pins[0].tree,'Run the target tests','Verify the sample',(Get-FileHash "$output/changes.patch").Hash) {
    if (!$prompt.Contains($required)) { throw 'Incomplete target instructions.' }
}
$zip=[IO.Compression.ZipFile]::OpenRead("$output/reviewed-source.zip")
try {
    if ($zip.Entries.Count -ne 2 -or !$zip.GetEntry('changes.patch') -or !$zip.GetEntry('Replit.md')) { throw 'Unexpected source archive.' }
} finally { $zip.Dispose() }
[IO.File]::AppendAllText("$output/Replit.md",'edited')
Assert-Refused { & $control @inputs -Request $result }
'Verified source transfer, deferred checks, idempotency, tamper detection and release isolation.'
