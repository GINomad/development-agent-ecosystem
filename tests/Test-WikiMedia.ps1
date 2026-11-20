[CmdletBinding()]
param([string]$ConfigPath)
$ErrorActionPreference='Stop'
$repo=Split-Path -Parent $PSScriptRoot
if(-not$ConfigPath){$ConfigPath=Join-Path $repo 'config/agents.json'}
$root=Join-Path $repo ('.test-output/media-'+[guid]::NewGuid().ToString('N').Substring(0,8));$state=Join-Path $root 'state';$current=Join-Path $state 'wiki/current'
[IO.Directory]::CreateDirectory((Join-Path $current 'pages'))|Out-Null;[IO.Directory]::CreateDirectory((Join-Path $current 'media'))|Out-Null
$cfg=Get-Content -LiteralPath $ConfigPath -Raw|ConvertFrom-Json;$cfg.runtime.stateRoot=$state
$configFile=Join-Path $root 'agents.json';[IO.File]::WriteAllText($configFile,($cfg|ConvertTo-Json -Depth 80))
$bytes=[Convert]::FromBase64String('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aL1sAAAAASUVORK5CYII=')
$hash=[Security.Cryptography.SHA256]::Create();try{$sha=[BitConverter]::ToString($hash.ComputeHash($bytes)).Replace('-','').ToLowerInvariant()}finally{$hash.Dispose()}
$id=$sha+'.png';$image=Join-Path $current ('media/'+$id);[IO.File]::WriteAllBytes($image,$bytes)
$index=@{pages=@(@{id='fixture';projectId='planning-space'});schemaVersion='2.0'}
[IO.File]::WriteAllText((Join-Path $current 'index.json'),($index|ConvertTo-Json -Depth 10))
$page=@{media=@(@{relativePath='media/'+$id;sha256=$sha;mimeType='image/png';bytes=$bytes.Length})}
$pageFile=Join-Path $current 'pages/fixture.json'
function Save-Page {[IO.File]::WriteAllText($pageFile,($page|ConvertTo-Json -Depth 10))}
function Assert-Rejected([string]$MediaId) {$rejected=$false;try{& (Join-Path $repo 'scripts/Get-Wiki.ps1') -ConfigPath $configFile -MediaId $MediaId|Out-Null}catch{$rejected=$true};if(-not$rejected){throw 'Invalid media was accepted.'}}
Save-Page
$result=& (Join-Path $repo 'scripts/Get-Wiki.ps1') -ConfigPath $configFile -MediaId $id
if($result.ContentType-ne'image/png'-or$result.Bytes.Length-ne$bytes.Length){throw 'Valid published screenshot was not returned.'}
Assert-Rejected (('f'*64)+'.png');Assert-Rejected ('../'+$id)
$page.media[0].mimeType='text/html';Save-Page;Assert-Rejected $id
$page.media[0].mimeType='image/png';$page.media[0].bytes=1;Save-Page;Assert-Rejected $id
$page.media[0].bytes=$bytes.Length;Save-Page;$bytes[10]=42;[IO.File]::WriteAllBytes($image,$bytes);Assert-Rejected $id
$parseErrors=$null;$tokens=$null
$serverAst=[Management.Automation.Language.Parser]::ParseFile((Join-Path $repo 'scripts/Start-AgentDashboard.ps1'),[ref]$tokens,[ref]$parseErrors)
if($parseErrors.Count){throw 'Dashboard server syntax is invalid.'}
$sendBytes=$serverAst.Find({param($node) $node-is[Management.Automation.Language.FunctionDefinitionAst]-and$node.Name-eq'Send-Bytes'},$true)
if(-not$sendBytes){throw 'Dashboard response writer is missing.'}
& {
    . ([scriptblock]::Create($sendBytes.Extent.Text))
    $stream=[IO.MemoryStream]::new()
    $response=[pscustomobject]@{StatusCode=0;ContentType='';ContentLength64=0;Headers=@{};OutputStream=$stream}
    $imageBytes=[byte[]]@(137,80,78,71,13,10,26,10)
    Send-Bytes -Response $response -Bytes $imageBytes -ContentType 'image/png'
    $directives=@{}
    foreach($part in ([string]$response.Headers['Content-Security-Policy']).Split(';')){
        $pair=$part.Trim()-split'\s+',2
        if($pair.Count-eq2){$directives[$pair[0]]=$pair[1]}
    }
    if($directives['img-src']-ne"'self' blob:"){throw 'Authenticated Wiki blob images are blocked or image origins are too broad.'}
    foreach($directive in @('default-src','script-src','style-src','connect-src')){
        if($directives[$directive]-ne"'self'"){throw ('Dashboard origin boundary changed: '+$directive)}
    }
    if($directives['frame-ancestors']-ne"'none'"-or$directives['base-uri']-ne"'none'"){throw 'Dashboard document boundary changed.'}
    if([Convert]::ToBase64String($stream.ToArray())-ne[Convert]::ToBase64String($imageBytes)-or$response.ContentLength64-ne$imageBytes.Length-or$response.ContentType-ne'image/png'){throw 'Dashboard response changed screenshot bytes or MIME.'}
}
Write-Output 'PASS: published-only media, exact content hash, MIME, size, path boundary and browser blob-image policy.'
