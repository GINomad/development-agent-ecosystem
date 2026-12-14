[CmdletBinding()]
param([switch]$Child,[string]$Target,[string]$OutputRoot)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
$ecosystemModule=Import-Module (Join-Path $root 'scripts\AgentEcosystem.psm1') -Force -PassThru
if($Child){
    if([string]::IsNullOrWhiteSpace($Target)){throw 'Child target is required.'}
    $unicodeName='unicode-'+[char]0x03bb+'.txt';$file=Join-Path $Target $unicodeName;$atomic=Join-Path $Target 'atomic.json'
    if([IO.Path]::GetFullPath($file).Length-ge248){throw 'Child target is not a short-path fixture.'}
    $content='short Unicode '+[char]0x03bb
    Write-Utf8NoBom -Path $file -Content $content
    if([IO.File]::ReadAllText($file)-ne$content){throw 'Unicode write readback changed content.'}
    Write-Utf8NoBomAtomic -Path $atomic -Content '{"step":1}'
    Write-Utf8NoBomAtomic -Path $atomic -Content '{"step":2}'
    if([IO.File]::ReadAllText($atomic)-ne'{"step":2}'){throw 'Atomic replacement did not retain second content.'}
    $hash=Get-EcosystemFileSha256 -Path $file
    $algorithm=[Security.Cryptography.SHA256]::Create();$stream=[IO.File]::OpenRead($file);try{$independent=([BitConverter]::ToString($algorithm.ComputeHash($stream))).Replace('-','').ToLowerInvariant()}finally{$stream.Dispose();$algorithm.Dispose()}
    if($hash-ne$independent){throw 'Shared SHA-256 differs from independent file hash.'}
    Write-Output 'io-child-ok';return
}
function Assert-That {param([bool]$Condition,[string]$Message);if(-not$Condition){throw $Message}}
if([Environment]::OSVersion.Platform-ne[PlatformID]::Win32NT){Write-Output ([pscustomobject]@{Passed=$true;Skipped=$true;Checks=@('Windows-only path conversion')});return}
function Convert-ForTest([string]$Path){& $ecosystemModule {param($p) ConvertTo-EcosystemIoPath -Path $p} $Path}
function Get-LegacyExtendedMapping([string]$Path){$full=[IO.Path]::GetFullPath($Path);if($full.StartsWith('\\',[StringComparison]::Ordinal)){return '\\?\UNC\'+$full.Substring(2)};return '\\?\'+$full}
function Assert-LegacySpecial([string]$Path,[string]$Label){Assert-That ((Convert-ForTest $Path)-eq(Get-LegacyExtendedMapping $Path)) "$Label did not retain exact legacy mapping."}
function New-ExactPath([string]$Prefix,[int]$Length,[string]$Character){$Prefix+($Character*($Length-$Prefix.Length))}
$collision=New-Module -Name AgentEcosystem -ScriptBlock {function ConvertTo-EcosystemIoPath {param([string]$Path)'collision-module'};Export-ModuleMember -Function ConvertTo-EcosystemIoPath}
Import-Module $collision -Force
try {
    Assert-That (@(Get-Module -Name AgentEcosystem).Count -ge 2) 'Duplicate AgentEcosystem module fixture was not loaded.'
    Assert-That ((Convert-ForTest 'C:\collision-check') -eq [IO.Path]::GetFullPath('C:\collision-check')) 'Captured canonical module was replaced by same-name module.'
}
finally {
    Remove-Module $collision -Force -ErrorAction SilentlyContinue
    Import-Module (Join-Path $root 'scripts\AgentEcosystem.psm1') -Force
}
$short=New-ExactPath 'C:\' 247 'a';$boundary=New-ExactPath 'C:\' 248 'b';$long=('C:\'+('c'*300))
$uncPrefix='\\server\share\';$shortUnc=New-ExactPath $uncPrefix 247 'd';$boundaryUnc=New-ExactPath $uncPrefix 248 'e'
Assert-That ((Convert-ForTest $short)-eq[IO.Path]::GetFullPath($short)) '247-character local path was extended.'
Assert-That ((Convert-ForTest $boundary)-like'\\?\C:\*') '248-character local path was not extended.'
Assert-That ((Convert-ForTest $long)-like'\\?\C:\*') 'Long local path was not extended.'
Assert-That ((Convert-ForTest $shortUnc)-eq[IO.Path]::GetFullPath($shortUnc)) '247-character UNC path was extended.'
Assert-That ((Convert-ForTest $boundaryUnc)-like'\\?\UNC\server\share\*') '248-character UNC path was not extended.'
$explicit='\\?\C:\explicit\path';Assert-That ((Convert-ForTest $explicit)-eq$explicit) 'Explicit extended path changed.'
Assert-LegacySpecial 'C:\safe\trailing.\file.txt' 'Trailing-dot component'
Assert-LegacySpecial 'C:\safe\trailing \file.txt' 'Trailing-space component'
Assert-LegacySpecial 'C:/safe/trailing./file.txt' 'Forward-slash trailing-dot component'
Assert-LegacySpecial 'C:/safe/trailing /file.txt' 'Forward-slash trailing-space component'
Assert-LegacySpecial 'C:\safe\NUL.txt' 'Reserved NUL component'
Assert-LegacySpecial 'C:\safe\COM1' 'Reserved COM1 component'
Assert-LegacySpecial 'C:\safe\CONIN$' 'Reserved CONIN$ component'
Assert-LegacySpecial 'C:\safe\CONOUT$' 'Reserved CONOUT$ component'
if([string]::IsNullOrWhiteSpace($OutputRoot)){$OutputRoot=Join-Path ([IO.Path]::GetTempPath()) 'ecosystem-io-validation'}
$fixture=Join-Path $OutputRoot ('ecosystem-io-'+[guid]::NewGuid().ToString('N'))
try {
    [IO.Directory]::CreateDirectory($fixture)|Out-Null
    if([IO.Path]::GetFullPath((Join-Path $fixture ('unicode-'+[char]0x03bb+'.txt'))).Length-ge248){throw 'OutputRoot does not leave a short-path fixture.'}
    $hosts=@((Get-Command powershell.exe -ErrorAction Stop).Source,(Get-Command pwsh -ErrorAction Stop).Source)|Select-Object -Unique
    foreach($hostPath in $hosts){
        $scriptPath=Join-Path $PSScriptRoot 'Test-EcosystemIoPath.ps1';$arguments='-NoProfile -ExecutionPolicy Bypass -File "'+$scriptPath+'" -Child -Target "'+$fixture+'"'
        $p=Start-Process -FilePath $hostPath -ArgumentList $arguments -PassThru -WindowStyle Hidden -RedirectStandardOutput (Join-Path $fixture ([IO.Path]::GetFileName($hostPath)+'.out')) -RedirectStandardError (Join-Path $fixture ([IO.Path]::GetFileName($hostPath)+'.err'))
        try{if(-not$p.WaitForExit(30000)){$p.Kill();$p.WaitForExit();throw "IO child did not finish: $hostPath"};if($p.ExitCode-ne0){$detail=(Get-Content -LiteralPath (Join-Path $fixture ([IO.Path]::GetFileName($hostPath)+'.err')) -Raw -ErrorAction SilentlyContinue);throw "IO child failed: $hostPath $detail"}}finally{$p.Dispose()}
    }
    [pscustomobject]@{Passed=$true;Checks=@('captured module survives same-name collision','247/248 local boundary','247/248 UNC boundary','explicit extended preservation','exact legacy mapping for slash-normalized special paths and DOS console devices','PS5 short Unicode write atomic hash','pwsh short Unicode write atomic hash')}
} finally {
    if(Test-Path -LiteralPath $fixture){$base=[IO.Path]::GetFullPath($OutputRoot).TrimEnd([IO.Path]::DirectorySeparatorChar);$target=[IO.Path]::GetFullPath($fixture);if([IO.Path]::GetDirectoryName($target)-eq$base-and[IO.Path]::GetFileName($target)-like'ecosystem-io-*'){Remove-Item -LiteralPath $target -Recurse -Force}else{throw 'Refusing fixture cleanup outside generated output root.'}}
}
