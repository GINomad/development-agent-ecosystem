[CmdletBinding()]
param([string] $OutputRoot=(Join-Path ([IO.Path]::GetTempPath()) ('knowledge-catalog-'+[guid]::NewGuid().ToString('N'))))
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $root 'scripts/AgentEcosystem.psm1') -Force
. (Join-Path $root 'scripts/KnowledgeCatalog.ps1')
. (Join-Path $root 'scripts/McpKnowledge.ps1')
$script:catalogChecks = 0
function Assert-That([bool] $Condition,[string] $Message){
    if(-not $Condition){throw $Message}
    $script:catalogChecks++
}
function Write-Json([string]$Path,$Value){[IO.Directory]::CreateDirectory((Split-Path -Parent $Path))|Out-Null;Write-Utf8NoBom -Path $Path -Content (($Value|ConvertTo-Json -Depth 24)+[Environment]::NewLine)}
$fixture=Join-Path ([IO.Path]::GetFullPath($OutputRoot)) ([guid]::NewGuid().ToString('N'))
$config=Read-KnowledgeJson (Join-Path $root 'config/agents.json')
$config.runtime.stateRoot=Join-Path $fixture 'state'
$config.knowledge.technicalRoot=Join-Path $fixture 'global'
$config.knowledge.globalStandardsPath=Join-Path $fixture 'global/engineering-code-standards.md'
$config.knowledge.seedSources=@()
foreach($project in $config.projects){$project.domainKnowledgeRoot=Join-Path $fixture ('projects/'+$project.id);[IO.Directory]::CreateDirectory($project.domainKnowledgeRoot)|Out-Null}
$config.knowledge.versionedRoots=@($config.knowledge.technicalRoot)+@($config.projects|ForEach-Object domainKnowledgeRoot)
[IO.Directory]::CreateDirectory($config.knowledge.technicalRoot)|Out-Null
Write-Utf8NoBom -Path $config.knowledge.globalStandardsPath -Content "# Coding standards`n`nUse descriptive names."
$project=$config.projects[0];$other=$config.projects[1]
$docPath=Join-Path $project.domainKnowledgeRoot 'architecture.md'
Write-Utf8NoBom -Path $docPath -Content "# Architecture overview`n`nComponents own their data.`n`nHidden fulltext sentinel-4729."
Write-Utf8NoBom -Path (Join-Path $other.domainKnowledgeRoot 'private.md') -Content '# Other project secret'
$junctionPath=Join-Path $project.domainKnowledgeRoot 'redirected-project'
New-Item -ItemType Junction -Path $junctionPath -Target $other.domainKnowledgeRoot | Out-Null
$junctionRejected=$false;try{Assert-KnowledgePath (Join-Path $junctionPath 'private.md')}catch{$junctionRejected=$_.Exception.Message -match 'reparse points'}
Assert-That $junctionRejected 'A source path through a project junction was accepted.'
[IO.Directory]::CreateDirectory((Join-Path $project.domainKnowledgeRoot 'skills'))|Out-Null
Write-Utf8NoBom -Path (Join-Path $project.domainKnowledgeRoot 'skills/private-skill.md') -Content '# Not catalog knowledge'
$taskRoot=Join-Path $config.runtime.stateRoot 'tasks/published-task'
$task=[ordered]@{taskId='published-task';projectId=$project.id;selector='Catalog fixture';status='completed';updatedAtUtc='2026-11-11T10:00:00Z'}
Write-Json (Join-Path $taskRoot 'task.json') $task
$entry=[ordered]@{id='RULE-1';status='verified';statement='The settlement flow uses an outbox.';title='Reliable settlement';description='Settlement work persists the outbound event with its data.';applicability='Settlement service';category='architecture & design';tags=@('business-flow/settlement','integration','tech-debt');discussionIds=@('https://example.invalid/discussion/1');source='fixture';revision='abc123';observedAtUtc='2026-11-11T10:00:00Z';observedBy='knowledge_keeper';targetPath='domain.md';owner='settlement-team';sourceBindings=@(@{repositoryId=$project.repositoryIds[0];path='src/settlement.cs';revision='abc123'});revalidation=@{lastVerifiedAtUtc='2026-11-11T10:00:00Z';triggers=@('source-revision-changed')};evidence=@('fixture')}
$knowledge=[ordered]@{schemaVersion='2.0';taskId='published-task';entries=@($entry);humanReadable=@{title='Settlement';overview='Reliable settlement';audience='Developers';updates=@(@{knowledgeId='RULE-1';title=$entry.title;description=$entry.description;applicability=$entry.applicability;status='verified'})}}
$artifact=Join-Path $taskRoot 'knowledge-update.json';Write-Json $artifact $knowledge
$ledger=Join-Path $taskRoot 'task-ledger.jsonl'
Write-Utf8NoBom -Path $ledger -Content ((@{actor='knowledge_keeper';type='agent-result';evidence=@('knowledge-update-sha256:'+(Get-EcosystemFileSha256 -Path $artifact))}|ConvertTo-Json -Compress)+[Environment]::NewLine)
$failedRoot=Join-Path $config.runtime.stateRoot 'tasks/unpublished-task'
Write-Json (Join-Path $failedRoot 'task.json') @{taskId='unpublished-task';projectId=$project.id;status='failed'}
$privateKnowledge=@{taskId='unpublished-task';entries=@(@{id='PRIVATE-FAILED';statement='Do not publish';status='verified'})}
Write-Json (Join-Path $failedRoot 'knowledge-update.json') $privateKnowledge
$mapFingerprint='a'*64
$mapPath=Join-Path $config.runtime.stateRoot ('repository-maps/'+$project.repositoryIds[0]+'-'+$mapFingerprint+'.json')
Write-Json $mapPath @{repositoryId=$project.repositoryIds[0];sourceFingerprint=$mapFingerprint;revision='abc123';generatedAtUtc='2026-11-11T09:00:00Z';summary=@{fileCount=3;componentCount=2};audit=@{semanticStatus='pending'};components=@(@{id='app';name='App';manifest='src/app.csproj'});entryPoints=@('src/Program.cs');recommendedStart=@('src/Program.cs');edges=@(@{from='app';to='core';kind='references'})}
$configPath=Join-Path $fixture 'agents.json';Write-Json $configPath $config
$overlappingMap=Join-Path $config.runtime.stateRoot ('repository-maps/'+$project.repositoryIds[0]+'-unrelated-'+$mapFingerprint+'.json')
Write-Json $overlappingMap @{repositoryId=($project.repositoryIds[0]+'-unrelated');sourceFingerprint=$mapFingerprint;revision='private'}
[IO.File]::SetLastWriteTimeUtc($overlappingMap,[DateTime]::UtcNow.AddMinutes(1))
$receiptFile=Join-Path $project.domainKnowledgeRoot 'publication-receipt.json'
Write-Json $receiptFile @{taskId='published-task';entries=@(@{id='kn-0123456789abcdef01234567';knowledgeId='RULE-1';status='verified'})}
$first=Update-KnowledgeCatalog -Config $config
Assert-That ('kn-0123456789abcdef01234567' -notin @($first.entries.knowledgeId)) 'A publication receipt was imported as knowledge.'
Assert-That ($first.coverage.entryCount -eq 5) "Expected 5 entries, got $($first.coverage.entryCount). Issues: $($first.coverage.issues|ConvertTo-Json -Compress)"
Assert-That (@($first.entries|Where-Object knowledgeId -eq 'PRIVATE-FAILED').Count -eq 0) 'An unpublished failed task leaked.'
Assert-That (@($first.entries|Where-Object kind -eq 'project-map').Count -eq 1) 'Repository map missing.'
$rule=@($first.entries|Where-Object knowledgeId -eq 'RULE-1')[0]
Assert-That ([DateTimeOffset]::Parse((Read-KnowledgeRecord -Config $config -Entry $rule).sourceObservedAtUtc).UtcDateTime -eq [DateTimeOffset]::Parse('2026-11-11T10:00:00Z').UtcDateTime) 'JSON DateTime conversion shifted the knowledge observation timezone.'
Assert-That ($rule.provenance[0].taskId -eq 'published-task' -and $rule.provenance[0].discussionIds.Count -eq 1) 'Task/discussion provenance was lost.'
Assert-That ($rule.freshness -eq 'unvalidated' -and $rule.tags.Count -eq 3) 'Source validation or tag semantics changed.'
$previousIndex=Get-KnowledgeCatalog $config
$previousIndex.entries+=@([pscustomobject]@{id='kn-9876543210abcdef01234567';knowledgeId='kn-0123456789abcdef01234567';freshness='metadata-missing';updatedAtUtc='2026-11-11T00:00:00Z';history=@();provenance=@(@{path=$receiptFile})})
Write-Json (Join-Path $config.runtime.stateRoot 'knowledge-catalog/index.json') $previousIndex
$second=Update-KnowledgeCatalog -Config $config
Assert-That ('kn-0123456789abcdef01234567' -notin @($second.entries.knowledgeId)) 'A previously imported receipt survived reindexing.'
Assert-That ($second.coverage.newVersions -eq 0 -and @($second.entries|Where-Object {$_.history.Count -ne 1}).Count -eq 0) 'Unchanged indexing created duplicate versions.'
$changedMap=Read-KnowledgeJson $mapPath;$changedMap.edges=@(@{from='app';to='domain';kind='references'});Write-Json $mapPath $changedMap
$mapUpdate=Update-KnowledgeCatalog -Config $config
$mapEntry=@($mapUpdate.entries|Where-Object kind -eq 'project-map')[0]
$mapRecord=Read-KnowledgeRecord -Config $config -Entry $mapEntry
Assert-That ($mapEntry.version -eq 2 -and $mapRecord.map.edges[0].to -eq 'domain' -and $mapRecord.content -match 'app -> domain' -and (Read-KnowledgeRecord -Config $config -Entry $mapEntry -Version 1).map.edges[0].to -eq 'core') 'A dependency change at the same Git revision did not update the map and its immutable history.'
$legacyRoot=Join-Path $config.runtime.stateRoot 'tasks/legacy-finished'
Write-Json (Join-Path $legacyRoot 'task.json') @{taskId='legacy-finished';projectId=$project.id;status='completed';agentStatuses=@{knowledge_keeper=@{status='completed'}}}
$legacyEntry=$entry|ConvertTo-Json -Depth 20|ConvertFrom-Json;$legacyEntry.id='LEGACY-FACT';$legacyEntry.tags=@('legacy-import')
Write-Json (Join-Path $legacyRoot 'knowledge-update.json') @{taskId='legacy-finished';entries=@($legacyEntry)}
$legacySummary=Join-Path $legacyRoot 'task-summary.json';Write-Json $legacySummary @{taskId='legacy-finished';status='completed'}
Write-Utf8NoBom -Path (Join-Path $legacyRoot 'task-ledger.jsonl') -Content ((@{eventId='legacy-publication';actor='knowledge_keeper';type='agent-result';artifact=$legacySummary;timestampUtc=[DateTime]::UtcNow.ToString('o');evidence=@('agent:knowledge_keeper',('task-summary-sha256:'+(Get-EcosystemFileSha256 -Path $legacySummary)))}|ConvertTo-Json -Compress)+[Environment]::NewLine)
$legacyImport=Update-KnowledgeCatalog -Config $config
$legacyFact=@($legacyImport.entries|Where-Object knowledgeId -eq 'LEGACY-FACT')
Assert-That ($legacyFact.Count -eq 1 -and $legacyFact[0].status -eq 'unreviewed' -and $legacyFact[0].provenance[0].publicationBinding -eq 'legacy-summary-only' -and $legacyFact[0].provenance[0].claimedStatus -eq 'verified') 'Legacy completed knowledge was omitted or promoted without an exact artifact binding.'
$query=& (Join-Path $root 'scripts/Get-KnowledgeCatalog.ps1') -ConfigPath $configPath -ProjectId $project.id -Query 'sentinel-4729'
Assert-That ($query.total -eq 1 -and $query.items[0].knowledgeId -eq 'architecture.md') 'Catalog fulltext search failed.'
$filtered=& (Join-Path $root 'scripts/Get-KnowledgeCatalog.ps1') -ConfigPath $configPath -ProjectId $project.id -Category 'architecture & design' -Tags @('integration','business-flow/settlement')
Assert-That ($filtered.total -eq 1 -and $filtered.items[0].id -eq $rule.id) 'Category and multiple-tag filter failed.'
$scoped=& (Join-Path $root 'scripts/Get-KnowledgeCatalog.ps1') -ConfigPath $configPath -ProjectId $project.id -Limit 1
Assert-That ($scoped.items.Count -eq 1 -and $scoped.nextOffset -eq 1 -and @($scoped.tree|Where-Object projectId -eq $other.id).Count -eq 0) 'Pagination or project facets leaked.'
$vaultExport=& (Join-Path $root 'scripts/Export-ObsidianVault.ps1') -Config $config
$vaultCatalog=Join-Path $vaultExport.Vault 'Published/Catalog'
$mapNote=Get-Content -LiteralPath (Join-Path $vaultCatalog ($mapEntry.id+'.md')) -Raw
Assert-That ($mapNote -match 'Semantic audit: pending' -and $mapNote -match '## Entry points' -and $mapNote -match 'app -> domain') 'Current project graph is missing from Obsidian.'
$sources=@(Get-McpKnowledgeSources -Config $config -AgentId developer -RepositoryIds @($project.repositoryIds[0]))
Assert-That (@($sources|Where-Object { (Get-KnowledgeProperty $_ 'projectId') -eq $other.id }).Count -eq 0 -and @($sources|Where-Object id -eq ('entry/'+$rule.id)).Count -eq 1) 'MCP indexed entry scoping failed.'
$vaultSource=@($sources | Where-Object id -eq ('entry/'+$rule.id))[0]
Assert-That ($vaultSource.path -eq (Join-Path $vaultCatalog ($rule.id+'.md')) -and $vaultSource.sha256 -eq (Get-EcosystemFileSha256 $vaultSource.path)) 'MCP did not bind the scoped Obsidian note.'
$entry.tags=@('integration');$entry.description='Settlement now has no recorded tech debt.';$entry.observedAtUtc='2026-11-11T11:00:00Z';Write-Json $artifact $knowledge
[IO.File]::AppendAllText($ledger,((@{actor='knowledge_keeper';type='agent-result';evidence=@('knowledge-update-sha256:'+(Get-EcosystemFileSha256 -Path $artifact))}|ConvertTo-Json -Compress)+[Environment]::NewLine))
$third=Update-KnowledgeCatalog -Config $config
$changed=@($third.entries|Where-Object id -eq $rule.id)[0]
Assert-That ($changed.version -eq 2 -and $changed.history.Count -eq 2 -and $changed.tags.Count -eq 1 -and $changed.tags -notcontains 'tech-debt') 'Stable identity, history or tag removal failed.'
$old=Read-KnowledgeRecord -Config $config -Entry $changed -Version 1
Assert-That ($old.tags -contains 'tech-debt' -and $old.description -eq $rule.description) 'Old knowledge revision was overwritten.'
$current=Read-KnowledgeRecord -Config $config -Entry $changed
Assert-That ($current.version -eq 2) 'Default read did not select current knowledge version.'
$entry.tags=@('business-flow/settlement','integration','tech-debt');$entry.description=$rule.description;$entry.observedAtUtc='2026-11-11T12:00:00Z';Write-Json $artifact $knowledge
[IO.File]::AppendAllText($ledger,((@{actor='knowledge_keeper';type='agent-result';evidence=@('knowledge-update-sha256:'+(Get-EcosystemFileSha256 -Path $artifact))}|ConvertTo-Json -Compress)+[Environment]::NewLine))
$reverted=Update-KnowledgeCatalog -Config $config
$revertedRule=@($reverted.entries|Where-Object id -eq $rule.id)[0]
Assert-That ($revertedRule.version -eq 3 -and (Read-KnowledgeRecord -Config $config -Entry $revertedRule).version -eq 3) 'Reverting content did not create a new immutable version.'
$publishedHash=Get-EcosystemFileSha256 -Path $artifact
$markerPath=Join-Path $vaultExport.Vault 'Published/.ecosystem.json'
$originalMarker=[IO.File]::ReadAllText($markerPath)
try {
    Write-Json $markerPath @{owner='personal'}
    $unmanagedRejected=$false
    try { & (Join-Path $root 'scripts/Update-KnowledgeCatalog.ps1') -ConfigPath $configPath -PublicationTaskId 'published-task' -PublicationSha256 $publishedHash | Out-Null }
    catch { $unmanagedRejected=$_.Exception.Message -match 'Unmanaged vault' }
    Assert-That $unmanagedRejected 'Vault export failed but indexing still advertised success.'
} finally {
    [IO.File]::WriteAllText($markerPath,$originalMarker)
}
# A second publisher must wait for the full transaction, including the
# interval when the first writer is still waiting for the inner index lock.
$catalogDir=Join-Path $config.runtime.stateRoot 'knowledge-catalog'
$indexLock=[IO.File]::Open((Join-Path $catalogDir 'index.lock'),'OpenOrCreate','ReadWrite','None')
$writer=[PowerShell]::Create()
try {
    $null=$writer.AddCommand((Join-Path $root 'scripts/Update-KnowledgeCatalog.ps1')).AddParameter('ConfigPath',$configPath).AddParameter('PublicationTaskId','published-task').AddParameter('PublicationSha256',$publishedHash)
    $pending=$writer.BeginInvoke()
    $wait=[Diagnostics.Stopwatch]::StartNew()
    $held=$false
    while (-not $pending.IsCompleted -and $wait.Elapsed.TotalSeconds -lt 30) {
        try {
            $probe=[IO.File]::Open((Join-Path $catalogDir 'publication.lock'),'OpenOrCreate','ReadWrite','None')
            $probe.Dispose()
        }
        catch [IO.IOException] { $held=$true; break }
        Start-Sleep -Milliseconds 100
    }
    $indexLock.Dispose()
    $result=@($writer.EndInvoke($pending))
    Assert-That ($held -and $result.Count -eq 1) 'Catalog publication did not serialize writers or return a single receipt.'
    $indexReceipt=$result[0]
} finally {
    $indexLock.Dispose()
    $writer.Dispose()
}
Assert-That ($indexReceipt.indexedPublicationSha256 -eq $publishedHash) 'Indexing did not bind to the exact published artifact.'
$vaultMarker=Read-KnowledgeJson $markerPath
Assert-That ($indexReceipt.obsidianCatalogHash -eq $vaultMarker.catalogHash -and $vaultMarker.catalogHash -eq (Get-EcosystemFileSha256 (Join-Path $config.runtime.stateRoot 'knowledge-catalog/index.json'))) 'Retry did not publish the exact catalog revision to the headless vault.'
Assert-That ($indexReceipt.indexedMapHashes -contains (Get-EcosystemFileSha256 $mapPath) -and (Get-Content $vaultSource.path -Raw) -match $revertedRule.fingerprint) 'Vault revision does not contain the indexed map and updated rule.'
# A second task can publish a newer graph while this task reuses its audited map.
$repo=$project.repositoryIds[0]
$task.repositoryIds=@($repo)
Write-Json (Join-Path $taskRoot 'task.json') $task
$older=Read-KnowledgeJson $mapPath
$older.sourceFingerprint='b'*64
$older.revision='def456'
$older.audit=@{semanticStatus='verified';knowledgeAudit=@{taskId='published-task';taskIds=@('published-task');repositoryRevision=$older.revision}}
$olderPath=Join-Path $config.runtime.stateRoot "repository-maps/$repo-$($older.sourceFingerprint).json"
Write-Json $olderPath $older
[IO.File]::SetLastWriteTimeUtc($olderPath,[IO.File]::GetLastWriteTimeUtc($mapPath).AddMinutes(-1))
$olderHash=Get-EcosystemFileSha256 $olderPath
$mapEvidence=@("knowledge-update-sha256:$publishedHash","repository-map:${repo}:$olderHash","repository-map-source:${repo}:$($older.sourceFingerprint):$olderHash")
$mapEvent=@{actor='knowledge_keeper';type='knowledge-updated';evidence=$mapEvidence}
[IO.File]::AppendAllText($ledger,(($mapEvent|ConvertTo-Json -Compress)+[Environment]::NewLine))
$withOlder=& (Join-Path $root 'scripts/Update-KnowledgeCatalog.ps1') -ConfigPath $configPath -PublicationTaskId 'published-task' -PublicationSha256 $publishedHash
Assert-That ($olderHash -in $withOlder.indexedMapHashes) 'Reusing a finalized task map lost its exact hash when a newer graph existed.'
$publishedMap=@((Get-KnowledgeCatalog $config).entries | Where-Object kind -eq 'project-map')
Assert-That ($publishedMap.Count -eq 1 -and $publishedMap[0].version -eq $mapEntry.version -and $publishedMap[0].provenance.Count -eq 2) 'Historical evidence replaced or duplicated the current graph.'
$note=Get-Content -LiteralPath (Join-Path $vaultCatalog ($mapEntry.id+'.md')) -Raw
Assert-That ($note -match 'Revision: abc123' -and $note -match 'def456' -and $note -notmatch 'Revision: def456') 'The exported note lost the current graph or the exact historical source.'
$older.revision='changed'
Write-Json $olderPath $older
[IO.File]::SetLastWriteTimeUtc($olderPath,[IO.File]::GetLastWriteTimeUtc($mapPath).AddMinutes(-1))
$changedMap=Update-KnowledgeCatalog -Config $config
Assert-That (@($changedMap.entries | Where-Object kind -eq 'project-map' | ForEach-Object provenance).Count -eq 1) 'A changed historical map was credited to the task.'
$older.revision='def456'
$older.audit.knowledgeAudit.taskIds=@('other-task')
$older.audit.knowledgeAudit.taskId='other-task'
Write-Json $olderPath $older
[IO.File]::SetLastWriteTimeUtc($olderPath,[IO.File]::GetLastWriteTimeUtc($mapPath).AddMinutes(-1))
$foreignHash=Get-EcosystemFileSha256 $olderPath
[IO.File]::AppendAllText($ledger,(($mapEvent|ConvertTo-Json -Compress).Replace($olderHash,$foreignHash)+[Environment]::NewLine))
$foreignMap=Update-KnowledgeCatalog -Config $config
Assert-That (@($foreignMap.entries | Where-Object kind -eq 'project-map' | ForEach-Object provenance).Count -eq 1) 'A matching hash with an unrelated task audit was credited.'
$older.audit.knowledgeAudit.taskIds=@('published-task')
$older.audit.knowledgeAudit.taskId='published-task'
Write-Json $olderPath $older
[IO.File]::SetLastWriteTimeUtc($olderPath,[IO.File]::GetLastWriteTimeUtc($mapPath).AddMinutes(-1))
[IO.File]::AppendAllText($ledger,(($mapEvent|ConvertTo-Json -Compress)+[Environment]::NewLine))
$task.repositoryIds=@('different-repo')
Write-Json (Join-Path $taskRoot 'task.json') $task
$otherScope=Update-KnowledgeCatalog -Config $config
Assert-That (@($otherScope.entries | Where-Object kind -eq 'project-map' | ForEach-Object provenance).Count -eq 1) 'A task credited a map outside its repository scope.'
$task.repositoryIds=@($repo)
Write-Json (Join-Path $taskRoot 'task.json') $task
$wrongPublicationRejected=$false;try{& (Join-Path $root 'scripts/Update-KnowledgeCatalog.ps1') -ConfigPath $configPath -PublicationTaskId 'published-task' -PublicationSha256 ('0'*64)|Out-Null}catch{$wrongPublicationRejected=$true}
Assert-That $wrongPublicationRejected 'An unindexed or mismatched publication produced an indexing receipt.'
$timeline=& (Join-Path $root 'scripts/Get-KnowledgeCatalog.ps1') -ConfigPath $configPath -ProjectId $project.id -View history -Limit 1
Assert-That ($timeline.updates.Count -eq 1 -and $timeline.nextOffset -eq 1 -and $timeline.updates[0].version.version -eq 3) 'Global update chronology or pagination failed.'
$invalidScope=$false;try{& (Join-Path $root 'scripts/Get-KnowledgeCatalog.ps1') -ConfigPath $configPath -ProjectId $other.id -Id $rule.id|Out-Null}catch{$invalidScope=$true}
Assert-That $invalidScope 'Cross-project detail read was accepted.'
& (Join-Path $root 'scripts/Test-AgentOutcomeArtifact.ps1') -TaskId 'published-task' -AgentId knowledge_keeper -ArtifactName 'knowledge-update.json' -Path $artifact -TaskRoot $taskRoot -ConfigPath $configPath
$entry.category='unknown';Write-Json $artifact $knowledge
$invalidContract=$false;try{& (Join-Path $root 'scripts/Test-AgentOutcomeArtifact.ps1') -TaskId 'published-task' -AgentId knowledge_keeper -ArtifactName 'knowledge-update.json' -Path $artifact -TaskRoot $taskRoot -ConfigPath $configPath}catch{$invalidContract=$true}
Assert-That $invalidContract 'Invalid v2 category passed publication validation.'
# Do not enumerate product checkouts: only configured knowledge roots and exact published artifacts.
$removed=Join-Path $project.domainKnowledgeRoot 'architecture.md';Remove-Item -LiteralPath $removed
$fourth=Update-KnowledgeCatalog -Config $config
Assert-That (@($fourth.entries|Where-Object {$_.knowledgeId -eq 'architecture.md' -and $_.freshness -eq 'source-missing'}).Count -eq 1) 'Missing source lost its entry/history.'
$catalogSchema=Get-Content -LiteralPath (Join-Path $root 'config/schemas/knowledge-update.schema.json') -Raw
Assert-That ($catalogSchema -match 'schemaVersion' -and $catalogSchema -match 'discussionIds') 'Catalog publication schema missing.'
$catalogJson=$fourth|ConvertTo-Json -Depth 24
Assert-That (Test-Json -Json $catalogJson -SchemaFile (Join-Path $root 'config/schemas/knowledge-catalog.schema.json') -ErrorAction Stop) 'Generated index violated its schema.'
$gateTaskId='catalog-final-gate';$gateRoot=Join-Path $config.runtime.stateRoot ('tasks/'+$gateTaskId)
$gateStatuses=[ordered]@{};foreach($agentId in @('requirements_analyst','developer','reviewer','review_verifier','pipeline_monitor')){$gateStatuses[$agentId]=@{status='skipped'}};$gateStatuses.knowledge_keeper=@{status='completed'}
Write-Json (Join-Path $gateRoot 'task.json') @{taskId=$gateTaskId;projectId=$project.id;status='running';agentStatuses=$gateStatuses;workflowAttemptId='attempt-catalog-123';workflowAttemptAgentId='knowledge_keeper';executionRunId='run-catalog-12345';workspaceLeaseId='lease-catalog-123'}
$gateSummary=Join-Path $gateRoot 'task-summary.json';Write-Json $gateSummary @{taskId=$gateTaskId;status='completed'}
$gateKnowledge=Join-Path $gateRoot 'knowledge-update.json';Write-Json $gateKnowledge @{taskId=$gateTaskId;entries=@()}
$gateLedger=Join-Path $gateRoot 'task-ledger.jsonl'
$gateOutcome=@{eventId='catalog-outcome';type='agent-result';actor='knowledge_keeper';artifact=$gateSummary;timestampUtc=[DateTime]::UtcNow.ToString('o');evidence=@('agent:knowledge_keeper','knowledge-catalog-required:1.0',('task-summary-sha256:'+(Get-EcosystemFileSha256 -Path $gateSummary)),'execution-attempt:attempt-catalog-123','execution-run:run-catalog-12345','workspace-lease:lease-catalog-123')}
Write-Utf8NoBom -Path $gateLedger -Content (($gateOutcome|ConvertTo-Json -Compress)+[Environment]::NewLine)
$gateBefore=& (Join-Path $root 'scripts/Test-FinalKnowledgePublication.ps1') -TaskId $gateTaskId -ConfigPath $configPath
Assert-That (-not $gateBefore.Eligible -and $gateBefore.Reason -eq 'knowledge-index-publication-missing') 'Task completed without its catalog indexing receipt.'
$gateReceipt=@{eventId='catalog-indexed';type='knowledge-indexed';actor='knowledge_keeper';artifact=$gateKnowledge;timestampUtc=[DateTime]::UtcNow.ToString('o');evidence=@('knowledge-outcome:another-outcome',('knowledge-update-sha256:'+(Get-EcosystemFileSha256 -Path $gateKnowledge)))}
[IO.File]::AppendAllText($gateLedger,(($gateReceipt|ConvertTo-Json -Compress)+[Environment]::NewLine))
$wrongReceipt=& (Join-Path $root 'scripts/Test-FinalKnowledgePublication.ps1') -TaskId $gateTaskId -ConfigPath $configPath
Assert-That (-not $wrongReceipt.Eligible) 'An indexing receipt for a different outcome completed the task.'
$gateReceipt.evidence=@('knowledge-outcome:catalog-outcome',('knowledge-update-sha256:'+(Get-EcosystemFileSha256 -Path $gateKnowledge)))
[IO.File]::AppendAllText($gateLedger,(($gateReceipt|ConvertTo-Json -Compress)+[Environment]::NewLine))
$gateAfter=& (Join-Path $root 'scripts/Test-FinalKnowledgePublication.ps1') -TaskId $gateTaskId -ConfigPath $configPath
Assert-That $gateAfter.Eligible 'Matching catalog publication receipt did not permit final closure.'
# New outcomes require the same vault hash in both the outcome and its receipt.
$gateOutcome.evidence+=@('obsidian-publication-required:1.0',('obsidian-catalog-sha256:'+$indexReceipt.obsidianCatalogHash))
Write-Utf8NoBom -Path $gateLedger -Content (($gateOutcome|ConvertTo-Json -Compress)+[Environment]::NewLine)
$gateReceipt.evidence+=@('obsidian-catalog-sha256:'+('b'*64))
[IO.File]::AppendAllText($gateLedger,(($gateReceipt|ConvertTo-Json -Compress)+[Environment]::NewLine))
$staleVault=& (Join-Path $root 'scripts/Test-FinalKnowledgePublication.ps1') -TaskId $gateTaskId -ConfigPath $configPath
Assert-That (-not $staleVault.Eligible -and $staleVault.Reason -eq 'obsidian-publication-missing') 'A stale vault receipt completed the task.'
$gateReceipt.evidence[-1]='obsidian-catalog-sha256:'+$indexReceipt.obsidianCatalogHash
[IO.File]::AppendAllText($gateLedger,(($gateReceipt|ConvertTo-Json -Compress)+[Environment]::NewLine))
$currentVault=& (Join-Path $root 'scripts/Test-FinalKnowledgePublication.ps1') -TaskId $gateTaskId -ConfigPath $configPath
Assert-That $currentVault.Eligible 'A matching vault receipt was rejected.'
# Exercise the real HTTP API and token-scoped page using an isolated server.
$portListener=[Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,0);try{$portListener.Start();$port=([Net.IPEndPoint]$portListener.LocalEndpoint).Port}finally{$portListener.Stop()}
$config.ui.port=$port;$config.ui.listenAddress='127.0.0.1';$config.ui.openBrowser=$false;Write-Json $configPath $config
$stdout=Join-Path $fixture 'dashboard.out.log';$stderr=Join-Path $fixture 'dashboard.err.log'
$process=Start-Process -FilePath (Get-Command pwsh.exe).Source -ArgumentList @('-NoProfile','-File',('"'+(Join-Path $root 'scripts/Start-AgentDashboard.ps1')+'"'),'-NoOpen','-ConfigPath',('"'+$configPath+'"')) -WindowStyle Hidden -RedirectStandardOutput $stdout -RedirectStandardError $stderr -PassThru
try{
    $deadline=[DateTime]::UtcNow.AddSeconds(60);$token=$null
    while([DateTime]::UtcNow -lt $deadline -and -not $token){if($process.HasExited){throw ('Dashboard failed to start. '+(Get-Content $stderr -Tail 4 | Out-String))};try{$page=Invoke-WebRequest -Uri "http://127.0.0.1:$port/knowledge" -UseBasicParsing;$match=[regex]::Match($page.Content,'data-session-token="([^"]+)"');if($match.Success){$token=$match.Groups[1].Value}}catch{Start-Sleep -Milliseconds 100}}
    Assert-That ([bool]$token -and $page.Content -notmatch '__SESSION_TOKEN__') 'Knowledge page did not receive the dashboard token.'
    $response=Invoke-RestMethod -Uri "http://127.0.0.1:$port/api/knowledge?projectId=$($project.id)&tag=integration" -Headers @{'X-Ecosystem-Token'=$token}
    Assert-That ($response.total -eq 1 -and $response.items[0].id -eq $rule.id) 'HTTP knowledge filters failed.'
    $detail=Invoke-RestMethod -Uri "http://127.0.0.1:$port/api/knowledge?id=$($rule.id)&version=1&projectId=$($project.id)" -Headers @{'X-Ecosystem-Token'=$token}
    Assert-That ($detail.record.version -eq 1 -and $detail.record.tags -contains 'tech-debt') 'HTTP version history failed.'
}finally{if(-not $process.HasExited){Stop-Process -Id $process.Id};$process.Dispose()}
[pscustomobject]@{Status='passed';Checks=$script:catalogChecks;OutputRoot=$fixture}
