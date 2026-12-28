[CmdletBinding()]
param([string]$ConfigPath=(Join-Path (Split-Path -Parent $PSScriptRoot) 'config\agents.json'),
    [string]$CodexHome, [string]$OutputRoot=(Join-Path ([IO.Path]::GetTempPath()) ('mcp-knowledge-'+[guid]::NewGuid().ToString('N'))),
    [string[]]$Roles)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$OutputRoot=[IO.Path]::GetFullPath($OutputRoot)
$root=Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $root 'scripts\AgentEcosystem.psm1') -Force
. (Join-Path $root 'scripts\Read-McpBoundSnapshot.ps1')
function Assert-That([bool]$Condition,[string]$Message){if(-not $Condition){throw $Message}}
function Write-Json($Path,$Value){[IO.File]::WriteAllText($Path,(($Value|ConvertTo-Json -Depth 60)+[Environment]::NewLine),(New-Object Text.UTF8Encoding($false)))}
New-Item -ItemType Directory -Path $OutputRoot -Force|Out-Null
$snapshotFixture=Join-Path $OutputRoot 'snapshot-interleaving';New-Item -ItemType Directory -Path $snapshotFixture -Force|Out-Null
foreach($pathKind in @('session-context','server-context','artifact-summary','artifact-evidence')){
    $path=Join-Path $snapshotFixture ($pathKind+'.json')
    $original=[Text.Encoding]::UTF8.GetBytes("{`"kind`":`"$pathKind`",`"line`":`"before`"}`n")
    $replacement=[Text.Encoding]::UTF8.GetBytes("{`"kind`":`"$pathKind`",`"line`":`"after`"}`r`n")
    [IO.File]::WriteAllBytes($path,$original)
    $snapshot=Read-McpBoundSnapshot -Path $path -Label $pathKind -AfterReadAction { [IO.File]::WriteAllBytes($path,$replacement) }
    Assert-That ($snapshot.Text -match 'before' -and $snapshot.Text -notmatch 'after') "Snapshot replacement leaked into $pathKind consumption."
    Assert-That (([IO.File]::ReadAllText($path,[Text.Encoding]::UTF8)) -match 'after') "Replacement hook did not run for $pathKind."
    Assert-That ($snapshot.Sha256 -ne (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()) "Snapshot hash did not remain bound for $pathKind."
}
$config=Get-EcosystemConfig -ConfigPath $ConfigPath -CodexHome $CodexHome
$config.runtime.stateRoot=Join-Path $OutputRoot 'state'
$knowledgeRoot=Join-Path $OutputRoot 'global'
New-Item -ItemType Directory -Path $knowledgeRoot -Force|Out-Null
$standard=Join-Path $knowledgeRoot 'engineering-code-standards.md'
[IO.File]::WriteAllText($standard,"# Standards`nUse evidence.`nPreserve boundaries.`n")
$oversized=Join-Path $knowledgeRoot 'oversized.md'
[IO.File]::WriteAllText($oversized,((1..250|ForEach-Object{"Line $_"}) -join [Environment]::NewLine)+[Environment]::NewLine)
foreach($index in 1..51){[IO.File]::WriteAllText((Join-Path $knowledgeRoot ('catalog-{0:D2}.md' -f $index)),"Catalog $index")}
$config.knowledge.technicalRoot=$knowledgeRoot
$config.knowledge.globalStandardsPath=$standard
$config.knowledge.versionedRoots=@($knowledgeRoot)
$config.knowledge.seedSources=@()
$projectRoot=Join-Path $OutputRoot 'project'
$otherRoot=Join-Path $OutputRoot 'other-project'
New-Item -ItemType Directory -Path $projectRoot,$otherRoot -Force|Out-Null
[IO.File]::WriteAllText((Join-Path $projectRoot 'domain.md'),'Only the scoped project.')
[IO.File]::WriteAllText((Join-Path $otherRoot 'private.md'),'Must not be visible.')
$projects=@($config.projects|Where-Object enabled)
Assert-That ($projects.Count -ge 2) 'Fixture requires two projects.'
$projects[0].domainKnowledgeRoot=$projectRoot
foreach($project in @($projects|Select-Object -Skip 1)){$project.domainKnowledgeRoot=$otherRoot}
$repositoryId=[string]$projects[0].repositoryIds[0]
$mcpEnabledRoles=@($config.mcp.rolePolicies.PSObject.Properties | Where-Object {
    @($_.Value | Where-Object { [string]$_.server -eq 'ecosystem-read' -and @($_.tools).Count -gt 0 }).Count -gt 0
} | ForEach-Object { [string]$_.Name })
$roles=if($PSBoundParameters.ContainsKey('Roles')){@($Roles)}else{$mcpEnabledRoles}
foreach($role in $roles){
    Assert-That ($role -in @($config.agents|ForEach-Object{[string]$_.id})) "Unknown fixture role '$role'."
    Assert-That ($role -in $mcpEnabledRoles) "Role '$role' is not MCP-enabled and must not enter the MCP knowledge fixture."
}
Assert-That ($mcpEnabledRoles.Count -eq 8) 'The MCP knowledge fixture must cover all eight configured MCP-enabled roles.'
$wikiPolicy=$config.mcp.rolePolicies.PSObject.Properties['wiki_curator']
if($wikiPolicy){Assert-That (@($wikiPolicy.Value | ForEach-Object tools).Count -eq 0) 'The background Wiki Curator must not receive MCP tools.'}
. (Join-Path $root 'scripts/KnowledgeCatalog.ps1')
$config.knowledge.wiki.outputRoot=Join-Path $OutputRoot 'wiki'
Update-KnowledgeCatalog -Config $config | Out-Null
. (Join-Path $root 'scripts/McpKnowledge.ps1')
$denied=$false
try { Get-McpVaultSnapshot -Config $config | Out-Null } catch { $denied=$_.Exception.Message -match 'not published' }
Assert-That $denied 'MCP accepted a catalog with no Obsidian publication.'
$totalCalls=0
foreach($role in $roles){
    $taskId='task-mcp-'+$role
    $taskRoot=Join-Path $OutputRoot $taskId
    New-Item -ItemType Directory -Path $taskRoot -Force|Out-Null
    $runId='run-123456789012';$leaseId='lease-123456789012';$attemptId=[guid]::NewGuid().ToString('N')
    Write-Json (Join-Path $taskRoot 'task.json') @{taskId=$taskId;projectId=$projects[0].id;status='running';practiceVersion='spec-practices-1.0.0';repositoryIds=@($repositoryId);agentStatuses=@{$role=@{status='running'}}}
    Write-Json (Join-Path $taskRoot ('execution-context-'+$runId+'.json')) @{runId=$runId;leaseId=$leaseId}
    foreach($artifact in @('requirements-analysis.json','review-history-index.json','review-decisions.json','workflow-routing.jsonl','review-result.json','review-verification.json')){
        [IO.File]::WriteAllText((Join-Path $taskRoot $artifact),('{"name":"'+$artifact+'"}'))
    }
    $artifactSummaries=@()
    foreach($artifact in @('requirements-analysis.json','review-history-index.json','review-decisions.json','workflow-routing.jsonl','review-result.json','review-verification.json')){
        $artifactSummaries+=@{name=$artifact;sha256=(Get-FileHash -LiteralPath (Join-Path $taskRoot $artifact) -Algorithm SHA256).Hash.ToLowerInvariant();summary='Synthetic public artifact'}
    }
    Write-Json (Join-Path $taskRoot 'context-pack.json') @{taskId=$taskId;recipient=$role;acceptedKnowledge=@('Verified knowledge');heldScope=@('held-1',('check-'+[char]0x0416+[char]0x03bb+[char]0x2713));openQuestions=@();engineeringGuidance=@{selectedSkills=@('skill')};artifactSummaries=$artifactSummaries}
    $contextFile=Join-Path $taskRoot 'context-pack.json'
    $context=Get-Content $contextFile -Raw | ConvertFrom-Json
    $context | Add-Member repositoryMaps @(
        @{repositoryId=$repositoryId;path='private-cache';revision='rev';sourceFingerprint='fixture';codeGraph=@{status='indexed'}},
        @{repositoryId='outside-task';path='private-cache';revision='other';sourceFingerprint='other';codeGraph=@{status='indexed'}}
    )
    Write-Json $contextFile $context
    $published=Join-Path (Get-KnowledgeStorage $config $config.runtime.stateRoot).vault 'Published'
    & (Join-Path $root 'scripts/Export-ObsidianVault.ps1') -Config $config -IfChanged | Out-Null
    $session=& (Join-Path $root 'scripts\New-McpSession.ps1') -TaskId $taskId -AgentId $role -RunId $runId -LeaseId $leaseId -AttemptId $attemptId -TaskRoot $taskRoot -Workspaces @($taskRoot) -Config $config
    $catalog=@($session.Session.sources)
    Assert-That (@($catalog|Where-Object path -like ($otherRoot+'*')).Count -eq 0) "Other project leaked to $role."
    Assert-That (@($catalog|Where-Object { $_.kind -eq 'knowledge' -and $_.knowledgeId -eq 'domain.md' -and $_.path.StartsWith($published) }).Count -eq 1) "Scoped knowledge missing for $role."
    if($role -eq 'reviewer'){
        Assert-That ('review-verification.json' -notin $session.Session.publicArtifacts) 'Reviewer can read the verifier artifact.'
        foreach($artifact in @('review-history-index.json','review-decisions.json','workflow-routing.jsonl')){Assert-That ($artifact -in $session.Session.publicArtifacts) "Reviewer lost context-pack artifact '$artifact'."}
    }
    if($role -eq 'developer'){Assert-That ('review-result.json' -in $session.Session.publicArtifacts) 'Developer lost the public review result.'}
    $requiredSkill=@{requirements_analyst='analyze-requirements';knowledge_keeper='keep-task-knowledge'}[$role]
    $skill=if($requiredSkill){
        $selected=@($catalog|Where-Object { $_.kind -eq 'skill' -and $_.id -like "skill/$requiredSkill/*" })
        Assert-That ($selected.Count -eq 1) "Expected a unique $requiredSkill skill for $role."
        $selected[0]
    }else{@($catalog|Where-Object kind -eq 'skill')[0]}
    $psi=[Diagnostics.ProcessStartInfo]::new()
    $psi.FileName=(Get-Command powershell.exe -ErrorAction Stop).Source
    $psi.Arguments='-NoProfile -ExecutionPolicy Bypass -File "'+(Join-Path $root 'scripts\Start-EcosystemReadMcpServer.ps1')+'"'
    $psi.UseShellExecute=$false;$psi.CreateNoWindow=$true
    $psi.RedirectStandardInput=$true;$psi.RedirectStandardOutput=$true;$psi.RedirectStandardError=$true
    $psi.StandardOutputEncoding=[Text.UTF8Encoding]::new($false,$true)
    $psi.EnvironmentVariables['ECOSYSTEM_MCP_SESSION_PATH']=$session.Path
    $process=[Diagnostics.Process]::Start($psi)
    function Rpc([string]$Name,$Arguments){
        $process.StandardInput.WriteLine((@{jsonrpc='2.0';id=1;method='tools/call';params=@{name=$Name;arguments=$Arguments}}|ConvertTo-Json -Depth 8 -Compress))
        $read=$process.StandardOutput.ReadLineAsync()
        if(-not $read.Wait(15000)){throw "MCP request timed out: $Name"}
        $raw=$read.Result
        if(-not $raw){throw "MCP server exited: $($process.StandardError.ReadToEnd())"}
        $response=$raw|ConvertFrom-Json
        if($response.PSObject.Properties['error']){return $response}
        $response.result.content[0].text|ConvertFrom-Json
    }
    try{
        $process.StandardInput.WriteLine('{"jsonrpc":"2.0","id":100,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"mcp-knowledge-test","version":"1"}}}')
        $initialize=$process.StandardOutput.ReadLine()|ConvertFrom-Json
        Assert-That ($initialize.id -eq 100 -and $initialize.result.serverInfo.name -eq 'ecosystem-read') 'MCP initialization failed.'
        $process.StandardInput.WriteLine('{"jsonrpc":"2.0","method":"notifications/initialized"}')
        $process.StandardInput.WriteLine('{"jsonrpc":"2.0","id":101,"method":"tools/list"}')
        $tools=$process.StandardOutput.ReadLine()|ConvertFrom-Json
        Assert-That ($tools.id -eq 101 -and 'read_skill' -in @($tools.result.tools.name)) 'MCP notification handling or tool discovery failed.'
        $pack=Rpc 'get_context_pack' @{}
        $allowedGraphRole=$role -in @('requirements_analyst','developer','reviewer','review_verifier','knowledge_keeper')
        Assert-That (@($pack.data.codeGraphs).Count -eq [int]$allowedGraphRole) "Wrong graph scope for $role."
        if ($allowedGraphRole) {
            Assert-That ($pack.data.codeGraphBinding.runId -ceq $runId -and $pack.data.codeGraphBinding.leaseId -ceq $leaseId -and $pack.data.codeGraphBinding.projectId -ceq $projects[0].id) 'Wrong graph execution binding.'
            Assert-That ($pack.data.codeGraphs[0].repositoryId -eq $repositoryId -and !$pack.data.codeGraphs[0].PSObject.Properties['path']) 'MCP leaked a cache path or an unrelated repository.'
        }
        else { Assert-That (!$pack.data.PSObject.Properties['codeGraphBinding']) 'Non-code role received graph binding.' }
        Assert-That ($pack.data.heldScope -contains ('check-'+[char]0x0416+[char]0x03bb+[char]0x2713)) "MCP Unicode data corrupted for $role."
        Assert-That ($pack.data.heldScope -contains 'held-1') "Held scope missing for $role."
        if($role -eq 'reviewer'){Assert-That (@($pack.data.artifactSummaries|Where-Object name -eq 'review-verification.json').Count -eq 0) 'Context summary leaked verifier evidence to reviewer.'}
        if($role -eq 'reviewer'){
            foreach($artifact in @('review-history-index.json','review-decisions.json','workflow-routing.jsonl')){
                $summary=Rpc 'get_artifact_summary' @{name=$artifact}
                Assert-That ($summary.data.artifact -eq $artifact) "Reviewer could not read public artifact '$artifact'."
            }
            $denied=Rpc 'get_artifact_summary' @{name='review-verification.json'}
            Assert-That ($denied.error.message -match 'not public') 'Reviewer accessed verifier-private evidence.'
        }
        if($role -eq 'developer'){
            $review=Rpc 'read_artifact_evidence' @{name='review-result.json'}
            Assert-That ($review.data.artifact -eq 'review-result.json') 'Developer could not read the public review result.'
            [IO.File]::AppendAllText((Join-Path $taskRoot 'review-result.json'),'stale')
            $stale=Rpc 'read_artifact_evidence' @{name='review-result.json'}
            Assert-That ($stale.error.message -match 'revision changed') 'A changed artifact was served under the original MCP session.'
            $mutatedPack=Get-Content -LiteralPath (Join-Path $taskRoot 'context-pack.json') -Raw -Encoding UTF8|ConvertFrom-Json
            $mutatedPack.heldScope=@('tampered-held-scope')
            Write-Json (Join-Path $taskRoot 'context-pack.json') $mutatedPack
            $mutatedContext=Rpc 'get_context_pack' @{}
            Assert-That ($mutatedContext.error.message -match 'Context pack revision changed') 'A mutated context pack was served under the original MCP session.'
        }
        $state=Rpc 'get_task_state' @{}
        Assert-That ($state.data.practiceVersion -eq 'spec-practices-1.0.0') 'Task practice policy missing.'
        $knowledge=Rpc 'list_knowledge' @{limit=1}
        Assert-That ($knowledge.data.items.Count -eq 1 -and $knowledge.data.nextOffset -eq 1 -and $knowledge.truncated) 'Knowledge catalog pagination failed.'
        $oversizedCatalog=Rpc 'list_knowledge' @{limit=100}
        Assert-That ($oversizedCatalog.data.items.Count -eq 50 -and $oversizedCatalog.data.nextOffset -eq 50 -and $oversizedCatalog.truncated) 'Oversized catalog request was not safely capped and paginated.'
        [IO.File]::WriteAllText($standard,'A direct read would return the wrong text.')
        $entry=Rpc 'read_knowledge' @{name='global/engineering-code-standards.md';maxLines=1}
        Assert-That ($entry.data.text -eq '# Standards' -and $entry.data.nextLine -eq 2 -and $entry.truncated -and $entry.revision) 'Knowledge read lost content, revision or pagination.'
        $entry2=Rpc 'read_knowledge' @{name='global/engineering-code-standards.md';startLine=2;maxLines=2}
        Assert-That ($entry2.data.text -match 'Use evidence' -and $entry2.data.text -notmatch '# Standards') 'Knowledge continuation returned the wrong lines.'
        $oversizedRead=Rpc 'read_knowledge' @{name='global/oversized.md';startLine=1;maxLines=1000}
        Assert-That ($oversizedRead.data.startLine -eq 1 -and $oversizedRead.data.endLine -eq 200 -and $oversizedRead.data.nextLine -eq 201 -and $oversizedRead.truncated) 'Oversized source request was not safely capped and paginated.'
        $indexed=Rpc 'list_knowledge' @{projectId=[string]$projects[0].id;category='business';tags=@('project-knowledge');query='Only the scoped project'}
        Assert-That ($indexed.data.total -eq 1 -and $indexed.data.items[0].id -like 'entry/*') 'Indexed fulltext/category/tag query failed.'
        $privateIndex=Rpc 'list_knowledge' @{projectId=[string]$projects[1].id}
        Assert-That ($privateIndex.data.total -eq 0) 'MCP project filter escaped its task scope.'
        $indexedRead=Rpc 'read_knowledge' @{name=$indexed.data.items[0].id;maxLines=2}
        Assert-That ($indexedRead.data.text -match 'Only the scoped project' -and $indexedRead.data.knowledge.freshness -eq 'unreviewed' -and $indexedRead.data.knowledge.version -eq 1) 'Indexed read lost readable content or source validation state.'
        if($config.knowledge.storageMode -eq 'folders'){
            Assert-That ($indexedRead.data.knowledge.sourceUri -eq ('Published/Catalog/'+$indexedRead.data.id.Substring(6)+'.md') -and -not $indexedRead.data.knowledge.PSObject.Properties['obsidianUri']) 'Expected a relative Markdown reference with no desktop link.'
        }else{
            Assert-That ($indexedRead.data.knowledge.obsidianUri -eq ('obsidian://open?vault=Agent%20Knowledge&file=Published%2FCatalog%2F'+$indexedRead.data.id.Substring(6)+'.md')) 'The scoped record lost its Obsidian navigation link.'
        }
        [IO.File]::AppendAllText($indexedRead.source,'Changed.')
        $staleIndex=Rpc 'read_knowledge' @{name=$indexed.data.items[0].id}
        Assert-That ($staleIndex.error.message -match 'Source revision changed') 'Indexed read served a modified Obsidian card under its old revision.'

        $skills=Rpc 'list_skills' @{}
        Assert-That ($skills.data.items.Count -gt 0) "No skills supplied to $role."
        $readSkill=Rpc 'read_skill' @{name=$skill.id;maxLines=20}
        Assert-That ($readSkill.data.text -match '---|#' -and $readSkill.revision) "Skill content missing for $role."
        $displayName=([string]$skill.id -split '/')[1]
        $generatedSkillName=Rpc 'read_skill' @{name=$displayName;maxLines=20}
        Assert-That ($generatedSkillName.error.message -match 'not allowed') 'A generated skill display name was accepted instead of the exact opaque catalog ID.'
        if($requiredSkill){
            Assert-That ($skill.id -in @($skills.data.items.id)) "Missing $requiredSkill in the scoped listing."
            foreach($term in @('Obsidian','list_knowledge','read_knowledge','knowledge.obsidianUri','Wiki Curator')){
                Assert-That ($readSkill.data.text.Contains($term)) "The $requiredSkill skill lost its $term guidance."
            }
        }
        $escape=Rpc 'read_knowledge' @{name='../other-project/private.md'}
        Assert-That ($escape.error.message -match 'not allowed') 'Arbitrary knowledge path was accepted.'
        $badRange=Rpc 'read_skill' @{name=$skill.id;startLine=0}
        Assert-That ($badRange.error.message -match 'out of bounds') 'Invalid line range was accepted.'
        $badCatalog=Rpc 'list_knowledge' @{limit=0}
        Assert-That ($badCatalog.error.message -match 'out of range') 'Zero catalog limit was accepted.'
        $badCount=Rpc 'read_knowledge' @{name='global/oversized.md';maxLines=0}
        Assert-That ($badCount.error.message -match 'out of bounds') 'Zero source line count was accepted.'
        [IO.File]::AppendAllText($entry.source,'Changed revision.')
        $changed=Rpc 'read_knowledge' @{name='global/engineering-code-standards.md'}
        Assert-That ($changed.error.message -match 'revision changed') 'Changed knowledge was served under an old revision.'
        [IO.File]::WriteAllText($standard,"# Standards`nUse evidence.`nPreserve boundaries.`n")
    }finally{
        $process.StandardInput.Close()
        if(-not $process.WaitForExit(3000)){$process.Kill();$process.WaitForExit()}
        $process.Dispose()
    }
    $metrics=@(Get-Content -LiteralPath (Join-Path $taskRoot 'mcp-metrics.jsonl')|ForEach-Object{$_|ConvertFrom-Json})
    $expectedSucceeded=12;if($role -eq 'reviewer'){$expectedSucceeded+=3};if($role -eq 'developer'){$expectedSucceeded+=1}
    $expectedFailed=7;if($role -eq 'reviewer'){$expectedFailed+=1};if($role -eq 'developer'){$expectedFailed+=2}
    Assert-That (@($metrics|Where-Object status -eq 'succeeded').Count -eq $expectedSucceeded -and @($metrics|Where-Object status -eq 'failed').Count -eq $expectedFailed) "Real MCP call accounting failed for $role."
    $knowledgeMetrics=@(Get-Content -LiteralPath (Join-Path $taskRoot 'knowledge-usage.jsonl')|ForEach-Object{$_|ConvertFrom-Json})
    Assert-That ($knowledgeMetrics.Count -eq 5 -and @($knowledgeMetrics|Where-Object{[string]$_.accessMode -ne 'read' -or -not $_.sourceRevision}).Count -eq 0) 'Actual MCP knowledge and skill reads were not recorded with source revisions.'
    $readLabel=if($config.knowledge.storageMode -eq 'folders'){'MCP read from a hash-verified local Markdown file.'}else{'MCP read from a hash-verified Obsidian note.'}
    Assert-That (@($knowledgeMetrics|Where-Object { $_.detail -eq $readLabel -and $_.sourceLocation.StartsWith($published) }).Count -eq 4) 'MCP reported a read without a published source.'
    $summary=& (Join-Path $root 'scripts\Get-McpTranscriptSummary.ps1') -Path (Join-Path $taskRoot 'workflow-claude.jsonl') -AttemptId $attemptId
    Assert-That ($summary.CallCount -eq ($expectedSucceeded+$expectedFailed) -and $summary.SucceededCallCount -eq $expectedSucceeded -and @($summary.TransportFailedServers).Count -eq 0) 'Provider-independent accounting failed or a bounded source rejection incorrectly tripped server recovery.'
    if($role -in @('reviewer','developer')){Assert-That ('ecosystem-read' -in @($summary.AccessDeniedServers)) 'An access or stale-context denial was not classified as non-transport evidence.'}
    $clientLog=Join-Path $taskRoot 'workflow-codex.jsonl'
    $clientEntries=@(@{type='ecosystem-workflow-run';attemptId=$attemptId})
    for($failure=0;$failure -lt ($expectedFailed+1);$failure++){$clientEntries+=@{type='item.completed';item=@{type='mcp_tool_call';server='ecosystem-read';status='failed'}}}
    [IO.File]::WriteAllLines($clientLog,@($clientEntries|ForEach-Object{$_|ConvertTo-Json -Depth 5 -Compress}))
    $clientSummary=& (Join-Path $root 'scripts\Get-McpTranscriptSummary.ps1') -Path $clientLog -AttemptId $attemptId
    Assert-That ('ecosystem-read' -in @($clientSummary.TransportFailedServers) -and $clientSummary.CallCount -eq ($expectedSucceeded+$expectedFailed+1)) 'A client-side transport failure was hidden by earlier server metrics.'
    $roleMetric=& (Join-Path $root 'scripts\Write-RoleAttemptMetric.ps1') -TaskRoot $taskRoot -TaskId $taskId -AgentId $role -RunId $runId -LeaseId $leaseId -AttemptId $attemptId -ConfiguredMode mcp -EffectiveMode mcp-with-tool-fallback -Status succeeded -DurationMs 10 -McpCallCount 10 -McpSucceededCallCount 7 -FallbackUsed -FallbackReasons @('read_knowledge: source revision changed')
    Assert-That ($roleMetric.Record.fallbackUsed -and $roleMetric.Record.fallbackReasons.Count -eq 1 -and $roleMetric.Record.server -eq 'ecosystem-read') 'Fallback reason or MCP server attribution was lost from role metrics.'
    $totalCalls+=$metrics.Count
}
[pscustomobject]@{Passed=$true;Roles=$roles.Count;ObservedMcpCalls=$totalCalls;OutputRoot=[IO.Path]::GetFullPath($OutputRoot)}
