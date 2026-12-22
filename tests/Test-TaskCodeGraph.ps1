[CmdletBinding()]
param([string] $OutputRoot = (Join-Path ([IO.Path]::GetTempPath()) 'dae-graph'))

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Join-Path ([IO.Path]::GetFullPath($OutputRoot)) ([guid]::NewGuid().ToString('N'))
$repo = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $repo 'scripts/AgentEcosystem.psm1') -Force
$state = Join-Path $root 'state'
$task = 'graph-1'
$repository = 'fixture-core'
$taskRoot = Join-Path $state "tasks/$task"
$config = Get-Content -LiteralPath (Join-Path $repo 'config/agents.json') -Raw | ConvertFrom-Json
# Keep project membership and Git identities entirely local to this fixture.
$client = 'fixture-client'
$library = 'fixture-library'
$api = 'fixture-service'
$external = 'fixture-external'
$config.projects = @(
    [pscustomobject]@{id='fixture-primary';name='Example A';enabled=$true;repositoryIds=@($repository,'fixture-spare',$client,$library,$api);domainKnowledgeRoot=(Join-Path $root 'knowledge/a')}
    [pscustomobject]@{id='fixture-secondary';name='Example B';enabled=$true;repositoryIds=@($external);domainKnowledgeRoot=(Join-Path $root 'knowledge/b')}
)
$config.repositories = @(foreach ($id in $config.projects.repositoryIds) {
    $source = Join-Path $root "sources/$id"
    $item = [ordered]@{
        id=$id;enabled=$true;provider='azure-devops';credentialProfile='azure-default'
        url="https://example.invalid/sample/_git/$id";organizationUrl='https://example.invalid'
        project='sample';repository=$id;reviewer='reviewer@example.invalid'
        localWorkspace=$source;includeAuthors=@();excludeAuthors=@()
    }
    if ($id -eq $api) { $item.workspaceCloneSource=$source; $item.baseBranch='release/example' }
    [pscustomobject]$item
})
$config.taskSources = @()
$config.knowledge.seedSources = @()
$config.pipeline.repositories = @()
$config.runtime.stateRoot = $state
$config.workflow.workspaceScheduling.workspaceRoot = Join-Path $root 'w'
$configPath = Join-Path $root 'agents.json'
$run = 'graph-test-run-123'
$lease = 'graph-test-lease-456'
function Get-FixtureClone($TaskId,$RepositoryId) {
    (Get-TaskWorkspaceLayout -WorkspaceRoot $config.workflow.workspaceScheduling.workspaceRoot -TaskId $TaskId -RepositoryId $RepositoryId -RunId $run).ClonePath
}
$ws = Get-FixtureClone $task $repository
$origin = ($config.repositories | Where-Object id -eq $repository).url
New-Item -ItemType Directory -Path "$ws/src","$ws/tests","$ws/.private" -Force | Out-Null
function Write-GraphFixture($Path,$Value) { [IO.File]::WriteAllText($Path,($Value | ConvertTo-Json -Depth 60)) }
function Assert-Graph($Condition,$Detail) { if (-not $Condition) { throw $Detail } }
function Assert-GraphRejected([scriptblock] $Action) {
    $rejected=$false
    try { & $Action | Out-Null } catch { $rejected=$true }
    Assert-Graph $rejected 'Graph access was not rejected.'
}
Write-GraphFixture $configPath $config
Set-Content "$ws/src/price.ts" 'export function computePrice() { return 12 } // hiddenCall()'
Set-Content "$ws/src/cart.ts" "import { computePrice } from './price';","export const getCart = () => computePrice();"
Set-Content "$ws/tests/cart.spec.ts" "import { getCart } from '../src/cart';","getCart();"
Set-Content "$ws/src/Tax.cs" 'public class Tax { public int GetRate() => 3; }'
Set-Content "$ws/src/Totals.cs" 'class Totals { int Total(Tax tax) => tax.GetRate(); }'
Set-Content "$ws/tests/TaxTests.cs" 'class TaxTests { void Checks() { new Totals(); } }'
Set-Content "$ws/src/left.py" 'def duplicate():' , '    pass'
Set-Content "$ws/src/right.py" 'def duplicate():' , '    pass'
Set-Content "$ws/src/use.py" 'duplicate()'
Set-Content "$ws/.private/local.ts" 'function hiddenCall() {}'
Set-Content "$ws/src/first.ps1" 'function Get-Totals { }'
Set-Content "$ws/src/second.ps1" 'Get-Totals'
Set-Content "$ws/src/entry.ts" 'console.log("hiddenCall()")'
& git -C $ws init -b main | Out-Null
& git -C $ws remote add origin $origin
& git -C $ws add .
& git -C $ws -c user.name=Graph -c user.email=graph@example.invalid commit -m initial | Out-Null
if ($LASTEXITCODE) { throw 'Fixture commit failed.' }
$sha = [string](& git -C $ws rev-parse HEAD)
& "$repo/scripts/New-AgentTask.ps1" -TaskId $task -Mode manual -TaskSelector 'computePrice' -ProjectId 'fixture-primary' -RepositoryId $repository -ConfigPath $configPath | Out-Null
New-Item -ItemType Directory -Path "$taskRoot/workspaces" -Force | Out-Null
$manifest = @{taskId=$task;repositoryId=$repository;clonePath=$ws;branch='main';baseSha=$sha;lifecycle='active';canonicalOrigin=$origin;runId=$run;leaseId=$lease}
Write-GraphFixture "$taskRoot/workspaces/$repository.json" $manifest
$graph = Join-Path $repo 'scripts/Get-TaskCodeGraph.ps1'
$binding = @{TaskId=$task; RunId=$run; LeaseId=$lease; ConfigPath=$configPath}
$query = @{RepositoryId=$repository} + $binding
$first = & $graph @query -Mode context -Query computePrice
Assert-Graph (!$first.reused -and $first.matches[0].line -eq 1 -and $first.tests -contains 'tests/cart.spec.ts') 'Missing definition or transitive TypeScript test.'
Assert-Graph ($first.dependents[0].confidence -eq 'relative-import' -and $first.ambiguous -ge 1) 'Import provenance or ambiguity missing.'
$second = & $graph @query -Mode impact -Query Tax.cs
Assert-Graph ($second.reused -and $second.tests -contains 'tests/TaxTests.cs' -and $second.dependents[0].confidence -eq 'inferred') 'Missing C# impact or cache reuse.'
$ps = & $graph @query -Query Get-Totals
Assert-Graph ($ps.dependents[0].from -eq 'src/second.ps1') 'PowerShell function not resolved.'
Assert-Graph ((& $graph @query -Query duplicate -Limit 1).truncated) 'Ambiguous results were not bounded.'
Assert-Graph ((& $graph @query -Query left.py).dependents.Count -eq 0) 'Ambiguous calls must not silently resolve.'
Assert-Graph ((& $graph @query -Query hiddenCall).matches.Count -eq 0) 'Private path or comments indexed.'
$packScript = Join-Path $repo 'scripts/Update-AgentContextPack.ps1'
$p = & $packScript @binding -RecipientAgentId reviewer
$pack = Get-Content -LiteralPath $p.ContextPath -Raw | ConvertFrom-Json
Assert-Graph ($pack.repositoryMaps[0].codeGraph.tests -contains 'tests/cart.spec.ts') 'Active role did not receive targeted context.'
Assert-Graph ((& $packScript @binding -RecipientAgentId reviewer).Reused) 'Stable graph invalidated the context pack.'
$other = & $packScript @binding -RecipientAgentId orchestrator
Assert-Graph (!(Get-Content $other.ContextPath -Raw | ConvertFrom-Json).repositoryMaps[0].PSObject.Properties['codeGraph']) 'Graph exposed to a non-code role.'
Set-Content "$ws/src/price.ts" 'export function newPrice() { return 15 }'
$dirty = & $graph @query -Mode impact
Assert-Graph (!$dirty.reused -and $dirty.parsed -eq 1 -and $dirty.matches[0].path -eq 'src/price.ts' -and $dirty.tests -contains 'tests/cart.spec.ts') 'Changed-file impact or incremental refresh failed.'
Set-Content "$ws/src/Fresh.cs" 'class FreshClass {}'
Assert-Graph ((& $graph @query -Query FreshClass).matches[0].path -eq 'src/Fresh.cs') 'Untracked symbol absent.'
Set-Content "$taskRoot/code-graph/fixture-primary/$repository.json" 'broken'
Assert-Graph (!(& $graph @query -Mode status).reused) 'Corrupt cache was trusted.'
Assert-GraphRejected { & $graph @binding -RepositoryId 'other-project' -Mode status }
Assert-GraphRejected { & $graph @binding -RepositoryId 'fixture-spare' -Mode status }
$query.LeaseId='other-lease'
Assert-GraphRejected { & $graph @query -Mode status }
$manifest.lifecycle='released'
Write-GraphFixture "$taskRoot/workspaces/$repository.json" $manifest
Assert-GraphRejected { & $graph @binding -RepositoryId $repository -Mode status }

