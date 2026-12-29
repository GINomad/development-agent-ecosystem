#Requires -Version 7.0
[CmdletBinding(SupportsShouldProcess)]
param([string]$ConfigPath=(Join-Path $PSScriptRoot '../config/agents.json'),[string]$CodexHome)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module (Join-Path $PSScriptRoot 'AgentEcosystem.psm1') -Force
$file=Join-Path (Get-DefaultCodexHome -Override $CodexHome) 'AGENTS.md'
$resolved=Resolve-EcosystemConfigPath $ConfigPath
$escapedConfig=$resolved.Replace("'","''")
$scriptRoot=$PSScriptRoot.Replace("'","''")
$homeArg=if($CodexHome){" -CodexHome '"+(Get-DefaultCodexHome -Override $CodexHome).Replace("'","''")+"'"}else{''}
$begin='<!-- development-agent-ecosystem:routing:start -->'
$end='<!-- development-agent-ecosystem:routing:end -->'
$block=@(
    $begin
    [IO.File]::ReadAllText((Join-Path $PSScriptRoot '../prompts/chat-routing.md')).Trim()
    'Allow setup without projects. Leave an empty installation idle after diagnostics. On the first request for real work with no configured project, follow the setup guide to connect the requested project before starting a workflow. Never dispatch work to examples.'
    'When installing or initializing a project collect its display name and Git URLs. Ask which PRs to monitor, the reviewer login and the CI/CD provider and pipeline URLs for each repository, or accept an explicit opt-out. Follow the repository setup prompt linked below. Do not copy delivery permissions from another project.'
    ("    Setup instructions: "+(Join-Path (Split-Path -Parent $PSScriptRoot) 'SETUP_WITH_LLM.md'))
    ("    Task control guide: "+(Join-Path (Split-Path -Parent $PSScriptRoot) 'docs/task-control.md'))
    ("    & '$scriptRoot/Invoke-TaskControl.ps1' -ConfigPath '$escapedConfig'$homeArg -Request " + '$request')
    $end
) -join [Environment]::NewLine
$original=''
if(Test-Path -LiteralPath $file){
    if((Get-Item -LiteralPath $file -Force).Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'Linked instruction file.'}
    $original=[IO.File]::ReadAllText($file)
}
$start=$original.IndexOf($begin,[StringComparison]::Ordinal)
$last=$original.IndexOf($end,[StringComparison]::Ordinal)
if($start -lt 0 -and $last -lt 0){
    $updated=$original+$(if($original){[Environment]::NewLine+[Environment]::NewLine})+$block+[Environment]::NewLine
}elseif($start -ge 0 -and $last -gt $start -and $start -eq $original.LastIndexOf($begin,[StringComparison]::Ordinal) -and $last -eq $original.LastIndexOf($end,[StringComparison]::Ordinal)){
    $updated=$original.Substring(0,$start)+$block+$original.Substring($last+$end.Length)
}else{throw 'Ambiguous routing block in operator instructions.'}
if($updated -cne $original -and $PSCmdlet.ShouldProcess($file,'Update only task routing instructions')){
    if((Test-Path -LiteralPath $file) -and [IO.File]::ReadAllText($file) -cne $original){throw 'Instructions changed.'}
    Write-Utf8NoBomAtomic -Path $file -Content $updated
}
[pscustomobject]@{Current=($updated -ceq $original);Path=$file}
