param(
    [Parameter(Mandatory)][string]$TaskRoot,
    [Parameter(Mandatory)][string]$TaskId,
    [Parameter(Mandatory)][string]$Instruction
)
$ErrorActionPreference='Stop'
# Dashboard retries identify one finding, but the owner may have already
# approved several findings on the same independently verified artifact.
$binding=[regex]::Match($Instruction, "^Process the explicit approved review finding '(REV-[0-9]{3,})' bound to review revision '([^']+)' and artifact SHA-256 '([a-fA-F0-9]{64})'\.$")
if (-not $binding.Success) { return $Instruction }
$requested=$binding.Groups[1].Value
$revision=$binding.Groups[2].Value
$hash=$binding.Groups[3].Value
$reviewPath=Join-Path $TaskRoot 'review-result.json'
$verificationPath=Join-Path $TaskRoot 'review-verification.json'
$review=Get-Content -LiteralPath $reviewPath -Raw -Encoding UTF8 | ConvertFrom-Json
$verification=Get-Content -LiteralPath $verificationPath -Raw -Encoding UTF8 | ConvertFrom-Json
if ($review.taskId -ne $TaskId -or $review.reviewedRevision -cne $revision -or
    (Get-FileHash -LiteralPath $reviewPath -Algorithm SHA256).Hash -ne $hash -or
    $verification.taskId -ne $TaskId -or $verification.reviewedRevision -cne $revision -or
    $verification.reviewArtifactSha256 -ne $hash -or $verification.verificationStatus -ne 'passed') {
    throw 'The approved review changed before Developer dispatch. Refresh the task.'
}
$null=& (Join-Path $PSScriptRoot 'Test-AgentOutcomeArtifact.ps1') -TaskId $TaskId -AgentId review_verifier -ArtifactName 'review-verification.json' -Path $verificationPath -TaskRoot $TaskRoot
$decisions=Get-Content -LiteralPath (Join-Path $TaskRoot 'review-decisions.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$latest=@{}
foreach ($entry in $decisions.decisions) {
    if ($entry.reviewedRevision -ceq $revision -and $entry.PSObject.Properties['reviewArtifactSha256'] -and $entry.reviewArtifactSha256 -eq $hash) {
        $latest[$entry.findingId]=$entry.decision
    }
}
$approved=@(foreach ($finding in $review.findings) {
    if ($finding.id -cnotmatch '^REV-[0-9]{3,}$' -or $latest[$finding.id] -ne 'approved') { continue }
    $verified=@($verification.findingVerifications | Where-Object { $_.findingKind -eq 'product' -and $_.findingId -eq $finding.id })
    if ($verified.Count -eq 1 -and $verified[0].verdict -in @('confirmed','needs-human')) { $finding.id }
})
if ($requested -notin $approved) { throw 'Current approval required for the requested finding.' }
if ($approved.Count -eq 1) { return $Instruction }
return "$Instruction Handle all explicitly approved findings for this exact review in this run ($($approved -join ', ')). Report the change and test evidence or a blocker for each ID."
