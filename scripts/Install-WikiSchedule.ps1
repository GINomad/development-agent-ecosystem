[CmdletBinding()]
param([ValidateSet('Preview','Install','Rollback')][string]$Action='Preview',[switch]$Disabled,[string]$ConfigPath,[string]$CodexHome)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if(-not $ConfigPath){$ConfigPath=Join-Path (Split-Path -Parent $PSScriptRoot) 'config/agents.json'}
Import-Module (Join-Path $PSScriptRoot 'AgentEcosystem.psm1') -Force
$config=Get-EcosystemConfig -ConfigPath $ConfigPath -CodexHome $CodexHome
$taskName='Development Ecosystem - Wiki Curator';$script=Join-Path $PSScriptRoot 'Invoke-ScheduledWiki.ps1';$policy=$config.knowledge.wiki
$powershellPath=(Get-Command pwsh.exe -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
if($Action-ne'Rollback'-and$policy.PSObject.Properties['powershellExecutable']-and-not[string]::IsNullOrWhiteSpace([string]$policy.powershellExecutable)){$powershellPath=Resolve-EcosystemPath -Value ([string]$policy.powershellExecutable) -Config $config -CodexHome $CodexHome}
if($Action-ne'Rollback'-and-not(Test-Path -LiteralPath $powershellPath -PathType Leaf)){throw "Wiki PowerShell executable was not found: $powershellPath"}
$spec=[pscustomobject]@{Action=$Action;TaskName=$taskName;Enabled=([bool]$policy.enabled -and -not $Disabled);LogonType='Interactive';DayOfWeek=[string]$policy.dayOfWeek;LocalTime=[string]$policy.localTime;TimeZone=[string]$policy.timeZone;Cadence='hourly due-check';Script=$script;PowerShellExecutable=$powershellPath}
if($Action -eq 'Preview'){return $spec}
if($Action -eq 'Rollback'){if(Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue){Unregister-ScheduledTask -TaskName $taskName -Confirm:$false};return [pscustomobject]@{Removed=$true;TaskName=$taskName}}
if(-not [bool]$policy.enabled){throw 'Wiki curator is disabled.'}
$quote=[string][char]34
$arguments='-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File '+$quote+$script+$quote+' -DueOnly -ConfigPath '+$quote+$ConfigPath+$quote
$scheduledAction=New-ScheduledTaskAction -Execute $powershellPath -Argument $arguments
$nextHour=(Get-Date).Date.AddHours((Get-Date).Hour + 1)
$trigger=New-ScheduledTaskTrigger -Once -At $nextHour -RepetitionInterval (New-TimeSpan -Hours 1)
$settings=New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Hours 12) -MultipleInstances IgnoreNew
$settings.Enabled=(-not $Disabled)
$principal=New-ScheduledTaskPrincipal -UserId ([Security.Principal.WindowsIdentity]::GetCurrent().Name) -LogonType Interactive -RunLevel Limited
Register-ScheduledTask -TaskName $taskName -Action $scheduledAction -Trigger $trigger -Settings $settings -Principal $principal -Description 'Runs the configured Codex Wiki Curator once on Friday at 18:00 Europe/Kyiv; hourly due checks preserve Kyiv DST timing.' -Force -ErrorAction Stop|Out-Null
if($Disabled){Disable-ScheduledTask -TaskName $taskName -ErrorAction Stop|Out-Null}
$installedTask=Get-ScheduledTask -TaskName $taskName -ErrorAction Stop
if($Disabled -and ($installedTask.Settings.Enabled -or [string]$installedTask.State -ne 'Disabled')){throw 'Wiki task registration did not retain its disabled state.'}
[pscustomobject]@{Installed=$true;TaskName=$taskName;Enabled=(-not $Disabled);Schedule=$spec}
