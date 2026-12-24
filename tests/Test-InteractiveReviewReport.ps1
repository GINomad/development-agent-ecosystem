#Requires -Version 7.4
[CmdletBinding()]
param([Parameter(Mandatory)][string]$OutputRoot,[switch]$WindowsPowerShell)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$root=Split-Path -Parent $PSScriptRoot
$skill=Join-Path $root 'plugins/development-agent-ecosystem/skills/azure-pr-review-monitor/scripts'
$reports=Join-Path $OutputRoot 'reports'
$isolated=Join-Path $OutputRoot 'review-server'
$null=New-Item -ItemType Directory -Path $reports,$isolated
function Get-TestPort {
    $listener=[Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,0)
    try { $listener.Start(); $listener.LocalEndpoint.Port } finally { $listener.Stop() }
}
function Start-TestServer([string]$Script,[string[]]$Params,[string]$Base,[string]$Log){
    $arguments=@('-NoProfile','-NonInteractive','-File',$Script)+$Params
    $quoted=@($arguments|ForEach-Object {'"'+$_+'"'})
    $hostPath=if($WindowsPowerShell -and $Script.EndsWith('open_review_dashboard.ps1')){"$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"}else{Join-Path $PSHOME 'pwsh.exe'}
    $proc=Start-Process -FilePath $hostPath -ArgumentList $quoted -PassThru -WindowStyle Hidden -RedirectStandardError "$Log.err" -RedirectStandardOutput "$Log.out"
    $servers.Add($proc)
    $end=[datetime]::UtcNow.AddSeconds(35)
    while([datetime]::UtcNow -lt $end -and !$proc.HasExited){
        try {
            if((Invoke-RestMethod "$Base/health" -NoProxy -TimeoutSec 2).status -eq 'ok'){return}
        }catch{}
        Start-Sleep -Milliseconds 200
    }
    throw "Test server failed to start. Inspect $Log.err"
}
function Get-TestPage([string]$Url){
    $r=Invoke-WebRequest -Uri $Url -NoProxy -TimeoutSec 10
    if($r.Content -is [byte[]]){return [Text.Encoding]::UTF8.GetString($r.Content)}
    [string]$r.Content
}

$reviewPort=Get-TestPort
do{$deskPort=Get-TestPort}while($deskPort -eq $reviewPort)
$reviewBase="http://127.0.0.1:$reviewPort"
$deskBase="http://127.0.0.1:$deskPort"
$launch="$deskBase/external-review-report/fixture.html"
$cfg=Get-Content (Join-Path $root 'config/agents.json') -Raw|ConvertFrom-Json
$cfg.ui.port=$deskPort
$cfg.runtime.stateRoot=Join-Path $OutputRoot 'state'
$cfg.review.monitorDataRoot=$OutputRoot
$configPath=Join-Path $OutputRoot 'fixture.json'
$cfg|ConvertTo-Json -Depth 100|Set-Content -LiteralPath $configPath
foreach($file in @('open_review_dashboard.ps1','review_report_ui.ps1')){
    Copy-Item -LiteralPath (Join-Path $skill $file) -Destination (Join-Path $isolated $file)
}
# No provider code or credentials in the test server.
@'
[CmdletBinding(SupportsShouldProcess)]
param($Action,$FindingId,$ReviewPath,$DataRoot)
if($Action -eq 'Restore'){return 'Restored'}
if($Action -ne 'Publish' -or $FindingId -notin @('RVW-100','RVW-101')){throw 'Unexpected mock action'}
Add-Content -LiteralPath (Join-Path $PSScriptRoot 'calls.txt') -Value $FindingId
if($FindingId -eq 'RVW-101' -and !(Test-Path "$PSScriptRoot/retry")){throw 'Mock provider failure'}
$end=[datetime]::UtcNow.AddSeconds(40)
while(!(Test-Path "$PSScriptRoot/release")){
    if([datetime]::UtcNow -gt $end){throw 'Mock publication barrier timed out'}
    Start-Sleep -Milliseconds 100
}
'Mock publication recorded'
'@|Set-Content -LiteralPath (Join-Path $isolated 'manage_review_findings.ps1')

