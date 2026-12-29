#Requires -Version 7.0
# Run by Test-ObsidianCatalog with its freshly published, isolated vault.
[CmdletBinding()]
param([Parameter(Mandatory)][string]$ConfigPath,[Parameter(Mandatory)][string]$Published)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$start=[Diagnostics.ProcessStartInfo]::new()
$start.FileName=(Get-Process -Id $PID).Path
$start.UseShellExecute=$false
$start.CreateNoWindow=$true
$start.RedirectStandardInput=$start.RedirectStandardOutput=$true
$start.StandardInputEncoding=$start.StandardOutputEncoding=[Text.UTF8Encoding]::new($false)
$start.Environment.Remove('ECOSYSTEM_MCP_SESSION_PATH')|Out-Null
foreach($arg in @('-NoProfile','-NonInteractive','-File',(Join-Path $PSScriptRoot '../scripts/Start-EcosystemChatMcpServer.ps1'),'-ConfigPath',$ConfigPath)){$start.ArgumentList.Add($arg)}
$process=[Diagnostics.Process]::Start($start)
$script:seq=0
function Invoke-ChatRpc([string]$Method,$Data){
    $script:seq++
    $request=@{jsonrpc='2.0';id=$script:seq;method=$Method;params=$Data}
    $process.StandardInput.WriteLine(($request|ConvertTo-Json -Depth 10 -Compress))
    $line=$process.StandardOutput.ReadLineAsync()
    if(-not $line.Wait(45000) -or -not $line.Result){throw "No response to $Method"}
    $reply=$line.Result|ConvertFrom-Json
    if($reply.id -ne $script:seq){throw 'Wrong request id.'}
    $reply
}
function Invoke-ChatTest([string]$Tool,$Data,[switch]$Reject){
    $result=(Invoke-ChatRpc 'tools/call' @{name=$Tool;arguments=$Data}).result
    if($result.isError -ne $Reject.IsPresent){throw "Unexpected $Tool result for request $script:seq"}
    if(-not $Reject){$result.content[0].text|ConvertFrom-Json}
}
try{
    # Codex probes discovery before falling back to initialize. A duplicate
    # response here would be consumed as the initialize reply.
    if((Invoke-ChatRpc 'server/discover' @{}).error.code -ne -32601){throw 'Discovery fallback failed.'}
    $init=Invoke-ChatRpc 'initialize' @{protocolVersion='2025-06-18'}
    if($init.result.serverInfo.name -ne 'ecosystem-chat'){throw 'Unexpected server.'}
    $process.StandardInput.WriteLine('{"jsonrpc":"2.0","method":"notifications/initialized"}')
    $tools=(Invoke-ChatRpc 'tools/list' @{}).result.tools
    if(($tools.name -join ',') -ne 'get_overview,find_guides,read_guide,list_knowledge,read_knowledge' -or
       @($tools|Where-Object {-not $_.annotations.readOnlyHint}).Count){throw 'Unexpected chat capabilities.'}
    if((Invoke-ChatRpc 'tools/call' @{name='write_note';arguments=@{}}).error.code -ne -32602){throw 'Unexpected write tool.'}
    $map=Invoke-ChatTest get_overview @{projectId='beta'}
    if($map.projects.Count -ne 1 -or $map.projects[0].projectId -ne 'sample-beta' -or $map.projects[0].records -ne 2 -or
        $map.projects[0].guides -ne 1 -or 'find-project-knowledge' -notin $map.skills){throw 'Project aliases or skills missing.'}
    $guide=(Invoke-ChatTest find_guides @{query='Earlier details'}).items[0]
    $request=@{name=$guide.name;projectId='beta';revision=$guide.revision}
    $page=Invoke-ChatTest read_guide $request
    if($page.text -notmatch 'Check the item' -or $page.references[0].version -ne 1 -or $page.references[0].citedVersion -ne 1){throw 'Guide citation missing.'}
    $hit=(Invoke-ChatTest list_knowledge @{projectId='sample-beta';query='end of detail';fullText=$true;tags=@('second')}).items[0]
    if($hit.status -ne 'proposed' -or $hit.projectId -ne 'beta'){throw 'Lost source status or scope.'}
    $read=@{name=$hit.name;projectId='beta'}
    $first=Invoke-ChatTest read_knowledge $read
    foreach($card in @($first,$page)){
        if($map.storageMode -eq 'folders'){
            if($card.sourceUri -notlike 'file:*' -or $card.PSObject.Properties['obsidianUri'] -or -not (Test-Path -LiteralPath ([uri]$card.sourceUri).LocalPath)){throw 'Invalid local folder link.'}
        }elseif($card.sourceUri -notlike 'obsidian://*' -or $card.obsidianUri -ne $card.sourceUri){throw 'Invalid Obsidian link.'}
    }
    $more=$read+@{offset=$first.nextOffset}
    Invoke-ChatTest read_knowledge $more -Reject
    Invoke-ChatTest read_knowledge ($more+@{revision=('0'*64)}) -Reject
    $tail=Invoke-ChatTest read_knowledge ($more+@{revision=$first.revision})
    if($first.nextOffset -ne 6000 -or $tail.text -notmatch 'End of detail' -or $null -ne $tail.nextOffset){throw 'Incomplete continuation.'}
    Invoke-ChatTest read_knowledge @{projectId='global';name=$hit.name} -Reject
    Invoke-ChatTest read_knowledge @{projectId='beta';name='../Personal/private.md'} -Reject
    Invoke-ChatTest find_guides @{projectId='missing'} -Reject
    Invoke-ChatTest get_overview @{path='other'} -Reject
    # Stub edits in the isolated test vault must not become trusted content.
    foreach($check in @(@('Topics/sample.md','read_guide',$request),@('Catalog/kn-222222222222222222222222.md','read_knowledge',$read))){
        $file=Join-Path $Published $check[0]
        $original=[IO.File]::ReadAllBytes($file)
        try{
            [IO.File]::AppendAllText($file,'drift')
            Invoke-ChatTest $check[1] $check[2] -Reject
        }finally{[IO.File]::WriteAllBytes($file,$original)}
    }
}finally{
    $process.StandardInput.Close()
    if(-not $process.WaitForExit(3000)){$process.Kill();$process.WaitForExit()}
    $process.Dispose()
}

