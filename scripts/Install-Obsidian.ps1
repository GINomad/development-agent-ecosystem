#Requires -Version 7.0
[CmdletBinding()]
param([string]$ConfigPath=(Join-Path $PSScriptRoot '../config/agents.json'),[string]$CodexHome)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
Import-Module (Join-Path $PSScriptRoot 'AgentEcosystem.psm1') -Force
$instance=Get-EcosystemConfig -ConfigPath $ConfigPath -CodexHome $CodexHome
if($instance.knowledge.storageMode -eq 'folders'){throw 'This instance uses local folders. No Obsidian application is required.'}
function Find-Obsidian {
    foreach($path in @("$env:LOCALAPPDATA\Programs\Obsidian\Obsidian.exe","$env:LOCALAPPDATA\Obsidian\Obsidian.exe","$env:ProgramFiles\Obsidian\Obsidian.exe")){
        if(Test-Path -LiteralPath $path -PathType Leaf){return $path}
    }
}
$exe=Find-Obsidian
if(-not $exe){
    $manager=(Get-Command winget.exe -ErrorAction Stop).Source
    & $manager install --exact --id Obsidian.Obsidian --source winget --silent --scope user --disable-interactivity --accept-source-agreements --accept-package-agreements | Out-Host
    $code=$LASTEXITCODE
    $exe=Find-Obsidian
    if(-not $exe){throw "Obsidian installation failed ($code). Check WinGet availability and the current user installation path."}
}
$export=& (Join-Path $PSScriptRoot 'Export-ObsidianVault.ps1') -ConfigPath $ConfigPath -CodexHome $CodexHome -IfChanged
$root=Split-Path -Parent $export.Vault
[IO.File]::WriteAllText((Join-Path $root 'enabled.json'),(@{enabled=$true;vault=$export.Vault} | ConvertTo-Json))
# Only seed a new profile. Never rewrite an existing vault list or a running user's settings.
$settingsPath=Join-Path $env:APPDATA 'obsidian/obsidian.json'
$registered=$false
if(-not (Test-Path -LiteralPath $settingsPath) -and -not (Get-Process -Name Obsidian -ErrorAction SilentlyContinue)){
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $settingsPath))
    $id=[guid]::NewGuid().ToString('N').Substring(0,16)
    $registry=@{vaults=@{$id=@{path=$export.Vault;ts=[DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds();open=$true}}}
    $temp="$settingsPath.$id.tmp"
    [IO.File]::WriteAllText($temp,($registry|ConvertTo-Json -Depth 5))
    [IO.File]::Move($temp,$settingsPath)
}
if(Test-Path -LiteralPath $settingsPath){
    try{
        $settings=Get-Content -LiteralPath $settingsPath -Raw | ConvertFrom-Json
        $registered=@($settings.vaults.PSObject.Properties | Where-Object { $_.Value.path -eq $export.Vault }).Count -gt 0
    }catch{ Write-Warning 'Cannot inspect the existing Obsidian profile. Its settings were preserved.' }
}
if(-not $registered){ Write-Warning "Open folder as vault in Obsidian: $($export.Vault)" }
[pscustomobject]@{Installed=$true;Registered=$registered;Executable=$exe;Version=(Get-Item -LiteralPath $exe).VersionInfo.ProductVersion;Vault=$export.Vault;Export=$export.Status}
