[CmdletBinding()]
param(
    [ValidateSet('Preview','Install','Rollback')][string] $Action = 'Preview',
    [string] $ConfigPath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'config\agents.json'),
    [string] $CodexHome
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'AgentEcosystem.psm1') -Force
$config = Get-EcosystemConfig -ConfigPath $ConfigPath -CodexHome $CodexHome
$reviewEnabled=[bool]$config.review.monitorEnabled
$sync = if($Action -eq 'Install' -and $reviewEnabled){
    & (Join-Path $PSScriptRoot 'Sync-ReviewMonitorConfig.ps1') -ConfigPath $ConfigPath -CodexHome $CodexHome
}else{
    [pscustomobject]@{DataRoot=Resolve-EcosystemPath -Value $config.review.monitorDataRoot -Config $config -CodexHome $CodexHome}
}
$wrapper = Join-Path $PSScriptRoot 'Invoke-EnhancedReview.ps1'
$monitorRoot = Resolve-EcosystemPath -Value ([string]$config.review.monitorSkillRoot) -Config $config -CodexHome $CodexHome
$dashboard = Join-Path $monitorRoot 'scripts\open_review_dashboard.ps1'
$prLifecycle = Join-Path $PSScriptRoot 'Sync-ActiveTaskPullRequests.ps1'
$continuationRecoveryHost = Join-Path $PSScriptRoot 'Start-AgentContinuationRecoveryHost.ps1'
$weeklyKnowledgeReport = Join-Path $PSScriptRoot 'New-WeeklyKnowledgeReport.ps1'
$wikiCurator = Join-Path $PSScriptRoot 'Invoke-ScheduledWiki.ps1'
$dailyIncidentScan = Join-Path $PSScriptRoot 'Invoke-DailyHealthIncidentScan.ps1'
$powerShellPath = (Get-Command pwsh.exe -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
if (Test-Path -LiteralPath "$env:ProgramFiles\PowerShell\7\pwsh.exe") { $powerShellPath = "$env:ProgramFiles\PowerShell\7\pwsh.exe" }
$wikiPowerShellPath = $powerShellPath
if($Action -ne 'Rollback' -and $config.knowledge.wiki.PSObject.Properties['powershellExecutable'] -and -not [string]::IsNullOrWhiteSpace([string]$config.knowledge.wiki.powershellExecutable)) {
    $wikiPowerShellPath = Resolve-EcosystemPath -Value ([string]$config.knowledge.wiki.powershellExecutable) -Config $config -CodexHome $CodexHome
}
if($Action -ne 'Rollback' -and -not (Test-Path -LiteralPath $wikiPowerShellPath -PathType Leaf)) { throw "Wiki PowerShell executable was not found: $wikiPowerShellPath" }
$quote = [string][char]34
$newNames = @(
    'Development Ecosystem - PR Review Updates',
    'Development Ecosystem - PR Review Daily',
    'Development Ecosystem - PR Review Dashboard',
    'Development Ecosystem - Task PR Lifecycle',
    'Development Ecosystem - Continuation Recovery',
    'Development Ecosystem - Knowledge Weekly Report',
    'Development Ecosystem - Wiki Curator',
    'Development Ecosystem - Daily Incident Health Check'
)
$legacyNames = @(
    'Codex PR Review - Updates',
    'Codex PR Review - Daily',
    'Codex PR Review - Dashboard'
)

$specification = [pscustomobject]@{
    Action = $Action
    NewTasks = $newNames
    ReviewMonitorEnabled = $reviewEnabled
    LegacyTasks = @($legacyNames | Where-Object { Get-ScheduledTask -TaskName $_ -ErrorAction SilentlyContinue })
    PollIntervalMinutes = [int]$config.operation.automate.pollIntervalMinutes
    DailyTime = [string]$config.operation.automate.dailyTime
    Wrapper = $wrapper
    ReviewDataRoot = $sync.DataRoot
    PullRequestLifecycleIntervalMinutes = [int]$config.pipeline.pullRequests.pollIntervalMinutes
    ContinuationRecoveryIntervalMinutes = [int]$config.workflow.automaticContinuation.recoveryPollIntervalMinutes
    KnowledgeWeeklyReport = [pscustomobject]@{ Enabled=[bool]$config.knowledge.weeklyReport.enabled; DayOfWeek=[string]$config.knowledge.weeklyReport.dayOfWeek; LocalTime=[string]$config.knowledge.weeklyReport.localTime; OutputRoot=[string]$config.knowledge.weeklyReport.outputRoot }
    WikiCurator = [pscustomobject]@{ Enabled=[bool]$config.knowledge.wiki.enabled; DayOfWeek=[string]$config.knowledge.wiki.dayOfWeek; LocalTime=[string]$config.knowledge.wiki.localTime; TimeZone=[string]$config.knowledge.wiki.timeZone; OutputRoot=[string]$config.knowledge.wiki.outputRoot; Script=$wikiCurator; PowerShellExecutable=$wikiPowerShellPath }
    DailyIncidentHealthCheck = [pscustomobject]@{ Enabled=[bool]$config.health.dailyIncidentScan.enabled; LocalTime=[string]$config.health.dailyIncidentScan.localTime; LookbackHours=[int]$config.health.dailyIncidentScan.lookbackHours; Script=$dailyIncidentScan }
}
if ($Action -eq 'Preview') { return $specification }

if ($Action -eq 'Rollback') {
    foreach ($name in $newNames) {
        if (Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue) { Disable-ScheduledTask -TaskName $name | Out-Null }
    }
    foreach ($name in $legacyNames) {
        if (Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue) { Enable-ScheduledTask -TaskName $name | Out-Null }
    }
    return [pscustomobject]@{ RolledBack=$true; EnabledLegacyTasks=@($legacyNames); DisabledNewTasks=@($newNames) }
}

if($reviewEnabled){& $wrapper -Mode Manual -DryRun -ConfigPath $ConfigPath -CodexHome $CodexHome}

$principal = New-ScheduledTaskPrincipal -UserId ([Security.Principal.WindowsIdentity]::GetCurrent().Name) -LogonType Interactive -RunLevel Limited
$maintenancePrincipal = New-ScheduledTaskPrincipal -UserId ([Security.Principal.WindowsIdentity]::GetCurrent().Name) -LogonType Interactive -RunLevel Highest
$nonInteractivePrincipal = New-ScheduledTaskPrincipal -UserId ([Security.Principal.WindowsIdentity]::GetCurrent().Name) -LogonType S4U -RunLevel Limited
$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Hours 4)
$wikiSettings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Hours 12) -MultipleInstances IgnoreNew
$wikiOutputRoot = Resolve-EcosystemPath -Value ([string]$config.knowledge.wiki.outputRoot) -Config $config -CodexHome $CodexHome
$wikiSettings.Enabled = [bool]$config.knowledge.wiki.enabled
$reviewSettings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Hours 4)
$reviewSettings.Enabled = $reviewEnabled
$backgroundPowerShellArguments = '-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass'
$pollArguments = "$backgroundPowerShellArguments -File $quote$wrapper$quote -Mode Poll -ThrowOnFailure -ConfigPath $quote$ConfigPath$quote"
$dailyArguments = "$backgroundPowerShellArguments -File $quote$wrapper$quote -Mode Daily -ThrowOnFailure -ConfigPath $quote$ConfigPath$quote"
$dashboardArguments = "$backgroundPowerShellArguments -File $quote$dashboard$quote -Server -NoBrowser -DataRoot $quote$($sync.DataRoot)$quote"
$prLifecycleArguments = "$backgroundPowerShellArguments -File $quote$prLifecycle$quote -ConfigPath $quote$ConfigPath$quote"
$continuationArguments = "$backgroundPowerShellArguments -File $quote$continuationRecoveryHost$quote -ElevatedApproved -ConfigPath $quote$ConfigPath$quote"
$weeklyKnowledgeArguments = "$backgroundPowerShellArguments -File $quote$weeklyKnowledgeReport$quote -DueOnly -ConfigPath $quote$ConfigPath$quote"
$wikiCuratorArguments = "$backgroundPowerShellArguments -File $quote$wikiCurator$quote -DueOnly -ConfigPath $quote$ConfigPath$quote"
$pollAction = New-ScheduledTaskAction -Execute $powerShellPath -Argument $pollArguments
$dailyAction = New-ScheduledTaskAction -Execute $powerShellPath -Argument $dailyArguments
$dashboardAction = New-ScheduledTaskAction -Execute $powerShellPath -Argument $dashboardArguments
$prLifecycleAction = New-ScheduledTaskAction -Execute $powerShellPath -Argument $prLifecycleArguments
$continuationAction = New-ScheduledTaskAction -Execute $powerShellPath -Argument $continuationArguments
$dailyHealthArguments = $backgroundPowerShellArguments + ' -File ' + $quote + $dailyIncidentScan + $quote + ' -Repair -ThrowOnFailure -ConfigPath ' + $quote + $ConfigPath + $quote
$dailyHealthAction = New-ScheduledTaskAction -Execute $powerShellPath -Argument $dailyHealthArguments
$weeklyKnowledgeAction = New-ScheduledTaskAction -Execute $powerShellPath -Argument $weeklyKnowledgeArguments
$wikiCuratorAction = New-ScheduledTaskAction -Execute $wikiPowerShellPath -Argument $wikiCuratorArguments
$pollTrigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes ([int]$config.operation.automate.pollIntervalMinutes))
$dailyTrigger = New-ScheduledTaskTrigger -Daily -At ([string]$config.operation.automate.dailyTime)
$dashboardTrigger = New-ScheduledTaskTrigger -AtLogOn -User ([Security.Principal.WindowsIdentity]::GetCurrent().Name)
$prLifecycleTrigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes ([int]$config.pipeline.pullRequests.pollIntervalMinutes))
$continuationTrigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes ([int]$config.workflow.automaticContinuation.recoveryPollIntervalMinutes))
$weeklyKnowledgeDay = [Enum]::Parse([DayOfWeek], [string]$config.knowledge.weeklyReport.dayOfWeek, $true)
$weeklyKnowledgeAt = [DateTime]::ParseExact([string]$config.knowledge.weeklyReport.localTime, 'HH:mm', [Globalization.CultureInfo]::InvariantCulture)
$dailyHealthTrigger = New-ScheduledTaskTrigger -Daily -At ([string]$config.health.dailyIncidentScan.localTime)
$weeklyKnowledgeTrigger = New-ScheduledTaskTrigger -Weekly -WeeksInterval 1 -DaysOfWeek $weeklyKnowledgeDay -At $weeklyKnowledgeAt
$wikiCuratorTrigger = New-ScheduledTaskTrigger -Once -At ((Get-Date).Date.AddHours((Get-Date).Hour + 1)) -RepetitionInterval (New-TimeSpan -Hours 1)
# The ScheduledTasks cmdlet serializes -At in UTC on some Windows hosts.
# Use the configured wall clock directly, without a UTC suffix or fixed offset.
$today=(Get-Date).ToString('yyyy-MM-dd',[Globalization.CultureInfo]::InvariantCulture)
$dailyTrigger.StartBoundary = $today + 'T' + $config.operation.automate.dailyTime + ':00'
$dailyHealthTrigger.StartBoundary = $today + 'T' + $config.health.dailyIncidentScan.localTime + ':00'
$weeklyKnowledgeTrigger.StartBoundary = $today + 'T' + $config.knowledge.weeklyReport.localTime + ':00'
$dashboardSettings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1) -MultipleInstances IgnoreNew
$continuationSettings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1) -MultipleInstances IgnoreNew