# Exercise a live installation update without touching a shared module or
# changing the operator's profile. Keep the same process and JSON-RPC session.
$fixture=Join-Path (Split-Path -Parent $ConfigPath) ('chat-reload-'+[guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($fixture)|Out-Null
$server=Join-Path $fixture 'Start-EcosystemChatMcpServer.ps1'
Copy-Item -LiteralPath $start.ArgumentList[3] -Destination $server
$start.ArgumentList[3]=$server
$module=Join-Path $fixture 'AgentEcosystem.psm1'
$reader=Join-Path $fixture 'ChatKnowledge.ps1'
$provider=@'
function Get-ChatToolCatalog { @{name='get_overview'} }
function Invoke-ChatKnowledgeTool($Config,$Tool,$Values) { @{profile=$Config;reader='first'} }
'@
[IO.File]::WriteAllText($reader,$provider)
[IO.File]::WriteAllText($module,"function Get-EcosystemConfig { throw 'Old profile validator' }")
$process=[Diagnostics.Process]::Start($start)
try{
    $null=Invoke-ChatRpc 'initialize' @{protocolVersion='2025-06-18'}
    Invoke-ChatTest get_overview @{} -Reject
    [IO.File]::WriteAllText($module,"function Get-EcosystemConfig { 'updated' }")
    $map=Invoke-ChatTest get_overview @{}
    if($map.profile -ne 'updated' -or $map.reader -ne 'first'){throw 'Chat kept the previous config validator.'}
    [IO.File]::WriteAllText($reader,$provider.Replace('first','second'))
    if((Invoke-ChatTest get_overview @{}).reader -ne 'second'){throw 'Chat kept the previous reader.'}
    [IO.File]::WriteAllText($module,"function Get-EcosystemConfig { throw 'Profile rejected' }")
    Invoke-ChatTest get_overview @{} -Reject
}finally{
    $process.StandardInput.Close()
    if(-not $process.WaitForExit(3000)){$process.Kill();$process.WaitForExit()}
    $process.Dispose()
}