$md=Join-Path $reports 'fixture.md'
$diff=Join-Path $reports 'fixture.diff'
$file=Join-Path $reports 'fixture.html'
'Demo'|Set-Content $md
@'
diff --git a/sample.ts b/sample.ts
@@ -1,1 +1,2 @@
 first
+second
@@ -5,1 +6,1 @@
-old
+new
'@|Set-Content $diff
$findings=@(foreach($i in 0..2){
    @{FindingId="RVW-10$i";Severity='MEDIUM';Title="Finding $i";File='sample.ts';Line=@(1,2,500)[$i];Disposition='actionable'
      Rule='sample';Comment='Review the new value';Why='Prevent a regression';Recommendation='Test this case';DispositionReason=''}
})
$identity=@{provider='test';repositoryConfigId='demo';pullRequestId=123;sourceCommit='head'}
($identity+@{findings=$findings})|ConvertTo-Json -Depth 5|Set-Content (Join-Path $reports 'fixture.findings.json')
$older=$identity+@{findingId='RVW-100'}
$older.sourceCommit='older'
@{items=@(($identity+@{findingId='RVW-102';externalId='555'}),$older)} |
    ConvertTo-Json -Depth 5 | Set-Content (Join-Path $OutputRoot 'published-comments.json')
$null=& (Join-Path $skill 'render_azure_review.ps1') -DiffPath $diff -ReviewPath $md -OutputPath $file -Title 'Local test' -DashboardPort $reviewPort
$rendered=[IO.File]::ReadAllText($file)
if(!$rendered.Contains('id="next-finding"') -or !$rendered.Contains('code-divider') -or !$rendered.Contains('id=''next-change''')){throw 'Missing navigation or width controls.'}
$archive=[regex]::Replace($rendered,'(?s)<style id="review-navigation"[^>]*>.*?</script>','<style id="review-navigation">/* old */</style><script>const token = body.dataset.csrf;</script>')
if($archive -eq $rendered){throw 'Legacy fixture was not created.'}
[IO.File]::WriteAllText($file,$archive)
$hash=(Get-FileHash $file).Hash
$servers=[Collections.Generic.List[object]]::new()
try{
    Start-TestServer (Join-Path $root 'scripts/Start-AgentDashboard.ps1') @('-ConfigPath',$configPath,'-NoOpen','-ReviewDashboardPort',"$reviewPort") $deskBase (Join-Path $OutputRoot 'desk')
    $offline=Get-TestPage $launch
    if(!$offline.Contains('__CODEX_REVIEW_CSRF__') -or !$offline.Contains('id="next-finding"') -or !$offline.Contains("location.pathname.startsWith('/review/')")){throw 'Offline report must remain a navigable read-only preview.'}
    Start-TestServer (Join-Path $isolated 'open_review_dashboard.ps1') @('-Server','-NoBrowser','-Port',"$reviewPort",'-DataRoot',$OutputRoot,'-ReviewPath',$md) $reviewBase (Join-Path $OutputRoot 'review')
    $page=Invoke-WebRequest -Uri $launch -NoProxy -TimeoutSec 15
    $html=[string]$page.Content
    if($page.BaseResponse.RequestMessage.RequestUri.AbsoluteUri -ne "$reviewBase/review/fixture.html" -or
       $html.Contains('__CODEX_REVIEW_CSRF__') -or !$html.Contains('id="next-finding"') -or !$html.Contains('/api/publications?') -or
       ([regex]::Matches($html,'id="review-navigation"')).Count -ne 1 -or
       $html -notmatch "data-csrf='([^']+)'"){throw 'Report failed to open in the review server session.'}
    $token=$Matches[1]
    $action=@{review='fixture.md';findingId='RVW-100';action='publish';confirmation='RVW-100'}
    $post=@{Uri="$reviewBase/api/action";NoProxy=$true;MaximumRedirection=0;TimeoutSec=10;Method='POST';ContentType='application/json';SkipHttpErrorCheck=$true}
    $denied=Invoke-WebRequest @post -Body ($action|ConvertTo-Json) -Headers @{'X-Codex-Review-Token'='expired'}
    if($denied.StatusCode -ne 403){throw 'Rejected token was accepted.'}
    $post.Headers=@{'X-Codex-Review-Token'=$token}
    $action.confirmation='wrong'
    $invalid=Invoke-WebRequest @post -Body ($action|ConvertTo-Json)
    if($invalid.StatusCode -ne 400 -or (Test-Path "$isolated/calls.txt")){throw 'Publication requires a matching finding ID.'}
    $action.confirmation='RVW-100'
    $poll=@{Uri="$reviewBase/api/publications?review=fixture.md";NoProxy=$true;TimeoutSec=8;Headers=$post.Headers}
    function Wait-PublicationState($Id,$Expected){
        $end=[datetime]::UtcNow.AddSeconds(15)
        do {
            $states=(Invoke-RestMethod @poll).publications
            if($states.$Id.state -eq $Expected){return}
            Start-Sleep -Milliseconds 100
        }while([datetime]::UtcNow -lt $end)
        throw "Expected $Id to be $Expected. Got $($states.$Id.state)"
    }
    $accepted=Invoke-WebRequest @post -Body ($action|ConvertTo-Json)
    if($accepted.StatusCode -ne 202){throw "Expected background acceptance. $($accepted.Content)"}
    Wait-PublicationState 'RVW-100' 'running'
    $duplicate=Invoke-WebRequest @post -Body ($action|ConvertTo-Json)
    if($duplicate.StatusCode -ne 202 -or ($duplicate.Content|ConvertFrom-Json).publication.state -ne 'running'){throw 'Repeated click was not coalesced.'}
    $health=Invoke-RestMethod "$reviewBase/health" -NoProxy -TimeoutSec 5
    if($health.pendingPublications -ne 1 -or !(Get-TestPage $launch).Contains('data-publication-ui="1"')){throw 'Report unavailable during publication.'}
    $restore=Invoke-RestMethod @post -Body (@{review='fixture.md';findingId='RVW-101';action='restore'}|ConvertTo-Json)
    if(!$restore.ok -or $restore.finding.FindingId -ne 'RVW-101'){throw 'Local actions blocked during publication.'}
    $action.confirmation=$action.findingId='RVW-102'
    $saved=Invoke-RestMethod @post -Body ($action|ConvertTo-Json)
    if($saved.publication.externalId -ne '555'){throw 'Previously published finding was not locked.'}
    $action.confirmation=$action.findingId='RVW-101'
    $queued=Invoke-RestMethod @post -Body ($action|ConvertTo-Json)
    if($queued.publication.state -ne 'queued'){throw 'Concurrent publications must serialize ledger updates.'}
    Set-Content "$isolated/release" 'go'
    Wait-PublicationState 'RVW-100' 'published'
    Wait-PublicationState 'RVW-101' 'failed'
    Set-Content "$isolated/retry" 'go'
    $null=Invoke-RestMethod @post -Body ($action|ConvertTo-Json)
    Wait-PublicationState 'RVW-101' 'published'
    $null=Invoke-RestMethod @post -Body ($action|ConvertTo-Json)
    if((Get-Content "$isolated/calls.txt") -join ',' -ne 'RVW-100,RVW-101,RVW-101' -or (Get-FileHash $file).Hash -ne $hash){throw 'Invalid action count or archive change.'}
    & node --test (Join-Path $PSScriptRoot 'review-publication.test.cjs') | Out-Null
    if($LASTEXITCODE){throw 'Publication UI checks failed.'}
    [pscustomobject]@{Passed=$true;MockPublications=2;MockFailures=1;ArchiveUnchanged=$true}
}finally{
    foreach($proc in $servers){if(!$proc.HasExited){Stop-Process -InputObject $proc -Force;$null=$proc.WaitForExit(10000)};$proc.Dispose()}
}
