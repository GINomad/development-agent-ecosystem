#Requires -Version 7.0
# Local stdio client for operator chats that cannot refresh MCP discovery in place.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('get_overview','find_guides','read_guide','list_knowledge','read_knowledge')][string]$Tool,
    [hashtable]$Arguments=@{},
    [string]$ConfigPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:ECOSYSTEM_MCP_SESSION_PATH){throw 'Use the task MCP server in managed runs.'}
$psi=[Diagnostics.ProcessStartInfo]::new()
$psi.FileName=(Get-Process -Id $PID).Path
$psi.UseShellExecute=$false
$psi.CreateNoWindow=$true
$psi.RedirectStandardInput=$true
$psi.RedirectStandardOutput=$true
$psi.StandardInputEncoding=$psi.StandardOutputEncoding=[Text.UTF8Encoding]::new($false)
foreach($arg in @('-NoProfile','-NonInteractive','-File',(Join-Path $PSScriptRoot 'Start-EcosystemChatMcpServer.ps1'))){$psi.ArgumentList.Add($arg)}
if($ConfigPath){$psi.ArgumentList.Add('-ConfigPath');$psi.ArgumentList.Add([IO.Path]::GetFullPath($ConfigPath))}
$process=[Diagnostics.Process]::Start($psi)
function Send-ChatRequest($Request){
    $process.StandardInput.WriteLine((ConvertTo-Json -InputObject $Request -Depth 10 -Compress))
    if(-not $Request.ContainsKey('id')){return}
    $read=$process.StandardOutput.ReadLineAsync()
    if(-not $read.Wait(45000) -or -not $read.Result){throw 'Chat MCP server did not respond.'}
    $reply=$read.Result|ConvertFrom-Json
    if($reply.id -ne $Request.id -or $reply.PSObject.Properties['error']){throw 'Chat MCP rejected the request.'}
    $reply.result
}
try{
    $init=Send-ChatRequest @{jsonrpc='2.0';id=1;method='initialize';params=@{clientInfo=@{name='ecosystem-chat-client';version='1.0'};capabilities=@{};protocolVersion='2025-06-18'}}
    if($init.serverInfo.name -ne 'ecosystem-chat'){throw 'Unexpected MCP server.'}
    Send-ChatRequest @{jsonrpc='2.0';method='notifications/initialized'}
    $response=Send-ChatRequest @{jsonrpc='2.0';id=2;method='tools/call';params=@{name=$Tool;arguments=$Arguments}}
    if($response.isError){throw $response.content[0].text}
    $response.content[0].text
}finally{
    $process.StandardInput.Close()
    if(-not $process.WaitForExit(3000)){$process.Kill();$process.WaitForExit()}
    $process.Dispose()
}
