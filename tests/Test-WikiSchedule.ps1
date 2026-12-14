param([string]$OutputRoot=([IO.Path]::GetTempPath()))
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
$run=Join-Path $OutputRoot ('wiki-schedule-'+[guid]::NewGuid().ToString('N'))
try {
    [IO.Directory]::CreateDirectory($run)|Out-Null
    $config=Get-Content -LiteralPath (Join-Path $root 'config/agents.json') -Raw|ConvertFrom-Json
    $configPath=Join-Path $run 'agents.json';[IO.File]::WriteAllText($configPath,($config|ConvertTo-Json -Depth 80),[Text.UTF8Encoding]::new($false))
    $default=& (Join-Path $root 'scripts/Install-WikiSchedule.ps1') -Action Preview -ConfigPath $configPath
    $defaultHost=(Get-Command pwsh.exe -CommandType Application | Select-Object -First 1).Source
    if([string]$default.PowerShellExecutable-ne$defaultHost){throw 'Wiki schedule default host changed.'}
    $customExecutable=Join-Path $run 'pwsh.exe';[IO.File]::WriteAllText($customExecutable,'Fixture path only; never executed.')
    $config.knowledge.wiki|Add-Member -NotePropertyName powershellExecutable -NotePropertyValue $customExecutable
    $configPath=Join-Path $run 'agents.json';[IO.File]::WriteAllText($configPath,($config|ConvertTo-Json -Depth 80),[Text.UTF8Encoding]::new($false))
    $custom=& (Join-Path $root 'scripts/Install-WikiSchedule.ps1') -Action Preview -ConfigPath $configPath
    if([IO.Path]::GetFileName([string]$custom.PowerShellExecutable)-ne'pwsh.exe'){throw 'Explicit Wiki host was not selected.'}
    $config.knowledge.wiki.powershellExecutable='C:/not-a-real-host/pwsh.exe';[IO.File]::WriteAllText($configPath,($config|ConvertTo-Json -Depth 80),[Text.UTF8Encoding]::new($false))
    $rejected=$false;try{& (Join-Path $root 'scripts/Install-WikiSchedule.ps1') -Action Preview -ConfigPath $configPath|Out-Null}catch{if($_.Exception.Message-like'Wiki PowerShell executable was not found:*'){$rejected=$true}else{throw}}
    if(-not$rejected){throw 'Invalid Wiki host was accepted.'}
    function Get-ScheduledTask { param([string]$TaskName,[string]$ErrorAction) $null }
    try { $rollback=& (Join-Path $root 'scripts/Install-WikiSchedule.ps1') -Action Rollback -ConfigPath $configPath;if(-not$rollback.Removed){throw 'Rollback requires an unavailable host.'} } finally { Remove-Item Function:Get-ScheduledTask }
    $common=Get-Content -LiteralPath (Join-Path $root 'scripts/Install-EcosystemScheduledTasks.ps1') -Raw
    if($common-notmatch '\$wikiCuratorAction\s*=\s*New-ScheduledTaskAction\s+-Execute\s+\$wikiPowerShellPath' -or $common-notmatch '\$pollAction\s*=\s*New-ScheduledTaskAction\s+-Execute\s+\$powerShellPath'){throw 'Common installer does not isolate the Wiki host.'}
    [pscustomobject]@{Passed=$true;Checks=@('PowerShell 7 selected by default','explicit Wiki host previewed','invalid Wiki host rejected','rollback works without host','common installer isolates Wiki host')}
} finally {
    if(Test-Path -LiteralPath $run){$parent=[IO.Path]::GetFullPath($OutputRoot);$target=[IO.Path]::GetFullPath($run);if($target.StartsWith($parent+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)){Remove-Item -LiteralPath $target -Recurse -Force}}
}
