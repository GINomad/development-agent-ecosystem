# Only the operator adapter calls this, under the task ownership lock.
# Managed publications continue to require their own Keeper ledger evidence.
function Get-ChatKnowledgeScope($Settings,$InputScope) {
    $projectId = [string]$InputScope['projectId']
    $projects = @($Settings.projects | Where-Object { $_.enabled -and $_.id -ceq $projectId })
    $repos = @($InputScope['repositoryIds'] | Sort-Object -Unique)
    if ($projects.Count -ne 1 -or !$repos.Count) { throw 'Supply an enabled project and repository scope.' }
    $enabled = @($Settings.repositories | Where-Object enabled | ForEach-Object id)
    foreach ($repo in $repos) {
        if (!$repo -or $repo -cnotin $projects[0].repositoryIds -or $repo -cnotin $enabled) {
            throw 'Invalid chat repository scope.'
        }
    }
    return @{projectId=$projectId;repositoryIds=$repos}
}

function Publish-ChatTaskKnowledge($Settings,$ProfilePath,$HomePath,$Record,$Task,$Command,$RequestHash) {
    . (Join-Path $PSScriptRoot 'KnowledgeCatalog.ps1')
    . (Join-Path $PSScriptRoot 'KnowledgeFreshness.ps1')
    $id = $Record.taskId
    $state = Get-EcosystemStateRoot -Config $Settings -CodexHome $HomePath
    $ownerPath = Get-OwnershipPath $state $id
    $bound = if ($Task) { $Task } elseif ($Record['chatScope']) { $Record.chatScope } else { $Command }
    $scope = Get-ChatKnowledgeScope $Settings $bound
    if (($Command['projectId'] -and $Command.projectId -cne $scope.projectId) -or
        ($Command['repositoryIds'] -and (Compare-Object $scope.repositoryIds @($Command.repositoryIds) -CaseSensitive))) {
        throw 'Chat publication scope differs from the task.'
    }
    $item = $Command['knowledge']
    if ($item -isnot [Collections.IDictionary]) { throw 'Project work requires a knowledge summary before closure.' }
    if (!$Record['pendingKnowledge']) {
        foreach ($name in 'id','title','description','statement','applicability','owner') {
            if ($item[$name] -isnot [string] -or !$item[$name].Trim()) { throw "Missing knowledge field $name." }
        }
        if ($item.id -cnotmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,159}$' -or
            $item['status'] -cnotin 'verified','proposed' -or $item.Contains('chatEvidence') -or
            $item['evidence'] -isnot [array] -or !$item.evidence.Count -or
            $item['sourceBindings'] -isnot [array] -or !$item.sourceBindings.Count) {
            throw 'Supply a stable knowledge ID, status, evidence and source bindings.'
        }
        foreach ($source in $item.evidence) {
            if ($source -isnot [string] -or !$source.Trim()) { throw 'Empty knowledge evidence.' }
        }
        foreach ($binding in $item.sourceBindings) {
            if ($binding.repositoryId -cnotin $scope.repositoryIds -or
                !(Test-KnowledgeRelativePath ([string]$binding.path).Replace('\','/')) -or
                $binding.revision -cnotmatch '^[a-f0-9]{40}$') { throw 'Invalid knowledge source binding.' }
        }
        $catalogId = 'kn-' + (Get-KnowledgeHash "$($scope.projectId)/knowledge/$($item.id)").Substring(0,24)
        $existing = @((Get-KnowledgeCatalog $Settings $HomePath).entries | Where-Object id -eq $catalogId)
        if ($existing.Count) {
            $latest = $existing[0].history | Where-Object version -eq $existing[0].version
            if (!$latest.source.published -or $latest.source.taskId -cne $id -or $existing[0].version -ne $Command['knowledgeVersion']) {
                throw 'Expected the current knowledgeVersion of a record published for this task.'
            }
        } elseif ($Command['knowledgeVersion']) { throw 'Knowledge record not found.' }

        $now = [DateTime]::UtcNow.ToString('o')
        $item.source = "operator/ownership/$id"
        $item.revision = $RequestHash.ToLowerInvariant()
        $item.observedAtUtc = $now
        $item.observedBy = 'operator'
        $item.targetPath = "Catalog/$catalogId.md"
        $item.revalidation = @{lastVerifiedAtUtc=$now;triggers=@('source-revision-changed','source-file-missing','owner-request','contradictory-evidence')}
        $update = @{knowledgeId=$item.id;title=$item.title;description=$item.description;applicability=$item.applicability;status=$item.status}
        $doc = @{schemaVersion='2.0';taskId=$id;entries=@($item)
            humanReadable=@{title=$item.title;overview=$item.description;audience=$item.owner;updates=@($update)}}
        $body = ConvertTo-Json -InputObject $doc -Depth 24 -Compress
        $schema = Join-Path $PSScriptRoot '../config/schemas/knowledge-update.schema.json'
        if (!(Test-Json -Json $body -SchemaFile $schema -ErrorAction Stop)) { throw 'Invalid chat knowledge.' }
        $sha = Get-KnowledgeHash $body
        $artifact = Join-Path $state "operator/knowledge/$id/$sha.json"
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $artifact))
        Assert-KnowledgePath (Split-Path -Parent $artifact)
        if (Test-Path -LiteralPath $artifact) { Assert-KnowledgePath $artifact }
        Write-Utf8NoBomAtomic -Path $artifact -Content $body
        if ((Get-EcosystemFileSha256 -Path $artifact) -ne $sha) { throw 'Knowledge artifact integrity check failed.' }
        # Reserve the exact input before indexing. A failed export is retried
        # with the same bytes and cannot mark an active task completed.
        $Record.chatScope = $scope
        $Record.pendingKnowledge = @{requestId=$Command.requestId;requestHash=$RequestHash;sha256=$sha;entryId=$catalogId}
        Save-Ownership $ownerPath $Record
    }
    $pending = $Record.pendingKnowledge
    $publication = & (Join-Path $PSScriptRoot 'Update-KnowledgeCatalog.ps1') -ConfigPath $ProfilePath -CodexHome $HomePath -PublicationTaskId $id -PublicationSha256 $pending.sha256 -ChatEntryId $pending.entryId
    return @{entryId=$pending.entryId;version=$publication.chatEntryVersion;sha256=$publication.indexedPublicationSha256
        catalogHash=$publication.obsidianCatalogHash;status=$publication.obsidianStatus;publishedAtUtc=$publication.generatedAtUtc}
}
