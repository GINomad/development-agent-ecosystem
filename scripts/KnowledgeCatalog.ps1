Set-StrictMode -Version Latest

function Get-KnowledgeProperty($Object, [string] $Name, $Default = $null) {
    if ($null -eq $Object) { return $Default }
    if ($Object -is [Collections.IDictionary]) { if ($Object.Contains($Name)) { return $Object[$Name] }; return $Default }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -ne $property) { return $property.Value }
    return $Default
}

function Get-KnowledgeStorage($Config,[string]$StateRoot) {
    $mode=Get-KnowledgeProperty $Config.knowledge 'storageMode' 'obsidian'
    if($mode -cnotin @('obsidian','folders')){throw 'Unsupported knowledge storage mode.'}
    $area=if($mode -eq 'folders'){'knowledge-files'}else{'obsidian'}
    $directory=Join-Path $StateRoot $area
    [pscustomobject]@{storageMode=$mode;root=$directory;vault=(Join-Path $directory 'Agent Knowledge')}
}

function Set-PublishedKnowledgeLink($Card,$Storage,[string]$RelativePath,[switch]$RelativeOnly){
    if($RelativePath -cnotmatch '^(Topics|Catalog)/[a-z0-9_-]+\.md$'){throw 'Invalid published note ID.'}
    $path='Published/'+$RelativePath
    if($Storage.storageMode -eq 'folders'){
        $Card.sourceUri=if($RelativeOnly){$path}else{([uri][IO.Path]::GetFullPath((Join-Path $Storage.vault $path))).AbsoluteUri}
    }else{
        $Card.obsidianUri='obsidian://open?vault=Agent%20Knowledge&file='+[uri]::EscapeDataString($path)
        $Card.sourceUri=$Card.obsidianUri
    }
}

function Get-KnowledgeHash([string] $Text) {
    $hash = [Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($hash.ComputeHash([Text.Encoding]::UTF8.GetBytes($Text)))).Replace('-', '').ToLowerInvariant() }
    finally { $hash.Dispose() }
}

