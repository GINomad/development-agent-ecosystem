[CmdletBinding()]
param([Parameter(Mandatory)]$Policy,[Parameter(Mandatory)][string]$Branch,
    [Parameter(Mandatory)][ValidatePattern('^[0-9a-fA-F]{40}$')][string]$Commit,
    [Parameter(Mandatory)][datetime]$QueuedAfter,[Parameter(Mandatory)][string]$TaskId,
    [Parameter(Mandatory)][string]$RepositoryId,[Parameter(Mandatory)][string]$ResultPath,
    [int]$RemediationCycle=0,[int]$MaxRemediationCycles=3,[int]$DiscoveryTimeoutMinutes=5,
    [scriptblock]$ProgressCallback)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'ExternalPipeline.ps1')
if($Policy.repositoryId -cne $RepositoryId -or @($Policy.autoQueueDefinitionIds).Count){throw 'Expected a matching observation-only CI policy.'}
$definitions=@($Policy.pipelines)
if(-not $definitions.Count){throw 'Missing pipeline definitions.'}
$start=[datetime]::UtcNow
$discovery=$start.AddMinutes($DiscoveryTimeoutMinutes)
$timeout=$start.AddHours(2)
do {
    $runs=@()
    $missing=0
    $pending=0
    foreach($definition in $definitions){
        $latest=Get-ExternalPipelineRuns $definition $Policy.provider $RepositoryId $Branch $Commit |
            Where-Object {$_.Created -ge $QueuedAfter.ToUniversalTime()} |
            Sort-Object Created,@{Expression={$_.Run.id}} -Descending | Select-Object -First 1
        if(-not $latest){$missing++;continue}
        if($latest.Run.result -eq 'pending'){
            $pending++
            if([datetime]::UtcNow -lt $timeout -and $DiscoveryTimeoutMinutes -gt 0){continue}
            if($DiscoveryTimeoutMinutes -eq 0){continue}
            $latest.Run.result='timedOut'
        }
        $runs+=$latest.Run
    }
    if($runs.Count -eq $definitions.Count -or $DiscoveryTimeoutMinutes -eq 0 -or
       ($missing -and [datetime]::UtcNow -ge $discovery) -or [datetime]::UtcNow -ge $timeout){break}
    if($ProgressCallback){& $ProgressCallback 'pipeline_wait' "Waiting for $($Policy.provider) on $Branch." "$missing missing, $pending running."|Out-Null}
    Start-Sleep -Seconds 20
}while($true)
$overall=if(-not $runs.Count){'no-run'}elseif($runs.Count -ne $definitions.Count -or @($runs|Where-Object {$_.result -ne 'succeeded'}).Count){'non-success'}else{'succeeded'}
$category=if($overall -eq 'succeeded'){'none'}else{'unknown'}
$output=[ordered]@{
    taskId=$TaskId;repositoryId=$RepositoryId;observedAtUtc=[datetime]::UtcNow.ToString('o')
    branch=$Branch;commit=$Commit;queuedDefinitionIds=@();runs=$runs;overallResult=$overall
    failureClassification=@{category=$category;developerEligible=$false;matchedSignals=@()}
    remediation=@{status='not-applicable';cycle=$RemediationCycle;maxCycles=$MaxRemediationCycles;failureSignature=$null;targetAgentId=$null;reason='Observation only. Inspect the linked CI evidence before remediation.'}
    summary="$($Policy.provider) $overall for $Branch at $Commit. $($runs.Count)/$($definitions.Count) terminal results, $missing missing, $pending pending at last poll."
}
Import-Module (Join-Path $PSScriptRoot 'AgentEcosystem.psm1')
Write-Utf8NoBomAtomic -Path $ResultPath -Content ($output|ConvertTo-Json -Depth 10)
[pscustomobject]$output
