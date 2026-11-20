param([string]$OutputRoot=([IO.Path]::GetTempPath()))
$OutputRoot=Join-Path $OutputRoot ('wiki-generation-'+[guid]::NewGuid().ToString('N'))
Set-StrictMode -Version Latest;$ErrorActionPreference='Stop';$root=Split-Path -Parent $PSScriptRoot;Import-Module (Join-Path $root 'scripts/WikiGeneration.psm1') -Force
function J($p,$v){New-Item -ItemType Directory -Path (Split-Path $p) -Force|Out-Null;($v|ConvertTo-Json -Depth 30)|Set-Content $p -Encoding utf8}
try{
 $records=@{};$entries=@();1..27|%{$id='kn-x{0:d2}' -f $_;$e=[pscustomobject]@{id=$id;projectId='p';version=1;fingerprint='f'+$_;status='verified';title=('T'+$_);category='business'};$entries+=$e;$records[$id]=[pscustomobject]@{content=('x'*100)}};$b=@(New-WikiSourceBatches -Entries $entries -Records $records);if($b.Count -ne 2 -or $b[0].entries.Count -ne 25){throw 'Batch limits failed.'}
 $batch=$b[0];$cache=Join-Path $OutputRoot 'cache';$manifest=[pscustomobject]@{entries=$batch.entries;promptSha256='p';model='m';reasoningEffort='high'};J (Join-Path $cache 'input/manifest.json') $manifest;$page=[pscustomobject]@{id=($batch.prefix+'page');projectId='p';path='x';title='x';summary='';category='x';markdown=(($batch.entries|%{'[{0} v1]' -f $_.id})-join ' ');sourceIds=@($batch.entries|% id)};J (Join-Path $cache 'output/pages/anything.json') $page;J (Join-Path $cache 'output/coverage.json') ([pscustomobject]@{assignments=@($batch.entries|%{[pscustomobject]@{id=$_.id;pageId=$page.id}});unclassified=@()})
 $ok=Test-WikiBatchCache -CachedBatchRoot $cache -Entries $batch.entries -ProjectIds p -PageIdPrefix $batch.prefix -PromptSha256 p -Model m -ReasoningEffort high;if(-not $ok.valid){throw 'Valid cache rejected.'};$tampered=Get-Content (Join-Path $cache 'input/manifest.json') -Raw|ConvertFrom-Json;$tampered.entries[0].fingerprint='wrong';J (Join-Path $cache 'input/manifest.json') $tampered;$bad=Test-WikiBatchCache -CachedBatchRoot $cache -Entries $batch.entries -ProjectIds p -PageIdPrefix $batch.prefix -PromptSha256 p -Model m -ReasoningEffort high;if($bad.valid){throw 'Fingerprint mismatch accepted.'}
 $featureEntries=@($entries[0],$entries[1]);$featureEntries[1].category='architecture & design';$plan=New-WikiFeaturePlan -Entries $featureEntries -ContractSha256 contract;if(-not $plan.features[0].featureId -or -not $plan.features[0].dependencySha256){throw 'Feature plan lacks stable identity or dependency hash.'};$shards=Split-WikiFeatureSources -Sources $featureEntries -Records $records -MaximumBytes 50;if(@($shards).Count -lt 2){throw 'Large feature sources were not sharded.'};$planningShards=@(New-WikiFeaturePlanningShards -Entries $entries -Records $records);if($planningShards.Count-ne2-or$planningShards[0].entries.Count-ne25){throw 'Planning shards did not use bounded size rather than category pages.'}
 $chat=[pscustomobject]@{artifactId=('chat-'+('a'*24));projectId='p';threadId='00000000-0000-0000-0000-000000000000';title='Published answer';capturedAt='2026-01-01T00:00:00Z';sha256=('b'*64);text='Evidence';sourceIds=@();projectBinding=@{kind='configured-project-chat-scope'};media=@()}
 $featureDependency=Get-WikiFeatureDependencySha256 -Sources $featureEntries -Artifacts @($chat) -ContractSha256 contract
 $semanticPlan=[pscustomobject]@{schemaVersion='2.0';features=@([pscustomobject]@{featureId='feat-p-cross-category-capability';projectId='p';title='Cross category capability';path='Business/Cross category capability';aliases=@();sourceIds=@($featureEntries|ForEach-Object id);artifactIds=@($chat.artifactId);dependencySha256=$featureDependency});coverage=[pscustomobject]@{assignments=@($featureEntries|ForEach-Object{[pscustomobject]@{id=$_.id;featureId='feat-p-cross-category-capability'}});unclassified=@()}}
 $validatedPlan=Read-ValidatedWikiFeaturePlan -Plan $semanticPlan -Entries $featureEntries -Artifacts @($chat) -ProjectIds p -ContractSha256 contract;if($validatedPlan.features.Count-ne1-or$validatedPlan.coverage.assignments.Count-ne2){throw 'Valid semantic feature plan rejected.'}
 foreach($case in @(
   @('Insurance/Policy records','Business/Insurance','Policy capture','Business/Insurance/Policy capture'),
   @('Business/Insurance/Policy records','Business/Insurance','Policy capture','Business/Insurance/Policy capture'),
   @('Engineering/Insurance QA and fixtures','Business/Insurance','QA fixtures','Business/Insurance/QA fixtures'),
   @('Taxes/History','Business/Taxes','Payment history','Business/Taxes/Payment history'),
   @('Taxes/History','business','Payment history','Business/Taxes/Payment history'),
   @('Architecture/Navigation','Tech/Architecture','Application navigation','Tech/Architecture/Application navigation'),
   @('beta/Insurance/Policy records','Business/Insurance','Policy capture','Business/Insurance/Policy capture')
 )){
   $location=Resolve-WikiPageLocation -Path $case[0] -Category $case[1] -Title $case[2] -ProjectId beta
   if($location.path-ne$case[3]){throw ('Legacy taxonomy split a capability: '+$location.path)}
   $again=Resolve-WikiPageLocation -Path $location.path -Category $location.category -Title $case[2] -ProjectId beta
   if($again.path-ne$location.path-or$again.category-ne$location.category){throw 'Canonical taxonomy projection is not idempotent.'}
 }
 $untyped=($semanticPlan|ConvertTo-Json -Depth 30|ConvertFrom-Json);$untyped.features[0].path='Insurance/Policy capture';$untypedRejected=$false
 try{Read-ValidatedWikiFeaturePlan -Plan $untyped -Entries $featureEntries -Artifacts @($chat) -ProjectIds p -ContractSha256 contract|Out-Null}catch{$untypedRejected=$_.Exception.Message-like'*canonical Business/*'}
 if(-not$untypedRejected){throw 'Planner accepted a second root-level capability tree.'}
 $duplicates=($semanticPlan|ConvertTo-Json -Depth 30|ConvertFrom-Json)
 $duplicate=($duplicates.features[0]|ConvertTo-Json -Depth 20|ConvertFrom-Json);$duplicate.featureId='feat-p-duplicate-route'
 $duplicates.features[0].sourceIds=@($featureEntries[0].id);$duplicate.sourceIds=@($featureEntries[1].id)
 foreach($item in @($duplicates.features[0],$duplicate)){$item.artifactIds=@();$item.PSObject.Properties.Remove('dependencySha256')}
 $duplicates.features+=@($duplicate);$duplicates.coverage.assignments[1].featureId=$duplicate.featureId
 $duplicateRejected=$false;try{Read-ValidatedWikiFeaturePlan -Plan $duplicates -Entries $featureEntries -ProjectIds p -ContractSha256 contract|Out-Null}catch{$duplicateRejected=$_.Exception.Message-like'*repeats a canonical*'}
 if(-not$duplicateRejected){throw 'Planner accepted two documents at one canonical location.'}
 $single=($semanticPlan|ConvertTo-Json -Depth 30|ConvertFrom-Json);$single.features[0].sourceIds=@($featureEntries[0].id);$single.features[0].artifactIds=@();$single.features[0].PSObject.Properties.Remove('dependencySha256');$single.coverage.assignments=@([pscustomobject]@{id=$featureEntries[0].id;featureId=$single.features[0].featureId})
 $singleResult=Read-ValidatedWikiFeaturePlan -Plan $single -Entries @($featureEntries[0]) -Artifacts @() -ProjectIds p -ContractSha256 contract
 if(@($singleResult.features).Count-ne1-or@($singleResult.features[0].sourceIds).Count-ne1){throw 'Single-source feature was rejected.'}
 $singleAgain=Read-ValidatedWikiFeaturePlan -Plan $single -Entries @($featureEntries[0]) -Artifacts @() -ProjectIds p -ContractSha256 contract -PreviousFeatures $singleResult.features
 if($singleAgain.features[0].featureId-ne$singleResult.features[0].featureId){throw 'Single-source prior identity was not retained.'}
 $single.features[0].sourceIds=@();$emptyRejected=$false;try{Read-ValidatedWikiFeaturePlan -Plan $single -Entries @($featureEntries[0]) -Artifacts @() -ProjectIds p -ContractSha256 contract|Out-Null}catch{$emptyRejected=$_.Exception.Message-eq'Feature plan feature has no evidence.'};if(-not$emptyRejected){throw 'Empty evidence collection did not produce its explicit validation error.'}
 Assert-WikiArtifactCitations -Markdown ('Uses ['+$chat.artifactId+' sha256:'+('b'*12)+'].') -Artifacts @($chat) -ArtifactIds @($chat.artifactId)
 # A page may be grounded solely in a scoped immutable chat artifact.  The
 # supplied Knowledge entries remain explicitly unclassified rather than being
 # falsely attributed to this feature.
 $artifactOnlyPlan=[pscustomobject]@{schemaVersion='2.0';features=@([pscustomobject]@{featureId='feat-p-chat-only';projectId='p';title='Chat-only capability';path='Business/Chat-only';aliases=@();sourceIds=@();artifactIds=@($chat.artifactId);dependencySha256=(Get-WikiFeatureDependencySha256 -Sources @() -Artifacts @($chat) -ContractSha256 contract)});coverage=[pscustomobject]@{assignments=@();unclassified=@($featureEntries|ForEach-Object{[pscustomobject]@{id=$_.id;reason='Not part of chat-only capability'}})}}
 $artifactOnly=Read-ValidatedWikiFeaturePlan -Plan $artifactOnlyPlan -Entries $featureEntries -Artifacts @($chat) -ProjectIds p -ContractSha256 contract
 if($artifactOnly.features[0].sourceIds.Count -ne 0 -or $artifactOnly.features[0].artifactIds.Count -ne 1){throw 'Valid artifact-only feature was rejected.'}
 $artifactPageRoot=Join-Path $OutputRoot 'artifact-only-output';$artifactPage=[pscustomobject]@{id='feat-p-chat-only-documentation';projectId='p';path='Business/Chat-only';title='Chat-only capability';summary='';category='Business';markdown=('This document is grounded in an immutable published chat artifact ['+$chat.artifactId+' sha256:'+('b'*12)+'].');sourceIds=@();artifactIds=@($chat.artifactId)};J (Join-Path $artifactPageRoot 'pages/feature.json') $artifactPage;J (Join-Path $artifactPageRoot 'coverage.json') ([pscustomobject]@{assignments=@();unclassified=@($featureEntries|ForEach-Object{[pscustomobject]@{id=$_.id;reason='Not part of chat-only capability'}})})
 $artifactPageResult=Read-ValidatedWikiBatch -OutputRoot $artifactPageRoot -Entries $featureEntries -Artifacts @($chat) -ProjectIds p -PageIdPrefix 'feat-p-chat-only-';if($artifactPageResult.pages.Count-ne1-or$artifactPageResult.pages[0].sources.Count-ne0){throw 'Valid artifact-only page was rejected.'}
 # The feature pipeline passes only the feature's own Keeper entries. A
 # chat-only feature therefore supplies an actually empty Entries array.
 J (Join-Path $artifactPageRoot 'coverage.json') ([pscustomobject]@{assignments=@();unclassified=@()})
 $emptyEntriesPage=Read-ValidatedWikiBatch -OutputRoot $artifactPageRoot -Entries @() -Artifacts @($chat) -ProjectIds p -PageIdPrefix 'feat-p-chat-only-'
 if($emptyEntriesPage.pages.Count-ne1-or$emptyEntriesPage.pages[0].sources.Count-ne0){throw 'Chat-only page with an empty Entries array was rejected.'}
 foreach($case in @('no-evidence','unknown-artifact','cross-project','wrong-hash','uncited')){
  $invalid=($artifactPage|ConvertTo-Json -Depth 20|ConvertFrom-Json);$caseArtifacts=@($chat)
  switch($case){
   'no-evidence'{$invalid.artifactIds=@();$invalid.markdown='No evidence.';$expected='Wiki page has no evidence.'}
   'unknown-artifact'{$invalid.artifactIds=@('chat-unknown');$expected='Wiki page references unknown or cross-project chat artifact.'}
   'cross-project'{$other=($chat|ConvertTo-Json -Depth 20|ConvertFrom-Json);$other.projectId='other';$caseArtifacts=@($other);$expected='Wiki page references unknown or cross-project chat artifact.'}
   'wrong-hash'{$invalid.markdown=('Wrong hash ['+$chat.artifactId+' sha256:'+('c'*12)+'].');$expected='*hash*'}
   'uncited'{$invalid.markdown='Declared chat evidence has no citation.';$expected='*citation*'}
  }
  J (Join-Path $artifactPageRoot 'pages/feature.json') $invalid
  $rejected=$false;try{Read-ValidatedWikiBatch -OutputRoot $artifactPageRoot -Entries @() -Artifacts $caseArtifacts -ProjectIds p -PageIdPrefix 'feat-p-chat-only-'|Out-Null}catch{if($_.Exception.Message-notlike$expected){throw};$rejected=$true}
  if(-not$rejected){throw ('Invalid empty-Entries page was accepted: '+$case)}
 }
 J (Join-Path $artifactPageRoot 'pages/feature.json') $artifactPage
 J (Join-Path $artifactPageRoot 'coverage.json') ([pscustomobject]@{assignments=@();unclassified=@($featureEntries|ForEach-Object{[pscustomobject]@{id=$_.id;reason='Not part of chat-only capability'}})})
 $unknownArtifactPlan=($artifactOnlyPlan|ConvertTo-Json -Depth 30|ConvertFrom-Json);$unknownArtifactPlan.features[0].artifactIds=@(('chat-'+('d'*24)));$unknownRejected=$false;try{Read-ValidatedWikiFeaturePlan -Plan $unknownArtifactPlan -Entries $featureEntries -Artifacts @($chat) -ProjectIds p -ContractSha256 contract|Out-Null}catch{$unknownRejected=$true};if(-not$unknownRejected){throw 'Unknown chat artifact accepted.'}
 $otherChat=[pscustomobject]@{artifactId=('chat-'+('e'*24));projectId='other';threadId='00000000-0000-0000-0000-000000000001';title='Other';capturedAt='2026-01-01T00:00:00Z';sha256=('e'*64);text='Other';sourceIds=@();projectBinding=@{kind='configured-project-chat-scope'};media=@()};$crossArtifactPlan=($artifactOnlyPlan|ConvertTo-Json -Depth 30|ConvertFrom-Json);$crossArtifactPlan.features[0].artifactIds=@($otherChat.artifactId);$crossRejected=$false;try{Read-ValidatedWikiFeaturePlan -Plan $crossArtifactPlan -Entries $featureEntries -Artifacts @($chat,$otherChat) -ProjectIds p -ContractSha256 contract|Out-Null}catch{$crossRejected=$true};if(-not$crossRejected){throw 'Cross-project chat artifact accepted.'}
 $uncitedPage=($artifactPage|ConvertTo-Json -Depth 20|ConvertFrom-Json);$uncitedPage.markdown='Immutable chat artifact is declared but not cited.';J (Join-Path $artifactPageRoot 'pages/feature.json') $uncitedPage;$uncitedRejected=$false;try{Read-ValidatedWikiBatch -OutputRoot $artifactPageRoot -Entries $featureEntries -Artifacts @($chat) -ProjectIds p -PageIdPrefix 'feat-p-chat-only-'|Out-Null}catch{$uncitedRejected=$true};if(-not$uncitedRejected){throw 'Uncited declared chat artifact accepted.'};J (Join-Path $artifactPageRoot 'pages/feature.json') $artifactPage
 $wrongHashPage=($artifactPage|ConvertTo-Json -Depth 20|ConvertFrom-Json);$wrongHashPage.markdown=('Wrong hash ['+$chat.artifactId+' sha256:'+('c'*12)+'].');J (Join-Path $artifactPageRoot 'pages/feature.json') $wrongHashPage;$hashRejected=$false;try{Read-ValidatedWikiBatch -OutputRoot $artifactPageRoot -Entries $featureEntries -Artifacts @($chat) -ProjectIds p -PageIdPrefix 'feat-p-chat-only-'|Out-Null}catch{$hashRejected=$true};if(-not$hashRejected){throw 'Wrong chat hash accepted.'};J (Join-Path $artifactPageRoot 'pages/feature.json') $artifactPage
 $noEvidencePage=($artifactPage|ConvertTo-Json -Depth 20|ConvertFrom-Json);$noEvidencePage.artifactIds=@();$noEvidencePage.markdown='No evidence.';J (Join-Path $artifactPageRoot 'pages/feature.json') $noEvidencePage;$noEvidenceRejected=$false;try{Read-ValidatedWikiBatch -OutputRoot $artifactPageRoot -Entries $featureEntries -Artifacts @($chat) -ProjectIds p -PageIdPrefix 'feat-p-chat-only-'|Out-Null}catch{$noEvidenceRejected=$true};if(-not$noEvidenceRejected){throw 'Page without evidence accepted.'};J (Join-Path $artifactPageRoot 'pages/feature.json') $artifactPage
 $samePrior=Read-ValidatedWikiFeaturePlan -Plan $artifactOnlyPlan -Entries $featureEntries -Artifacts @($chat) -ProjectIds p -ContractSha256 contract -PreviousFeatures $artifactOnly.features;if($samePrior.features[0].featureId-ne'feat-p-chat-only'){throw 'Artifact-only stable identity was not retained.'};$differentChat=[pscustomobject]@{artifactId=('chat-'+('f'*24));projectId='p';threadId='00000000-0000-0000-0000-000000000002';title='Different';capturedAt='2026-01-01T00:00:00Z';sha256=('f'*64);text='Different';sourceIds=@();projectBinding=@{kind='configured-project-chat-scope'};media=@()};$unrelatedPrior=($artifactOnlyPlan|ConvertTo-Json -Depth 30|ConvertFrom-Json);$unrelatedPrior.features[0].artifactIds=@($differentChat.artifactId);$unrelatedPrior.features[0].dependencySha256=(Get-WikiFeatureDependencySha256 -Sources @() -Artifacts @($differentChat) -ContractSha256 contract);$unrelatedRejected=$false;try{Read-ValidatedWikiFeaturePlan -Plan $unrelatedPrior -Entries $featureEntries -Artifacts @($chat,$differentChat) -ProjectIds p -ContractSha256 contract -PreviousFeatures $artifactOnly.features|Out-Null}catch{$unrelatedRejected=$true};if(-not$unrelatedRejected){throw 'Artifact-only feature reused a wholly unrelated stable ID.'}
 $badPlan=($semanticPlan|ConvertTo-Json -Depth 20|ConvertFrom-Json);$badPlan.coverage.assignments[1].featureId='feat-missing';$rejected=$false;try{Read-ValidatedWikiFeaturePlan -Plan $badPlan -Entries $featureEntries -Artifacts @($chat) -ProjectIds p -ContractSha256 contract|Out-Null}catch{$rejected=$true};if(-not$rejected){throw 'Invalid feature coverage accepted.'}
 $churn=($semanticPlan|ConvertTo-Json -Depth 20|ConvertFrom-Json);$churn.features[0].featureId='feat-p-new-id';foreach($a in $churn.coverage.assignments){$a.featureId='feat-p-new-id'};$rejected=$false;try{Read-ValidatedWikiFeaturePlan -Plan $churn -Entries $featureEntries -Artifacts @($chat) -ProjectIds p -ContractSha256 contract -PreviousFeatures $semanticPlan.features|Out-Null}catch{$rejected=$true};if(-not$rejected){throw 'Unchanged feature was allowed to churn its stable identity.'}
 $badCitation=$false;try{Assert-WikiArtifactCitations -Markdown ('Uses ['+$chat.artifactId+' sha256:'+('c'*12)+'].') -Artifacts @($chat) -ArtifactIds @($chat.artifactId)}catch{$badCitation=$true};if(-not$badCitation){throw 'Invalid chat citation accepted.'}
 $outside=Join-Path $OutputRoot 'outside';New-Item -ItemType Directory -Path $outside|Out-Null
 $junction=Join-Path $cache 'output/pages-linked';$canCreate=$false
 try{New-Item -ItemType Junction -Path $junction -Target $outside -ErrorAction Stop|Out-Null;$canCreate=$true}catch{Write-Warning ('Junction fixture unavailable: '+$_.Exception.Message)}
 $reparseCheck='skipped (junction fixture unavailable)'
 if($canCreate){
  # Rename the real pages directory, then replace it with a junction containing valid output.
  $pagesRoot=Join-Path $cache 'output/pages';$savedPages=Join-Path $cache 'output/pages-saved';Move-Item -LiteralPath $pagesRoot -Destination $savedPages
  Copy-Item -LiteralPath (Join-Path $savedPages 'anything.json') -Destination $outside
  [IO.Directory]::Delete($junction);New-Item -ItemType Junction -Path $pagesRoot -Target $outside|Out-Null
  $rejected=$false;try{Read-ValidatedWikiBatch -OutputRoot (Join-Path $cache 'output') -Entries $batch.entries -ProjectIds p -PageIdPrefix $batch.prefix|Out-Null}catch{if($_.Exception.Message-like'*reparse*'){$rejected=$true}else{throw}}
  if(-not$rejected){throw 'Wiki accepted an output/pages junction.'}
  [IO.Directory]::Delete($pagesRoot);Move-Item -LiteralPath $savedPages -Destination $pagesRoot
  $output=Join-Path $cache 'output';$savedOutput=Join-Path $cache 'output-saved';Move-Item -LiteralPath $output -Destination $savedOutput
  New-Item -ItemType Junction -Path $output -Target $savedOutput|Out-Null
  $rejected=$false;try{Read-ValidatedWikiBatch -OutputRoot $output -Entries $batch.entries -ProjectIds p -PageIdPrefix $batch.prefix|Out-Null}catch{if($_.Exception.Message-like'*reparse*'){$rejected=$true}else{throw}}
  if(-not$rejected){throw 'Wiki accepted an output junction.'}
  [IO.Directory]::Delete($output);Move-Item -LiteralPath $savedOutput -Destination $output;$reparseCheck='output and pages junctions rejected'
 }
 [pscustomobject]@{Passed=$true;Checks=@('sorting and 25-entry cap','valid cache','fingerprint mismatch','inline citations','coverage','feature identity and dependency','feature source shards','bounded semantic planning shards','semantic feature plan validation','chat-only feature/page evidence, provenance, and identity validation','chat artifact citation validation',$reparseCheck)}
}finally{
 if(Test-Path $OutputRoot){
  $target=[IO.Path]::GetFullPath($OutputRoot);$base=[IO.Path]::GetFullPath((Split-Path -Parent $target))
  if([IO.Path]::GetFileName($target)-notlike'wiki-generation-*'){throw 'Refusing to clean a non-fixture output root.'}
  if([IO.Path]::GetDirectoryName($target)-ne$base){throw 'Fixture cleanup escaped its parent.'}
  foreach($link in @(Get-ChildItem -LiteralPath $target -Directory -Recurse -Force|Where-Object{($_.Attributes-band[IO.FileAttributes]::ReparsePoint)-ne0})){[IO.Directory]::Delete($link.FullName)}
  Remove-Item -LiteralPath $target -Recurse -Force
 }
}
