#Requires -Version 7.0
[CmdletBinding()]
param([string]$ConfigPath=(Join-Path $PSScriptRoot '../config/agents.json'),[string]$CodexHome,[switch]$StartIfMissing)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'AgentEcosystem.psm1') -Force
$cfg=Get-EcosystemConfig -ConfigPath $ConfigPath -CodexHome $CodexHome
if($cfg.ui.listenAddress -ne '127.0.0.1'){throw 'Expected a loopback dashboard.'}
$base='http://127.0.0.1:'+([int]$cfg.ui.port)
$files=Join-Path (Get-EcosystemRoot) 'dashboard'
function Test-SetupDashboardEndpoint {
    try{$health=Invoke-RestMethod "$base/health" -MaximumRedirection 0 -TimeoutSec 5 -NoProxy}
    catch{
        $inner=$_.Exception.GetBaseException()
        if($inner -is [Net.Sockets.SocketException] -and $inner.SocketErrorCode -eq 'ConnectionRefused'){return $false}
        throw 'Dashboard endpoint unavailable or occupied. Check the selected loopback port.'
    }
    if($health.status -ne 'ok'){throw 'Another service is using the dashboard port.'}
    foreach($asset in 'index.html','app.js'){
        $page=Invoke-WebRequest "$base/$asset" -MaximumRedirection 0 -TimeoutSec 15 -NoProxy
        $expected=[IO.File]::ReadAllText((Join-Path $files $asset))
        $content=if($page.Content -is [byte[]]){[Text.Encoding]::UTF8.GetString($page.Content)}else{[string]$page.Content}
        if($asset -eq 'index.html'){
            if($content -cnotmatch 'data-session-token="[A-Za-z0-9_-]{43}"'){throw 'Dashboard page missing its session marker.'}
            $content=$content -creplace 'data-session-token="[A-Za-z0-9_-]{43}"','data-session-token="__SESSION_TOKEN__"'
        }
        if($content.TrimStart([char]0xfeff).Replace([string][char]13,'') -cne $expected.Replace([string][char]13,'')){throw "Dashboard asset mismatch: $asset. Check which installation is running."}
    }
    $true
}
$started=$false
if(-not (Test-SetupDashboardEndpoint)){
    if(-not $StartIfMissing){throw 'Dashboard is stopped.'}
    $parameters=@('-NoProfile','-NonInteractive','-File',(Join-Path $PSScriptRoot 'Start-AgentDashboard.ps1'),'-NoOpen','-ConfigPath',(Resolve-EcosystemConfigPath $ConfigPath))
    if($CodexHome){$parameters+=@('-CodexHome',(Get-DefaultCodexHome -Override $CodexHome))}
    if(@($parameters|Where-Object {$_ -match '["\r\n]'}).Count){throw 'Invalid dashboard argument.'}
    $quoted=@($parameters|ForEach-Object {'"'+$_.TrimEnd('\')+'"'})
    $child=Start-Process -FilePath (Join-Path $PSHOME 'pwsh.exe') -ArgumentList $quoted -PassThru -WindowStyle Hidden
    $started=$true
    $end=[datetime]::UtcNow.AddSeconds(60)
    do{
        Start-Sleep -Milliseconds 500
        if($child.HasExited){
            $network=[Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties()
            $port=[int]$cfg.ui.port
            if($port -in $network.GetActiveTcpListeners().Port -or
               @($network.GetActiveTcpConnections()|Where-Object {$_.LocalEndPoint.Port -eq $port}).Count){
                throw "Dashboard port $port is in use. Keep the other connection, select a free ui.port in the local profile and retry."
            }
            throw "Dashboard exited at startup. Check ui.port $port, Windows port reservations and the selected configuration."
        }
        if(Test-SetupDashboardEndpoint){break}
        if([datetime]::UtcNow -gt $end){throw 'Dashboard startup timed out.'}
    }while($true)
}
[pscustomobject]@{Healthy=$true;Started=$started;Url=$base;Assets=@('index.html','app.js')}