# Distinct repositories in one project. A look-alike fourth repo must never join.
function New-GraphRepo($TaskId,$Id,$Files) {
    $clone = Get-FixtureClone $TaskId $Id
    $url = ($config.repositories | Where-Object id -eq $Id).url
    New-Item -ItemType Directory -Path $clone,"$state/tasks/$TaskId/workspaces" -Force | Out-Null
    foreach ($file in $Files.Keys) { [IO.File]::WriteAllText((Join-Path $clone $file),$Files[$file]) }
    & git -C $clone init -b main | Out-Null
    & git -C $clone remote add origin $url
    & git -C $clone add .
    & git -C $clone -c user.name=Graph -c user.email=graph@example.invalid commit -m initial | Out-Null
    if ($LASTEXITCODE) { throw 'Multi-repository fixture commit failed.' }
    $entry = @{taskId=$TaskId;repositoryId=$Id;clonePath=$clone;branch='main';baseSha=[string](& git -C $clone rev-parse HEAD);lifecycle='active';canonicalOrigin=$url;runId=$run;leaseId=$lease}
    Write-GraphFixture "$state/tasks/$TaskId/workspaces/$Id.json" $entry
}
$primaryTask = 'multi-1'
$otherTask = 'external-1'
$repos = @($client,$library,$api)
& "$repo/scripts/New-AgentTask.ps1" -TaskId $primaryTask -Mode manual -TaskSelector '12345' -ProjectId fixture-primary -RepositoryIds $repos -ConfigPath $configPath | Out-Null
& "$repo/scripts/New-AgentTask.ps1" -TaskId $otherTask -Mode manual -TaskSelector 'ExternalOnly' -ProjectId fixture-secondary -RepositoryId $external -ConfigPath $configPath | Out-Null
New-GraphRepo $primaryTask $client @{
    'Client.csproj'='<Project><ItemGroup><PackageReference Include="Example.Shared" Version="1.3.4" /></ItemGroup></Project>'
    'OrderClient.cs'='class OrderClient { void Load() { http.GetAsync($"api/orders/{id}"); } }'
    'OrderClientTests.cs'='class OrderClientTests { void Check() { new OrderClient(); } }'
}
New-GraphRepo $primaryTask $library @{'SharedSdk.csproj'='<Project><PropertyGroup><PackageId>Example.Shared</PackageId></PropertyGroup></Project>'; 'SharedSdk.cs'='class SharedSdk {}'}
New-GraphRepo $primaryTask $api @{'OrdersController.cs'=("[Route("+[char]34+"api/[controller]"+[char]34+")]"+[Environment]::NewLine+'class OrdersController {'+[Environment]::NewLine+'[HttpGet("{id:int}")]'+[Environment]::NewLine+'public void Get() {} }')}
New-GraphRepo $otherTask $external @{'External.cs'='class ExternalOnly {}';'Other.csproj'='<Project><PackageId>Example.Shared</PackageId></Project>'}
$binding.TaskId = $primaryTask
$joined = & $graph @binding -ProjectScope -Query SharedSdk.csproj -Mode impact
Assert-Graph ($joined.projectId -eq 'fixture-primary' -and @($joined.sources | Where-Object { !$_.readOnly }).Count -eq 3) 'Incorrect repository scope.'
Assert-Graph (@($joined.dependents | Where-Object { $_.kind -eq 'nuget' -and $_.from -eq "$client/Client.csproj" -and $_.version -eq '1.3.4' }).Count -eq 1) 'NuGet join missing.'
$routes = & $graph @binding -ProjectScope -Query OrdersController.cs -Mode impact
foreach ($contract in @('Example.Shared','GET api/orders/{}')) {
    $result = & $graph @binding -ProjectScope -Query $contract -Mode context
    $links = @($result.dependents | Where-Object { $_.kind -in 'nuget','http' -and $_.symbol -eq $contract })
    Assert-Graph ($result.matches.Count -eq 2 -and $links.Count -eq 1) 'A query matching both endpoints hid the contract.'
}
Assert-Graph (@($routes.dependents | Where-Object { $_.kind -eq 'http' -and $_.from -eq "$client/OrderClient.cs" -and $_.confidence -eq 'route-candidate' }).Count -eq 1 -and $routes.tests -contains "$client/OrderClientTests.cs") 'HTTP impact across repositories missing.'
$scopedPack = & $packScript @binding -RecipientAgentId developer
$multi = Get-Content -LiteralPath $scopedPack.ContextPath -Raw | ConvertFrom-Json
Assert-Graph ($multi.repositoryMaps.Count -eq 3 -and ($multi.repositoryMaps.codeGraph.dependents.kind -contains 'nuget')) 'Multi-repo preview missing.'
Assert-Graph ($multi.repositoryMaps.codeGraph.matches.reason -contains 'project-contract' -and $multi.repositoryMaps.codeGraph.dependents.kind -contains 'http') 'A work item number alone did not surface project contracts.'
$historyScript = Join-Path $repo 'scripts/Get-CodeGraphHistory.ps1'
$record = [pscustomobject]@{
    kind='knowledge';projectId='fixture-primary';status='verified';id=('entry/kn-'+('a'*24));version=5;freshness='unvalidated';sha256=('a'*64)
    provenance=@([pscustomobject]@{taskId='prior-5'})
    sourceBindings=@([pscustomobject]@{repositoryId=$library;path='SharedSdk.csproj'},[pscustomobject]@{repositoryId=$external;path='Other.csproj'})
}
$foreign = $record.PSObject.Copy()
$foreign.projectId='fixture-secondary'
$session = [pscustomobject]@{allowedTools=@('read_knowledge');codeGraphProject='fixture-primary';codeGraphRepositories=$repos;sources=@($record,$foreign)}
$history = @(& $historyScript -Session $session -Graphs $multi.repositoryMaps)
Assert-Graph ($history.Count -eq 1 -and $history[0].priorTasks -contains 'prior-5' -and $history[0].relatedPaths.Count -eq 1 -and $history[0].relatedPaths[0] -eq "$library/SharedSdk.csproj") 'Historical evidence was missing or crossed projects.'
$session.allowedTools=@('get_context_pack')
Assert-Graph (@(& $historyScript -Session $session -Graphs $multi.repositoryMaps).Count -eq 0) 'History bypassed role rights.'
Assert-GraphRejected { & $graph @binding -RepositoryId $external -Mode status }
$binding.TaskId=$otherTask
Assert-GraphRejected { & $graph @binding -RepositoryId $library -Mode status }
$alone = & $graph @binding -ProjectScope -Query SharedSdk
Assert-Graph ($alone.matches.Count -eq 0 -and $alone.projectId -eq 'fixture-secondary') 'Cross-project hit.'
$binding.TaskId=$primaryTask
# Only the client has a task clone. The producer and API have independent local
# Git stores with committed remote-tracking refs, and dirty working copies.
$single = 'client-only'
foreach ($id in @($api,$library,$external)) {
    $item = $config.repositories | Where-Object id -eq $id
    $clone = Join-Path $root "sources/$id"
    $item.localWorkspace = $clone
    if ($item.PSObject.Properties['workspaceCloneSource']) { $item.workspaceCloneSource = $clone }
    $sourceTask = if ($id -eq $external) { $otherTask } else { $primaryTask }
    $base = Get-FixtureClone $sourceTask $id
    & git clone --quiet --no-local $base $clone
    & git -C $clone remote set-url origin $item.url
    if ($id -eq $api) {
        [IO.File]::WriteAllText("$clone/Legacy.cs",'class LegacyHeader {}',[Text.Encoding]::Unicode)
        [IO.File]::WriteAllBytes("$clone/Binary.cs",[byte[]](0,1,2,3))
        & git -C $clone add Legacy.cs Binary.cs
        & git -C $clone -c user.name=Graph -c user.email=graph@example.invalid commit -m encoding | Out-Null
        if ($LASTEXITCODE) { throw 'Fixture encoding commit failed.' }
    }
    $branch = if ($item.PSObject.Properties['baseBranch']) { $item.baseBranch } else { $config.runtime.defaultBaseBranch }
    & git -C $clone update-ref "refs/remotes/origin/$branch" HEAD
    Set-Content "$clone/Untracked.cs" 'class PrivateLocalEdits {}'
}
Set-Content "$root/sources/$api/OrdersController.cs" 'class PrivateLocalEdits {}'
Write-GraphFixture $configPath $config
& "$repo/scripts/New-AgentTask.ps1" -TaskId $single -Mode manual -TaskSelector '12345' -ProjectId fixture-primary -RepositoryId $client -ConfigPath $configPath | Out-Null
New-GraphRepo $single $client @{
    'Client.csproj'='<Project><ItemGroup><PackageReference Include="Example.Shared" Version="1.3.4" /></ItemGroup></Project>'
    'OrderClient.cs'='class OrderClient { void Load() { http.GetAsync($"api/orders/{id}"); } }'
}
$binding.TaskId=$single
$singleRoot = Join-Path $state "tasks/$single"
$activeTask = Get-Content -LiteralPath "$singleRoot/task.json" -Raw | ConvertFrom-Json
$activeTask.agentStatuses.reviewer.status='running'
Write-GraphFixture "$singleRoot/task.json" $activeTask
Write-GraphFixture "$singleRoot/execution-context-$run.json" @{runId=$run;leaseId=$lease}
$p = & $packScript @binding -RecipientAgentId reviewer
$pack = Get-Content -LiteralPath $p.ContextPath -Raw | ConvertFrom-Json
$preview = $pack.repositoryMaps[0].codeGraph
Assert-Graph ($pack.repositoryMaps.Count -eq 1 -and $preview.dependencies.kind -contains 'nuget' -and $preview.dependencies.kind -contains 'http') 'Client-only context did not discover both dependencies.'
Assert-Graph (@($preview.projectSources | Where-Object { $_.readOnly -and $_.status -in 'indexed','partial' }).Count -eq 2 -and $preview.projectSources.repositoryId -cnotcontains $external) 'Wrong read-only snapshot scope.'
Assert-Graph (@(Get-ChildItem "$singleRoot/workspaces" -File).Count -eq 1 -and !(Test-Path "$singleRoot/code-graph/fixture-primary/$external.json")) 'Graph added a task workspace or crossed the project.'
Assert-GraphRejected { & $graph @binding -RepositoryId $library -Mode status }
$loadedConfig = Get-EcosystemConfig -ConfigPath $configPath
$session = & "$repo/scripts/New-McpSession.ps1" -TaskId $single -RunId $run -LeaseId $lease -AgentId reviewer -TaskRoot $singleRoot -Config $loadedConfig -AllowedTools @('get_context_pack') -Workspaces @((Get-FixtureClone $single $client))
function Read-GraphRpc($Requests) {
    $json = @(foreach ($r in $Requests) {
        @{jsonrpc='2.0';id=1;method='tools/call';params=@{name='get_context_pack';arguments=$r}} | ConvertTo-Json -Compress -Depth 6
    })
    $result = @($json | & powershell.exe -NoProfile -File "$repo/scripts/Start-EcosystemReadMcpServer.ps1" -SessionPath $session.Path)
    if ($LASTEXITCODE -or $result.Count -ne $Requests.Count) { throw 'Missing graph MCP result.' }
    foreach ($row in $result) {
        $response = $row | ConvertFrom-Json
        if ($response.PSObject.Properties['error']) { $response.error } else { ($response.result.content[0].text | ConvertFrom-Json).data }
    }
}
$rpc = @(Read-GraphRpc @(
    @{},@{graphMode='context';query='Example.Shared'},@{graphMode='source';query="$api/OrdersController.cs";startLine=3;maxLines=1},
    @{graphMode='search';query='PrivateLocalEdits'},@{graphMode='source';query="$external/External.cs"},
    @{graphMode='source';query="$api/../Untracked.cs"},@{graphMode='context';query='Example.Shared';projectId='fixture-secondary'},
    @{graphMode='contracts';limit=1},@{graphMode='contracts';limit=1;offset=1},
    @{graphMode='search';query='Binary.cs'},@{graphMode='source';query="$api/Legacy.cs"}
))
Assert-Graph ($rpc[0].codeGraphBinding.repositoryIds.Count -eq 1 -and $rpc[0].codeGraphBinding.readOnlyRepositoryIds.Count -eq 2) 'Read scope became delivery scope.'
Assert-Graph ($rpc[1].dependents.kind -contains 'nuget' -and $rpc[2].text -match 'HttpGet' -and $rpc[2].readOnly -and $rpc[3].matches.Count -eq 0) 'MCP did not resolve the committed dependency.'
foreach ($i in 4..6) { Assert-Graph ($rpc[$i].code -eq -32603) 'Out-of-scope MCP read.' }
Assert-Graph ($rpc[7].total -eq 2 -and $rpc[7].nextOffset -eq 1 -and $rpc[8].contracts[0].kind -ne $rpc[7].contracts[0].kind) 'Incomplete cross-repository contract discovery.'
Assert-Graph ($rpc[9].matches.Count -eq 0 -and $rpc[10].text -ceq 'class LegacyHeader {}') 'Binary file reappeared as a path or UTF-16 read failed.'
Assert-Graph (!(($rpc | ConvertTo-Json -Depth 12) -match 'gitDir|PrivateLocalEdits|\.git[\\/]')) 'Graph disclosed private data.'
& git -C "$root/sources/$library" remote set-url origin ($config.repositories | Where-Object id -eq $external).url
$degraded = & $graph @binding -ProjectScope -Mode context -Query 'Example.Shared'
Assert-Graph ($degraded.matches.Count -eq 1 -and ($degraded.sources | Where-Object repositoryId -eq $library).status -eq 'unavailable') 'Origin mismatch reused a stale peer.'
$binding.TaskId=$primaryTask
$target = "$state/tasks/$primaryTask/workspaces/$client.json"
$wrong = Get-Content $target -Raw | ConvertFrom-Json
$wrong.clonePath = Get-FixtureClone $otherTask $external
Write-GraphFixture $target $wrong
Assert-GraphRejected { & $graph @binding -ProjectScope -Mode status }
$wrong.clonePath = Get-FixtureClone $primaryTask $client
Write-GraphFixture $target $wrong
$taskFile="$state/tasks/$primaryTask/task.json"
$mixed=Get-Content $taskFile -Raw | ConvertFrom-Json
$mixed.repositoryIds += $external
Write-GraphFixture $taskFile $mixed
Assert-GraphRejected { & $graph @binding -RepositoryId $client -Mode status }
Assert-Graph (!(Test-Path "$state/tasks/$primaryTask/code-graph/fixture-secondary") -and !(Test-Path "$state/tasks/$otherTask/code-graph/fixture-primary")) 'Other project was indexed.'
'Code graph fixture passed.'
