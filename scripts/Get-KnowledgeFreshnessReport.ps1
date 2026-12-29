[CmdletBinding()]
param(
    [ValidatePattern('^[a-z0-9][a-z0-9-]*$')][string] $ProjectId,
    [hashtable] $RepositoryRoots = @{},
    [string] $OutputPath,
    [string] $ConfigPath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'config\agents.json'),
    [string] $CodexHome
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module (Join-Path $PSScriptRoot 'AgentEcosystem.psm1') -Force
$config=Get-EcosystemConfig -ConfigPath $ConfigPath -CodexHome $CodexHome
$tasksRoot=Join-Path (Get-EcosystemStateRoot -Config $config -CodexHome $CodexHome) 'tasks'
. (Join-Path $PSScriptRoot 'KnowledgeCatalog.ps1')
. (Join-Path $PSScriptRoot 'KnowledgeFreshness.ps1')
$sourceContext = New-KnowledgeSourceContext -Config $config -CodexHome $CodexHome -RepositoryRoots $RepositoryRoots
function Read-Json([string]$Path){try{Get-Content -LiteralPath $Path -Raw -Encoding UTF8|ConvertFrom-Json}catch{$null}}
$results=[Collections.Generic.List[object]]::new()
if(Test-Path -LiteralPath $tasksRoot -PathType Container){
 foreach($taskDirectory in @(Get-ChildItem -LiteralPath $tasksRoot -Directory)){
  $task=Read-Json (Join-Path $taskDirectory.FullName 'task.json');if(-not $task){continue};$taskProject=if($task.PSObject.Properties['projectId']){[string]$task.projectId}else{''};if($ProjectId -and $taskProject -ne $ProjectId){continue}
  foreach($file in @(Get-ChildItem -LiteralPath $taskDirectory.FullName -Recurse -File -Filter knowledge-update.json)){
   $knowledge=Read-Json $file.FullName;if(-not $knowledge){continue}
   foreach($entry in @($knowledge.entries)){
    $check = Test-KnowledgeSourceBindings $sourceContext $entry
    $owner = [string](Get-KnowledgeProperty $entry 'owner' '')
    $bindings = @(Get-KnowledgeProperty $entry 'sourceBindings' @())
    $triggers = @(Get-KnowledgeProperty (Get-KnowledgeProperty $entry 'revalidation') 'triggers' @())
    $reasons = @($check.reasons)
    $status = if ($check.status -eq 'metadata-missing') { 'contract-metadata-missing' } elseif ($check.status -eq 'current') { 'current' } else { 'stale' }
    $results.Add([pscustomobject][ordered]@{taskId=[string]$task.taskId;knowledgeId=[string]$entry.id;owner=$owner;status=$status;freshness=$check.status;targets=$check.targets;reasons=@($reasons);sourceBindings=$bindings;revalidationTriggers=$triggers})
   }
  }
 }
}
$entries=@($results);$report=[pscustomobject][ordered]@{schemaVersion='1.0';generatedAtUtc=[DateTime]::UtcNow.ToString('o');summary=[pscustomobject][ordered]@{entryCount=$entries.Count;currentCount=@($entries|Where-Object status -eq current).Count;staleCount=@($entries|Where-Object status -eq stale).Count;metadataMissingCount=@($entries|Where-Object status -eq contract-metadata-missing).Count};entries=$entries}
if($OutputPath){$resolved=[IO.Path]::GetFullPath($OutputPath);$parent=Split-Path -Parent $resolved;if($parent){New-Item -ItemType Directory -Path $parent -Force|Out-Null};Write-Utf8NoBom -Path $resolved -Content (($report|ConvertTo-Json -Depth 20)+[Environment]::NewLine)}
$report
