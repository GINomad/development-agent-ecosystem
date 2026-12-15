[CmdletBinding()]
param([string]$OutputRoot=([IO.Path]::GetTempPath()))
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
$fixture=Join-Path $OutputRoot ('boards-'+[guid]::NewGuid().ToString('N'))
$monitor=Join-Path $root 'plugins/development-agent-ecosystem/skills/azure-pr-review-monitor/scripts'
$providers=Join-Path $fixture 'scripts/providers'
[IO.Directory]::CreateDirectory($providers) | Out-Null
Copy-Item -LiteralPath (Join-Path $root 'scripts/Get-AssignedTaskContext.ps1') -Destination $fixture
Copy-Item -LiteralPath (Join-Path $monitor 'agent_config.ps1') -Destination (Join-Path $fixture 'scripts')
Copy-Item -LiteralPath (Join-Path $monitor 'providers/azure_devops.ps1') -Destination $providers

# Load the actual context reader, configuration helpers and Azure provider in
# isolation. No real configuration, credentials or Azure executable are used.
[IO.File]::WriteAllText((Join-Path $fixture 'AgentEcosystem.psm1'),@'
function Get-EcosystemConfig { param($ConfigPath,$CodexHome)
    [pscustomobject]@{
        review=[pscustomobject]@{monitorSkillRoot=$PSScriptRoot}
        taskSources=@([pscustomobject]@{enabled=$true;id='fixture';credentialProfile='mock';organization='https://example.invalid';project='Demo';includeComments=$true})
        credentialProfiles=@([pscustomobject]@{id='mock';mode='azure-cli'})
    }
}
function Resolve-EcosystemPath { param($Value,$Config,$CodexHome) $Value }
function Write-Utf8NoBom { param($Path,$Content) [IO.File]::WriteAllText($Path,$Content) }
'@)
[IO.File]::WriteAllText((Join-Path $providers 'provider_common.ps1'),@'
function Find-AgentExecutable { param($Names,$ConfiguredPath)
    if($ConfiguredPath -or 'az' -notin $Names){throw 'Expected normal discovery for an omitted cliPath.'}
    'mock-azure'
}
function Get-ProfileEnvironment { param($Profile) @{} }
function Invoke-AgentJson { param($FilePath,$Arguments,$Environment)
    if($FilePath -ne 'mock-azure'){throw 'Unexpected Azure executable.'}
    if($Arguments[0] -eq 'boards' -and 'show' -in $Arguments){return [pscustomobject]@{id=42;rev=3;fields=[pscustomobject]@{'System.Title'='Fixture'}}}
    if($Arguments[0] -eq 'devops' -and 'comments' -in $Arguments){return [pscustomobject]@{comments=@([pscustomobject]@{id=19;text='Comment'})}}
    throw 'Unexpected Azure request.'
}
'@)
# An existing helper in the parent session must not hide a missing import.
function Get-AgentOptionalPropertyValue { throw 'Context reader did not load the monitor configuration helpers.' }
$result=& (Join-Path $fixture 'Get-AssignedTaskContext.ps1') -WorkItemId 42 -SourceId fixture -OutputPath (Join-Path $fixture 'context.json')
if($result.WorkItemCount -ne 1 -or $result.WorkItems[0].id -ne 42 -or $result.WorkItems[0].comments[0].text -ne 'Comment'){throw 'Mock work item or comment was lost.'}
[pscustomobject]@{Passed=$true}
