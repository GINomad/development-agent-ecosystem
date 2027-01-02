#Requires -Version 7.0
param([string]$OutputRoot=[IO.Path]::GetTempPath())
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
$run=Join-Path $OutputRoot ([guid]::NewGuid().ToString('N'))
$settings=Get-Content (Join-Path $root 'config/agents.json') -Raw | ConvertFrom-Json
$settings.runtime.stateRoot=Join-Path $run 'state'
$settings.knowledge.technicalRoot=Join-Path $run 'global'
$settings.knowledge.wiki.outputRoot=Join-Path $run 'wiki'
$settings.knowledge.seedSources=@()
foreach ($group in $settings.projects) {
    $group.domainKnowledgeRoot=Join-Path $run $group.id
    [void][IO.Directory]::CreateDirectory($group.domainKnowledgeRoot)
}
$project=$settings.projects[0]
$scope=@{projectId=$project.id;repositoryIds=@($project.repositoryIds[0])}
$profilePath=Join-Path $run 'agents.json'
[IO.File]::WriteAllText($profilePath,($settings | ConvertTo-Json -Depth 100))
$params=@{ConfigPath=$profilePath;CodexHome=(Join-Path $run 'home')}
function Send-ClosureRequest($Body) {
    & (Join-Path $root 'scripts/Invoke-TaskControl.ps1') @params -Request $Body
}
function Assert-Rejection($Body,$Message) {
    try { $null=Send-ClosureRequest $Body } catch {
        if ($_.Exception.Message -match $Message) { return }
        throw
    }
    throw "Expected rejection matching $Message"
}
$plain=Send-ClosureRequest @{action='start';taskId='general';requestId='start-general';mode='chat'}
$end=@{action='finish';taskId='general';requestId='finish-general';version=$plain.version}
Assert-Rejection $end 'noProject'
if ((Send-ClosureRequest ($end+@{noProject=$true})).status -ne 'completed') { throw 'Unscoped closure failed.' }
$start=@{action='start';taskId='books';requestId='start-books';mode='chat'} + $scope
$first=Send-ClosureRequest $start
$finish=@{action='finish';taskId='books';version=$first.version;requestId='finish-books'}
Assert-Rejection $finish 'knowledge summary'
Assert-Rejection ($finish+@{noProject=$true}) 'knowledge summary'
Assert-Rejection ($finish+@{projectId='another'}) 'scope differs'
$entry=@{id='library-holds';owner='Librarians';kind='decision';status='verified';category='business'
    tags=@('holds');discussionIds=@();title='Hold expiry';description='Collect held books before closing.'
    statement='Holds expire at closing time.';applicability='Books on hold';evidence=@('Desk policy review')
    sourceBindings=@(@{repositoryId='outside';path='src/Holds.cs';revision=('a'*40)})}
$finish.knowledge=$entry
Assert-Rejection $finish 'source binding'
$entry.sourceBindings[0].repositoryId=$scope.repositoryIds[0]
$published=Send-ClosureRequest $finish
$proof=$published.knowledge
if ($published.status -ne 'completed' -or $proof.status -notin 'published','current' -or $proof.version -ne 1 -or
    $proof.catalogHash -notmatch '^[a-f0-9]{64}$') { throw 'Missing publication receipt.' }
if ((Send-ClosureRequest $finish).knowledge.sha256 -ne $proof.sha256) { throw 'Replay changed the publication.' }
$status=(Send-ClosureRequest @{action='result';taskId='books'}).orchestration
if ($status.phase -ne 'completed' -or $status.knowledge.entryId -ne $proof.entryId) { throw 'Missing chat completion.' }
$finish.version=$status.version
$finish.requestId='update-books'
Assert-Rejection $finish 'knowledgeVersion'
$finish.knowledgeVersion=1
$entry.statement='Holds expire at noon.'
$updated=Send-ClosureRequest $finish
if ($updated.knowledge.version -ne 2) { throw 'Expected an immutable new version.' }
$null=& (Join-Path $root 'scripts/Update-KnowledgeCatalog.ps1') @params
$catalog=Join-Path $root 'scripts/Get-KnowledgeCatalog.ps1'
$snapshot=& $catalog @params -Id $proof.entryId -Version 1
if ($snapshot.entry.version -ne 2 -or $snapshot.entry.history.Count -ne 2 -or
    $snapshot.record.content -ne 'Holds expire at closing time.') { throw 'Publication history changed on rebuild.' }

