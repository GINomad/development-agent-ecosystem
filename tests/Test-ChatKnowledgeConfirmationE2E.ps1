[CmdletBinding()]
param([string] $OutputRoot=([IO.Path]::GetTempPath()))

Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $root 'scripts/AgentEcosystem.psm1') -Force
function Assert-That([bool] $Condition,[string] $Message){if(-not $Condition){throw $Message}}
function Write-Json([string] $Path,$Value){[IO.Directory]::CreateDirectory((Split-Path -Parent $Path))|Out-Null;Write-Utf8NoBom -Path $Path -Content (($Value|ConvertTo-Json -Depth 30)+[Environment]::NewLine)}

$fixture=Join-Path ([IO.Path]::GetFullPath($OutputRoot)) ('chat-confirmation-e2e-'+[guid]::NewGuid().ToString('N'))
try {
    $config=Get-Content -LiteralPath (Join-Path $root 'config/agents.json') -Raw|ConvertFrom-Json
    $config.runtime.stateRoot=Join-Path $fixture 'state';$config.knowledge.technicalRoot=Join-Path $fixture 'global';$config.knowledge.globalStandardsPath=Join-Path $fixture 'global/standards.md';$config.knowledge.seedSources=@()
    foreach($project in @($config.projects)){$project.domainKnowledgeRoot=Join-Path $fixture ('projects/'+$project.id);[IO.Directory]::CreateDirectory($project.domainKnowledgeRoot)|Out-Null}
    $config.knowledge.versionedRoots=@($config.knowledge.technicalRoot)+@($config.projects|ForEach-Object domainKnowledgeRoot)
    [IO.Directory]::CreateDirectory($config.knowledge.technicalRoot)|Out-Null;Write-Utf8NoBom -Path $config.knowledge.globalStandardsPath -Content '# Standards'
    $config.knowledge.wiki.outputRoot=Join-Path $fixture 'wiki';$configPath=Join-Path $fixture 'agents.json';Write-Json $configPath $config
    $project=@($config.projects|Where-Object enabled|Select-Object -First 1)[0];$taskId='chat-confirmation-e2e';$taskRoot=Join-Path $config.runtime.stateRoot ('tasks/'+$taskId);Write-Json (Join-Path $taskRoot 'task.json') @{taskId=$taskId;projectId=$project.id;status='running'}
    $thread='00000000-0000-0000-0000-000000000001';$artifactId='chat-'+('a'*24);$text='The owner confirmed the business rule.';$hash=[BitConverter]::ToString(([Security.Cryptography.SHA256]::Create()).ComputeHash([Text.Encoding]::UTF8.GetBytes($text))).Replace('-','').ToLowerInvariant()
    $artifact=@{artifactId=$artifactId;projectId=$project.id;threadId=$thread;title='Published answer';capturedAt='2026-12-14T10:00:00Z';sha256=$hash;text=$text;projectBinding=@{kind='configured-project-chat-scope'};media=@()}
    $generation='generations/'+('b'*32);Write-Json (Join-Path $config.knowledge.wiki.outputRoot 'current.json') @{runId=('b'*32);generation=$generation}
    Write-Json (Join-Path $config.knowledge.wiki.outputRoot ($generation+'/pages/feature.json')) @{id='feature';projectId=$project.id;title='Feature';artifacts=@($artifact)}
    $comment=& (Join-Path $root 'scripts/Add-TaskComment.ps1') -TaskId $taskId -Author user -Text ('Confirm knowledge: codex://threads/'+$thread+' '+$artifactId) -ConfigPath $configPath
    $events=@(Get-Content -LiteralPath (Join-Path $taskRoot 'task-ledger.jsonl') -Encoding UTF8|ForEach-Object{$_|ConvertFrom-Json})
    $event=@($events|Where-Object eventId -eq $comment.CommentId)[0]
    Assert-That (@($event.evidence)-contains('chat-artifact:'+$artifactId)) 'The explicit confirmation did not bind the chat artifact.'
    Assert-That (@($event.evidence)-contains('chat-thread:'+$thread)) 'The explicit confirmation did not bind the chat thread.'
    $receipt=Get-Content -LiteralPath (Join-Path $taskRoot ('chat-evidence/'+$artifactId+'.json')) -Raw|ConvertFrom-Json
    Assert-That ($receipt.sha256-eq$hash-and$receipt.projectId-eq$project.id-and$receipt.threadId-eq$thread) 'Published page artifact was not preserved as a project-bound immutable receipt.'
    Assert-That ($comment.Text -eq ('Confirm knowledge: codex://threads/'+$thread+' '+$artifactId)) 'Confirmation required a repeated knowledge statement.'
    Write-Output 'PASS: explicit task comment imports one published chat artifact without repeated knowledge text.'
}
finally {if(Test-Path -LiteralPath $fixture){Remove-Item -LiteralPath $fixture -Recurse -Force}}
