#Requires -Version 7.0
[CmdletBinding()]
param([string]$OutputRoot=(Join-Path ([IO.Path]::GetTempPath()) ('obsidian-catalog-'+[guid]::NewGuid().ToString('N'))),
    [ValidateSet('folders','obsidian')][string]$StorageMode='obsidian')
$OutputRoot=Join-Path $OutputRoot ('vault-'+[guid]::NewGuid().ToString('N').Substring(0,8))
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
$config=Get-Content (Join-Path $root 'config/agents.json') -Raw|ConvertFrom-Json -Depth 100
$config.runtime.stateRoot=Join-Path $OutputRoot 'state'
$config.knowledge.storageMode=$StorageMode
$area=if($StorageMode -eq 'folders'){'knowledge-files'}else{'obsidian'}
$config.knowledge.wiki.outputRoot=Join-Path $OutputRoot 'wiki'
$configPath=Join-Path $OutputRoot 'agents.json'
[IO.Directory]::CreateDirectory($OutputRoot)|Out-Null
[IO.File]::WriteAllText($configPath,($config|ConvertTo-Json -Depth 100),[Text.UTF8Encoding]::new($false))
function Write-Json([string]$Path,$Value){
    [IO.Directory]::CreateDirectory((Split-Path -Parent $Path))|Out-Null
    [IO.File]::WriteAllText($Path,($Value|ConvertTo-Json -Depth 30),[Text.UTF8Encoding]::new($false))
}
$state=$config.runtime.stateRoot
$wiki=$config.knowledge.wiki.outputRoot
$run='0123456789abcdef0123456789abcdef'
$generation=Join-Path $wiki "generations/$run"
$page=@{id='sample';projectId='sample-beta';title='Sample topic';markdown='Published topic';sources=@(@{id='kn-111111111111111111111111';fingerprint=('a'*64)});artifacts=@();media=@()}
$pagePath=Join-Path $generation 'pages/sample.json'
Write-Json $pagePath $page
$source=@{id='kn-111111111111111111111111';fingerprint=('a'*64);projectId='sample-beta';title='Published source';status='verified';version=1}
$checkpoint=@{files=@(@{path='pages/sample.json';sha256=(Get-FileHash $pagePath).Hash});sources=@{knowledge=@($source)}}
$checkpointPath=Join-Path $generation 'source-checkpoint.json'
Write-Json $checkpointPath $checkpoint
$index=@{runId=$run;generatedAtUtc='2026-12-14T00:00:00Z';sourceCheckpointSha256=(Get-FileHash $checkpointPath).Hash;pages=@(@{id='sample';projectId='sample-beta';title='Sample topic'})}
Write-Json (Join-Path $generation 'index.json') $index
Write-Json (Join-Path $wiki 'current.json') @{runId=$run}
$wikiOnly=& (Join-Path $root 'scripts/Export-ObsidianVault.ps1') -ConfigPath $configPath
if ($wikiOnly.Status -ne 'published' -or $wikiOnly.Summary.catalogEntries -ne 0 -or $wikiOnly.Summary.pages -ne 1) { throw 'Wiki-only initial export failed.' }
$entry1=@{id='kn-111111111111111111111111';knowledgeId='one';projectId='sample-beta';title='Published source';description='Published description';applicability='project';category='business';tags=@('published');classificationSource='test';status='verified';kind='fact';version=1;fingerprint=('a'*64);updatedAtUtc='2026-12-14T00:00:00Z';freshness='current';recordPath='records/kn-111111111111111111111111/1.json';history=@();provenance=@(@{path='source-one.md';revision='rev-one'});sourceBindings=@()}
$entry2=@{id='kn-222222222222222222222222';knowledgeId='two';projectId='beta';title='Catalog-only';description='Catalog-only description';applicability='project';category='business';tags=@('pending','second');classificationSource='test';status='proposed';kind='fact';version=1;fingerprint=('b'*64);updatedAtUtc='2026-12-14T00:00:00Z';freshness='unreviewed';recordPath='records/kn-222222222222222222222222/1.json';history=@();provenance=@(@{path='source-two.md';revision='rev-two'});sourceBindings=@(@{repositoryId='repo';path='src/two.cs';revision='rev-two'})}
foreach($entry in @($entry1,$entry2)){
    $record=@{id=$entry.id;fingerprint=$entry.fingerprint;title=$entry.title;description=$entry.description;content="Full knowledge for $($entry.id)";applicability=$entry.applicability;sourceBindings=$entry.sourceBindings}
    if($entry.id -eq $entry2.id){$record.content+=('x'*6020)+' End of detail'}
    Write-Json (Join-Path (Join-Path $state 'knowledge-catalog') $entry.recordPath) $record
}
Write-Json (Join-Path $state 'knowledge-catalog/index.json') @{schemaVersion='1.0';generatedAtUtc='2026-12-14T00:00:00Z';entries=@($entry1,$entry2);categories=@();tags=@();coverage=@{}}
$result=& (Join-Path $root 'scripts/Export-ObsidianVault.ps1') -ConfigPath $configPath
if($result.Status -ne 'published'){throw 'Catalog export did not publish.'}
$published=Join-Path $state "$area/Agent Knowledge/Published"
$catalogOnly=Get-Content (Join-Path $published 'Catalog/kn-222222222222222222222222.md') -Raw
if($catalogOnly -notmatch '## Tags\r?\n- pending\r?\n- second' -or $catalogOnly.Contains('System.Object[]')){throw 'Multiple tags must export as separate Markdown list items.'}
if($catalogOnly -notmatch 'Full knowledge' -or $catalogOnly -notmatch 'proposed / unreviewed' -or $catalogOnly -notmatch 'src/two.cs'){throw 'Catalog-only knowledge was not exported with status, content and provenance.'}
$metrics=Get-Content (Join-Path $state "$area/metrics.json") -Raw|ConvertFrom-Json
if($metrics.status -ne 'published' -or $metrics.catalogEntries -ne 2 -or $metrics.catalogVerified -ne 1 -or $metrics.catalogSourceLinks -lt 2){throw 'Catalog metrics are incomplete.'}
if((Get-Content (Join-Path $published 'Catalog.md') -Raw) -notmatch 'Catalog-only'){throw 'Catalog summary is incomplete.'}
if((Get-Content (Join-Path $published 'Catalog.md') -Raw) -notmatch '\(Catalog/kn-222222222222222222222222\.md\)'){throw 'Catalog summary links must resolve from Published.'}
[IO.File]::Delete((Join-Path $published 'Catalog/kn-222222222222222222222222.md'))
$recovered=& (Join-Path $root 'scripts/Export-ObsidianVault.ps1') -ConfigPath $configPath -IfChanged
if($recovered.Status -ne 'published' -or -not (Test-Path -LiteralPath (Join-Path $published 'Catalog/kn-222222222222222222222222.md'))){throw 'Missing catalog note was not regenerated.'}
# A changed card before a new session must never become its own trust anchor.
. (Join-Path $root 'scripts/McpKnowledge.ps1')
$probeConfig=Get-EcosystemConfig -ConfigPath $configPath
$card=Join-Path $published "Catalog/$($entry1.id).md"
[IO.File]::AppendAllText($card,'unexpected editable content')
$snapshot=Get-McpVaultSnapshot -Config $probeConfig
$boundEntry=@($snapshot.entries|Where-Object id -eq $entry1.id)[0]
$blocked=$false
try{Read-McpVaultRecord $snapshot $boundEntry|Out-Null}catch{$blocked=$_.Exception.Message -match 'revision changed'}
if(-not $blocked){throw 'Edited note was accepted as an MCP source.'}
$repaired=& (Join-Path $root 'scripts/Export-ObsidianVault.ps1') -ConfigPath $configPath -IfChanged
if($repaired.Status -ne 'published' -or (Read-McpVaultRecord $snapshot $boundEntry).content -ne "Full knowledge for $($entry1.id)"){throw 'Card drift was not repaired.'}
$manifest=Join-Path $published '.mcp-index.json'
[IO.File]::AppendAllText($manifest,' ')
$blocked=$false
try{Get-McpVaultSnapshot -Config $probeConfig|Out-Null}catch{$blocked=$_.Exception.Message -match 'revision changed'}
if(-not $blocked){throw 'Changed manifest was trusted.'}
& (Join-Path $root 'scripts/Export-ObsidianVault.ps1') -ConfigPath $configPath -IfChanged|Out-Null
$publishedAtUtc=(Get-Content (Join-Path $state "$area/metrics.json") -Raw|ConvertFrom-Json).publishedAtUtc
$current=& (Join-Path $root 'scripts/Export-ObsidianVault.ps1') -ConfigPath $configPath -IfChanged
$checked=Get-Content (Join-Path $state "$area/metrics.json") -Raw|ConvertFrom-Json
if($current.Status -ne 'current' -or -not $checked.checkedAtUtc -or $checked.publishedAtUtc -ne $publishedAtUtc -or $checked.successfulRuns -lt 2){throw 'Current check did not preserve publication metrics.'}
$freshRoot=Join-Path $OutputRoot 'fresh'
[IO.Directory]::CreateDirectory((Join-Path $freshRoot 'state'))|Out-Null
Copy-Item -LiteralPath (Join-Path $state 'knowledge-catalog') -Destination (Join-Path $freshRoot 'state/knowledge-catalog') -Recurse
$freshConfig=Get-Content $configPath -Raw|ConvertFrom-Json -Depth 100
$freshConfig.runtime.stateRoot=Join-Path $freshRoot 'state'
$freshConfig.knowledge.wiki.outputRoot=Join-Path $freshRoot 'no-wiki'
$freshConfigPath=Join-Path $freshRoot 'agents.json'
[IO.File]::WriteAllText($freshConfigPath,($freshConfig|ConvertTo-Json -Depth 100),[Text.UTF8Encoding]::new($false))
$catalogOnly=& (Join-Path $root 'scripts/Export-ObsidianVault.ps1') -ConfigPath $freshConfigPath -IfChanged
if($catalogOnly.Status -ne 'published' -or -not (Test-Path -LiteralPath (Join-Path $freshRoot "state/$area/Agent Knowledge/Published/Catalog/kn-222222222222222222222222.md"))){throw 'Catalog-only first installation did not export knowledge.'}
# A historical bookmark targets a chapter only while the chapter is published.
$page.sources=@($source)
Write-Json $pagePath $page
$history=$page.Clone()
$history.id='old'
$history.title='Earlier details'
$history.markdown='Old workflow'
$historyPath=Join-Path $generation 'pages/old.json'
Write-Json $historyPath $history
$checkpoint.files=@(@{path='pages/sample.json';sha256=(Get-FileHash $pagePath).Hash},@{path='pages/old.json';sha256=(Get-FileHash $historyPath).Hash})
Write-Json $checkpointPath $checkpoint
$index.sourceCheckpointSha256=(Get-FileHash $checkpointPath).Hash
$index.projects=@(@{id='sample-beta';name='Example'},@{id='beta';name='Legacy'})
$index.pages+=@{id='old';projectId='sample-beta';title='Earlier details'}
Write-Json (Join-Path $generation 'index.json') $index
Write-Json (Join-Path $wiki 'reading-plan.json') @{version=1;projects=@(@{id='sample-beta';name='Example';aliases=@('beta')});guides=@(@{members=@('sample','old');lead='Check the item. [kn-111111111111111111111111 v1]';tags=@('Review')})}
$export=Join-Path $root 'scripts/Export-ObsidianVault.ps1'
& $export -ConfigPath $configPath -IfChanged|Out-Null
$bookmark=Join-Path $published 'Topics/old.md'
if((Get-Content $bookmark -Raw) -notmatch 'sample\.md#Earlier%20details\)'){throw 'Expected bookmark to current chapter.'}
& (Join-Path $PSScriptRoot 'Test-ChatKnowledge.ps1') -ConfigPath $configPath -Published $published
. (Join-Path $root 'scripts/PrReviewKnowledge.ps1')
$probeConfig=Get-EcosystemConfig -ConfigPath $configPath
$selection=Get-PrReviewKnowledge -Config $probeConfig -RepositoryId 'github-sample-service'
$proof=Read-PrReviewKnowledge $selection 'entry/kn-111111111111111111111111'
if($proof.Source.kind -ne ('mcp-'+$StorageMode) -or ($StorageMode -eq 'folders' -and $proof.Source.sourceUri -notlike 'file:///*')){throw 'Wrong reviewer publication.'}
$entry1.freshness='source-missing'
Write-Json (Join-Path $state 'knowledge-catalog/index.json') @{schemaVersion='1.0';generatedAtUtc='2026-12-14T01:00:00Z';entries=@($entry1,$entry2);categories=@();tags=@();coverage=@{}}
& $export -ConfigPath $configPath -IfChanged|Out-Null
if((Get-Content $bookmark -Raw) -notmatch '\(sample\.md\)' -or (Get-Content (Join-Path $published 'Topics/sample.md') -Raw) -match '## Earlier details'){throw 'Outdated chapter retained a dangling bookmark.'}
[pscustomobject]@{Passed=$true;CatalogEntries=$metrics.catalogEntries;Verified=$metrics.catalogVerified;OutputRoot=$OutputRoot}
