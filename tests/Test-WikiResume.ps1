param([string]$OutputRoot=(Join-Path (Split-Path -Parent $PSScriptRoot) '.test-output/wiki-resume'))
Set-StrictMode -Version Latest;$ErrorActionPreference='Stop';$root=Split-Path -Parent $PSScriptRoot;$run=Join-Path $OutputRoot ('run-'+[guid]::NewGuid().ToString('N'));$completed=$false
function J($p,$v){New-Item -ItemType Directory -Path (Split-Path $p) -Force|Out-Null;[IO.File]::WriteAllText($p,(($v|ConvertTo-Json -Depth 80)+[Environment]::NewLine),(New-Object Text.UTF8Encoding($false)))}
try{
 $repo=Join-Path $run 'repo';New-Item $repo -ItemType Directory -Force|Out-Null;foreach($d in 'scripts','prompts','plugins','dashboard'){Copy-Item (Join-Path $root $d) (Join-Path $repo $d) -Recurse -Force}
 # These tests supply a simulated model transport. Keep them independent of any installed CLI and operator data.
    [void][IO.Directory]::CreateDirectory((Join-Path $repo 'config'))
    Copy-Item -LiteralPath (Join-Path $root 'config/agents.json') -Destination (Join-Path $repo 'config/agents.json')
    Copy-Item -LiteralPath (Join-Path $root 'config/schemas') -Destination (Join-Path $repo 'config/schemas') -Recurse
    [void][IO.Directory]::CreateDirectory((Join-Path $repo 'knowledge/managed'))
    Copy-Item -LiteralPath (Join-Path $root 'knowledge/managed/global') -Destination (Join-Path $repo 'knowledge/managed/global') -Recurse
    $cfg=Get-Content (Join-Path $repo 'config/agents.json') -Raw|ConvertFrom-Json
    ($cfg.agents|Where-Object id -eq 'wiki_curator').provider='codex'
    $cfg.runtime.stateRoot=Join-Path $run 'state';$cfg.knowledge.wiki.windowsSandboxImplementation='elevated';$shellDir=Join-Path $run 'sandbox-shell';New-Item -ItemType Directory -Path $shellDir -Force|Out-Null;$shell=Join-Path $shellDir 'pwsh.exe';[IO.File]::WriteAllText($shell,'synthetic shell fixture');$cfg.knowledge.wiki|Add-Member -NotePropertyName sandboxPowerShellExecutable -NotePropertyValue $shell -Force;$env:WIKI_EXPECT_ELEVATED='1';$env:WIKI_EXPECT_SHELL_PREFIX=$shellDir;$cp=Join-Path $run 'agents.json';J $cp $cfg;$cat=Join-Path $cfg.runtime.stateRoot 'knowledge-catalog';$entries=@();1..25|%{$id='kn-{0:x24}'-f$_;$rp="records/$id/1.json";$rec=@{id=$id;knowledgeId=$id;projectId='planning-space';version=1;fingerprint=('f'+$_);updatedAtUtc='2026-01-01T00:00:00Z';title=('T'+$_);description='x';content='x';category='business';tags=@();status='verified';kind='fact';sourceBindings=@()};J (Join-Path $cat $rp) $rec;$entries+=@{id=$id;knowledgeId=$id;projectId='planning-space';title=$rec.title;description='x';category='business';tags=@();status='verified';kind='fact';version=1;fingerprint=$rec.fingerprint;updatedAtUtc=$rec.updatedAtUtc;freshness='current';recordPath=$rp;history=@(@{version=1;fingerprint=$rec.fingerprint;updatedAtUtc=$rec.updatedAtUtc;recordPath=$rp});provenance=@();sourceBindings=@()}};J (Join-Path $cat 'index.json') @{schemaVersion='1';generatedAtUtc='2026-01-01T00:00:00Z';entries=$entries;categories=@();tags=@();coverage=@{}}
 J (Join-Path $cfg.runtime.stateRoot 'obsidian/enabled.json') @{enabled=$true}
 $vaultExport=& (Join-Path $repo 'scripts/Export-ObsidianVault.ps1') -ConfigPath $cp
 $card=Join-Path $vaultExport.Vault ('Published/Catalog/'+$entries[0].id+'.md')
 $mock=@'
param([string]$WorkingDirectory,[string[]]$Arguments,[string]$Prompt)
if($env:WIKI_EXPECT_ELEVATED -and ('windows.sandbox="elevated"'-notin$Arguments-or'workspace-write'-notin$Arguments)){throw 'Wiki did not preserve workspace-write with explicit elevated sandbox.'}
if($env:WIKI_EXPECT_SHELL_PREFIX -and ($env:PATH-split[regex]::Escape([string][IO.Path]::PathSeparator))[0]-ne$env:WIKI_EXPECT_SHELL_PREFIX){throw 'Wiki did not select its sandbox-compatible PowerShell.'}
if($env:WIKI_EXPECT_HOST_COMPAT -and ('danger-full-access'-notin$Arguments-or@($Arguments|Where-Object{$_-like'windows.sandbox=*'}).Count-or$Prompt-notlike'*OS policy compatibility profile*')){throw 'Wiki host-compatible mode was not explicitly selected with its role boundaries.'}
$m=Get-Content "$WorkingDirectory\input\manifest.json" -Raw|ConvertFrom-Json
if($m.phase-eq'feature-map'){
 if($Prompt-notlike'*CURRENT EXECUTION PHASE: feature-map*'-or$Prompt-notlike'*only output/notes.json*'-or$Prompt-notlike'*outside the current shard belong to other shards*'){throw 'Mapping call lacks its explicit phase/output and shard contract.'}
 if(@($m.entries).Count-eq0){$env:WIKI_CHAT_ONLY_MAP_SEEN='1'}
}elseif($Prompt-like'*CURRENT EXECUTION PHASE: feature-map*'){throw 'Mapping instructions leaked into a different execution phase.'}
$counter=Join-Path (Split-Path -Parent $WorkingDirectory) 'mock-count.json';$n=if(Test-Path $counter){(Get-Content $counter -Raw|ConvertFrom-Json).n}else{0};$n++;@{n=$n}|ConvertTo-Json|Set-Content $counter;if($env:WIKI_FAIL_BATCH -and $n -eq [int]$env:WIKI_FAIL_BATCH){return [pscustomobject]@{guardTriggered=$false;exitCode=9}};$out=Join-Path $WorkingDirectory output;New-Item $out -ItemType Directory -Force|Out-Null;if($m.phase-eq'feature-discovery'){@{projectId=$m.projectId;features=@()}|ConvertTo-Json -Depth 20|Set-Content "$out\fragment.json"}elseif($m.phase-eq'feature-reduce'){Import-Module (Join-Path $PSScriptRoot 'WikiGeneration.psm1') -Force;$sources=@($m.entries);$dep=Get-WikiFeatureDependencySha256 -Sources $sources -Artifacts @($m.artifacts) -ContractSha256 $m.contractSha256;$id='feat-planning-space-synchronous-excel-calculation-and-authentication';@{schemaVersion='2.0';features=@(@{featureId=$id;projectId=$m.projectId;title='Synthetic';path='Business/Synthetic';sourceIds=@($sources|% id);artifactIds=@($m.artifacts|% artifactId);dependencySha256=$dep});artifactCoverage=@{assignments=@($m.artifacts|%{@{artifactId=$_.artifactId;featureId=$id}});unclassified=@()};coverage=@{assignments=@($sources|%{@{id=$_.id;featureId=$id}});unclassified=@()}}|ConvertTo-Json -Depth 30|Set-Content "$out\feature-plan.json"}elseif($m.phase-eq'feature-map'){@{notes='synthetic'}|ConvertTo-Json|Set-Content "$out\notes.json"}else{New-Item "$out\pages" -ItemType Directory -Force|Out-Null;$ids=@($m.entries|% id);$p=@{id=($m.feature.featureId+'-documentation');projectId='planning-space';path='Business/x';title='x';summary='';category='Business';markdown=('This feature supports business users through a documented workflow. The narrative explains actors, decisions, business rules, constraints, failure handling and open questions. Evidence states remain unchanged and all conclusions retain their original sources. '+(($m.entries|%{'[{0} v{1}]'-f $_.id,$_.version})-join ' '));sourceIds=$ids;artifactIds=@($m.artifacts|% artifactId)};if(-not$env:WIKI_OMIT_ARTIFACT_CITATION){$p.markdown+=' '+(($m.artifacts|%{'[{0} sha256:{1}]'-f$_.artifactId,$_.sha256})-join' ')};$p.documentKind='scope';$cite=[regex]::Match($p.markdown,'\[[^\]]+\]').Value;$p.markdown+="`n`n## Open questions`nWhich steps are confirmed? $cite`n`n## Sources`n- $cite";$p|ConvertTo-Json -Depth 20|Set-Content "$out\pages\$($p.id).json";@{assignments=@($ids|%{@{id=$_;pageId=$p.id}});unclassified=@()}|ConvertTo-Json -Depth 20|Set-Content "$out\coverage.json"};if($env:WIKI_TAMPER_ROOT_SNAPSHOT-and$m.phase-eq'feature-page'){$s=[IO.DirectoryInfo]$WorkingDirectory;while($s-and$s.Name-notlike'.staging-*'){$s=$s.Parent};if(-not$s){throw 'Snapshot fixture root missing.'};$record=Get-ChildItem (Join-Path $s.FullName 'input/records') -File|Select-Object -First 1;[IO.File]::AppendAllText($record.FullName,'tamper')};[pscustomobject]@{guardTriggered=$false;exitCode=0}
'@;[IO.File]::WriteAllText((Join-Path $repo 'scripts/Invoke-GuardedCodex.ps1'),$mock,(New-Object Text.UTF8Encoding($false)))
    Add-Content -LiteralPath (Join-Path $repo 'scripts/AgentEcosystem.psm1') -Value ([Environment]::NewLine+'function Resolve-CodexCliPath { (Get-Command powershell.exe).Source }'+[Environment]::NewLine+'Export-ModuleMember -Function Resolve-CodexCliPath')
 $collector=@'
function Export-WikiChatArtifacts {
 $text='Synthetic chat evidence';$h=[Security.Cryptography.SHA256]::Create();try{$hash=[BitConverter]::ToString($h.ComputeHash([Text.Encoding]::UTF8.GetBytes($text))).Replace('-','').ToLowerInvariant()}finally{$h.Dispose()}
 [pscustomobject]@{artifactId=('chat-'+('a'*24));projectId='planning-space';threadId='01234567-1234-1234-1234-123456789abc';title='Requirements';capturedAt='2026-01-01T00:00:00Z';sha256=$hash;text=$text;sourceIds=@();projectBinding=@{kind='fixture'};media=@()}
}
Export-ModuleMember -Function Export-WikiChatArtifacts
'@
 [IO.File]::WriteAllText((Join-Path $repo 'scripts/WikiChatArtifacts.psm1'),$collector,[Text.UTF8Encoding]::new($false))
 Remove-Item Env:WIKI_CHAT_ONLY_MAP_SEEN -ErrorAction SilentlyContinue
 $first=& (Join-Path $repo 'scripts/Invoke-WikiCurator.ps1') -ConfigPath $cp -FullRebuild;if($first.status-ne'succeeded'-or$first.pages-ne1){throw 'Fresh feature generation failed.'};$fresh=$first.runId;if($env:WIKI_CHAT_ONLY_MAP_SEEN-ne'1'){throw 'Chat-only evidence shard did not exercise its mapping phase.'}
 $cfg.knowledge.wiki|Add-Member -NotePropertyName useElevatedFallback -NotePropertyValue $true -Force;J $cp $cfg
 $published=Get-Content (Join-Path $cfg.runtime.stateRoot ('wiki/generations/'+$fresh+'/index.json')) -Raw|ConvertFrom-Json
 $publishedPage=Get-Content (Join-Path $cfg.runtime.stateRoot ('wiki/generations/'+$fresh+'/pages/'+$published.pages[0].id+'.json')) -Raw|ConvertFrom-Json
 if($publishedPage.title-ne'Synthetic'-or$publishedPage.path-ne'Business/Synthetic'-or$publishedPage.category-ne'Business'-or$published.pages[0].path-ne$publishedPage.path){throw 'Writer relocated or renamed the feature outside the validated plan.'}
 Remove-Item Env:WIKI_EXPECT_ELEVATED;$env:WIKI_EXPECT_HOST_COMPAT='1'
 $hostRun=& (Join-Path $repo 'scripts/Invoke-WikiCurator.ps1') -ConfigPath $cp -FullRebuild
 $hostManifest=Get-Content (Join-Path $cfg.runtime.stateRoot ('wiki/.staging-'+$hostRun.runId+'/input/manifest.json')) -Raw|ConvertFrom-Json
 if($hostRun.status-ne'succeeded'-or$hostManifest.sandboxMode-ne'danger-full-access'-or$hostManifest.executionProfile-ne'host-compatible'-or-not$hostManifest.compatibilityPromptSha256){throw 'Approved Wiki host-compatible generation was not recorded correctly.'}
 $beforeTamper=(Get-FileHash (Join-Path $cfg.runtime.stateRoot 'wiki/current.json')).Hash
 $env:WIKI_TAMPER_ROOT_SNAPSHOT='1';$tamperDuringRun=$false
 try{& (Join-Path $repo 'scripts/Invoke-WikiCurator.ps1') -ConfigPath $cp -FullRebuild|Out-Null}catch{$tamperDuringRun=$_.Exception.Message-like'*snapshot record changed during generation*'}finally{Remove-Item Env:WIKI_TAMPER_ROOT_SNAPSHOT}
 if(-not$tamperDuringRun-or(Get-FileHash (Join-Path $cfg.runtime.stateRoot 'wiki/current.json')).Hash-ne$beforeTamper){throw 'Modified model evidence was published.'}
 $wiki=Join-Path $cfg.runtime.stateRoot 'wiki';$pointer=Join-Path $wiki 'current.json';$pointerHash=(Get-FileHash $pointer).Hash
 $parentPath=$env:PATH;$env:WIKI_FAIL_BATCH='1';$resumed=& (Join-Path $repo 'scripts/Invoke-WikiCurator.ps1') -ConfigPath $cp -ResumeFromRunId $fresh;Remove-Item Env:WIKI_FAIL_BATCH
 if($env:PATH-ne$parentPath){throw 'Wiki leaked its model shell PATH into the parent.'}
 if($resumed.status-ne'succeeded'-or$resumed.reusedGroups-lt6){throw 'Unchanged feature resume did not reuse every completed model stage.'}
 # Simulate a schema-3 snapshot written before planning/writer contracts were
 # separated. Matching planner, requirements skill, model and effort must
 # select the historical composite contract for safe cache lookup.
 $legacyPath=Join-Path $wiki ('.staging-'+$fresh+'/input/manifest.json');$legacy=Get-Content $legacyPath -Raw|ConvertFrom-Json;$legacy.PSObject.Properties.Remove('planningCacheContract');$legacy.PSObject.Properties.Remove('writerCacheContract');J $legacyPath $legacy
 $legacyResumed=& (Join-Path $repo 'scripts/Invoke-WikiCurator.ps1') -ConfigPath $cp -ResumeFromRunId $fresh
 $legacyNew=Get-Content (Join-Path $wiki ('.staging-'+$legacyResumed.runId+'/input/manifest.json')) -Raw|ConvertFrom-Json;$legacyExpected=[string]$legacy.plannerPromptSha256+[string]$legacy.requirementsSkillSha256+[string]$legacy.promptSha256+[string]$legacy.model+[string]$legacy.reasoningEffort
 if([string]$legacyNew.planningCacheContract-ne$legacyExpected){throw 'Legacy schema-3 snapshot did not retain its compatible composite planning contract.'}
 $pointerHash=(Get-FileHash $pointer).Hash
 $env:WIKI_FAIL_BATCH='2';$failed=$false;try{& (Join-Path $repo 'scripts/Invoke-WikiCurator.ps1') -ConfigPath $cp -FullRebuild|Out-Null}catch{$failed=$true};if(-not$failed){throw 'Forced feature phase failure was accepted.'};Remove-Item Env:WIKI_FAIL_BATCH
 if($env:PATH-ne$parentPath){throw 'Wiki leaked its model shell PATH into the parent.'}
 if((Get-FileHash $pointer).Hash-ne$pointerHash){throw 'Failed feature generation changed the published pointer.'}
 $interrupted=(Get-Content (Join-Path $wiki 'wiki-run.json') -Raw|ConvertFrom-Json).runId
 $continued=& (Join-Path $repo 'scripts/Invoke-WikiCurator.ps1') -ConfigPath $cp -ResumeFromRunId $interrupted
 if($continued.status-ne'succeeded'-or$continued.reusedGroups-lt1){throw 'Interrupted feature generation did not reuse completed stages.'}
 $env:WIKI_OMIT_ARTIFACT_CITATION='1';$uncited=$false;try{& (Join-Path $repo 'scripts/Invoke-WikiCurator.ps1') -ConfigPath $cp -FullRebuild|Out-Null}catch{$uncited=$_.Exception.Message -like '*artifact*lacks*immutable citation*'};Remove-Item Env:WIKI_OMIT_ARTIFACT_CITATION;if(-not$uncited){throw 'Declared artifact without immutable inline citation was accepted.'}
 $role=Join-Path $repo 'prompts/roles/wiki-curator.md';[IO.File]::AppendAllText($role,"`nChanged writer generation contract.")
 # The second hop must retain the namespace persisted by the migration.  A
 # curator-only change therefore skips discovery/reduce and reaches map first.
 $env:WIKI_FAIL_BATCH='1';$writerOnly=$false;try{& (Join-Path $repo 'scripts/Invoke-WikiCurator.ps1') -ConfigPath $cp -ResumeFromRunId $legacyResumed.runId|Out-Null}catch{$writerOnly=$_.Exception.Message -like '*feature-map*execution guard*'};Remove-Item Env:WIKI_FAIL_BATCH;if(-not$writerOnly){throw 'Persisted legacy planning namespace was not reused before writer regeneration.'};$writerAttempt=(Get-Content (Join-Path $wiki 'wiki-run.json') -Raw|ConvertFrom-Json).runId
 $planner=Join-Path $repo 'prompts/roles/wiki-feature-planner.md';$plannerOriginal=[IO.File]::ReadAllText($planner);[IO.File]::AppendAllText($planner,"`nChanged planning contract.")
 $env:WIKI_FAIL_BATCH='1';$plannerInvalidated=$false;try{& (Join-Path $repo 'scripts/Invoke-WikiCurator.ps1') -ConfigPath $cp -ResumeFromRunId $writerAttempt|Out-Null}catch{$plannerInvalidated=$_.Exception.Message -like '*feature-discovery*execution guard*'};Remove-Item Env:WIKI_FAIL_BATCH;if(-not$plannerInvalidated){throw 'Changed planner contract reused stale planning stages.'};$plannerAttempt=(Get-Content (Join-Path $wiki 'wiki-run.json') -Raw|ConvertFrom-Json).runId;[IO.File]::WriteAllText($planner,$plannerOriginal,[Text.UTF8Encoding]::new($false))
 $complex=@($cfg.modelRouting.tiers|Where-Object id -eq 'complex'|Select-Object -First 1);$complex[0].model='synthetic-model-change';$wikiAgent=@($cfg.agents|Where-Object id -eq 'wiki_curator'|Select-Object -First 1);if($wikiAgent.Count-ne1){throw 'Synthetic fixture lacks the Wiki curator agent.'};$wikiAgent[0].model=$complex[0].model;J $cp $cfg
 $env:WIKI_FAIL_BATCH='1';$modelInvalidated=$false;try{& (Join-Path $repo 'scripts/Invoke-WikiCurator.ps1') -ConfigPath $cp -ResumeFromRunId $plannerAttempt|Out-Null}catch{$modelInvalidated=$_.Exception.Message -like '*feature-discovery*execution guard*'};Remove-Item Env:WIKI_FAIL_BATCH;if(-not$modelInvalidated){throw 'Changed model contract reused stale planning stages.'}
 $modelAttempt=(Get-Content (Join-Path $wiki 'wiki-run.json') -Raw|ConvertFrom-Json).runId
 $modelManifest=Get-Content (Join-Path $wiki ('.staging-'+$modelAttempt+'/input/manifest.json')) -Raw|ConvertFrom-Json
 $expectedModelPlanning=[string]$modelManifest.plannerPromptSha256+[string]$modelManifest.requirementsSkillSha256+'synthetic-model-change'+[string]$modelManifest.reasoningEffort
 if([string]$modelManifest.model-ne'synthetic-model-change'-or[string]$modelManifest.planningCacheContract-ne$expectedModelPlanning){throw 'Model invalidation did not record the changed model and fresh planning namespace.'}
 # A retained stage or catalog cannot replace a modified card.
 $original=[IO.File]::ReadAllBytes($card)
 foreach($resumeId in @('', $modelAttempt)){
     $rejected=$false
     [IO.File]::AppendAllText($card,'tamper')
     try{
         if($resumeId){& (Join-Path $repo 'scripts/Invoke-WikiCurator.ps1') -ConfigPath $cp -ResumeFromRunId $resumeId | Out-Null}
         else{& (Join-Path $repo 'scripts/Invoke-WikiCurator.ps1') -ConfigPath $cp -FullRebuild | Out-Null}
     }catch{if($_.Exception.Message -notmatch 'Obsidian|[Vv]ault|[Ss]ource revision changed'){throw};$rejected=$true}
     finally{[IO.File]::WriteAllBytes($card,$original)}
     if(-not$rejected){throw 'Wiki accepted a modified vault card.'}
 }
 $saved=Join-Path $wiki ('.staging-'+$modelAttempt+'/input/records/kn-000000000000000000000001-v1.json');[IO.File]::AppendAllText($saved,'tamper');$tamperRejected=$false;try{& (Join-Path $repo 'scripts/Invoke-WikiCurator.ps1') -ConfigPath $cp -ResumeFromRunId $modelAttempt|Out-Null}catch{$tamperRejected=$_.Exception.Message -like '*record hash mismatch*'};if(-not$tamperRejected){throw 'Tampered saved snapshot was accepted.'}
 $completed=$true;[pscustomobject]@{Passed=$true;Checks=@('tampered vault card rejected for both fresh generation and cached resume','chat-only map writes only notes; page phase stays separate','explicit per-Wiki host-compatible opt-in','post-model evidence hash and publication boundary','explicit elevated sandbox with workspace-write','sandbox shell selection and PATH restoration','feature discovery shards','project feature-plan reducer','feature map/reduce page','unchanged resume zero model calls','legacy schema-3 planning contract fallback','two-hop persisted legacy planning namespace','failed run retains pointer','interrupted resume reuses completed stages','curator-only change preserves planning and regenerates writers','planner/model changes invalidate planning cache','tampered immutable snapshot rejected')}
}finally{Remove-Item Env:WIKI_FAIL_BATCH,Env:WIKI_OMIT_ARTIFACT_CITATION,Env:WIKI_EXPECT_ELEVATED,Env:WIKI_EXPECT_SHELL_PREFIX,Env:WIKI_EXPECT_HOST_COMPAT,Env:WIKI_TAMPER_ROOT_SNAPSHOT,Env:WIKI_CHAT_ONLY_MAP_SEEN -ErrorAction SilentlyContinue;if($completed-and(Test-Path $run)){$base=[IO.Path]::GetFullPath($OutputRoot);$target=[IO.Path]::GetFullPath($run);if($target.StartsWith($base+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)){Remove-Item $target -Recurse -Force}}elseif(Test-Path $run){Write-Warning ('Retained failed Wiki fixture: '+$run)}}
