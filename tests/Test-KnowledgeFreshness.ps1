#Requires -Version 7.0
param([Parameter(Mandatory)][string]$OutputRoot)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$scripts=Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts'
Import-Module (Join-Path $scripts 'AgentEcosystem.psm1') -Force
. (Join-Path $scripts 'KnowledgeCatalog.ps1')
. (Join-Path $scripts 'KnowledgeFreshness.ps1')
$fixture=Join-Path $OutputRoot ([guid]::NewGuid().ToString('N').Substring(0,10))
$source=Join-Path $fixture 'source'
$clone=Join-Path $fixture 'clone'
$null=New-Item -ItemType Directory -Path $source -Force
function Invoke-FixtureGit([string]$Directory,[string[]]$Arguments) {
    $result=& git -C $Directory -c user.name=Fixture -c user.email=fixture@example.invalid -c commit.gpgsign=false @Arguments
    if ($LASTEXITCODE) { throw "Fixture Git failed for $($Arguments[0])" }
    $result
}
function Assert-Freshness([string]$Expected) {
    $ctx=New-KnowledgeSourceContext $cfg -Candidates @($entry)
    $result=Test-KnowledgeSourceBindings $ctx $entry
    if ($result.status -ne $Expected) { throw "Expected $Expected, got $($result.status) $($result.reasons)" }
    if ($Expected -eq 'current' -and $result.targets['sample'].revision -ne $tip) { throw 'Wrong branch revision.' }
}
if (-not (Test-KnowledgeOrigin 'https://host/org/project' 'https://user@host/org/project') -or
    (Test-KnowledgeOrigin 'https://host/org/project' 'https://user@host/other/project') -or
    (Test-KnowledgeOrigin 'https://host/org/project' 'https://host@other/org/project')) { throw 'Incorrect remote identity check.' }
$web='https://github.com/example/library'
if (-not (Test-KnowledgeOrigin $web "$web.git") -or -not (Test-KnowledgeOrigin "$web.git/" $web) -or
    (Test-KnowledgeOrigin $web 'https://github.com/other/library.git') -or
    (Test-KnowledgeOrigin $web 'https://github.com/example/other.git') -or
    (Test-KnowledgeOrigin $web 'https://github.com:8443/example/library.git') -or
    (Test-KnowledgeOrigin $web 'https://github.com@example.invalid/example/library.git') -or
    (Test-KnowledgeOrigin $web "$web.git?ref=other") -or
    (Test-KnowledgeOrigin 'https://host/org/project' 'https://host/org/project.git')) {
    throw 'Unexpected GitHub clone URL equivalence.'
}
Invoke-FixtureGit $source @('init','-q','-b','main')
$file=Join-Path $source 'A [1].cs'
'one' | Set-Content -LiteralPath $file
'second' | Set-Content -LiteralPath (Join-Path $source 'B.cs')
Invoke-FixtureGit $source @('add','.')
Invoke-FixtureGit $source @('commit','-q','-m','initial')
$tip=Invoke-FixtureGit $source @('rev-parse','HEAD')
Invoke-FixtureGit $fixture @('clone','-q',$source,$clone)
Invoke-FixtureGit $clone @('checkout','-q','-b','feature')
'dirty' | Set-Content -LiteralPath (Join-Path $clone 'A [1].cs')
$initialStatus=Invoke-FixtureGit $clone @('status','--porcelain')
$repository=[pscustomobject]@{id='sample';enabled=$true;url=(Invoke-FixtureGit $clone @('remote','get-url','origin'));localWorkspace=$clone}
$cfg=Get-Content (Join-Path $scripts '../config/agents.json') -Raw | ConvertFrom-Json
$cfg.repositories=@($repository)
$entry=[pscustomobject]@{status='verified';owner='fixture';sourceBindings=@(
    @{repositoryId='sample';path='A [1].cs';revision="git:$tip"},
    @{repositoryId='sample';path='B.cs';revision=$tip}
);revalidation=@{triggers=@('source-revision-changed')}}
Assert-Freshness current
$repository|Add-Member -NotePropertyName knowledgeValidationBranch -NotePropertyValue main
'other' | Set-Content -LiteralPath (Join-Path $source 'unrelated.txt')
Invoke-FixtureGit $source @('add','.')
Invoke-FixtureGit $source @('commit','-q','-m','unrelated')
$tip=Invoke-FixtureGit $source @('rev-parse','HEAD')
Assert-Freshness current
$entry.revalidation.nextReviewAtUtc='2000-01-01T00:00:00Z'
Assert-Freshness review-due
$entry.revalidation.Remove('nextReviewAtUtc')
$entry.sourceBindings[1].path='../outside'
Assert-Freshness metadata-missing
$entry.sourceBindings[1].path='B.cs'
'changed' | Set-Content -LiteralPath $file
Invoke-FixtureGit $source @('commit','-qam','changed')
Assert-Freshness stale
Invoke-FixtureGit $source @('rm','-q','B.cs')
Invoke-FixtureGit $source @('commit','-q','-m','deleted')
$ctx=New-KnowledgeSourceContext $cfg
$result=Test-KnowledgeSourceBindings $ctx $entry
if ($result.reasons -notcontains 'source-file-missing:sample/B.cs') { throw 'Deleted file was not detected.' }
$repository.knowledgeValidationBranch='missing'
Assert-Freshness unvalidated
$repository.url='https://wrong.example.invalid/project'
Assert-Freshness unvalidated
if ((Invoke-FixtureGit $clone @('status','--porcelain')) -ne $initialStatus -or
    (Invoke-FixtureGit $clone @('branch','--show-current')) -ne 'feature') { throw 'Validation changed the user checkout.' }
[pscustomobject]@{Passed=$true;OutputRoot=$fixture}
