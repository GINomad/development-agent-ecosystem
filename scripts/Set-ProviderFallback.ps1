#Requires -Version 7.4
[CmdletBinding(SupportsShouldProcess,DefaultParameterSetName='Read')]
param(
    [string]$ConfigPath=(Join-Path $PSScriptRoot '../config/agents.local.json'),
    [Parameter(Mandatory,ParameterSetName='Enable')]
    [ValidateSet('codex','claude','copilot','adapter')][string]$Provider,
    [Parameter(ParameterSetName='Enable')]
    [ValidatePattern('^[a-zA-Z0-9][a-zA-Z0-9_.:/@+-]{0,159}$')][string]$Model,
    [Parameter(Mandatory,ParameterSetName='Disable')][switch]$Disable
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module (Join-Path $PSScriptRoot 'AgentEcosystem.psm1') -Force
$file=Get-Item -LiteralPath $ConfigPath -Force
if($file.PSIsContainer -or $file.Name -notmatch '\.local\.json$' -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint)){
    throw 'Select the existing private *.local.json profile. The shared template cannot be modified.'
}
$original=[IO.File]::ReadAllText($file.FullName)
$jsonOptions=@{Depth=100}
if((Get-Command ConvertFrom-Json).Parameters.ContainsKey('DateKind')){$jsonOptions.DateKind='String'}
$config=$original|ConvertFrom-Json @jsonOptions
$routing=$config.providerRouting
$policy=$routing.limitFallback
$drivers=$routing.providers
$written=$false
if($Provider){
    $Provider=$Provider.ToLowerInvariant()
    if(-not $drivers.PSObject.Properties[$Provider]){
        if($Provider -eq 'adapter'){throw 'Configure and verify a local driver in the private profile before enabling it.'}
        if(-not $Model -or $Model -eq 'choose-at-setup'){throw 'Confirm a model ID to add this new fallback runner.'}
        $catalog=Get-Content (Join-Path $PSScriptRoot '../config/agents.json') -Raw|ConvertFrom-Json -Depth 100
        $preset=$catalog.providerRouting.providers.$Provider
        foreach($tier in $preset.models.PSObject.Properties){$tier.Value.model=$Model}
        $drivers|Add-Member -NotePropertyName $Provider -NotePropertyValue $preset
    }elseif($Model){
        throw 'Omit -Model for a configured runner. Its existing tier assignments will be preserved.'
    }
    $policy.provider=$Provider
    $policy.enabled=$true
    $null=& (Join-Path $PSScriptRoot 'Test-RunnerConfiguration.ps1') -Config $config
}elseif($Disable){
    # Keep the existing driver and tier assignments for manual switches.
    $policy.enabled=$false
}
if($Provider -or $Disable){
    $serialized=($config|ConvertTo-Json -Depth 100)+[Environment]::NewLine
    if(-not (Test-Json -Json $serialized -SchemaFile (Join-Path $PSScriptRoot '../config/schemas/agents.schema.json'))){
        throw 'Invalid private profile. No changes were saved.'
    }
    if($PSCmdlet.ShouldProcess($file.FullName,'Update the automatic provider switch for workflow usage limits')){
        if([IO.File]::ReadAllText($file.FullName) -cne $original){throw 'Profile changed during setup. Read it again.'}
        Write-Utf8NoBomAtomic -Path $file.FullName -Content $serialized
        $saved=([IO.File]::ReadAllText($file.FullName)|ConvertFrom-Json @jsonOptions).providerRouting.limitFallback
        if($saved.provider -ne $policy.provider -or $saved.enabled -ne $policy.enabled){throw 'Fallback readback failed.'}
        $written=$true
    }
}
[pscustomobject]@{
    Enabled=[bool]$policy.enabled
    Provider=if($policy.enabled){$policy.provider}else{$null}
    Configured=@($drivers.PSObject.Properties.Name)
    Written=$written
}