# Existing workflow transferred to chat. A vault failure must leave it active.
$start.taskId='returns'
$null=Send-ClosureRequest $start
$native=Join-Path $settings.runtime.stateRoot 'tasks/returns/task.json'
[void][IO.Directory]::CreateDirectory((Split-Path -Parent $native))
[IO.File]::WriteAllText($native,((@{taskId='returns';status='paused';revision=1}+$scope) | ConvertTo-Json))
$finish.taskId='returns'
$finish.version=1
$finish.knowledgeVersion=2
Assert-Rejection $finish 'knowledgeVersion'
$finish.Remove('knowledgeVersion')
$entry.id='library-returns'
$marker=Join-Path $settings.runtime.stateRoot 'obsidian/Agent Knowledge/Published/.ecosystem.json'
$original=[IO.File]::ReadAllText($marker)
try {
    [IO.File]::WriteAllText($marker,'{"owner":"personal"}')
    Assert-Rejection $finish 'Unmanaged vault'
    $pending=(Send-ClosureRequest @{action='status';taskId='returns'}).orchestration
    if ($pending.status -ne 'active' -or $pending.pendingRequestId -ne $finish.requestId) { throw 'Skipped publication gate.' }
    Assert-Rejection ($finish+@{changed=$true}) 'pending knowledge'
} finally { [IO.File]::WriteAllText($marker,$original) }
$retry=Send-ClosureRequest $finish
if ($retry.status -ne 'completed' -or $retry.knowledge.version -ne 1) { throw 'Failed to recover the original version.' }

# Old chat closure after a transfer, with a Keeper version in a prior revision.
$oldTask='shelves'
$oldRoot=Join-Path $settings.runtime.stateRoot 'tasks/shelves'
$prior=Join-Path $oldRoot 'revisions/revision-1/knowledge-update.json'
[void][IO.Directory]::CreateDirectory((Split-Path -Parent $prior))
$oldOwner=@{owner='chat';taskId=$oldTask;version=4;status='completed';receipts=@{};pending=@();workerPid=0;artifacts=@()}
$oldOwnerPath=Join-Path $settings.runtime.stateRoot 'operator/ownership/shelves.json'
[IO.File]::WriteAllText($oldOwnerPath,($oldOwner | ConvertTo-Json))
$oldState=@{taskId=$oldTask;status='checkpoint_incomplete';revision=2}+$scope
[IO.File]::WriteAllText((Join-Path $oldRoot 'task.json'),($oldState | ConvertTo-Json))
$originalEntry=@{id='shelf-rule';statement='Use the front desk.';observedAtUtc='2001-01-01T00:00:00Z'}
[IO.File]::WriteAllText($prior,(@{taskId=$oldTask;entries=@($originalEntry)} | ConvertTo-Json -Depth 6))
$originalHash=(Get-FileHash $prior).Hash.ToLowerInvariant()
$event=@{actor='knowledge_keeper';type='agent-result';evidence=@("knowledge-update-sha256:$originalHash")}
[IO.File]::WriteAllText((Join-Path $oldRoot 'task-ledger.jsonl'),($event | ConvertTo-Json -Compress))
$null=& (Join-Path $root 'scripts/Update-KnowledgeCatalog.ps1') @params
$entry.id='shelf-rule'
$finish.taskId=$oldTask
$finish.version=4
$finish.knowledgeVersion=1
$restored=Send-ClosureRequest $finish
if ($restored.knowledge.version -ne 2 -or (Get-FileHash $prior).Hash -ne $originalHash) {
    throw 'Chat backfill failed to preserve the managed version.'
}
$artifact=Join-Path $settings.runtime.stateRoot "operator/knowledge/shelves/$($restored.knowledge.sha256).json"
[IO.File]::AppendAllText($artifact,' ')
$null=& (Join-Path $root 'scripts/Update-KnowledgeCatalog.ps1') @params
$checked=& $catalog @params -Id $restored.knowledge.entryId
if ($checked.record.content -ne $originalEntry.statement) { throw 'Modified chat artifact was trusted.' }
[pscustomobject]@{Status='passed';OutputRoot=$run}
