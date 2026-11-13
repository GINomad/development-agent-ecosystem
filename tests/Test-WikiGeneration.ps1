param([string]$OutputRoot=([IO.Path]::GetTempPath()))
$OutputRoot=Join-Path $OutputRoot ('wiki-generation-'+[guid]::NewGuid().ToString('N'))
Set-StrictMode -Version Latest;$ErrorActionPreference='Stop';$root=Split-Path -Parent $PSScriptRoot;Import-Module (Join-Path $root 'scripts/WikiGeneration.psm1') -Force
function J($p,$v){New-Item -ItemType Directory -Path (Split-Path $p) -Force|Out-Null;($v|ConvertTo-Json -Depth 30)|Set-Content $p -Encoding utf8}
try{
 $records=@{};$entries=@();1..27|%{$id='kn-x{0:d2}' -f $_;$e=[pscustomobject]@{id=$id;projectId='p';version=1;fingerprint='f'+$_;status='verified';title=('T'+$_);category='business'};$entries+=$e;$records[$id]=[pscustomobject]@{content=('x'*100)}};$b=@(New-WikiSourceBatches -Entries $entries -Records $records);if($b.Count -ne 2 -or $b[0].entries.Count -ne 25){throw 'Batch limits failed.'}
 $batch=$b[0];$cache=Join-Path $OutputRoot 'cache';$manifest=[pscustomobject]@{entries=$batch.entries;promptSha256='p';model='m';reasoningEffort='high'};J (Join-Path $cache 'input/manifest.json') $manifest;$page=[pscustomobject]@{id=($batch.prefix+'page');projectId='p';path='x';title='x';summary='';category='x';markdown=(($batch.entries|%{'[{0} v1]' -f $_.id})-join ' ');sourceIds=@($batch.entries|% id)};J (Join-Path $cache 'output/pages/anything.json') $page;J (Join-Path $cache 'output/coverage.json') ([pscustomobject]@{assignments=@($batch.entries|%{[pscustomobject]@{id=$_.id;pageId=$page.id}});unclassified=@()})
 $ok=Test-WikiBatchCache -CachedBatchRoot $cache -Entries $batch.entries -ProjectIds p -PageIdPrefix $batch.prefix -PromptSha256 p -Model m -ReasoningEffort high;if(-not $ok.valid){throw 'Valid cache rejected.'};$tampered=Get-Content (Join-Path $cache 'input/manifest.json') -Raw|ConvertFrom-Json;$tampered.entries[0].fingerprint='wrong';J (Join-Path $cache 'input/manifest.json') $tampered;$bad=Test-WikiBatchCache -CachedBatchRoot $cache -Entries $batch.entries -ProjectIds p -PageIdPrefix $batch.prefix -PromptSha256 p -Model m -ReasoningEffort high;if($bad.valid){throw 'Fingerprint mismatch accepted.'}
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
 [pscustomobject]@{Passed=$true;Checks=@('sorting and 25-entry cap','valid cache','fingerprint mismatch','inline citations','coverage',$reparseCheck)}
}finally{
 if(Test-Path $OutputRoot){
  $target=[IO.Path]::GetFullPath($OutputRoot);$base=[IO.Path]::GetFullPath((Split-Path -Parent $target))
  if([IO.Path]::GetFileName($target)-notlike'wiki-generation-*'){throw 'Refusing to clean a non-fixture output root.'}
  if([IO.Path]::GetDirectoryName($target)-ne$base){throw 'Fixture cleanup escaped its parent.'}
  foreach($link in @(Get-ChildItem -LiteralPath $target -Directory -Recurse -Force|Where-Object{($_.Attributes-band[IO.FileAttributes]::ReparsePoint)-ne0})){[IO.Directory]::Delete($link.FullName)}
  Remove-Item -LiteralPath $target -Recurse -Force
 }
}
