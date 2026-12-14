[CmdletBinding()]
param()
$ErrorActionPreference='Stop'
Import-Module (Join-Path $PSScriptRoot '../scripts/WikiChatArtifacts.psm1') -Force
$root=Join-Path (Split-Path -Parent $PSScriptRoot) ('.test-output/chat-'+[guid]::NewGuid().ToString('N').Substring(0,8))
$session=Join-Path $root 'codex/sessions/2026/11/13';$workspace=Join-Path $root 'business';$out=Join-Path $workspace 'outputs'
[IO.Directory]::CreateDirectory($session)|Out-Null;[IO.Directory]::CreateDirectory($out)|Out-Null
$thread='01234567-1234-1234-1234-123456789abc';$path=Join-Path $session 'rollout.jsonl'
$events=@(
    @{type='session_meta';payload=@{id=$thread;cwd=$workspace;base_instructions='SECRET SYSTEM'}},
    @{type='response_item';payload=@{type='message';role='assistant';phase='analysis';content=@(@{type='output_text';text='HIDDEN REASONING'})}},
    @{type='response_item';payload=@{type='function_call_output';output='SECRET TOOL'}},
    @{type='response_item';timestamp='2026-11-13T10:00:00Z';payload=@{type='message';role='assistant';phase='final_answer';content=@(@{type='output_text';text=('Approved documentation [Guide](outputs/guide.md) '+[char]0x0416)})}}
)
$guardian=@{type='session_meta';payload=@{id='01234567-1234-1234-1234-123456789abd';cwd=$workspace;source=@{subagent=@{other='guardian'}};thread_source='guardian_review'}}
[IO.File]::WriteAllLines((Join-Path $session 'guardian.jsonl'),@(($guardian|ConvertTo-Json -Depth 12 -Compress),($events[3]|ConvertTo-Json -Depth 12 -Compress)),[Text.UTF8Encoding]::new($false))
[IO.File]::WriteAllLines($path,@($events|ForEach-Object{$_|ConvertTo-Json -Depth 12 -Compress}),[Text.UTF8Encoding]::new($false))
[IO.File]::WriteAllText((Join-Path $out 'guide.md'),'# Business flow'+"`n"+'Rules and open questions.')
[IO.File]::WriteAllBytes((Join-Path $out 'screen.png'),[Convert]::FromBase64String('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aL1sAAAAASUVORK5CYII='))
$config=[pscustomobject]@{knowledge=[pscustomobject]@{wiki=[pscustomobject]@{chatArtifacts=[pscustomobject]@{enabled=$true;projects=@([pscustomobject]@{projectId='p';threadIds=@($thread);workspaceRoots=@()})}}}}
$config.knowledge.wiki.chatArtifacts.projects[0].workspaceRoots=@($workspace)
$entries=@([pscustomobject]@{id='kn-one';version=2;fingerprint='abc';projectId='p';title='Rule'})
$result=@(Export-WikiChatArtifacts -Config $config -InputRoot (Join-Path $root 'input') -CatalogEntries $entries -CodexHome (Join-Path $root 'codex'))
if($result.Count-ne3){throw "Expected published answer, document and screenshot, got $($result.Count)."}
if(($result|ConvertTo-Json -Depth 20)-match'SECRET|HIDDEN'){throw 'Private instructions or reasoning leaked.'}
if(@($result|Where-Object{$_.sha256-notmatch'^[a-f0-9]{64}$'-or$_.artifactId-notmatch'^chat-[a-f0-9]{24}$'}).Count){throw 'Immutable identity missing.'}
if(@($result|Where-Object{$_.sourceIds.Count-ne0}).Count){throw 'Exporter fabricated Knowledge Keeper provenance.'}
$diagnostics=Get-Content -LiteralPath (Join-Path $root 'input/chat-artifacts/diagnostics.json') -Raw|ConvertFrom-Json
if($diagnostics.configuredProjectBindings-ne1-or$diagnostics.matchedSessionFiles-ne1-or$diagnostics.publishedArtifacts-ne3){throw 'Chat artifact diagnostics did not report configured scope and published coverage.'}
$again=@(Export-WikiChatArtifacts -Config $config -InputRoot (Join-Path $root 'again') -CatalogEntries $entries -CodexHome (Join-Path $root 'codex'))
if(($again.artifactId-join',')-ne($result.artifactId-join',')){throw 'Artifact identity is not stable.'}
$media=@($result|ForEach-Object media)
if($media.Count-ne1-or$media[0].relativePath-notmatch'^media/[a-f0-9]{64}\.png$'-or$media[0].mimeType-ne'image/png'){throw 'Screenshot binding is invalid.'}
$compressor=Join-Path $root 'compress.cjs';[IO.File]::WriteAllText($compressor,'const fs=require("node:fs"),z=require("node:zlib");fs.writeFileSync(process.argv[3],z.zstdCompressSync(fs.readFileSync(process.argv[2])));')
& node $compressor $path ($path+'.zst')
if($LASTEXITCODE-ne0){throw 'Archive test compression failed.'}
Remove-Item -LiteralPath $path
$archived=@(Export-WikiChatArtifacts -Config $config -InputRoot (Join-Path $root 'archive') -CatalogEntries $entries -CodexHome (Join-Path $root 'codex'))
if(($archived.artifactId-join',')-ne($result.artifactId-join',')){throw 'Archived sessions did not retain published artifact identities.'}
$scan=Join-Path $root 'archive/chat-artifacts/archive-scan.json';$scanConfig=Get-Content -LiteralPath $scan -Raw|ConvertFrom-Json;$scanConfig.maxDecodedBytes=1;[IO.File]::WriteAllText($scan,($scanConfig|ConvertTo-Json -Depth 20))
$budgetRejected=$false;try{& node (Join-Path $PSScriptRoot '../scripts/Read-WikiChatArchive.cjs') --scan $scan 2>$null|Out-Null;if($LASTEXITCODE-ne0){$budgetRejected=$true}}catch{$budgetRejected=$true};if(-not$budgetRejected){throw 'Archive scan aggregate byte budget was ignored.'}
$config.knowledge.wiki.chatArtifacts.projects[0].threadIds=@()
$config.knowledge.wiki.chatArtifacts.projects[0].workspaceRoots=@()
if(@(Export-WikiChatArtifacts -Config $config -InputRoot (Join-Path $root 'unrelated') -CatalogEntries $entries -CodexHome (Join-Path $root 'codex')).Count){throw 'Unrelated chat was exported.'}
Write-Output 'PASS: published-only evidence, explicit project scope, immutable identities, stable export, no fabricated provenance.'
