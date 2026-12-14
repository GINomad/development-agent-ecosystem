[CmdletBinding()]
param([string] $OutputRoot=([IO.Path]::GetTempPath()))

Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $root 'scripts/AgentEcosystem.psm1') -Force
. (Join-Path $root 'scripts/KnowledgeCatalog.ps1')

function Assert-That([bool] $Condition,[string] $Message){if(-not $Condition){throw $Message}}
function Write-Json([string] $Path,$Value){[IO.Directory]::CreateDirectory((Split-Path -Parent $Path))|Out-Null;Write-Utf8NoBom -Path $Path -Content (($Value|ConvertTo-Json -Depth 24)+[Environment]::NewLine)}

$fixture=Join-Path ([IO.Path]::GetFullPath($OutputRoot)) ('knowledge-chat-evidence-'+[guid]::NewGuid().ToString('N'))
try {
    $taskId='chat-evidence';$taskRoot=Join-Path $fixture 'task';$artifact=Join-Path $taskRoot 'knowledge-update.json'
    $chatText='The product owner confirmed the fixture rule.';$chatHash=([BitConverter]::ToString(([Security.Cryptography.SHA256]::Create()).ComputeHash([Text.Encoding]::UTF8.GetBytes($chatText)))).Replace('-','').ToLowerInvariant()
    $chat=[ordered]@{artifactId=('chat-'+('a'*24));threadId='00000000-0000-0000-0000-000000000001';artifactSha256=$chatHash;artifactPath=('chat-evidence/chat-'+('a'*24)+'.json');sourceUrl='codex://threads/00000000-0000-0000-0000-000000000001';confirmationType='confirmed-by-user';confirmationEvidenceId='confirmation-1';confirmedAtUtc='2026-12-14T10:00:00Z';confirmedBy='user'}
    $entry=[ordered]@{id='CHAT-RULE-1';status='verified';statement='The chat-confirmed rule is bound to the implementation source.';source='chat:00000000-0000-0000-0000-000000000001';revision='abc123';observedAtUtc='2026-12-14T10:00:00Z';observedBy='knowledge_keeper';targetPath='domain.md';owner='user';sourceBindings=@(@{repositoryId='fixture';path='src/rule.cs';revision='abc123'});revalidation=@{lastVerifiedAtUtc='2026-12-14T10:00:00Z';triggers=@('source-revision-changed','contradictory-evidence')};title='Chat-confirmed rule';description='A confirmed decision linked to its conversation and source revision.';applicability='Fixture';category='business';tags=@('decision');discussionIds=@($chat.sourceUrl);evidence=@($chat.artifactId);chatEvidence=$chat}
    $document=[ordered]@{schemaVersion='2.0';taskId=$taskId;entries=@($entry);humanReadable=@{title='Chat confirmation';overview='One confirmed chat-derived rule.';audience='Developers';updates=@(@{knowledgeId=$entry.id;title=$entry.title;description=$entry.description;applicability=$entry.applicability;status='verified'})}}
    Write-Json (Join-Path $taskRoot 'task.json') @{taskId=$taskId;projectId='fixture-project'}
    Write-Json (Join-Path $taskRoot $chat.artifactPath) @{artifactId=$chat.artifactId;projectId='fixture-project';threadId=$chat.threadId;sha256=$chatHash;text=$chatText;projectBinding=@{kind='configured-project-chat-scope'}}
    Write-Utf8NoBom -Path (Join-Path $taskRoot 'task-ledger.jsonl') -Content ((@{eventId='confirmation-1';actor='user';type='user-comment';summary=('Confirm knowledge: '+$chat.sourceUrl+' '+$chat.artifactId);evidence=@(('chat-artifact:'+$chat.artifactId),('chat-thread:'+$chat.threadId))}|ConvertTo-Json -Compress)+[Environment]::NewLine)
    Write-Json $artifact $document
    & (Join-Path $root 'scripts/Test-AgentOutcomeArtifact.ps1') -TaskId $taskId -AgentId knowledge_keeper -ArtifactName 'knowledge-update.json' -Path $artifact -TaskRoot $taskRoot
    $catalogConfig=Get-Content -LiteralPath (Join-Path $root 'config/agents.json') -Raw|ConvertFrom-Json
    $catalogConfig.runtime.stateRoot=Join-Path $fixture 'state'
    $catalogConfig.knowledge.technicalRoot=Join-Path $fixture 'global'
    $catalogConfig.knowledge.globalStandardsPath=Join-Path $fixture 'global/engineering-code-standards.md'
    $catalogConfig.knowledge.seedSources=@()
    foreach($project in @($catalogConfig.projects)){$project.domainKnowledgeRoot=Join-Path $fixture ('projects/'+$project.id);[IO.Directory]::CreateDirectory($project.domainKnowledgeRoot)|Out-Null}
    [IO.Directory]::CreateDirectory($catalogConfig.knowledge.technicalRoot)|Out-Null
    Write-Utf8NoBom -Path $catalogConfig.knowledge.globalStandardsPath -Content '# Standards'
    $project=@($catalogConfig.projects|Where-Object enabled|Select-Object -First 1)[0]
    $publishedRoot=Join-Path $catalogConfig.runtime.stateRoot ('tasks/'+$taskId)
    [IO.Directory]::CreateDirectory($publishedRoot)|Out-Null
    Write-Json (Join-Path $publishedRoot 'task.json') @{taskId=$taskId;projectId=$project.id;status='completed'}
    $catalogEntry=($entry|ConvertTo-Json -Depth 24|ConvertFrom-Json);$catalogEntry.sourceBindings[0].repositoryId=$project.repositoryIds[0]
    $catalogDocument=($document|ConvertTo-Json -Depth 24|ConvertFrom-Json);$catalogDocument.entries=@($catalogEntry)
    $publishedArtifact=Join-Path $publishedRoot 'knowledge-update.json';Write-Json $publishedArtifact $catalogDocument
    $publishedHash=Get-EcosystemFileSha256 -Path $publishedArtifact
    Write-Utf8NoBom -Path (Join-Path $publishedRoot 'task-ledger.jsonl') -Content ((@{actor='knowledge_keeper';type='agent-result';evidence=@('knowledge-update-sha256:'+$publishedHash)}|ConvertTo-Json -Compress)+[Environment]::NewLine)
    $catalog=Update-KnowledgeCatalog -Config $catalogConfig
    $indexed=@($catalog.entries|Where-Object knowledgeId -eq $catalogEntry.id|Select-Object -First 1)[0]
    Assert-That ($null-ne$indexed.chatEvidence-and$indexed.chatEvidence.artifactId-eq$chat.artifactId-and$indexed.chatEvidence.sourceUrl-eq$chat.sourceUrl) 'Catalog lost the confirmation and chat source link.'
    $missing=($document|ConvertTo-Json -Depth 24|ConvertFrom-Json);$missing.entries[0].PSObject.Properties.Remove('chatEvidence');Write-Json $artifact $missing
    $rejected=$false;try { & (Join-Path $root 'scripts/Test-AgentOutcomeArtifact.ps1') -TaskId $taskId -AgentId knowledge_keeper -ArtifactName 'knowledge-update.json' -Path $artifact -TaskRoot $taskRoot } catch {$rejected=$true}
    Assert-That $rejected 'Verified chat-derived knowledge was accepted without a confirmation binding.'
    $ledger=Join-Path $taskRoot 'task-ledger.jsonl'
    $original=Get-Content -LiteralPath $ledger -Raw
    foreach($case in @(@('reviewer','user-comment'),@('knowledge_keeper','user-comment'),@('user','review-decision'),@('user','question-resolved'),@('user','unrelated-text'))){
        $fake=$original|ConvertFrom-Json
        $fake.actor=$case[0]
        if ($case[1] -eq 'unrelated-text') { $fake.summary='Unrelated user comment.' } else { $fake.type=$case[1] }
        Write-Utf8NoBom -Path $ledger -Content ($fake|ConvertTo-Json -Compress)
        $forged=$document|ConvertTo-Json -Depth 24|ConvertFrom-Json
        $forged.entries[0].chatEvidence.confirmedBy=$case[0]
        Write-Json $artifact $forged
        $rejected=$false
        try { & (Join-Path $root 'scripts/Test-AgentOutcomeArtifact.ps1') -TaskId $taskId -AgentId knowledge_keeper -ArtifactName 'knowledge-update.json' -Path $artifact -TaskRoot $taskRoot } catch { $rejected=$true }
        Assert-That $rejected "A forged confirmation was accepted ($case)."
    }
    Write-Utf8NoBom -Path $ledger -Content $original
    $letter=$document|ConvertTo-Json -Depth 24|ConvertFrom-Json
    $item=$letter.entries[0]
    $url='https://example.org/messages/123'
    $item.source=$url
    $item.discussionIds=@('owner-message')
    $item.evidence=@($url)
    $item.chatEvidence=@{sourceUrl=$url;confirmationType='confirmed-correspondence';confirmationEvidenceId='owner-message';confirmedBy='user';confirmedAtUtc='2026-12-14T10:00:00Z'}
    $mailEvent=@{eventId='owner-message';type='user-comment';actor='user';timestampUtc='2026-12-14T10:00:00Z';summary=('Подтверждаю знание: '+$url+' | '+$item.statement)}
    Write-Utf8NoBom -Path $ledger -Content ($mailEvent|ConvertTo-Json -Compress)
    Write-Json $artifact $letter
    & (Join-Path $root 'scripts/Test-AgentOutcomeArtifact.ps1') -TaskId $taskId -AgentId knowledge_keeper -ArtifactName 'knowledge-update.json' -Path $artifact -TaskRoot $taskRoot
    foreach($field in @('statement','link','author','timestamp')){
        $copy=$letter|ConvertTo-Json -Depth 24|ConvertFrom-Json
        $candidate=$copy.entries[0]
        switch($field){
            'statement' {$candidate.statement+=' altered'}
            'link' {$candidate.source=$candidate.chatEvidence.sourceUrl='https://example.org/messages/456'}
            'author' {$candidate.chatEvidence.confirmedBy='reviewer'}
            'timestamp' {$candidate.chatEvidence.confirmedAtUtc='2026-12-13T10:00:00Z'}
        }
        Write-Json $artifact $copy
        $rejected=$false
        try { & (Join-Path $root 'scripts/Test-AgentOutcomeArtifact.ps1') -TaskId $taskId -AgentId knowledge_keeper -ArtifactName 'knowledge-update.json' -Path $artifact -TaskRoot $taskRoot } catch { $rejected=$true }
        Assert-That $rejected "A substituted correspondence $field was accepted."
    }
    Write-Utf8NoBom -Path $ledger -Content $original
    $invalid=($document|ConvertTo-Json -Depth 24|ConvertFrom-Json);$invalid.entries[0].chatEvidence.confirmationType='assistant-summary';Write-Json $artifact $invalid
    $rejected=$false;try { & (Join-Path $root 'scripts/Test-AgentOutcomeArtifact.ps1') -TaskId $taskId -AgentId knowledge_keeper -ArtifactName 'knowledge-update.json' -Path $artifact -TaskRoot $taskRoot } catch {$rejected=$true}
    Assert-That $rejected 'Unaccountable chat confirmation was accepted.'
    $unbound=($document|ConvertTo-Json -Depth 24|ConvertFrom-Json);$unbound.entries[0].chatEvidence.confirmationEvidenceId='other-event';Write-Json $artifact $unbound
    $rejected=$false;try { & (Join-Path $root 'scripts/Test-AgentOutcomeArtifact.ps1') -TaskId $taskId -AgentId knowledge_keeper -ArtifactName 'knowledge-update.json' -Path $artifact -TaskRoot $taskRoot } catch {$rejected=$true}
    Assert-That $rejected 'A confirmation event unrelated to the immutable artifact was accepted.'
    $tampered=($document|ConvertTo-Json -Depth 24|ConvertFrom-Json);$tampered.entries[0].chatEvidence.artifactSha256=('0'*64);Write-Json $artifact $tampered
    $rejected=$false;try { & (Join-Path $root 'scripts/Test-AgentOutcomeArtifact.ps1') -TaskId $taskId -AgentId knowledge_keeper -ArtifactName 'knowledge-update.json' -Path $artifact -TaskRoot $taskRoot } catch {$rejected=$true}
    Assert-That $rejected 'A substituted chat artifact hash was accepted.'
    $wrongProject=($document|ConvertTo-Json -Depth 24|ConvertFrom-Json);$receipt=Get-Content -LiteralPath (Join-Path $taskRoot $chat.artifactPath) -Raw|ConvertFrom-Json;$receipt.projectId='other-project';Write-Json (Join-Path $taskRoot $chat.artifactPath) $receipt;Write-Json $artifact $wrongProject
    $rejected=$false;try { & (Join-Path $root 'scripts/Test-AgentOutcomeArtifact.ps1') -TaskId $taskId -AgentId knowledge_keeper -ArtifactName 'knowledge-update.json' -Path $artifact -TaskRoot $taskRoot } catch {$rejected=$true}
    Assert-That $rejected 'Cross-project chat evidence was accepted.'
    Write-Output 'PASS: chat-derived verified knowledge requires immutable source evidence and accountable confirmation.'
}
finally {
    if(Test-Path -LiteralPath $fixture){Remove-Item -LiteralPath $fixture -Recurse -Force}
}
