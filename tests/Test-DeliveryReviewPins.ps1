Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
Import-Module (Join-Path $root 'scripts/AgentEcosystem.psm1') -Force
. (Join-Path $root 'scripts/TaskOwnership.ps1')
. (Join-Path $root 'scripts/VerifiedDelivery.ps1')
$dir = Join-Path $PSScriptRoot ('.delivery-pins-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($dir)
function Expect-Denied([scriptblock]$Action) {
    $denied = $false
    try { & $Action } catch { $denied = $true }
    if (!$denied) { throw 'Expected rejection.' }
}
try {
    $old = 'a' * 40; $base = 'b' * 40; $head = 'c' * 40
    $pins = @([ordered]@{repository='fixture';base=$base;head=$head;tree=('d' * 40)})
    $stamp = Get-DeliveryFingerprint $pins
    $review = @{reviewedRevision=$head; reviewCoverage=@(@{dimension='testing';status='covered'}); reviewScope=@{repositories=@(@{repositoryId='fixture';baseRevision=$old;targetRevision=$head})}}
    $reviewPath = Join-Path $dir 'review-result.json'
    $checkPath = Join-Path $dir 'review-verification.json'
    Save-Ownership $reviewPath $review
    $events = @(
        @{actor='reviewer';type='agent-result';eventId='review-event';evidence=@('execution-attempt:review-attempt')},
        @{actor='review_verifier';type='agent-result';eventId='verify-event';evidence=@('execution-attempt:verify-attempt')}
    )
    $events | ForEach-Object { Add-Content -LiteralPath (Join-Path $dir 'task-ledger.jsonl') -Value ($_ | ConvertTo-Json -Compress) }
    Expect-Denied { Save-RoleVerification $dir reviewer 1 $pins $stamp 'review-attempt' }
    if (Test-Path (Join-Path $dir 'verified-reviewer.json')) { throw 'Stale review received a receipt.' }
    $review.reviewScope.repositories[0].baseRevision = $base
    Save-Ownership $reviewPath $review
    Save-RoleVerification $dir reviewer 1 $pins $stamp 'review-attempt'
    $verification = @{reviewedRevision=$head;verificationStatus='passed';reviewArtifactSha256=('0' * 64)
        coverageVerification=@('testing','regression' | ForEach-Object { @{dimension=$_;claimedStatus='covered';verdict='confirmed';evidence=@('checked')} })}
    Save-Ownership $checkPath $verification
    Expect-Denied { Save-RoleVerification $dir review_verifier 1 $pins $stamp 'verify-attempt' }
    if (Test-Path (Join-Path $dir 'verified-review_verifier.json')) { throw 'Unbound verification received a receipt.' }
    $verification.reviewArtifactSha256 = (Get-FileHash $reviewPath).Hash
    Save-Ownership $checkPath $verification
    Save-RoleVerification $dir review_verifier 1 $pins $stamp 'verify-attempt'
    Assert-DeliveryProof $dir 1 $pins
    Write-Output 'PASS: stale base rejected before receipt; wrong review hash rejected; current review and independent verification pass delivery proof.'
} finally {
    Remove-Item -LiteralPath $dir -Recurse -Force
}