function ConvertTo-KnowledgeTimestamp($Value, [string] $Default='') {
    if ($Value -is [DateTimeOffset]) { return $Value.ToUniversalTime().ToString('o') }
    if ($Value -is [DateTime]) { if($Value.Kind -eq [DateTimeKind]::Unspecified){return [DateTime]::SpecifyKind($Value,[DateTimeKind]::Utc).ToString('o')}; return $Value.ToUniversalTime().ToString('o') }
    $parsed=[DateTimeOffset]::MinValue
    if ([DateTimeOffset]::TryParse([string]$Value,[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::AssumeUniversal,[ref]$parsed)) { return $parsed.ToUniversalTime().ToString('o') }
    return $Default
}

function Assert-KnowledgePath([string] $Path) {
    $current = [IO.Path]::GetFullPath($Path)
    while ($current) {
        if ([IO.File]::GetAttributes($current) -band [IO.FileAttributes]::ReparsePoint) { throw 'Knowledge sources cannot traverse reparse points.' }
        $parent = [IO.Path]::GetDirectoryName($current.TrimEnd([IO.Path]::DirectorySeparatorChar))
        if (-not $parent -or $parent -eq $current) { break }
        $current = $parent
    }
}

function Get-KnowledgeFiles([string] $Root) {
    if (-not (Test-Path -LiteralPath $Root -PathType Container)) { return }
    Assert-KnowledgePath $Root
    # Explicit traversal never follows directory junctions into another project.
    $pending = [Collections.Generic.Stack[string]]::new(); $pending.Push($Root)
    while ($pending.Count) {
        foreach ($item in @(Get-ChildItem -LiteralPath $pending.Pop() -Force)) {
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
            if ($item.PSIsContainer) {
                if ($item.Name -notin @('.git','node_modules','skills','exports')) { $pending.Push($item.FullName) }
            }
            elseif (-not $item.Name.StartsWith('.') -and $item.Extension -in @('.md','.txt','.json','.yaml','.yml')) { $item }
        }
    }
}

function ConvertTo-KnowledgeTag([string] $Tag) {
    $value = [regex]::Replace($Tag.Trim().ToLowerInvariant(), '[^\p{L}\p{Nd}/._-]+', '-')
    $value = $value.Trim('-').Substring(0, [Math]::Min(80, $value.Trim('-').Length))
    switch ($value) { 'technical-debt' { return 'tech-debt' }; 'coding-standards' { return 'coding-standard' }; 'proposal' { return 'proposals' }; 'discussions' { return 'discussion' } }
    return $value
}

function Get-KnowledgeClassification([string] $Text, [string] $Path, $Metadata) {
    $categories = @('architecture & design','coding standards and practices','business')
    $category = [string](Get-KnowledgeProperty $Metadata 'category' '')
    $explicit = $category -in $categories
    $haystack = "$Path`n$Text"
    if (-not $explicit) {
        $focus = "$Path`n$(($Text -split '\r?\n')[0])"
        $category = 'business'
        if ($focus -match '(?i)auth|pipeline|signing|nuget|docker|cancellation|testing|\btests?\b|coding|standards|control.plane|workflow|agent|mcp') { $category=$categories[1] }
        if ($haystack -match '(?i)architecture|architectural|dependency injection|\bdesign pattern|\u0430\u0440\u0445\u0438\u0442\u0435\u043a\u0442\u0443\u0440|\bcomponents?\b|\bmodule boundar') { $category = $categories[0] }
        if ($haystack -match '(?i)coding.standard|code.style|naming convention|engineering.code.standards|\u0441\u0442\u0430\u043d\u0434\u0430\u0440\u0442.*\u043a\u043e\u0434|\u043f\u0440\u0430\u0432\u0438\u043b.*\u043a\u043e\u0434') { $category = $categories[1] }
    }
    if (-not $explicit) {
        if ($focus -match '(?i)loan|insurance|insurer|borrower|payment|settlement|\bfpi\b|scenario|variable') { $category=$categories[2] }
        if ($focus -match '(?i)architectur|\bdesign\b|api.contract|interface.contract|parsing.contract|data.model') { $category=$categories[0] }
        if ($focus -match '(?i)coding.standard|code.style|naming.convention') { $category=$categories[1] }
    }
    $tags = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $provided = @(Get-KnowledgeProperty $Metadata 'tags' @())
    if ($explicit) {
        foreach ($tag in $provided) { $normalized = ConvertTo-KnowledgeTag ([string]$tag); if ($normalized) { [void]$tags.Add($normalized) } }
    }
    else {
        $rules = [ordered]@{
            'tech-debt'='(?i)tech(nical)?[ -]debt|\u0442\u0435\u0445.*\u0434\u043e\u043b\u0433'; 'coding-standard'='(?i)coding.standard|code.style|naming convention';
            'discussion'='(?i)discussion|conversation.history|\u043e\u0431\u0441\u0443\u0436\u0434\u0435\u043d\u0438'; 'proposals'='(?i)proposal|\u043f\u0440\u0435\u0434\u043b\u043e\u0436\u0435\u043d\u0438';
            'architecture'='(?i)architectur|\u0430\u0440\u0445\u0438\u0442\u0435\u043a\u0442\u0443\u0440'; 'api-contract'='(?i)\bapi\b|interface.contract|\u043a\u043e\u043d\u0442\u0440\u0430\u043a\u0442';
            'testing'='(?i)\btests?\b|testing|\u0442\u0435\u0441\u0442\u0438\u0440\u043e\u0432\u0430\u043d'; 'data-access'='(?i)database|\bsql\b|data.access|entity.framework';
            'integration'='(?i)integration|\u0438\u043d\u0442\u0435\u0433\u0440\u0430\u0446'; 'security'='(?i)security|authorization|authentication|\u0431\u0435\u0437\u043e\u043f\u0430\u0441\u043d\u043e\u0441\u0442';
            'business-flow'='(?i)business.flow|workflow|\u0431\u0438\u0437\u043d\u0435\u0441.\u043f\u0440\u043e\u0446\u0435\u0441\u0441'; 'decision'='(?i)\bdecision\b|\badr\b|\u0440\u0435\u0448\u0435\u043d\u0438';
            'dotnet'='(?i)\b\.net\b|\bc#\b|asp.net'; 'typescript'='(?i)typescript|\btsx?\b';
            'react'='(?i)\breact\b'; 'angular'='(?i)\bangular\b'; 'project-map'='(?i)repository.map|project.map'
            'excel'='(?i)\bexcel\b'; 'calculation'='(?i)calculation|\bcalculat(e|or|ing)\b';
            'scenario'='(?i)\bscenarios?\b'; 'variables'='(?i)\bvariables?\b';
            'loans'='(?i)\bloan(s|.servicing)?\b'; 'insurance'='(?i)insurance|insurer|\bfpi\b';
            'document-management'='(?i)\bdms\b|document.management'; 'email-intake'='(?i)inbound.email|email.intake';
            'pipeline'='(?i)\bpipelines?\b|\bci/cd\b'; 'cancellation'='(?i)cancellation|cancelled';
            'business-flow/scenario-targeting'='(?i)scenario.targeting|per.project.scenario';
            'business-flow/manual-sync'='(?i)manual.sync'; 'business-flow/email-intake'='(?i)inbound.email|email.intake';
            'business-flow/loan-linking'='(?i)loan.linking|link.*loan';
        }
        foreach ($tag in $rules.Keys) { if ($haystack -match $rules[$tag]) { [void]$tags.Add($tag) } }
        foreach ($match in [regex]::Matches($Text, '(?im)^#{1,6}\s*(?:business flow|\u0431\u0438\u0437\u043d\u0435\u0441.\u043f\u0440\u043e\u0446\u0435\u0441\u0441|flow)\s*[:\u2014-]\s*(.{3,70})$')) {
            [void]$tags.Add(('business-flow/' + (ConvertTo-KnowledgeTag $match.Groups[1].Value)))
        }
        if (-not $tags.Count) { [void]$tags.Add('project-knowledge') }
    }
    [pscustomobject]@{ category=$category; tags=@($tags | Sort-Object); classificationSource=$(if ($explicit) {'knowledge-keeper'} else {'inferred'}) }
}

function Read-KnowledgeJson([string] $Path) {
    Get-Content -LiteralPath $Path -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
}

function Get-KnowledgeCatalogRoot($Config, [string] $CodexHome) {
    Join-Path (Get-EcosystemStateRoot -Config $Config -CodexHome $CodexHome) 'knowledge-catalog'
}

function Get-KnowledgeCatalog($Config, [string] $CodexHome) {
    $path = Join-Path (Get-KnowledgeCatalogRoot $Config $CodexHome) 'index.json'
    if (-not (Test-Path -LiteralPath $path)) { return [pscustomobject]@{ schemaVersion='1.0'; generatedAtUtc=$null; entries=@(); coverage=@{}; tags=@(); categories=@('architecture & design','coding standards and practices','business') } }
    Assert-KnowledgePath $path
    $catalog=Read-KnowledgeJson $path
    foreach($entry in @($catalog.entries)) {
        $entry.updatedAtUtc=ConvertTo-KnowledgeTimestamp $entry.updatedAtUtc
        foreach($version in @($entry.history)) { $version.updatedAtUtc=ConvertTo-KnowledgeTimestamp $version.updatedAtUtc }
    }
    $catalog
}

function Get-AuditedMapSource {
    param([string] $MapRoot, [string] $RepositoryId, $Claim, [string] $CurrentPath)
    # Construct paths only from the configured repository and a validated fingerprint.
    $path = Join-Path $MapRoot "$RepositoryId-$($Claim.fingerprint).json"
    if ($path -eq $CurrentPath -or -not (Test-Path -LiteralPath $path -PathType Leaf)) { return }
    Assert-KnowledgePath $path
    # A subsequent audit can legitimately supersede a ledger hash. Never return it
    # as a source unless the exact bytes and the task's audit still agree.
    if ((Get-EcosystemFileSha256 -Path $path) -ne $Claim.sha256) { return }
    $map = Read-KnowledgeJson $path
    $audit = Get-KnowledgeProperty $map.audit 'knowledgeAudit'
    $taskIds = @(Get-KnowledgeProperty $audit 'taskIds' @((Get-KnowledgeProperty $audit 'taskId' '')))
    if ($map.repositoryId -ne $RepositoryId -or $map.sourceFingerprint -ne $Claim.fingerprint -or
        $map.audit.semanticStatus -ne 'verified' -or $Claim.taskId -notin $taskIds -or
        -not $map.revision -or $map.revision -ne $audit.repositoryRevision) {
        throw 'Finalized repository map identity or task audit mismatch.'
    }
    if ((Get-EcosystemFileSha256 -Path $path) -ne $Claim.sha256) { throw 'Repository map changed during indexing.' }
    [pscustomobject]@{
        path=$path; sha256=$Claim.sha256; relativePath="maps/$RepositoryId/$($Claim.fingerprint)"
        taskId=$Claim.taskId; discussionIds=@(); revision=[string]$map.revision; published=$false
    }
}

function Update-KnowledgeCatalog {
    param([Parameter(Mandatory)] $Config, [string] $CodexHome, [ref] $IndexHash)
    . (Join-Path $PSScriptRoot 'KnowledgeFreshness.ps1')
    $catalogRoot = Get-KnowledgeCatalogRoot $Config $CodexHome
    [IO.Directory]::CreateDirectory($catalogRoot) | Out-Null
    Assert-KnowledgePath $catalogRoot
    $lock = $null; $timer = [Diagnostics.Stopwatch]::StartNew()
    while (-not $lock) {
        try { $lock = [IO.File]::Open((Join-Path $catalogRoot 'index.lock'), 'OpenOrCreate', 'ReadWrite', 'None') }
        catch [IO.IOException] { if ($timer.Elapsed.TotalSeconds -gt 60) { throw 'Knowledge index is busy; retry publication.' }; Start-Sleep -Milliseconds 100 }
    }
    try {
        $previous = Get-KnowledgeCatalog $Config $CodexHome
        $oldEntries = @{}; foreach ($entry in @($previous.entries)) { $oldEntries[[string]$entry.id] = $entry }
        $candidates = [Collections.Generic.List[object]]::new()
        $issues = [Collections.Generic.List[object]]::new()
        $seenFiles = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        $stateRoot = Get-EcosystemStateRoot -Config $Config -CodexHome $CodexHome
        $projects = @($Config.projects | Where-Object enabled)
        $roots = @([pscustomobject]@{projectId='global';path=(Resolve-EcosystemPath -Value ([string]$Config.knowledge.technicalRoot) -Config $Config -CodexHome $CodexHome)})
        foreach ($project in $projects) { $roots += [pscustomobject]@{projectId=[string]$project.id;path=(Resolve-EcosystemPath -Value ([string]$project.domainKnowledgeRoot) -Config $Config -CodexHome $CodexHome)} }

        function Add-CatalogSource([string] $Path, [string] $ProjectId, [string] $Relative, [string] $TaskId = '', [bool] $Published = $false, [bool] $LegacyPublication = $false, $ChatReceipt = $null) {
            # Receipts enumerate IDs already published by the Keeper. They contain no guidance.
            if ([IO.Path]::GetFileName($Path) -eq 'publication-receipt.json') { return }
            if (-not $seenFiles.Add($Path)) { return }
            try {
                Assert-KnowledgePath $Path
                $file = Get-Item -LiteralPath $Path
                if ($file.Length -gt 4194304) { throw 'Source exceeds 4 MiB; split into focused knowledge documents.' }
                $sourceBytes = [IO.File]::ReadAllBytes($Path)
                if ($sourceBytes.Length -gt 4194304) { throw 'Source exceeds 4 MiB; split into focused knowledge documents.' }
                $text = [Text.Encoding]::UTF8.GetString($sourceBytes).TrimStart([char]0xfeff)
                $sourceHasher = [Security.Cryptography.SHA256]::Create()
                try { $sourceSha = ([BitConverter]::ToString($sourceHasher.ComputeHash($sourceBytes))).Replace('-','').ToLowerInvariant() }
                finally { $sourceHasher.Dispose() }
                $document = $null
                if ($file.Extension -eq '.json') { $document = $text | ConvertFrom-Json -ErrorAction Stop }
                $entries = @(Get-KnowledgeProperty $document 'entries' @())
                if ($TaskId -and [string](Get-KnowledgeProperty $document 'taskId' '') -ne $TaskId) { throw 'Knowledge artifact does not belong to the published task.' }
                if ($ChatReceipt -and ($sourceSha -cne $ChatReceipt.sha256 -or $entries.Count -ne 1 -or
                    $ChatReceipt.entryId -cne ('kn-' + (Get-KnowledgeHash "$ProjectId/knowledge/$($entries[0].id)").Substring(0,24)))) {
                    throw 'Chat knowledge does not match the operator receipt.'
                }
                if ($entries.Count -and (Get-KnowledgeProperty $document 'taskId' '')) {
                    $sourceTaskId = [string](Get-KnowledgeProperty $document 'taskId' $TaskId)
                    foreach ($item in $entries) {
                        $human = @(Get-KnowledgeProperty (Get-KnowledgeProperty $document 'humanReadable') 'updates' @() | Where-Object { [string]$_.knowledgeId -eq [string]$item.id }) | Select-Object -First 1
                        $statement = [string](Get-KnowledgeProperty $item 'statement' '')
                        $title = [string](Get-KnowledgeProperty $item 'title' (Get-KnowledgeProperty $human 'title' ''))
                        if (-not $title) { $title = $statement.Substring(0, [Math]::Min(120,$statement.Length)) }
                        $description = [string](Get-KnowledgeProperty $item 'description' (Get-KnowledgeProperty $human 'description' $statement))
                        $classification = Get-KnowledgeClassification "$title`n$description`n$statement" $Relative $item
                        $bindings = @(Get-KnowledgeProperty $item 'sourceBindings' @())
                        $observed = ConvertTo-KnowledgeTimestamp (Get-KnowledgeProperty $item 'observedAtUtc' $file.LastWriteTimeUtc) $file.LastWriteTimeUtc.ToString('o')
                        $candidates.Add([pscustomobject][ordered]@{
                            identity="$ProjectId/knowledge/$([string]$item.id)"; knowledgeId=[string]$item.id; projectId=$ProjectId; title=$title; description=$description; content=$statement
                            applicability=[string](Get-KnowledgeProperty $item 'applicability' (Get-KnowledgeProperty $human 'applicability' (Get-KnowledgeProperty $item 'scope' $ProjectId)))
                            category=$classification.category; tags=@($classification.tags); classificationSource=$classification.classificationSource
                            status=$(if($LegacyPublication -and [string](Get-KnowledgeProperty $item 'status' '') -eq 'verified'){'unreviewed'}else{[string](Get-KnowledgeProperty $item 'status' 'unreviewed')}); kind=[string](Get-KnowledgeProperty $item 'kind' 'fact')
                            owner=[string](Get-KnowledgeProperty $item 'owner' ''); sourceBindings=$bindings; revalidation=(Get-KnowledgeProperty $item 'revalidation')
                            chatEvidence=(Get-KnowledgeProperty $item 'chatEvidence')
                            observedAtUtc=$observed; source=[pscustomobject]@{path=$Path;sha256=$sourceSha;relativePath=$Relative;taskId=$sourceTaskId;discussionIds=@(Get-KnowledgeProperty $item 'discussionIds' @());revision=[string](Get-KnowledgeProperty $item 'revision' '');published=$Published;publicationBinding=$(if($Published){'exact-sha256'}elseif($LegacyPublication){'legacy-summary-only'}else{'managed-root'});claimedStatus=[string](Get-KnowledgeProperty $item 'status' '')}
                            evidence=@(Get-KnowledgeProperty $item 'evidence' @()); supersedes=@(Get-KnowledgeProperty $item 'supersedes' @()); map=$null
                        })
                    }
                }
                else {
                    $heading = [regex]::Match($text, '(?m)^#{1,6}\s+(.+)$')
                    $title = if ($heading.Success) { $heading.Groups[1].Value.Trim() } else { [IO.Path]::GetFileNameWithoutExtension($file.Name).Replace('-',' ').Replace('_',' ') }
                    $paragraphs = @($text -split '\r?\n\s*\r?\n' | Where-Object { $_.Trim() -and $_ -notmatch '^\s*(#|```|\{|\[)' })
                    $description = if ($paragraphs.Count) { $paragraphs[0].Trim() } else { $text.Trim() }
                    if ($document) {
                        $presentation=Get-KnowledgeProperty $document 'humanReadable'
                        $title=[string](Get-KnowledgeProperty $document 'title' (Get-KnowledgeProperty $presentation 'title' $title))
                        $description=[string](Get-KnowledgeProperty $document 'description' (Get-KnowledgeProperty $presentation 'overview' ''))
                        if (-not $description) {
                            if ($document -is [array]) { $description="Supporting reference with $($document.Count) recorded items. Open the entry to inspect the original structured content." }
                            else { $fieldNames=@($document.PSObject.Properties.Name|Select-Object -First 8);$description="Structured reference for $title. Fields include $($fieldNames -join ', ')." }
                        }
                    }
                    elseif ($text -match '^\s*-\s+(generic|navigation|button|link):') { $description="Recorded interface observations for $title. The original evidence is preserved in this entry." }
                    $description = $description.Substring(0,[Math]::Min(600,$description.Length))
                    $classification = Get-KnowledgeClassification $text $Relative $null
                    $candidates.Add([pscustomobject][ordered]@{
                        identity="$ProjectId/document/$Relative"; knowledgeId=$Relative; projectId=$ProjectId; title=$title; description=$description; content=$text; applicability=$ProjectId
                        category=$classification.category; tags=@($classification.tags); classificationSource=$classification.classificationSource
                        status='unreviewed'; kind='document';owner=''; sourceBindings=@(); revalidation=$null; observedAtUtc=$file.LastWriteTimeUtc.ToString('o')
                        source=[pscustomobject]@{path=$Path;sha256=$sourceSha;relativePath=$Relative;taskId=$(if($TaskId){$TaskId}else{[string](Get-KnowledgeProperty $document 'taskId' '')});discussionIds=@(@(Get-KnowledgeProperty $document 'discussionIds' @())+@(if($Relative -match '(?i)conversation.history|discussion|\u043e\u0431\u0441\u0443\u0436\u0434\u0435\u043d'){$Relative})|Sort-Object -Unique);revision=$sourceSha;published=$Published;publicationBinding=$(if($Published){'exact-sha256'}elseif($LegacyPublication){'legacy-summary-only'}else{'managed-root'})}; evidence=@(); supersedes=@(); map=$null
                    })
                }
            }
            catch { $issues.Add([pscustomobject]@{path=$Path;reason=$_.Exception.Message}) }
        }

        foreach ($root in $roots) {
            if (-not (Test-Path -LiteralPath $root.path)) { $issues.Add([pscustomobject]@{path=$root.path;reason='Configured knowledge root is missing.'}); continue }
            foreach ($file in @(Get-KnowledgeFiles $root.path | Sort-Object FullName)) {
                $relative = $file.FullName.Substring($root.path.TrimEnd('\','/').Length+1).Replace('\','/')
                Add-CatalogSource $file.FullName $root.projectId $relative
            }
        }
        $mapClaims = @{}
        $tasksRoot = Join-Path $stateRoot 'tasks'
        if (Test-Path -LiteralPath $tasksRoot) {
            foreach ($directory in @(Get-ChildItem -LiteralPath $tasksRoot -Directory | Where-Object { -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) } | Sort-Object Name)) {
                $taskPath = Join-Path $directory.FullName 'task.json'
                if (-not (Test-Path -LiteralPath $taskPath)) { continue }
                try { $task = Read-KnowledgeJson $taskPath } catch { $issues.Add([pscustomobject]@{path=$taskPath;reason=$_.Exception.Message}); continue }
                $projectId = [string](Get-KnowledgeProperty $task 'projectId' '')
                $taskRepositories=@(Get-KnowledgeProperty $task 'repositoryIds' @((Get-KnowledgeProperty $task 'repositoryId' '')))
                if (-not $projectId) {
                    $inferredProjects=@($projects | Where-Object { @($_.repositoryIds | Where-Object { $_ -in $taskRepositories }).Count })
                    if ($inferredProjects.Count -eq 1) { $projectId=[string]$inferredProjects[0].id }
                }
                if ($projectId -notin @($projects | ForEach-Object { [string]$_.id })) { continue }
                $ledgerPath = Join-Path $directory.FullName 'task-ledger.jsonl'
                $publishedHashes = @()
                $taskMapClaims = @{}
                $legacyPublications = [Collections.Generic.List[object]]::new()
                if (Test-Path -LiteralPath $ledgerPath) {
                    foreach ($line in [IO.File]::ReadLines($ledgerPath)) {
                        try {
                            $event = $line | ConvertFrom-Json
                            if ([string]$event.actor -eq 'knowledge_keeper' -and [string]$event.type -in @('agent-result','knowledge-updated')) {
                                $boundHashes=@(Get-KnowledgeProperty $event 'evidence' @() | Where-Object { $_ -like 'knowledge-update-sha256:*' } | ForEach-Object { $_.Substring(24) })
                                $publishedHashes += $boundHashes
                                if ($boundHashes.Count -eq 1 -and $boundHashes[0] -match '^[a-f0-9]{64}$') {
                                    foreach ($binding in @($event.evidence)) {
                                        if ($binding -notmatch '^repository-map-source:([a-z0-9-]+):([a-f0-9]{64}):([a-f0-9]{64})$') { continue }
                                        $repo, $fp, $sha = $Matches[1], $Matches[2], $Matches[3]
                                        if ($repo -notin $taskRepositories -or "repository-map:${repo}:$sha" -notin $event.evidence) { continue }
                                        $taskMapClaims["$($boundHashes[0])/$repo"] = [pscustomobject]@{
                                            taskId=$directory.Name; fingerprint=$fp; sha256=$sha
                                        }
                                    }
                                }
                                if (-not $boundHashes.Count -and [string]$event.type -eq 'agent-result' -and @(Get-KnowledgeProperty $event 'evidence' @()) -contains 'agent:knowledge_keeper') { $legacyPublications.Add($event) }
                            }
                        } catch { }
                    }
                }
                $artifactRoots = @($directory.FullName)
                $revisionsRoot = Join-Path $directory.FullName 'revisions'
                if (Test-Path -LiteralPath $revisionsRoot) { $artifactRoots = @(Get-ChildItem -LiteralPath $revisionsRoot -Directory -Filter 'revision-*' | Where-Object { -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) } | Sort-Object Name | ForEach-Object FullName) + $artifactRoots }
                foreach ($artifactRoot in $artifactRoots) {
                    $artifact = Join-Path $artifactRoot 'knowledge-update.json'
                    if (-not (Test-Path -LiteralPath $artifact)) { continue }
                    $hash = Get-EcosystemFileSha256 -Path $artifact
                    $isPublished = $hash -in $publishedHashes
                    $isLegacy=$false
                    $legacySummaryPath=Join-Path $artifactRoot 'task-summary.json'
                    $keeperState=[string](Get-KnowledgeProperty (Get-KnowledgeProperty (Get-KnowledgeProperty $task 'agentStatuses') 'knowledge_keeper') 'status' '')
                    if (-not $isPublished -and $legacyPublications.Count -and ($artifactRoot -ne $directory.FullName -or ([string]$task.status -eq 'completed' -and $keeperState -eq 'completed')) -and (Test-Path -LiteralPath $legacySummaryPath)) {
                        try {
                            Assert-KnowledgePath $legacySummaryPath
                            $legacySummary=Read-KnowledgeJson $legacySummaryPath
                            $summaryHash=Get-EcosystemFileSha256 -Path $legacySummaryPath
                            if ([string]$legacySummary.taskId -eq [string]$task.taskId -and [string]$legacySummary.status -eq 'completed') {
                                foreach($legacyEvent in $legacyPublications){
                                    $publicationTime=ConvertTo-KnowledgeTimestamp $legacyEvent.timestampUtc
                                    if ($publicationTime -and @($legacyEvent.evidence) -contains ("task-summary-sha256:$summaryHash") -and (Get-Item -LiteralPath $artifact).LastWriteTimeUtc -le [DateTimeOffset]::Parse($publicationTime).UtcDateTime) { $isLegacy=$true;break }
                                }
                            }
                        } catch { }
                    }
                    if ($isPublished -or $isLegacy) {
                        $before = $candidates.Count
                        Add-CatalogSource $artifact $projectId ('tasks/'+$directory.Name+'/'+(Split-Path -Leaf $artifactRoot)+'/knowledge-update.json') ([string]$task.taskId) $isPublished $isLegacy
                        if (-not $isPublished -or $candidates.Count -eq $before -or $task.taskId -ne $directory.Name) { continue }
                        foreach ($repo in $taskRepositories) {
                            $claim = $taskMapClaims["$hash/$repo"]
                            if (-not $claim) { continue }
                            $key = "$projectId/map/$repo"
                            if (-not $mapClaims.ContainsKey($key)) { $mapClaims[$key] = @{} }
                            $mapClaims[$key]["$($claim.fingerprint)/$($claim.sha256)"] = $claim
                        }
                    }
                }
            }
        }
        # A chat-only task need not have a workflow directory. Only consume
        # immutable artifacts bound by the operator, never arbitrary chat files.
        $chatRoot = Join-Path $stateRoot 'operator/knowledge'
        if (Test-Path -LiteralPath $chatRoot) {
            Assert-KnowledgePath $chatRoot
            foreach ($folder in Get-ChildItem -LiteralPath $chatRoot -Directory) {
                try {
                    $ownerPath = Join-Path $stateRoot "operator/ownership/$($folder.Name).json"
                    Assert-KnowledgePath $ownerPath
                    $owner = Read-KnowledgeJson $ownerPath
                    $scope = Get-KnowledgeProperty $owner 'chatScope'
                    if (!$scope -or $owner.taskId -cne $folder.Name -or $scope.projectId -cnotin @($projects | ForEach-Object id)) { continue }
                    $receipts = @(Get-KnowledgeProperty $owner 'pendingKnowledge')
                    foreach ($saved in $owner.receipts.PSObject.Properties) {
                        $receipts += Get-KnowledgeProperty $saved.Value.reply 'knowledge'
                    }
                    foreach ($receipt in $receipts) {
                        if (!$receipt -or $receipt.sha256 -cnotmatch '^[a-f0-9]{64}$') { continue }
                        $relative = "operator/knowledge/$($folder.Name)/$($receipt.sha256).json"
                        Add-CatalogSource (Join-Path $stateRoot $relative) $scope.projectId $relative $folder.Name $true $false $receipt
                    }
                } catch { $issues.Add([pscustomobject]@{path=$folder.FullName;reason=$_.Exception.Message}) }
            }
        }
        # Keep a single current graph. Task-specific audited maps contribute evidence
        # only and must never replace the default graph or advance its version.
        $mapRoot = Join-Path $stateRoot 'repository-maps'
        $mapFiles = @(if (Test-Path -LiteralPath $mapRoot) { Get-ChildItem -LiteralPath $mapRoot -File -Filter '*.json' })
        foreach ($project in $projects) {
            foreach ($repositoryId in @($project.repositoryIds)) {
                # A longer repository ID may share this prefix, including across projects.
                $mapPattern = '^' + [regex]::Escape($repositoryId) + '-[a-f0-9]{64}\.json$'
                $mapFile = @($mapFiles | Where-Object { $_.Name -match $mapPattern } | Sort-Object LastWriteTimeUtc,Name -Descending | Select-Object -First 1)
                if (-not $mapFile.Count) { continue }
                try {
                    Assert-KnowledgePath $mapFile[0].FullName
                    $mapHash = Get-EcosystemFileSha256 -Path $mapFile[0].FullName
                    $map = Read-KnowledgeJson $mapFile[0].FullName
                    if ($map.repositoryId -ne $repositoryId -or "$repositoryId-$($map.sourceFingerprint).json" -ne $mapFile[0].Name) { throw 'Repository map identity mismatch.' }
                    if ($mapHash -ne (Get-EcosystemFileSha256 -Path $mapFile[0].FullName)) { throw 'Repository map changed during indexing.' }
                    $graph = [pscustomobject]@{repositoryId=[string]$repositoryId;revision=[string]$map.revision;sourceFingerprint=[string](Get-KnowledgeProperty $map 'sourceFingerprint' '');summary=$map.summary;semanticStatus=[string]$map.audit.semanticStatus;components=@($map.components);entryPoints=@($map.entryPoints);recommendedStart=@($map.recommendedStart);edges=@($map.edges | Where-Object kind -eq 'references' | Select-Object -First 200);truncated=@($map.edges | Where-Object kind -eq 'references').Count -gt 200}
                    $body = @("# $repositoryId", "Revision: $($map.revision)", "Source fingerprint: $($graph.sourceFingerprint)", "Semantic audit: $($graph.semanticStatus)", "Files: $($map.summary.fileCount); components: $($map.summary.componentCount)", '## Starting points') + @($map.recommendedStart | ForEach-Object { "- $_" }) + @('## Entry points') + @($graph.entryPoints | ForEach-Object { "- $_" }) + @('## Components') + @($map.components | ForEach-Object { "- $($_.name): $($_.manifest)" }) + @('## Dependencies') + @($graph.edges | ForEach-Object { "- $($_.from) -> $($_.to)" })
                    if($graph.truncated){$body+=@('Dependency preview is truncated; the original repository map retains all edges.')}
                    $candidates.Add([pscustomobject][ordered]@{
                        identity="$($project.id)/map/$repositoryId";knowledgeId="map/$repositoryId";projectId=[string]$project.id;title="$repositoryId project map";description="Repository structure, components, dependencies and starting points.";content=($body -join "`n");applicability=[string]$repositoryId
                        category='architecture & design';tags=@('architecture','project-map');classificationSource='repository-map';status='unreviewed';kind='project-map';owner='knowledge_keeper';sourceBindings=@();revalidation=$null;observedAtUtc=(ConvertTo-KnowledgeTimestamp $map.generatedAtUtc $mapFile[0].LastWriteTimeUtc.ToString('o'))
                        source=[pscustomobject]@{path=$mapFile[0].FullName;sha256=$mapHash;relativePath="maps/$repositoryId";taskId=[string](Get-KnowledgeProperty (Get-KnowledgeProperty $map.audit 'knowledgeAudit') 'taskId' '');discussionIds=@();revision=[string]$map.revision;published=$false};evidence=@();supersedes=@();map=$graph
                    })
                }
                catch { $issues.Add([pscustomobject]@{path=$mapFile[0].FullName;reason=$_.Exception.Message}) }
            }
        }

        $sourceContext = New-KnowledgeSourceContext -Config $Config -CodexHome $CodexHome -Candidates $candidates.ToArray()
        $entries = [Collections.Generic.List[object]]::new()
        $changedCount = 0
        foreach ($group in @($candidates | Group-Object identity | Sort-Object Name)) {
            $id = 'kn-' + (Get-KnowledgeHash $group.Name).Substring(0,24)
            $old = if ($oldEntries.ContainsKey($id)) { $oldEntries[$id] } else { $null }
            $versions = [Collections.Generic.List[object]]::new()
            foreach ($history in @(Get-KnowledgeProperty $old 'history' @())) { $versions.Add($history) }
            $latest = $null
            $orderedCandidates=@($group.Group | Sort-Object { try { [DateTimeOffset]::Parse($_.observedAtUtc) } catch { [DateTimeOffset]::MinValue } }, { if($_.source.published){2}elseif((Get-KnowledgeProperty $_.source 'publicationBinding' '') -eq 'legacy-summary-only'){0}else{1} }, { $_.source.path })
            foreach ($candidate in $orderedCandidates) {
                $classification = [ordered]@{title=$candidate.title;description=$candidate.description;content=$candidate.content;category=$candidate.category;tags=@($candidate.tags);classificationSource=$candidate.classificationSource;status=$candidate.status;kind=$candidate.kind;applicability=$candidate.applicability;sourceBindings=@($candidate.sourceBindings);sourceRevision=$candidate.source.revision;revalidation=$candidate.revalidation;owner=$candidate.owner;chatEvidence=(Get-KnowledgeProperty $candidate 'chatEvidence');evidence=@($candidate.evidence);supersedes=@($candidate.supersedes);discussions=@($candidate.source.discussionIds);map=$candidate.map}
                # An optional field must not change the identity of every existing rule.
                $nullFieldFingerprint = $null
                if ($null -eq $classification.chatEvidence) {
                    if ($old -and $candidate -eq $orderedCandidates[-1]) {
                        $nullFieldFingerprint = Get-KnowledgeHash ($classification | ConvertTo-Json -Depth 12 -Compress)
                    }
                    $classification.Remove('chatEvidence')
                }
                $classificationKey = $classification | ConvertTo-Json -Depth 12 -Compress
                $fingerprint = Get-KnowledgeHash $classificationKey
                $existingVersion = @($versions | Where-Object fingerprint -eq $fingerprint | Select-Object -First 1)
                $isLatestCandidate = $candidate -eq $orderedCandidates[-1]
                $isReversion = $isLatestCandidate -and $old -and $old.fingerprint -ne $fingerprint -and $existingVersion.Count
                # Reuse the canonical version after the transitional null-field build.
                # Preserve every record and history entry. Real content reversions still get a new version.
                if ($isReversion -and $nullFieldFingerprint -and $old.fingerprint -eq $nullFieldFingerprint) { $isReversion = $false }
                if (-not $existingVersion.Count -or $isReversion) {
                    $version = $versions.Count+1
                    $updatedAt = if ($old) { [DateTime]::UtcNow.ToString('o') } else { $candidate.observedAtUtc }
                    $record = [ordered]@{id=$id;knowledgeId=$candidate.knowledgeId;projectId=$candidate.projectId;version=$version;fingerprint=$fingerprint;updatedAtUtc=$updatedAt;sourceObservedAtUtc=$candidate.observedAtUtc;title=$candidate.title;description=$candidate.description;content=$candidate.content;applicability=$candidate.applicability;category=$candidate.category;tags=@($candidate.tags);classificationSource=$candidate.classificationSource;status=$candidate.status;kind=$candidate.kind;owner=$candidate.owner;sourceBindings=@($candidate.sourceBindings);revalidation=$candidate.revalidation;chatEvidence=(Get-KnowledgeProperty $candidate 'chatEvidence');evidence=@($candidate.evidence);supersedes=@($candidate.supersedes);map=$candidate.map}
                    $recordRelative = "records/$id/$version-$fingerprint.json"
                    $recordPath = Join-Path $catalogRoot $recordRelative
                    [IO.Directory]::CreateDirectory((Split-Path -Parent $recordPath)) | Out-Null
                    Assert-KnowledgePath (Split-Path -Parent $recordPath)
                    if (-not (Test-Path -LiteralPath $recordPath)) { Write-Utf8NoBomAtomic -Path $recordPath -Content (($record | ConvertTo-Json -Depth 20)+[Environment]::NewLine) }
                    $versions.Add([pscustomobject]@{version=$version;fingerprint=$fingerprint;updatedAtUtc=$updatedAt;title=$candidate.title;description=$candidate.description;category=$candidate.category;tags=@($candidate.tags);status=$candidate.status;recordPath=$recordRelative;source=$candidate.source})
                    $changedCount++
                }
                $latest = $candidate
            }
            $currentVersion = @($versions | Where-Object fingerprint -eq $fingerprint | Sort-Object version -Descending | Select-Object -First 1)[0]
            $validation = $null
            $freshness = 'unvalidated'
            if ($latest.status -eq 'superseded') { $freshness='superseded' }
            elseif ($latest.status -eq 'proposed' -or $latest.status -eq 'unreviewed') { $freshness='unreviewed' }
            elseif ($latest.status -eq 'verified') {
                $validation = Test-KnowledgeSourceBindings $sourceContext $latest
                $freshness = $validation.status
            }
            $provenance = @($group.Group | ForEach-Object source | Sort-Object path,taskId -Unique)
            if ($latest.kind -eq 'project-map' -and $mapClaims.ContainsKey($group.Name)) {
                foreach ($claim in @($mapClaims[$group.Name].Values | Sort-Object fingerprint,sha256)) {
                    try {
                        $source = Get-AuditedMapSource -MapRoot $mapRoot -RepositoryId $latest.map.repositoryId -Claim $claim -CurrentPath $latest.source.path
                        if ($source) { $provenance += $source }
                    }
                    catch { $issues.Add([pscustomobject]@{path=$claim.fingerprint;reason=$_.Exception.Message}) }
                }
            }
            $entries.Add([pscustomobject][ordered]@{id=$id;knowledgeId=$latest.knowledgeId;projectId=$latest.projectId;title=$latest.title;description=$latest.description;applicability=$latest.applicability;category=$latest.category;tags=@($latest.tags);classificationSource=$latest.classificationSource;status=$latest.status;kind=$latest.kind;version=[int]$currentVersion.version;fingerprint=$fingerprint;updatedAtUtc=$currentVersion.updatedAtUtc;freshness=$freshness;recordPath=$currentVersion.recordPath;history=@($versions);provenance=$provenance;sourceBindings=@($latest.sourceBindings);chatEvidence=(Get-KnowledgeProperty $latest 'chatEvidence')})
            if ($validation) { $entries[$entries.Count-1] | Add-Member -NotePropertyName sourceValidation -NotePropertyValue $validation }
        }
        # Disappeared sources stay visible as stale records and never lose their history.
        foreach ($old in @($previous.entries)) {
            # Retire only erroneous receipt projections. Immutable history stays on disk.
            if (@($old.provenance).Count -and -not @($old.provenance | Where-Object {
                [IO.Path]::GetFileName([string]$_.path) -ne 'publication-receipt.json'
            }).Count) { continue }
            if ($old.id -notin @($entries | ForEach-Object id)) {
                $old.freshness='source-missing'
                $old.PSObject.Properties.Remove('sourceValidation')
                $entries.Add($old)
            }
        }
        $tagPool = @($entries | ForEach-Object tags | Group-Object | Sort-Object Name | ForEach-Object { [pscustomobject]@{id=$_.Name;count=$_.Count} })
        $index = [ordered]@{schemaVersion='1.0';generatedAtUtc=[DateTime]::UtcNow.ToString('o');categories=@('architecture & design','coding standards and practices','business');tags=$tagPool;entries=@($entries);coverage=[ordered]@{sourceFiles=$seenFiles.Count;entryCount=$entries.Count;newVersions=$changedCount;issueCount=$issues.Count;issues=@($issues)}}
        $indexText = ($index | ConvertTo-Json -Depth 24)+[Environment]::NewLine
        Write-Utf8NoBomAtomic -Path (Join-Path $catalogRoot 'index.json') -Content $indexText
        if ($IndexHash) { $IndexHash.Value = Get-KnowledgeHash $indexText }
        [pscustomobject]$index
    }
    finally { if ($lock) { $lock.Dispose() } }
}

function Find-KnowledgeEntries {
    param([Parameter(Mandatory)] $Catalog, [string[]] $ProjectIds=@(), [string] $Query='', [string] $Category='', [string[]] $Tags=@(), [string] $Freshness='', [string] $Status='', [string] $Kind='', [string] $CatalogRoot='')
    foreach ($entry in @($Catalog.entries)) {
        if ($ProjectIds.Count -and $entry.projectId -notin $ProjectIds) { continue }
        if ($Category -and $entry.category -ne $Category) { continue }
        if ($Status -and $entry.status -ne $Status) { continue }
        if ($Kind -and $entry.kind -ne $Kind) { continue }
        if ($Freshness -and $entry.freshness -ne $Freshness) { continue }
        if (@($Tags | Where-Object { $_ -notin @($entry.tags) }).Count) { continue }
        if ($Query -and ("$($entry.title) $($entry.description) $($entry.knowledgeId) $($entry.tags -join ' ') $($entry.provenance.taskId -join ' ') $(@($entry.sourceBindings|ForEach-Object repositoryId) -join ' ')").IndexOf($Query,[StringComparison]::OrdinalIgnoreCase) -lt 0) {
            if (-not $CatalogRoot) { continue }
            $root=[IO.Path]::GetFullPath($CatalogRoot).TrimEnd('\','/')
            $path=[IO.Path]::GetFullPath((Join-Path $root $entry.recordPath))
            if (-not $path.StartsWith($root+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)) { throw 'Knowledge path escapes catalog.' }
            Assert-KnowledgePath $path
            $record=Read-KnowledgeJson $path
            if (([string]$record.content).IndexOf($Query,[StringComparison]::OrdinalIgnoreCase) -lt 0) { continue }
        }
        $entry
    }
}

function Read-KnowledgeRecord {
    param([Parameter(Mandatory)] $Config, [Parameter(Mandatory)] $Entry, [int] $Version=0, [string] $CodexHome)
    $history = @($Entry.history | Where-Object { -not $Version -or [int]$_.version -eq $Version } | Sort-Object version -Descending | Select-Object -First 1)
    if (-not $Version) { $history=@($Entry.history | Where-Object fingerprint -eq $Entry.fingerprint | Sort-Object version -Descending | Select-Object -First 1) }
    if (-not $history.Count) { throw 'Knowledge version not found.' }
    $root = [IO.Path]::GetFullPath((Get-KnowledgeCatalogRoot $Config $CodexHome)).TrimEnd('\','/')
    $path = [IO.Path]::GetFullPath((Join-Path $root $history[0].recordPath))
    if (-not $path.StartsWith($root+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)) { throw 'Knowledge path escapes catalog.' }
    Assert-KnowledgePath $path
    $record=Read-KnowledgeJson $path
    $record.updatedAtUtc=ConvertTo-KnowledgeTimestamp $record.updatedAtUtc
    if($record.PSObject.Properties['sourceObservedAtUtc']){$record.sourceObservedAtUtc=ConvertTo-KnowledgeTimestamp $record.sourceObservedAtUtc}
    $record
}
