[CmdletBinding()]
param([string] $SessionPath = $env:ECOSYSTEM_MCP_SESSION_PATH,[switch] $Probe)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module Microsoft.PowerShell.Utility -ErrorAction Stop
. (Join-Path $PSScriptRoot 'McpKnowledge.ps1')
. (Join-Path $PSScriptRoot 'Read-McpBoundSnapshot.ps1')
# JSON-RPC over stdio uses UTF-8 regardless of the Windows console code page.
if ([Console]::IsInputRedirected) { [Console]::InputEncoding=[Text.UTF8Encoding]::new($false) }
if ([Console]::IsOutputRedirected) { [Console]::OutputEncoding=[Text.UTF8Encoding]::new($false) }
function Reply($Value) { [Console]::Out.WriteLine(($Value | ConvertTo-Json -Depth 12 -Compress)); [Console]::Out.Flush() }
function FileSha([string] $Path) { $sha=[Security.Cryptography.SHA256]::Create();try{$stream=[IO.File]::OpenRead($Path);try{([BitConverter]::ToString($sha.ComputeHash($stream))).Replace('-','').ToLowerInvariant()}finally{$stream.Dispose()}}finally{$sha.Dispose()} }
if ($Probe) { Write-Output 'ecosystem-read: healthy'; exit 0 }
if ([string]::IsNullOrWhiteSpace($SessionPath) -or -not (Test-Path -LiteralPath $SessionPath -PathType Leaf)) { throw 'A bound immutable MCP session is required.' }
$sessionJson = [IO.File]::ReadAllText($SessionPath,[Text.Encoding]::UTF8).TrimEnd([char[]]@(13,10))
$session = $sessionJson | ConvertFrom-Json
foreach ($name in 'taskId','agentId','runId','leaseId','taskRoot','allowedTools','publicArtifacts','publicArtifactRevisions','contextPackSha256','metricsPath','signingKeyPath','maxCalls','maxResponseBytes','toolTimeoutSeconds','sessionHmac') { if (-not $session.PSObject.Properties[$name]) { throw "MCP session is missing '$name'." } }
$keyPath=[IO.Path]::GetFullPath([string]$session.signingKeyPath);if($keyPath.StartsWith([IO.Path]::GetFullPath([string]$session.taskRoot),[StringComparison]::OrdinalIgnoreCase) -or -not(Test-Path -LiteralPath $keyPath)){throw 'MCP session signing key is missing or unsafe.'}
if ($session.PSObject.Properties['signatureEncoding']) {
    $suffix=',"sessionHmac":"'+[string]$session.sessionHmac+'"}'
    if ($session.signatureEncoding -cne 'compact-json-v1' -or $session.sessionHmac -cnotmatch '^[0-9a-f]{64}$' -or -not $sessionJson.EndsWith($suffix,[StringComparison]::Ordinal)) { throw 'MCP session integrity validation failed.' }
    $signedJson=$sessionJson.Substring(0,$sessionJson.Length-$suffix.Length)+'}'
} else {
    $copy=[ordered]@{}
    foreach($property in $session.PSObject.Properties){if($property.Name -ne 'sessionHmac'){$copy[$property.Name]=$property.Value}}
    $signedJson=$copy|ConvertTo-Json -Depth 8 -Compress
}
$hmac=[Security.Cryptography.HMACSHA256]::new([IO.File]::ReadAllBytes($keyPath));try{$expected=([BitConverter]::ToString($hmac.ComputeHash([Text.Encoding]::UTF8.GetBytes($signedJson)))).Replace('-','').ToLowerInvariant()}finally{$hmac.Dispose()};if($expected -ne [string]$session.sessionHmac){throw 'MCP session integrity validation failed.'}
$taskRoot = [IO.Path]::GetFullPath([string]$session.taskRoot).TrimEnd('\') + '\'
$taskDocument=Get-Content (Join-Path $taskRoot 'task.json') -Raw -Encoding UTF8|ConvertFrom-Json;$persistedTaskId=if($taskDocument.PSObject.Properties['taskId']){[string]$taskDocument.taskId}else{[string]$taskDocument.id};if($persistedTaskId -ne [string]$session.taskId){throw 'MCP session task binding does not match task.json.'}
$agentStatus=$null;if(-not $taskDocument.PSObject.Properties['agentStatuses'] -or -not $taskDocument.agentStatuses.PSObject.Properties[[string]$session.agentId]){throw 'MCP session agent status is missing for this task.'};$agentStatus=[string]$taskDocument.agentStatuses.([string]$session.agentId).status;if($agentStatus -ne 'running'){throw 'MCP session agent is not actively running for this task.'}
$taskRun=if($taskDocument.PSObject.Properties['executionRunId']){[string]$taskDocument.executionRunId}else{''};$taskLease=if($taskDocument.PSObject.Properties['workspaceLeaseId']){[string]$taskDocument.workspaceLeaseId}else{''};if(($taskRun -and $taskRun -ne [string]$session.runId) -or ($taskLease -and $taskLease -ne [string]$session.leaseId)){throw 'MCP session does not own the active task lease.'}
$executionPath=Join-Path $taskRoot ('execution-context-'+[string]$session.runId+'.json');if(-not(Test-Path $executionPath)){throw 'MCP execution context is missing.'};$execution=Get-Content $executionPath -Raw -Encoding UTF8|ConvertFrom-Json;if([string]$execution.runId -ne [string]$session.runId -or [string]$execution.leaseId -ne [string]$session.leaseId){throw 'MCP session run or lease binding does not match execution context.'}
function TaskPath([string] $Name) { $path = Join-Path $taskRoot $Name; if (-not $path.StartsWith($taskRoot,[StringComparison]::OrdinalIgnoreCase)) { throw 'Requested path escapes task root.' }; $path }
function Assert-ArtifactRevision([string] $Artifact,[string] $Path) {
    if(-not $session.publicArtifactRevisions.PSObject.Properties[$Artifact]){throw 'Artifact revision is not bound to this MCP session.'}
    $expected=[string]$session.publicArtifactRevisions.$Artifact
    if($expected -notmatch '^[a-fA-F0-9]{64}$'){throw 'Artifact revision is not bound to this MCP session.'}
    return Read-McpBoundSnapshot -Path $Path -ExpectedSha256 $expected -Label 'Artifact'
}
function Envelope($Source,$Data,[bool]$Truncated=$false,[string]$Revision=$null) { $path=TaskPath $Source; @{source=$Source;revision=if($Revision){$Revision}elseif(Test-Path $path){FileSha $path}else{$null};retrievedAtUtc=[DateTime]::UtcNow.ToString('o');truncated=$Truncated;data=$Data} }

function SourceEnvelope($Source,$Data,[bool]$Truncated=$false) {
    @{source=$Source.path;revision=$Source.sha256;retrievedAtUtc=[DateTime]::UtcNow.ToString('o');truncated=$Truncated;data=$Data}
}
function Read-SessionKnowledge($Source) {
    if((Get-KnowledgeProperty $Source 'provider' '') -notin @('obsidian','folders')){throw 'Source revision changed. Renew the session for the selected knowledge library.'}
    Read-McpCardText $Source.path $Source.sha256 $Source.contentOffset $Source.contentLength
}
function Get-SourcePage($Kind,$Arguments) {
    $query=if($Arguments.PSObject.Properties['query']){[string]$Arguments.query}else{''}
    $offset=if($Arguments.PSObject.Properties['offset']){[int]$Arguments.offset}else{0}
    $limit=if($Arguments.PSObject.Properties['limit']){[int]$Arguments.limit}else{30}
    if($offset -lt 0 -or $limit -lt 1){throw 'Catalog offset/limit is out of range.'}
    $limit=[Math]::Min($limit,50)
    $matches=@($session.sources | Where-Object {
        if ([string]$_.kind -ne $Kind) { return $false }
        $source=$_
        foreach ($filter in @('projectId','category','freshness','status')) {
            $requested=[string](Get-KnowledgeProperty $Arguments $filter '')
            if ($requested -and [string](Get-KnowledgeProperty $source $filter '') -ne $requested) { return $false }
        }
        $tags=@(Get-KnowledgeProperty $Arguments 'tags' @())
        if (@($tags | Where-Object { $_ -notin @(Get-KnowledgeProperty $source 'tags' @()) }).Count) { return $false }
        if ($query) {
            $search="$($source.id) $(Get-KnowledgeProperty $source 'alias' '') $(Get-KnowledgeProperty $source 'title' '') $(Get-KnowledgeProperty $source 'description' '') $(@(Get-KnowledgeProperty $source 'tags' @()) -join ' ')"
            if ($search.IndexOf($query,[StringComparison]::OrdinalIgnoreCase) -lt 0) {
                if (-not $source.PSObject.Properties['knowledgeId']) { return $false }
                $content=Read-SessionKnowledge $source
                if ($content.IndexOf($query,[StringComparison]::OrdinalIgnoreCase) -lt 0) { return $false }
            }
        }
        return $true
    })
    $items=@($matches|Select-Object -Skip $offset -First $limit|ForEach-Object{
        $item=@{id=$_.id;source=$_.path;revision=$_.sha256}
        foreach ($field in @('knowledgeId','projectId','title','description','category','tags','freshness','status','version')) { if ($_.PSObject.Properties[$field]) { $item[$field]=$_.PSObject.Properties[$field].Value } }
        $item
    })
    Envelope 'context-pack.json' @{items=$items;total=$matches.Count;nextOffset=$(if($offset+$items.Count -lt $matches.Count){$offset+$items.Count}else{$null})} ($offset+$items.Count -lt $matches.Count)
}
function Read-SourcePage($Kind,$Arguments) {
    $source=@($session.sources|Where-Object{[string]$_.kind -eq $Kind -and ([string]$_.id -ceq [string]$Arguments.name -or ($_.PSObject.Properties['alias'] -and $_.alias -ceq [string]$Arguments.name))})|Select-Object -First 1
    if(-not $source){throw 'Source is not allowed for this role and task.'}
    $record=$null
    if($Kind -eq 'knowledge'){
        $decoded=Read-SessionKnowledge $source
        $record=$source
    } else {
        Assert-McpSourcePath $source.path
        if([IO.FileInfo]::new($source.path).Length -gt 4194304){throw 'Source exceeds the bounded read size.'}
        $decoded=(Read-McpBoundSnapshot -Path $source.path -ExpectedSha256 $source.sha256 -Label 'Source').Text.TrimStart([char]0xfeff)
    }
    $lines=@($decoded -split '\r?\n')
    $start=if($Arguments.PSObject.Properties['startLine']){[int]$Arguments.startLine}else{1}
    $count=if($Arguments.PSObject.Properties['maxLines']){[int]$Arguments.maxLines}else{120}
    if($start -lt 1 -or $count -lt 1 -or $start -gt $lines.Count){throw 'Source line range is out of bounds.'}
    $count=[Math]::Min($count,200)
    $page=@($lines|Select-Object -Skip ($start-1) -First $count)
    $next=$start+$page.Count
    $data=@{id=$source.id;startLine=$start;endLine=($next-1);totalLines=$lines.Count;nextLine=$(if($next -le $lines.Count){$next}else{$null});text=($page -join [Environment]::NewLine)}
    if ($record) {
        $data.knowledge=@{}
        foreach ($field in @('knowledgeId','projectId','title','description','applicability','category','tags','status','version','updatedAtUtc','sourceBindings','revalidation','classificationSource','chatEvidence')) { $data.knowledge[$field]=Get-KnowledgeProperty $record $field }
        if ($source.PSObject.Properties['obsidianUri']) { $data.knowledge.obsidianUri=[string]$source.obsidianUri }
        if ($source.PSObject.Properties['sourceUri']) { $data.knowledge.sourceUri=[string]$source.sourceUri }
        $data.knowledge.storageMode=$source.provider
        $data.knowledge.freshness=$source.freshness; $data.knowledge.provenance=@($source.provenance)
        $data.knowledge.updatedAtUtc=ConvertTo-KnowledgeTimestamp $record.updatedAtUtc
    }
    SourceEnvelope $source $data ($next -le $lines.Count)
}
function Get-McpToolErrorClass([string] $Message) {
    if($Message -match '(?i)(artifact|source|tool) is not (public|allowed) for this role|MCP session .*?(integrity|binding|lease|task)|MCP session agent is not actively running|requested path escapes task root|(artifact|source|context pack) revision changed|MCP role call limit|MCP response exceeds'){
        return 'access-or-contract'
    }
    return 'tool-error'
}
 $callCount=0
function WriteMetric($Status,$Tool,$Duration,$Bytes,$ErrorClass,[int]$RequestBytes=0,[string]$SourceRevision=$null){$circuitState='unknown';$circuitPath=Join-Path (Split-Path -Parent ([string]$session.signingKeyPath)) 'ecosystem-read.json';if(Test-Path -LiteralPath $circuitPath){try{$circuitState=[string]((Get-Content -LiteralPath $circuitPath -Raw -Encoding UTF8|ConvertFrom-Json).state)}catch{}};$record=[ordered]@{schemaVersion=2;metricLevel='tool';eventType='mcp-tool-call-completed';timestampUtc=[DateTime]::UtcNow.ToString('o');taskId=$session.taskId;attemptId=if($session.PSObject.Properties['attemptId']){[string]$session.attemptId}else{[string]$session.runId};runId=$session.runId;leaseId=$session.leaseId;agentId=$session.agentId;server='ecosystem-read';tool=$Tool;status=$Status;durationMs=$Duration;requestBytes=$RequestBytes;responseBytes=$Bytes;cacheStatus='not-applicable';circuitState=$circuitState;sourceRevision=$SourceRevision;fallbackUsed=$false;errorClass=$ErrorClass;configuredMode='mcp';effectiveMode='mcp';mode='mcp'};$path=[string]$session.metricsPath;$lock=$path+'.lock';$stream=[IO.File]::Open($lock,[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None);try{[IO.File]::AppendAllText($path,(($record|ConvertTo-Json -Compress)+[Environment]::NewLine),(New-Object Text.UTF8Encoding($false)))}finally{$stream.Dispose()}}
function ToolResult($Name,$ToolArguments) {
 $started=[Diagnostics.Stopwatch]::StartNew();try {
 $callCount++;if($callCount -gt [int]$session.maxCalls){throw 'MCP role call limit exceeded.'}
 if ($Name -notin @($session.allowedTools)) { throw "Tool '$Name' is not allowed for this role." }
 switch($Name) {
  'get_context_pack' {
    $path=TaskPath 'context-pack.json';$contextSnapshot=Read-McpBoundSnapshot -Path $path -ExpectedSha256 ([string]$session.contextPackSha256) -Label 'Context pack';$pack=$contextSnapshot.Text|ConvertFrom-Json
    if([string]$pack.taskId -ne [string]$session.taskId -or [string]$pack.recipient -ne [string]$session.agentId){throw 'Context pack does not belong to the active task and role.'}
    if ($ToolArguments.PSObject.Properties['graphMode']) {
        if (!$session.PSObject.Properties['codeGraphSnapshots'] -or !$session.codeGraphSnapshots.Count) { throw 'No signed graph for this role.' }
        $mode = [string]$ToolArguments.graphMode
        $query = [string](Get-KnowledgeProperty $ToolArguments 'query' '')
        if ($mode -cnotin 'contracts','search','context','impact','source' -or ($mode -ne 'contracts' -and !$query.Trim()) -or $query.Length -gt 512) { throw 'Invalid signed graph query.' }
        if ($ToolArguments.PSObject.Properties['projectId'] -and $ToolArguments.projectId -cne $session.codeGraphProject) { throw 'Wrong project.' }
        foreach ($id in $session.codeGraphTaskRepositories) {
            $manifest = Get-Content -LiteralPath (Join-Path $taskRoot "workspaces/$id.json") -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($manifest.lifecycle -ne 'active' -or $manifest.runId -cne $session.runId -or $manifest.leaseId -cne $session.leaseId -or
                $manifest.taskId -cne $session.taskId -or $manifest.repositoryId -cne $id) { throw 'Graph assignment expired.' }
        }
        $graphRequest = @{
            mode=$mode; query=$query; projectId=$session.codeGraphProject; pinned=$true
            repositories=@($session.codeGraphSnapshots); depth=2
            limit=[Math]::Min(20,[Math]::Max(1,[int](Get-KnowledgeProperty $ToolArguments 'limit' 8)))
            offset=[Math]::Max(0,[int](Get-KnowledgeProperty $ToolArguments 'offset' 0))
            startLine=[Math]::Max(1,[int](Get-KnowledgeProperty $ToolArguments 'startLine' 1))
            maxLines=[Math]::Min(80,[Math]::Max(1,[int](Get-KnowledgeProperty $ToolArguments 'maxLines' 40)))
        }
        $answer = & (Join-Path $PSScriptRoot 'Invoke-CodeGraphNode.ps1') -InputJson ($graphRequest | ConvertTo-Json -Compress -Depth 6) -TimeoutMs ([int]$session.toolTimeoutSeconds * 1000)
        $value=Envelope 'context-pack.json' $answer ([bool]$answer.truncated) $contextSnapshot.Sha256
        break
    }
    $data=@{taskId=$pack.taskId;recipient=$pack.recipient;acceptedKnowledge=@($pack.acceptedKnowledge);heldScope=@($pack.heldScope);openQuestions=@($pack.openQuestions);engineeringGuidance=$pack.engineeringGuidance;artifactSummaries=@($pack.artifactSummaries|Where-Object{[string]$_.name -in @($session.publicArtifacts)})}
    if ($session.PSObject.Properties['codeGraphTaskRepositories'] -and $pack.PSObject.Properties['repositoryMaps']) {
        $data.codeGraphs = @($pack.repositoryMaps | Where-Object {
            $_.PSObject.Properties['codeGraph'] -and $_.repositoryId -cin $session.codeGraphTaskRepositories
        } | Select-Object repositoryId,revision,sourceFingerprint,codeGraph)
        if ($session.PSObject.Properties['codeGraphProject'] -and $data.codeGraphs.Count) {
            $data.codeGraphBinding = @{
                taskId=$session.taskId; projectId=$session.codeGraphProject
                repositoryIds=@($session.codeGraphTaskRepositories); runId=$session.runId; leaseId=$session.leaseId
                readOnlyRepositoryIds=@($session.codeGraphRepositories | Where-Object { $_ -cnotin $session.codeGraphTaskRepositories })
            }
            $data.codeGraphHistory = @(& (Join-Path $PSScriptRoot 'Get-CodeGraphHistory.ps1') -Session $session -Graphs $data.codeGraphs)
        }
        if ([Text.Encoding]::UTF8.GetByteCount(($data | ConvertTo-Json -Depth 12 -Compress)) -gt [int]$session.maxResponseBytes - 512) {
            $data.Remove('codeGraphs')
            $data.Remove('codeGraphBinding')
            $data.Remove('codeGraphHistory')
            $data.codeGraphsOmitted = $true
        }
    }
    $value=Envelope 'context-pack.json' $data $false $contextSnapshot.Sha256
  }
  'list_knowledge' { $value=Get-SourcePage 'knowledge' $ToolArguments }
  'list_skills' { $value=Get-SourcePage 'skill' $ToolArguments }
  'read_knowledge' { $value=Read-SourcePage 'knowledge' $ToolArguments }
  'read_skill' { $value=Read-SourcePage 'skill' $ToolArguments }
  'get_task_state' { $path=TaskPath 'task.json'; $task=Get-Content $path -Raw -Encoding UTF8|ConvertFrom-Json; $taskId=if($task.PSObject.Properties['taskId']){[string]$task.taskId}else{[string]$task.id}; $currentStage=if($task.PSObject.Properties['currentStage']){[string]$task.currentStage}else{$null}; $practiceVersion=if($task.PSObject.Properties['practiceVersion']){[string]$task.practiceVersion}else{$null}; $data=@{taskId=$taskId;practiceVersion=$practiceVersion;status=$task.status;currentStage=$currentStage;agentStatuses=$task.agentStatuses}; $value=Envelope 'task.json' $data }
  'get_artifact_summary' { $artifact=[string]$ToolArguments.name; if($artifact -notin @($session.publicArtifacts)){throw 'Artifact is not public for this role.'}; $path=TaskPath $artifact; $snapshot=Assert-ArtifactRevision $artifact $path; $data=@{artifact=$artifact;exists=$true;sha256=$snapshot.Sha256}; $value=Envelope $artifact $data $false $snapshot.Sha256 }
  'read_artifact_evidence' { $artifact=[string]$ToolArguments.name; if($artifact -notin @($session.publicArtifacts)){throw 'Artifact is not public for this role.'}; $path=TaskPath $artifact; $snapshot=Assert-ArtifactRevision $artifact $path; $raw=$snapshot.Text;$limited=$raw.Substring(0,[Math]::Min($raw.Length,16384)); $value=Envelope $artifact @{artifact=$artifact;excerpt=$limited} ($raw.Length -gt $limited.Length) $snapshot.Sha256 }
  'list_pending_comments' {
    $path=TaskPath 'task-ledger.jsonl'; $events=@()
    if(Test-Path $path){ $events=@(Get-Content $path -Encoding UTF8|Where-Object{$_}|ForEach-Object{try{$_|ConvertFrom-Json}catch{}}) }
    $ack=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach($event in @($events|Where-Object{[string]$_.type -eq 'user-comment-acknowledged'})){ foreach($id in @($event.evidence)){ if($id){$null=$ack.Add([string]$id)} } }
    $items=@($events|Where-Object{[string]$_.type -in @('user-comment','agent-routing-request','workflow-input-routed') -and -not $ack.Contains([string]$_.eventId) -and (-not $_.PSObject.Properties['targetAgentId'] -or [string]::IsNullOrWhiteSpace([string]$_.targetAgentId) -or [string]$_.targetAgentId -eq [string]$session.agentId)}|Sort-Object timestampUtc|ForEach-Object{
      $sourceEventId=if([string]$_.type -eq 'workflow-input-routed' -and @($_.evidence).Count){[string]$_.evidence[0]}else{[string]$_.eventId}
      $target=if($_.PSObject.Properties['targetAgentId']){[string]$_.targetAgentId}else{$null}
      [pscustomobject]@{eventId=[string]$_.eventId;timestampUtc=[string]$_.timestampUtc;author=[string]$_.actor;text=[string]$_.summary;eventType=[string]$_.type;sourceEventId=$sourceEventId;targetAgentId=$target;evidence=@($_.evidence)}
    })
    $value=Envelope 'task-ledger.jsonl' $items
  }
  default { throw "Unsupported tool '$Name'." }
 }
 $text=$value|ConvertTo-Json -Depth 12 -Compress;if([Text.Encoding]::UTF8.GetByteCount($text) -gt [int]$session.maxResponseBytes){throw 'MCP response exceeds configured limit.'}
 if($Name -in @('read_knowledge','read_skill')){
    $kind=if($Name -eq 'read_skill'){'skill'}else{'knowledge'}
    $readDetail='Content read through the task-bound MCP server.'
    if ($kind -eq 'knowledge' -and $value.data.ContainsKey('knowledge') -and $value.data.knowledge.storageMode -eq 'folders') { $readDetail='MCP read from a hash-verified local Markdown file.' }
    if ($kind -eq 'knowledge' -and $value.data.ContainsKey('knowledge') -and $value.data.knowledge.ContainsKey('obsidianUri')) { $readDetail='MCP read from a hash-verified Obsidian note.' }
    try{& (Join-Path $PSScriptRoot 'Write-KnowledgeAccessMetric.ps1') -TaskRoot $taskRoot -TaskId ([string]$session.taskId) -AttemptId ([string]$session.attemptId) -RunId ([string]$session.runId) -LeaseId ([string]$session.leaseId) -AgentId ([string]$session.agentId) -SourceKind $kind -AccessMode read -SourceId ([string]$value.data.id) -SourceLocation ([string]$value.source) -SourceRevision ([string]$value.revision) -DurationMs $started.ElapsedMilliseconds -EvidenceKind observed -Detail $readDetail -LockTimeoutSeconds 1|Out-Null}catch{Write-Verbose 'Knowledge usage metric could not be persisted; MCP call metrics remain authoritative.'}
 }
 WriteMetric 'succeeded' $Name $started.ElapsedMilliseconds ([Text.Encoding]::UTF8.GetByteCount($text)) $null $script:requestBytes ([string]$value.revision);@{content=@(@{type='text';text=$text});isError=$false}
 } catch {WriteMetric 'failed' $Name $started.ElapsedMilliseconds 0 (Get-McpToolErrorClass $_.Exception.Message) $script:requestBytes;throw}
}
$tools=@(); foreach($tool in @($session.allowedTools)){ $tools += @{name=$tool;description=$(switch($tool){'get_context_pack'{'Read accepted knowledge, held scope and role-filtered artifact summaries first.'};'list_knowledge'{'Find scoped knowledge by content, projectId, category, tags (all), freshness and status. Includes legacy source IDs. Paginate with offset/limit.'};'list_skills'{'List skills allowed for this role and task repository. Paginate with offset/limit.'};'read_knowledge'{'Read a catalog knowledge ID using name, startLine and maxLines; follow nextLine when truncated.'};'read_skill'{'Copy an exact items[].id from list_skills into name. Display names and paths are invalid. Do not retry denied sources. Use startLine and maxLines, following nextLine when truncated.'};default{'Task-scoped read-only ecosystem data.'}});inputSchema=@{type='object';properties=@{projectId=@{type='string'};category=@{type='string';enum=@('architecture & design','coding standards and practices','business')};tags=@{type='array';items=@{type='string'}};freshness=@{type='string'};status=@{type='string'};name=@{type='string'};query=@{type='string'};offset=@{type='integer';minimum=0};limit=@{type='integer';minimum=1;maximum=50};startLine=@{type='integer';minimum=1};maxLines=@{type='integer';minimum=1;maximum=200}};additionalProperties=$false}} }
if ($session.PSObject.Properties['codeGraphSnapshots'] -and $session.codeGraphSnapshots.Count) {
    foreach ($tool in $tools | Where-Object { $_.name -eq 'get_context_pack' }) {
        $tool.inputSchema.properties.graphMode = @{type='string';enum=@('contracts','search','context','impact','source')}
        $tool.description += ' Use graphMode contracts with offset/limit to discover cross-repository links. Other modes require query. For source use repositoryId/path with startLine and maxLines on a read-only dependency.'
    }
}
$script:requestBytes=0
while(($line=[Console]::In.ReadLine()) -ne $null){$id=$null;try{$script:requestBytes=[Text.Encoding]::UTF8.GetByteCount($line);$request=$line|ConvertFrom-Json;$id=if($request.PSObject.Properties['id']){$request.id}else{$null};switch([string]$request.method){'initialize'{Reply @{jsonrpc='2.0';id=$id;result=@{protocolVersion='2024-11-05';capabilities=@{tools=@{}};serverInfo=@{name='ecosystem-read';version='1.3.0'}}}}'notifications/initialized'{}'tools/list'{Reply @{jsonrpc='2.0';id=$id;result=@{tools=$tools}}}'tools/call'{Reply @{jsonrpc='2.0';id=$id;result=(ToolResult $request.params.name $request.params.arguments)}}default{Reply @{jsonrpc='2.0';id=$id;error=@{code=-32601;message='Method not found'}}}}}catch{Reply @{jsonrpc='2.0';id=$id;error=@{code=-32603;message=$_.Exception.Message}}}}
