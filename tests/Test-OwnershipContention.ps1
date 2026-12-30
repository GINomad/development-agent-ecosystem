#Requires -Version 7.0
param([string]$OutputRoot = [IO.Path]::GetTempPath())

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$scripts = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts'
Import-Module (Join-Path $scripts 'AgentEcosystem.psm1') -Force
. (Join-Path $scripts 'TaskOwnership.ps1')
$dir = Join-Path $OutputRoot ('reader-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
[void][IO.Directory]::CreateDirectory($dir)
$file = Join-Path $dir 'task.json'
if ($null -ne (Read-Ownership $file)) { throw 'An absent optional document must return null.' }
[IO.File]::WriteAllText($file, '{"taskId":"sample","details":{"items":[1,2]}}')

# Release a real exclusive handle at the first backoff, without a timing race.
& {
    $reader = (Get-Command Read-TaskStateWithRetry).ScriptBlock.ToString()
    Set-Item Function:Read-TaskStateWithRetry ([scriptblock]::Create($reader))
    $waits = [Collections.Generic.List[int]]::new()
    $held = [IO.File]::Open($file, 'Open', 'ReadWrite', 'None')
    function Start-Sleep {
        param($Milliseconds)
        $waits.Add($Milliseconds)
        $held.Dispose()
    }
    try { $value = Read-Ownership $file } finally { $held.Dispose() }
    if ($waits.Count -ne 1 -or $value -isnot [Collections.IDictionary] -or
        $value.details -isnot [Collections.IDictionary] -or $value.details.items.Count -ne 2) {
        throw 'A transient sharing conflict must preserve the complete dictionary.'
    }
}
$held = [IO.File]::Open($file, 'Open', 'ReadWrite', 'None')
try {
    try { $null = Read-Ownership $file; throw 'A locked document was treated as absent.' }
    catch [IO.IOException] { }
} finally { $held.Dispose() }
if ((Read-Ownership $file).taskId -ne 'sample') { throw 'The state changed while reading.' }
foreach ($bad in '{', '[]', 'null', '') {
    [IO.File]::WriteAllText($file, $bad)
    $invalid = $false
    try { $null = Read-Ownership $file } catch { $invalid = $true }
    if (!$invalid) { throw 'Invalid state was silently discarded.' }
}
[pscustomobject]@{Status='passed';Checks=8}
