[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9._-]+$')][string] $TaskId,
    [Parameter(Mandatory)][ValidatePattern('^[a-z][a-z0-9_]*$')][string] $AgentId,
    [Parameter(Mandatory)][ValidateLength(1,4000)][string] $Question,
    [Parameter(Mandatory)][ValidateLength(1,4000)][string] $Reason,
    [Parameter(Mandatory)][ValidateCount(1,10)][string[]] $Options,
    [Parameter(Mandatory)][ValidateLength(1,4000)][string] $RecommendedOption,
    [Parameter(Mandatory)][ValidateLength(1,4000)][string] $RecommendationRationale,
    [string[]] $Evidence = @(),
    [string] $Stage = 'waiting_for_input',
    [string] $ConfigPath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'config\agents.json'),
    [string] $CodexHome,
    [pscustomobject] $ExpectedTaskState
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'AgentEcosystem.psm1') -Force
$questionText = $Question.Trim()
if (-not $questionText) { throw 'Question cannot be empty.' }
$reasonText = $Reason.Trim()
$optionTexts = @($Options | ForEach-Object { ([string]$_).Trim() } | Where-Object { $_ })
$recommendedOptionText = $RecommendedOption.Trim()
$recommendationRationaleText = $RecommendationRationale.Trim()
if (-not $reasonText) { throw 'Reason cannot be empty.' }
if (-not $optionTexts.Count) { throw 'At least one non-empty option is required.' }
if (-not @($optionTexts | Where-Object { $_.Equals($recommendedOptionText, [StringComparison]::OrdinalIgnoreCase) }).Count) {
    throw 'RecommendedOption must exactly match one of Options.'
}
if (-not $recommendationRationaleText) { throw 'RecommendationRationale cannot be empty.' }
$config = Get-EcosystemConfig -ConfigPath $ConfigPath -CodexHome $CodexHome
if (-not @($config.agents | Where-Object { [string]$_.id -eq $AgentId }).Count) { throw "Unknown agent '$AgentId'." }
$taskPath = Join-Path (Get-EcosystemStateRoot -Config $config -CodexHome $CodexHome) "tasks\$TaskId\task.json"
if (-not (Test-Path -LiteralPath $taskPath -PathType Leaf)) { throw "Task '$TaskId' was not found." }

$humanIntervention = [pscustomobject][ordered]@{
    required = $true
    request = $questionText
    reason = $reasonText
    options = @($optionTexts)
    recommendedOption = $recommendedOptionText
    recommendationRationale = $recommendationRationaleText
}
$summaryLines = @(
    ('Your decision: {0}' -f $questionText)
    ('Why work is paused: {0}' -f $reasonText)
    'Choices:'
)
for ($index = 0; $index -lt $optionTexts.Count; $index++) {
    $summaryLines += ('{0}. {1}' -f ($index + 1), $optionTexts[$index])
}
$summaryLines += ('Recommended choice: {0}' -f $recommendedOptionText)
$summaryLines += ('Why I recommend it: {0}' -f $recommendationRationaleText)
$summary = $summaryLines -join [Environment]::NewLine
$statusParameters = @{
    TaskId=$TaskId; Status='waiting_for_input'; AgentId=$AgentId; AgentStatus='waiting'
    Stage=$Stage; Message=$summary; Actor=$AgentId; ConfigPath=$ConfigPath; CodexHome=$CodexHome
}
$taskRoot = Split-Path -Parent $taskPath
$managed = Test-Path -LiteralPath (Join-Path (Split-Path (Split-Path $taskRoot)) "operator/ownership/$TaskId.json")
Invoke-EcosystemFileLock -LockPath (Join-Path $taskRoot 'question-gate.lock') -Action {
    if ($managed) {
        . (Join-Path $PSScriptRoot 'TaskOwnership.ps1')
        $task = Read-Ownership $taskPath
        $content = @($task.revision,$questionText,$reasonText,($optionTexts -join [char]30),$recommendedOptionText) -join [char]31
        $fingerprint = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($content)))
        $binding = "question-key:$fingerprint"
        $history = @(Read-ControlLedger $taskRoot)
        $prior = $history | Where-Object { $_.type -eq 'question-opened' -and $binding -in $_.evidence } | Select-Object -Last 1
        if ($prior) {
            $decision = $history | Where-Object { $_.type -eq 'question-resolved' -and $prior.eventId -in $_.evidence } | Select-Object -Last 1
            return [pscustomobject]@{TaskId=$TaskId;QuestionId=$prior.eventId;AgentId=$prior.actor;Question=$questionText
                HumanIntervention=$prior.humanIntervention;TimestampUtc=$prior.timestampUtc;Resolved=[bool]$decision;Decision=$decision}
        }
        $Evidence = @($Evidence) + @($binding,"revision:$($task.revision)")
    }
    if ($ExpectedTaskState) {
        $transition = & (Join-Path $PSScriptRoot 'Set-AgentTaskStatus.ps1') @statusParameters -ExpectedTaskState $ExpectedTaskState
        if ($transition.Status -eq 'task-changed') { return $transition }
    }
    $event = & (Join-Path $PSScriptRoot 'Add-TaskEvent.ps1') -TaskId $TaskId -Actor $AgentId -Type 'question-opened' -Summary $summary -Evidence $Evidence -HumanIntervention $humanIntervention -ConfigPath $ConfigPath -CodexHome $CodexHome
    if (-not $ExpectedTaskState) { & (Join-Path $PSScriptRoot 'Set-AgentTaskStatus.ps1') @statusParameters | Out-Null }


    [pscustomobject]@{
        TaskId = $TaskId
        QuestionId = [string]$event.eventId
        AgentId = $AgentId
        Question = $questionText
        HumanIntervention = $humanIntervention
        TimestampUtc = [string]$event.timestampUtc
    }
}
