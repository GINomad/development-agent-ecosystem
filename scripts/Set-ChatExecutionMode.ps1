#Requires -Version 7.0
# Omitting -Mode is a read. No task, credential, prompt or URL is recorded.
[CmdletBinding(SupportsShouldProcess)]
param(
    [ValidateSet('ask','chat','ecosystem','inherit')][string]$Mode,
    [string]$ProjectId,
    [string]$ConfigPath=(Join-Path $PSScriptRoot '../config/agents.json'),
    [string]$CodexHome
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:ECOSYSTEM_MCP_SESSION_PATH){throw 'Only an operator can change chat routing.'}
Import-Module (Join-Path $PSScriptRoot 'AgentEcosystem.psm1') -Force
$config=Get-EcosystemConfig -ConfigPath $ConfigPath -CodexHome $CodexHome
$state=Get-EcosystemStateRoot -Config $config -CodexHome $CodexHome
$profile=Join-Path $state 'operator/chat-execution.local.json'
if($ProjectId -and $ProjectId -cnotin @($config.projects|Where-Object enabled|ForEach-Object id)){throw 'Choose an enabled project ID.'}
if($Mode -eq 'inherit' -and -not $ProjectId){throw 'Use ask to reset the default.'}
function Read-ChatPreference {
    if(-not (Test-Path -LiteralPath $profile)){return @{default='ask';projects=@{}}}
    if((Get-Item -LiteralPath $profile -Force).Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'Linked preference file.'}
    $settings=Get-Content -LiteralPath $profile -Raw|ConvertFrom-Json -AsHashtable
    if($settings.default -cnotin @('ask','chat','ecosystem') -or $settings.projects -isnot [Collections.IDictionary] -or
       @($settings.projects.Values|Where-Object {$_ -cnotin @('ask','chat','ecosystem')}).Count){throw 'Invalid preference. Ask for the route.'}
    return $settings
}
if($Mode -and $PSCmdlet.ShouldProcess('Local operator profile',"Save task mode $Mode")){
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $profile))
    Invoke-EcosystemFileLock -LockPath ($profile+'.lock') -Action {
        $settings=Read-ChatPreference
        if(-not $ProjectId){$settings.default=$Mode.ToLowerInvariant()}
        elseif($Mode -eq 'inherit'){$settings.projects.Remove($ProjectId)}
        else{$settings.projects[$ProjectId]=$Mode.ToLowerInvariant()}
        Write-Utf8NoBomAtomic -Path $profile -Content ($settings|ConvertTo-Json -Depth 4)
    }|Out-Null
}
$settings=Read-ChatPreference
$override=$ProjectId -and $settings.projects.Contains($ProjectId)
[pscustomobject]@{
    Mode=if($override){$settings.projects[$ProjectId]}else{$settings.default}
    Scope=if($override){$ProjectId}else{'default'}
    Default=$settings.default
    Projects=@($config.projects|Where-Object enabled|ForEach-Object {
        [pscustomobject]@{Id=$_.id;Name=$_.name;Mode=if($settings.projects.Contains($_.id)){$settings.projects[$_.id]}else{$settings.default}}
    })
}
