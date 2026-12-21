param([string]$OutputRoot=(Join-Path (Split-Path -Parent $PSScriptRoot) '.test-output/wiki-incremental'))
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
$run=Join-Path $OutputRoot ('inc-'+[guid]::NewGuid().ToString('N'))
$completed=$false
function J($Path,$Value){[IO.Directory]::CreateDirectory((Split-Path -Parent $Path))|Out-Null;[IO.File]::WriteAllText($Path,(ConvertTo-Json -InputObject $Value -Depth 80),[Text.UTF8Encoding]::new($false))}
function ReadJ($Path){Get-Content -LiteralPath $Path -Raw|ConvertFrom-Json}
function Assert($Condition,[string]$Message){if(-not$Condition){throw $Message}}
try{
    $repo=Join-Path $run 'repo';[IO.Directory]::CreateDirectory($repo)|Out-Null
    foreach($d in 'scripts','prompts','plugins','dashboard'){Copy-Item -LiteralPath (Join-Path $root $d) -Destination (Join-Path $repo $d) -Recurse -Force}
    # These tests supply a simulated model transport. Keep them independent of any installed CLI and operator data.
    [void][IO.Directory]::CreateDirectory((Join-Path $repo 'config'))
    Copy-Item -LiteralPath (Join-Path $root 'config/agents.json') -Destination (Join-Path $repo 'config/agents.json')
    Copy-Item -LiteralPath (Join-Path $root 'config/schemas') -Destination (Join-Path $repo 'config/schemas') -Recurse
    [void][IO.Directory]::CreateDirectory((Join-Path $repo 'knowledge/managed'))
    Copy-Item -LiteralPath (Join-Path $root 'knowledge/managed/global') -Destination (Join-Path $repo 'knowledge/managed/global') -Recurse
    $cfg=ReadJ (Join-Path $repo 'config/agents.json')
    ($cfg.agents|Where-Object id -eq 'wiki_curator').provider='codex'
    $cfg.runtime.stateRoot=Join-Path $run 'state'
    $cp=Join-Path $run 'agents.json';J $cp $cfg
    $cat=Join-Path $cfg.runtime.stateRoot 'knowledge-catalog';$wiki=Join-Path $cfg.runtime.stateRoot 'wiki'
    $script:entries=@();$script:artifacts=@();$env:WIKI_INC_CALLS=Join-Path $run 'calls.json';$env:WIKI_INC_ARTIFACTS=Join-Path $run 'chat.json'
    function Source([string]$Id,[string]$Feature,[int]$Version=1){
        $entry=[pscustomobject]@{id=$Id;knowledgeId=$Id;projectId='planning-space';title=$Feature;description='fixture';category='business';tags=@();status='verified';kind='fact';version=$Version;fingerprint=($Id+'-'+$Version);updatedAtUtc='2020-01-01T00:00:00Z';freshness='current';recordPath=('records/'+$Id+'/'+$Version+'.json');history=@();provenance=@();sourceBindings=@()}
        $entry.history=@(@{version=$Version;fingerprint=$entry.fingerprint;updatedAtUtc=$entry.updatedAtUtc;recordPath=$entry.recordPath})
        $record=$entry|Select-Object *;$record|Add-Member -NotePropertyName content -NotePropertyValue ('PRIVATE-RAW-'+$Id+'-v'+$Version)
        J (Join-Path $cat $entry.recordPath) $record
        $script:entries=@($script:entries|Where-Object id -ne $Id)+@($entry)
    }
    function Chat([string]$Letter,[string]$Feature,[string]$Text){
        $id='chat-'+($Letter*24);$h=[Security.Cryptography.SHA256]::Create();try{$hash=[BitConverter]::ToString($h.ComputeHash([Text.Encoding]::UTF8.GetBytes($Text))).Replace('-','').ToLowerInvariant()}finally{$h.Dispose()}
        $a=[pscustomobject]@{artifactId=$id;projectId='planning-space';threadId='01234567-1234-1234-1234-123456789abc';title=$Feature;capturedAt='2020-01-01T00:00:00Z';sha256=$hash;text=$Text;sourceIds=@();projectBinding=@{kind='fixture'};media=@()}
        $script:artifacts=@($script:artifacts|Where-Object artifactId -ne $id)+@($a)
    }
    J (Join-Path $cfg.runtime.stateRoot 'obsidian/enabled.json') @{enabled=$true}
    $script:publishedInput=''
    function SaveCatalog{
        # Publish a new MCP snapshot only for changed knowledge. This lets us
        # test upgrading a legacy Wiki generation with no durable checkpoint.
        $indexPath=Join-Path $cat 'index.json'
        J $indexPath ([ordered]@{schemaVersion='1';generatedAtUtc='2026-11-23T00:00:00Z';entries=$script:entries;categories=@();tags=@();coverage=@{}})
        $hash=(Get-FileHash $indexPath).Hash
        if($hash-ne$script:publishedInput){
            & (Join-Path $repo 'scripts/Export-ObsidianVault.ps1') -ConfigPath $cp | Out-Null
            $script:publishedInput=$hash
        }
        J $env:WIKI_INC_ARTIFACTS $script:artifacts
    }
    function RunWiki([string]$Resume=''){
        SaveCatalog
        if($Resume){& (Join-Path $repo 'scripts/Invoke-WikiCurator.ps1') -ConfigPath $cp -ResumeFromRunId $Resume}else{& (Join-Path $repo 'scripts/Invoke-WikiCurator.ps1') -ConfigPath $cp}
    }
    function Calls{if(Test-Path $env:WIKI_INC_CALLS){@(ReadJ $env:WIKI_INC_CALLS)}else{@()}}
    function Published{ReadJ (Join-Path $wiki 'current.json')}
    function PageHashes{ $p=Published;$h=@{};Get-ChildItem -LiteralPath (Join-Path $wiki ($p.generation+'/pages')) -File|ForEach-Object{$h[$_.Name]=(Get-FileHash -LiteralPath $_.FullName).Hash};$h }
    $mock=@'
param([string]$WorkingDirectory,[string[]]$Arguments,[string]$Prompt)
Set-StrictMode -Version Latest;$ErrorActionPreference='Stop'
if($Arguments -notcontains 'mcp_servers.ecosystem-chat.enabled=false'){throw 'Interactive chat MCP was not disabled for the background Wiki run.'}
function J($p,$v){[IO.Directory]::CreateDirectory((Split-Path -Parent $p))|Out-Null;[IO.File]::WriteAllText($p,(ConvertTo-Json -InputObject $v -Depth 80))}
$m=Get-Content (Join-Path $WorkingDirectory 'input/manifest.json') -Raw|ConvertFrom-Json
if($m.phase -eq 'feature-page'){
    foreach($skill in 'analyze-requirements','keep-task-knowledge','architecture-and-pattern-selection'){
        if(-not (Test-Path -LiteralPath (Join-Path $WorkingDirectory "input/skills/$skill.md"))){throw "Writer skill missing $skill"}
    }
}
if($m.phase -eq 'feature-discovery' -or $m.phase -eq 'feature-page'){
    if($Prompt -notmatch 'Obsidian snapshot' -or $Prompt -notmatch 'Skip interactive MCP calls'){throw 'Wiki phase lost the host-supplied Obsidian boundary.'}
}
foreach($entry in $m.entries){
    $file=Join-Path $WorkingDirectory ('input/'+$entry.recordPath)
    if((Test-Path -LiteralPath $file) -and (Get-FileHash -LiteralPath $file).Hash -ne $entry.recordSha256){throw 'Stage received different record bytes.'}
}
$calls=@(if(Test-Path $env:WIKI_INC_CALLS){Get-Content $env:WIKI_INC_CALLS -Raw|ConvertFrom-Json})
$calls+=@([pscustomobject]@{phase=$m.phase;root=$WorkingDirectory});J $env:WIKI_INC_CALLS $calls
if($env:WIKI_INC_FORBID_MODEL){throw 'Unexpected model call for unchanged corpus.'}
if($m.PSObject.Properties['incremental']-and$m.incremental){
    foreach($file in @(Get-ChildItem (Join-Path $WorkingDirectory 'input') -File -Recurse)){
        $raw=[IO.File]::ReadAllText($file.FullName)
        foreach($forbidden in @('PRIVATE-RAW-kn-0000000000000000000000b1-v1','PRIVATE-UNCHANGED-CHAT')){if($raw.Contains($forbidden)){throw ('Unchanged source body leaked: '+$forbidden)}}
    }
}
$out=Join-Path $WorkingDirectory 'output'
if($m.phase-eq'feature-discovery'){J (Join-Path $out 'fragment.json') @{projectId=$m.projectId;features=@()}}
elseif($m.phase-eq'feature-reduce'){
    $features=@();$ka=@();$aa=@()
    foreach($name in @(@($m.entries|ForEach-Object title)+@($m.artifacts|ForEach-Object title)|Sort-Object -Unique)){
        $id='feat-planning-space-'+$name.ToLowerInvariant();$es=@($m.entries|Where-Object title -eq $name);$as=@($m.artifacts|Where-Object title -eq $name)
        $features+=@(@{featureId=$id;projectId='planning-space';title=$name;path=('Business/'+$name+'/'+$name);sourceIds=@($es|ForEach-Object id);artifactIds=@($as|ForEach-Object artifactId)})
        $ka+=@($es|ForEach-Object{@{id=$_.id;featureId=$id}});$aa+=@($as|ForEach-Object{@{artifactId=$_.artifactId;featureId=$id}})
    }
    J (Join-Path $out 'feature-plan.json') @{features=$features;coverage=@{assignments=$ka;unclassified=@()};artifactCoverage=@{assignments=$aa;unclassified=@()}}
}elseif($m.phase-eq'feature-map'){J (Join-Path $out 'notes.json') @{notes='Mapped fixture'}}
else{
    if($env:WIKI_INC_TAMPER_CARD){[IO.File]::AppendAllText($env:WIKI_INC_TAMPER_CARD,'tamper')}
    if($env:WIKI_INC_FAIL_PAGE){return [pscustomobject]@{guardTriggered=$false;exitCode=9}}
    $id=$m.feature.featureId+'-documentation';$md='This capability supports users through a documented business workflow. Actors perform ordered operations under explicit business rules, evidence states, constraints and failure handling. Open questions remain visible and all claims retain immutable citations. '
    $md+=(@($m.entries|ForEach-Object{'[{0} v{1}]'-f$_.id,$_.version})+@($m.artifacts|ForEach-Object{'[{0} sha256:{1}]'-f$_.artifactId,$_.sha256}))-join' '
    $cite=[regex]::Match($md,'\[[^\]]+\]').Value
    $fence=([string][char]96)*3
    $md+="`n`n## User flow`n1. Open the request. $cite`n2. Review the result. $cite`n`n${fence}mermaid`nflowchart TD`nA[Open] --> B[Review]`n$fence`n`n## Exceptions`nNo further behaviour established. $cite`n`n## Sources`n- $cite"
    J (Join-Path $out ('pages/'+$id+'.json')) @{documentKind='workflow';id=$id;projectId=$m.feature.projectId;title=$m.feature.title;path=$m.feature.path;category='Business';summary='Fixture';markdown=$md;sourceIds=@($m.entries|ForEach-Object id);artifactIds=@($m.artifacts|ForEach-Object artifactId);media=@()}
    J (Join-Path $out 'coverage.json') @{assignments=@($m.entries|ForEach-Object{@{id=$_.id;pageId=$id}});unclassified=@()}
}
[pscustomobject]@{guardTriggered=$false;exitCode=0}
'@
    [IO.File]::WriteAllText((Join-Path $repo 'scripts/Invoke-GuardedCodex.ps1'),$mock)
    Add-Content -LiteralPath (Join-Path $repo 'scripts/AgentEcosystem.psm1') -Value ([Environment]::NewLine+'function Resolve-CodexCliPath { (Get-Command powershell.exe).Source }'+[Environment]::NewLine+'Export-ModuleMember -Function Resolve-CodexCliPath')
    [IO.File]::WriteAllText((Join-Path $repo 'scripts/WikiChatArtifacts.psm1'),@'
function Export-WikiChatArtifacts {
    Get-Content -LiteralPath $env:WIKI_INC_ARTIFACTS -Raw|ConvertFrom-Json|ForEach-Object{
        # The real collector emits nested hashtables; retained JSON snapshots
        # deserialize them as PSCustomObjects. Both must compare identically.
        $_.projectBinding=@{kind=$_.projectBinding.kind;workspace='fixture';threadId=$_.threadId}
        $_
    }
}
Export-ModuleMember -Function Export-WikiChatArtifacts
'@)
    Source 'kn-0000000000000000000000a1' 'A';Source 'kn-0000000000000000000000b1' 'B';Chat 'a' 'A' 'PRIVATE-UNCHANGED-CHAT'
    $first=RunWiki;Assert ($first.pages-eq2-and$first.refresh.mode-eq'full') 'Initial bootstrap did not publish two pages.'
    $vault=Join-Path $cfg.runtime.stateRoot 'obsidian/Agent Knowledge/Published'
    Assert ($first.snapshot.knowledgeProvider-eq'mcp-obsidian'-and(ReadJ (Join-Path $vault '.ecosystem.json')).run-eq$first.runId) 'Curator did not publish its MCP-backed generation to Obsidian.'
    Assert (Test-Path (Join-Path $vault 'Topics/feat-planning-space-a-documentation.md')) 'Curated topic missing from Obsidian.'
    $publishedCheckpoint=ReadJ (Join-Path $wiki ('generations/'+$first.runId+'/source-checkpoint.json'))
    Assert ($publishedCheckpoint.sources.artifacts[0].projectBinding.kind-eq'fixture'-and$publishedCheckpoint.sources.artifacts[0].projectBinding.workspace-eq'fixture') 'Fresh collector dictionary metadata was lost from the checkpoint.'
    Import-Module (Join-Path $repo 'scripts/WikiIncremental.psm1') -Force
    $referenceFixture=$script:artifacts[0]|Select-Object *
    $referenceFixture.sourceIds=@(@{id='kn-0000000000000000000000a1';version=1;fingerprint='v1'},@{id='kn-0000000000000000000000b1';version=1;fingerprint='v1'})
    $dictionaryCheckpoint=New-WikiSourceCheckpoint @() @($referenceFixture)
    $referenceFixture.projectBinding=[pscustomobject]$referenceFixture.projectBinding
    $referenceFixture.sourceIds=@([pscustomobject][ordered]@{fingerprint='v1';version=1;id='kn-0000000000000000000000b1'},[pscustomobject][ordered]@{version=1;id='kn-0000000000000000000000a1';fingerprint='v1'})
    $objectCheckpoint=New-WikiSourceCheckpoint @() @($referenceFixture)
    Assert (@((Compare-WikiSourceCheckpoint $dictionaryCheckpoint $objectCheckpoint).artifacts.dirty).Count-eq0) 'Reference key order, reference order or dictionary/object shape produced false changes.'
    # Upgrade an existing schema-3 publication which predates durable checkpoints.
    $firstRoot=Join-Path $wiki ('generations/'+$first.runId)
    $legacyIndex=ReadJ (Join-Path $firstRoot 'index.json');$legacyIndex.PSObject.Properties.Remove('sourceCheckpointSha256');J (Join-Path $firstRoot 'index.json') $legacyIndex
    Remove-Item -LiteralPath (Join-Path $firstRoot 'source-checkpoint.json')
    $initialHashes=PageHashes;$before=@(Calls).Count;$env:WIKI_INC_FORBID_MODEL='1'
    $same=RunWiki;Remove-Item Env:WIKI_INC_FORBID_MODEL
    Assert (@(Calls).Count-eq$before-and$same.refresh.reusedPages-eq2) 'Unchanged incremental scan invoked the model.'
    $sameHashes=PageHashes;foreach($key in $initialHashes.Keys){Assert ($initialHashes[$key]-eq$sameHashes[$key]) 'Unchanged page bytes changed.'}
    Source 'kn-0000000000000000000000a2' 'A';$added=RunWiki
    Assert ($added.refresh.writtenPages-eq1-and$added.refresh.reusedPages-eq1-and'kn-0000000000000000000000a2'-in$added.refresh.knowledge.added) 'Backdated new evidence did not update just its existing feature.'
    Source 'kn-0000000000000000000000c1' 'C';$new=RunWiki
    Assert ($new.pages-eq3-and$new.refresh.writtenPages-eq1-and$new.refresh.reusedPages-eq2) 'New feature rewrote unrelated pages.'
    Source 'kn-0000000000000000000000a1' 'A' 2;Chat 'a' 'A' 'Changed chat evidence'
    $changed=RunWiki;Assert ($changed.refresh.writtenPages-eq1-and'kn-0000000000000000000000a1'-in$changed.refresh.knowledge.changed) 'Revised source did not invalidate its supporting page.'
    $page=ReadJ (Join-Path $wiki ((Published).generation+'/pages/feat-planning-space-a-documentation.json'))
    Assert ($page.markdown.Contains('[kn-0000000000000000000000a1 v2]')-and-not$page.markdown.Contains('[kn-0000000000000000000000a1 v1]')) 'Revised page retained stale source version.'
    Chat 'b' 'B' 'New artifact only'
    $chatOnly=RunWiki;Assert ($chatOnly.refresh.writtenPages-eq1-and$chatOnly.refresh.reusedPages-eq2) 'Chat-only delta did not update just its feature.'
    Chat 'b' 'B' 'Revised artifact only'
    $chatChanged=RunWiki;Assert ($chatChanged.refresh.writtenPages-eq1-and@($chatChanged.refresh.artifacts.changed).Count-eq1) 'Chat-only content revision was missed.'
    $script:entries=@($script:entries|Where-Object id -ne 'kn-0000000000000000000000a1');$removed=RunWiki
    Assert ($removed.refresh.writtenPages-eq1-and'kn-0000000000000000000000a1'-in$removed.refresh.knowledge.removed) 'Deleted evidence did not update its feature.'
    $script:entries=@($script:entries|Where-Object id -ne 'kn-0000000000000000000000a2');$script:artifacts=@($script:artifacts|Where-Object title -ne 'A');$retired=RunWiki
    Assert ($retired.pages-eq2-and'feat-planning-space-a'-in$retired.refresh.retiredFeatureIds) 'Unsupported feature was not retired.'
    Assert (Test-Path (Join-Path $wiki ('generations/'+$first.runId+'/pages/feat-planning-space-a-documentation.json'))) 'Retirement deleted published history.'
    $pointerHash=(Get-FileHash (Join-Path $wiki 'current.json')).Hash
    Source 'kn-0000000000000000000000c2' 'C';$env:WIKI_INC_FAIL_PAGE='1';$failed=$false
    try{RunWiki|Out-Null}catch{$failed=$_.Exception.Message-like'*execution guard*'}finally{Remove-Item Env:WIKI_INC_FAIL_PAGE}
    Assert ($failed-and(Get-FileHash (Join-Path $wiki 'current.json')).Hash-eq$pointerHash) 'Failed update advanced the published checkpoint.'
    $interrupted=(ReadJ (Join-Path $wiki 'wiki-run.json')).runId;$before=@(Calls).Count
    # Arriving after the frozen failed snapshot, this record belongs to the next scan.
    Source 'kn-0000000000000000000000b2' 'B';$resumed=RunWiki $interrupted
    Assert ($resumed.reusedGroups-ge2-and@(Calls).Count-eq($before+1)) 'Resume did not reuse completed delta planning stages.'
    $next=RunWiki;Assert ('kn-0000000000000000000000b2'-in$next.refresh.knowledge.added-and$next.refresh.writtenPages-eq1) 'Resume lost evidence arriving after its frozen snapshot.'
    # Durable checkpoint no longer relies on retained staging from the baseline.
    $baselineStage=Join-Path $wiki ('.staging-'+$next.runId)
    Rename-Item -LiteralPath $baselineStage -NewName ('.archived-'+$next.runId)
    $env:WIKI_INC_FORBID_MODEL='1';$durable=RunWiki;Remove-Item Env:WIKI_INC_FORBID_MODEL
    Assert ($durable.refresh.writtenPages-eq0) 'Checkpoint required transient staging.'
    1..26|ForEach-Object{Source ('kn-{0:x24}'-f$_) 'C'}
    $before=@(Calls).Count;$large=RunWiki;$largeCalls=@(Calls|Select-Object -Skip $before)
    Assert ($large.refresh.writtenPages-eq1-and@($largeCalls|Where-Object phase -eq 'feature-map').Count-eq2) 'Large delta did not map only its changed evidence.'
    Source 'kn-0000000000000000000000c3' 'C';$env:WIKI_INC_FAIL_PAGE='1';try{RunWiki|Out-Null}catch{}finally{Remove-Item Env:WIKI_INC_FAIL_PAGE}
    $stale=(ReadJ (Join-Path $wiki 'wiki-run.json')).runId
    $advanced=RunWiki;$before=@(Calls).Count;$staleRejected=$false
    try{RunWiki $stale|Out-Null}catch{$staleRejected=$_.Exception.Message-like'*baseline advanced*'}
    Assert ($staleRejected-and@(Calls).Count-eq$before) 'Stale resume overwrote a newer publication or called the model.'
    SaveCatalog;$full=& (Join-Path $repo 'scripts/Invoke-WikiCurator.ps1') -ConfigPath $cp -FullRebuild
    Assert ($full.refresh.mode-eq'full'-and$full.refresh.reusedPages-eq0-and$full.refresh.writtenPages-eq2) 'Explicit full rebuild did not rewrite all current features.'
    $pointer=Published;$path=Join-Path $wiki ($pointer.generation+'/pages/feat-planning-space-b-documentation.json');$bytes=[IO.File]::ReadAllBytes($path);[IO.File]::AppendAllText($path,'tamper');$tamper=$false
    try{RunWiki|Out-Null}catch{$tamper=$_.Exception.Message-like'*baseline file hash mismatch*'}finally{[IO.File]::WriteAllBytes($path,$bytes)}
    Assert $tamper 'Tampered baseline page was accepted.'
    $pointerHash=(Get-FileHash (Join-Path $wiki 'current.json')).Hash
    $env:WIKI_INC_TAMPER_CARD=Join-Path $vault ('Catalog/'+$script:entries[0].id+'.md')
    $original=[IO.File]::ReadAllBytes($env:WIKI_INC_TAMPER_CARD)
    $modified=$false
    try{& (Join-Path $repo 'scripts/Invoke-WikiCurator.ps1') -ConfigPath $cp -FullRebuild | Out-Null}
    catch{if($_.Exception.Message -notmatch 'Obsidian|[Vv]ault|[Ss]ource revision changed'){throw};$modified=$true}
    finally{[IO.File]::WriteAllBytes($env:WIKI_INC_TAMPER_CARD,$original);Remove-Item Env:WIKI_INC_TAMPER_CARD}
    Assert ($modified-and(Get-FileHash (Join-Path $wiki 'current.json')).Hash-eq$pointerHash) 'Curator published despite a modified vault card.'
    $completed=$true
    [pscustomobject]@{Passed=$true;Checks=@('changed Obsidian input blocks publication','MCP-sourced generation published to Obsidian','initial full bootstrap and explicit full rebuild','legacy snapshot migrates without model calls','unchanged zero model calls and byte identity','backdated addition updates one existing feature','new capability creates one page','unchanged raw knowledge and chat bodies absent from model input','source and chat revision invalidation including chat-only deltas','deleted evidence cleanup and feature retirement','published history retained','failed update does not advance checkpoint','resume reuses planning with frozen evidence','post-snapshot arrivals picked up next scan','durable checkpoint independent of staging retention','large delta maps changed evidence only','stale baseline resume rejected before model calls','baseline page tamper rejected')}
}finally{
    Remove-Item Env:WIKI_INC_CALLS,Env:WIKI_INC_ARTIFACTS,Env:WIKI_INC_FORBID_MODEL,Env:WIKI_INC_FAIL_PAGE -ErrorAction SilentlyContinue
    if($completed-and(Test-Path -LiteralPath $run)){$base=[IO.Path]::GetFullPath($OutputRoot);$target=[IO.Path]::GetFullPath($run);if($target.StartsWith($base+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)){Remove-Item -LiteralPath $target -Recurse -Force}}elseif(Test-Path -LiteralPath $run){Write-Warning ('Retained failed incremental Wiki fixture: '+$run)}
}