$backupRoot = Join-Path (Get-EcosystemStateRoot -Config $config -CodexHome $CodexHome) 'scheduled-task-backup'
New-Item -ItemType Directory -Path $backupRoot -Force | Out-Null
foreach ($name in @($legacyNames + $newNames)) {
    $task = Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue
    if ($task) {
        $safeName = $name -replace '[^A-Za-z0-9.-]', '-'
        Write-Utf8NoBom -Path (Join-Path $backupRoot "$safeName.xml") -Content (Export-ScheduledTask -TaskName $name)
    }
}

$legacyDisabled = [Collections.Generic.List[string]]::new()
try {
    $dashboardSettings.Enabled = $reviewEnabled
    Register-ScheduledTask -TaskName $newNames[0] -Action $pollAction -Trigger $pollTrigger -Settings $reviewSettings -Principal $principal -Description 'Checks active assigned PRs and reruns review when code or comments change.' -Force | Out-Null
    Register-ScheduledTask -TaskName $newNames[1] -Action $dailyAction -Trigger $dailyTrigger -Settings $reviewSettings -Principal $principal -Description 'Runs the vendored ecosystem PR review monitor daily.' -Force | Out-Null
    Register-ScheduledTask -TaskName $newNames[2] -Action $dashboardAction -Trigger $dashboardTrigger -Settings $dashboardSettings -Principal $principal -Description 'Serves vendored ecosystem review reports on loopback.' -Force | Out-Null
    Register-ScheduledTask -TaskName $newNames[3] -Action $prLifecycleAction -Trigger $prLifecycleTrigger -Settings $settings -Principal $principal -Description 'Synchronizes task PR status without AI polling and routes completed PR tasks through Orchestrator for final Knowledge Keeper publication.' -Force | Out-Null
    Register-ScheduledTask -TaskName $newNames[4] -Action $continuationAction -Trigger $continuationTrigger -Settings $continuationSettings -Principal $maintenancePrincipal -Description 'Runs one hidden resident elevated recovery host; the recurring trigger is ignored while healthy and relaunches it after termination.' -Force | Out-Null
    Register-ScheduledTask -TaskName $newNames[5] -Action $weeklyKnowledgeAction -Trigger $weeklyKnowledgeTrigger -Settings $settings -Principal $nonInteractivePrincipal -Description 'Generates a Friday HTML report from verified Knowledge Keeper learning, decisions, and durable evidence without invoking AI.' -Force | Out-Null
    Register-ScheduledTask -TaskName $newNames[6] -Action $wikiCuratorAction -Trigger $wikiCuratorTrigger -Settings $wikiSettings -Principal $principal -Description 'Checks hourly and runs the configured Codex Wiki Curator once on Friday at 18:00 Europe/Kyiv, including DST changes.' -Force | Out-Null
    Register-ScheduledTask -TaskName $newNames[7] -Action $dailyHealthAction -Trigger $dailyHealthTrigger -Settings $settings -Principal $principal -Description 'Scans daily bounded failures and invokes Health Check only for incidents.' -Force | Out-Null
    foreach ($name in $newNames) {
        if (-not (Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue)) { throw "New scheduled task '$name' was not registered." }
    }
    foreach ($name in $legacyNames) {
        if (Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue) {
            Disable-ScheduledTask -TaskName $name | Out-Null
            $legacyDisabled.Add($name)
        }
    }
    Start-ScheduledTask -TaskName $newNames[2]
    Start-ScheduledTask -TaskName $newNames[4]
}
catch {
    foreach ($name in $legacyDisabled) { Enable-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue | Out-Null }
    throw
}

[pscustomobject]@{
    Installed = $true
    NewTasks = $newNames
    DisabledLegacyTasks = @($legacyDisabled)
    RollbackBackupRoot = $backupRoot
    ReviewDataRoot = $sync.DataRoot
}
