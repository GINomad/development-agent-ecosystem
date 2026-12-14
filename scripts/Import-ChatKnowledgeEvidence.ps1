[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9._-]+$')][string] $TaskId,
    [Parameter(Mandatory)][string] $ArtifactPath,
    [ValidatePattern('^chat-[a-f0-9]{24}$')][string] $ArtifactId,
    [Parameter(Mandatory)][string] $SourceUrl,
    [ValidateSet('confirmed-by-user','confirmed-by-owner','corroborated-by-source')][string] $ConfirmationType='confirmed-by-user',
    [Parameter(Mandatory)][string] $ConfirmationEvidenceId,
    [Parameter(Mandatory)][string] $ConfirmedBy,
    [string] $ConfigPath=(Join-Path (Split-Path -Parent $PSScriptRoot) 'config/agents.json'),
    [string] $CodexHome
)

Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module (Join-Path $PSScriptRoot 'AgentEcosystem.psm1') -Force

function Test-ContainedPath([string] $Path,[string] $Root) {
    $resolved=[IO.Path]::GetFullPath($Path);$rootPath=[IO.Path]::GetFullPath($Root).TrimEnd('\','/')
    return $resolved.StartsWith($rootPath+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)
}
function Get-TextSha256([string] $Text) {
    $hash=[Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($hash.ComputeHash([Text.Encoding]::UTF8.GetBytes($Text)))).Replace('-','').ToLowerInvariant() }
    finally { $hash.Dispose() }
}

$config=Get-EcosystemConfig -ConfigPath $ConfigPath -CodexHome $CodexHome
$stateRoot=Get-EcosystemStateRoot -Config $config -CodexHome $CodexHome
$taskRoot=Join-Path $stateRoot ('tasks/'+$TaskId);$taskPath=Join-Path $taskRoot 'task.json'
if(-not(Test-Path -LiteralPath $taskPath -PathType Leaf)){throw "Task '$TaskId' was not found."}
$task=Get-Content -LiteralPath $taskPath -Raw -Encoding UTF8|ConvertFrom-Json
if([string]::IsNullOrWhiteSpace([string]$task.projectId)){throw "Task '$TaskId' has no project binding."}
$wikiRoot=Resolve-EcosystemPath -Value ([string]$config.knowledge.wiki.outputRoot) -Config $config -CodexHome $CodexHome
$source=[IO.Path]::GetFullPath($ArtifactPath)
if(-not(Test-ContainedPath $source $wikiRoot)-or-not(Test-Path -LiteralPath $source -PathType Leaf)){throw 'Chat artifact must be a readable file inside the configured Wiki output root.'}
$document=Get-Content -LiteralPath $source -Raw -Encoding UTF8|ConvertFrom-Json
$artifact=if($document.PSObject.Properties['artifactId'] -and [string]$document.artifactId){$document}else{if(-not$ArtifactId){throw 'ArtifactId is required when the Wiki page contains multiple artifacts.'};$matches=@($document.artifacts|Where-Object{[string]$_.artifactId-eq$ArtifactId});if($matches.Count-ne1){throw 'Published Wiki page does not contain exactly one requested chat artifact.'};$matches[0]}
if([string]$artifact.artifactId-notmatch'^chat-[a-f0-9]{24}$'-or[string]$artifact.threadId-notmatch'^[a-f0-9-]{36}$'-or[string]$artifact.sha256-notmatch'^[a-f0-9]{64}$'){throw 'Chat artifact identity is invalid.'}
if([string]$artifact.projectId-ne[string]$task.projectId-or[string]$artifact.projectBinding.kind-ne'configured-project-chat-scope'){throw 'Chat artifact project binding does not match the task.'}
if((Get-TextSha256 ([string]$artifact.text))-ne[string]$artifact.sha256){throw 'Chat artifact text does not match its immutable hash.'}
if($SourceUrl-ne('codex://threads/'+[string]$artifact.threadId)){throw 'SourceUrl must use the canonical Codex link for the same chat thread.'}
$ledgerPath=Join-Path $taskRoot 'task-ledger.jsonl';$confirmation=@();if(Test-Path -LiteralPath $ledgerPath){$confirmation=@(Get-Content -LiteralPath $ledgerPath -Encoding UTF8|Where-Object{$_.Trim()}|ForEach-Object{$_|ConvertFrom-Json}|Where-Object{[string]$_.eventId-eq$ConfirmationEvidenceId-and[string]$_.type-in@('user-comment','question-resolved','review-decision')})}
if($confirmation.Count-ne1-or[string]$confirmation[0].actor-ne$ConfirmedBy){throw 'ConfirmationEvidenceId must identify one permitted task event by ConfirmedBy.'}
$confirmationEvidence=@($confirmation[0].evidence);if(($confirmationEvidence-notcontains('chat-artifact:'+[string]$artifact.artifactId))-or($confirmationEvidence-notcontains('chat-thread:'+[string]$artifact.threadId))){throw 'Confirmation event must bind the same immutable chat artifact and thread.'}
$targetRelative='chat-evidence/'+[string]$artifact.artifactId+'.json';$target=Join-Path $taskRoot $targetRelative
[IO.Directory]::CreateDirectory((Split-Path -Parent $target))|Out-Null
Write-Utf8NoBomAtomic -Path $target -Content (($artifact|ConvertTo-Json -Depth 20)+[Environment]::NewLine)
[pscustomobject]@{artifactId=[string]$artifact.artifactId;threadId=[string]$artifact.threadId;artifactSha256=[string]$artifact.sha256;artifactPath=$targetRelative;sourceUrl=$SourceUrl;confirmationType=$ConfirmationType;confirmationEvidenceId=$ConfirmationEvidenceId;confirmedAtUtc=[DateTime]::UtcNow.ToString('o');confirmedBy=$ConfirmedBy}
