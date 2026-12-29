#Requires -Version 7.0
[CmdletBinding()]
param([string]$ConfigPath=(Join-Path $PSScriptRoot '../config/agents.json'),[string]$CodexHome,[switch]$DueOnly)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module (Join-Path $PSScriptRoot 'AgentEcosystem.psm1') -Force
$config=Get-EcosystemConfig -ConfigPath $ConfigPath -CodexHome $CodexHome
$state=Get-EcosystemStateRoot -Config $config -CodexHome $CodexHome
$policy=$config.knowledge.wiki
# Recover a missed Friday report on the next logged-in due check.
$weeklyFailure=$null
if($DueOnly -and $config.knowledge.weeklyReport.enabled){
    try { & (Join-Path $PSScriptRoot 'New-WeeklyKnowledgeReport.ps1') -DueOnly -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null }
    catch { $weeklyFailure=$_.Exception.Message }
}
$executionState=$false
$priorPath=$env:PATH
try {
    if($policy.PSObject.Properties['useElevatedFallback'] -and $policy.useElevatedFallback){
        # Reuse only the original local operator approval and signed runtime.
        $approvalRoot=Join-Path $state 'wiki/runtime-probes/approved'
        $proof=Get-Content -LiteralPath (Join-Path $approvalRoot 'wiki-host-compatible-runtime-probe.json') -Raw | ConvertFrom-Json
        $consent=Get-Content -LiteralPath (Join-Path $approvalRoot 'wiki-elevated-fallback-consent.json') -Raw | ConvertFrom-Json
        if(-not $consent.Approved -or $consent.Scope -ne 'Wiki Curator only' -or -not $proof.Passed -or $proof.ExecutionProfile -ne 'host-compatible' -or
           $proof.SandboxMode -ne 'danger-full-access' -or -not $proof.SyntheticReadWriteVerified -or $proof.CoordinatorElevated -or
           $policy.sandboxPowerShellExecutable -ne $proof.ShellExecutable -or (Get-FileHash -LiteralPath $proof.ShellExecutable).Hash -ne $proof.ShellSha256){
            throw 'The Wiki-only approved host and its local verification do not match.'
        }
        $principal=[Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
        if($principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)){throw 'Wiki must run as an unprivileged user.'}
        $package=Get-AppxPackage -Name OpenAI.Codex | Where-Object PackageFamilyName -eq 'OpenAI.Codex_2p2nqsd0c76g0' | Sort-Object Version -Descending | Select-Object -First 1
        $cli=Join-Path $package.InstallLocation 'app/resources/codex.exe'
        $signature=Get-AuthenticodeSignature -LiteralPath $cli
        if($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch 'O="OpenAI OpCo, LLC"'){throw 'Unverified Codex runtime.'}
        $env:PATH=(Split-Path $cli -Parent)+';'+$env:PATH
        if((Resolve-CodexCliPath) -ne $cli){throw 'Unexpected Codex binary.'}
        if(-not ('WikiRuntime.NativePower' -as [type])){
            Add-Type -Namespace WikiRuntime -Name NativePower -MemberDefinition '[System.Runtime.InteropServices.DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint flags);'
        }
        $executionState=[WikiRuntime.NativePower]::SetThreadExecutionState([uint32]2147483649) -ne 0
    }
    if($policy.enabled){
        # Recheck repository tips and due dates daily even without a new task.
        $index=Get-Item -LiteralPath (Join-Path $state 'knowledge-catalog/index.json') -ErrorAction SilentlyContinue
        if($index -and $index.LastWriteTimeUtc -gt [datetime]::UtcNow.AddDays(-1)){
            & (Join-Path $PSScriptRoot 'Export-ObsidianVault.ps1') -Config $config -CodexHome $CodexHome -IfChanged | Out-Null
        }else{
            & (Join-Path $PSScriptRoot 'Update-KnowledgeCatalog.ps1') -ConfigPath $ConfigPath -CodexHome $CodexHome | Out-Null
        }
    }
    $result=& (Join-Path $PSScriptRoot 'Invoke-WikiCurator.ps1') -DueOnly:$DueOnly -ConfigPath $ConfigPath -CodexHome $CodexHome
    if($result.status -notin @('succeeded','already-ran','already-running','disabled')){throw "Wiki requires attention ($($result.status))."}
    if($weeklyFailure){throw "Weekly report failed. $weeklyFailure"}
    $result
} finally {
    $env:PATH=$priorPath
    if($executionState){[void][WikiRuntime.NativePower]::SetThreadExecutionState([uint32]2147483648)}
}
