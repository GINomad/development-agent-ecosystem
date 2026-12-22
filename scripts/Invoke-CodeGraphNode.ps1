param([Parameter(Mandatory)][string]$InputJson,[int]$TimeoutMs=100000)
$ErrorActionPreference = 'Stop'
$node = (Get-Command node -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
$start = [Diagnostics.ProcessStartInfo]::new()
$start.FileName = $node
$start.WorkingDirectory = $PSScriptRoot
$start.Arguments = '"' + (Join-Path $PSScriptRoot 'RepositoryCodeGraph.cjs') + '"'
$start.UseShellExecute = $false
$start.CreateNoWindow = $true
$start.RedirectStandardInput = $true
$start.RedirectStandardOutput = $true
$start.RedirectStandardError = $true
$start.StandardOutputEncoding = [Text.UTF8Encoding]::new($false)
foreach ($key in @($start.EnvironmentVariables.Keys)) {
    if ($key -match '^(GIT_|NODE_OPTIONS$)') { $start.EnvironmentVariables.Remove($key) }
}
$start.EnvironmentVariables['GIT_NO_LAZY_FETCH']='1'
$start.EnvironmentVariables['GIT_OPTIONAL_LOCKS']='0'
$start.EnvironmentVariables['GIT_TERMINAL_PROMPT']='0'
$process = [Diagnostics.Process]::Start($start)
try {
    $output = $process.StandardOutput.ReadToEndAsync()
    $errors = $process.StandardError.ReadToEndAsync()
    $bytes = [Text.Encoding]::UTF8.GetBytes($inputJson)
    $process.StandardInput.BaseStream.Write($bytes,0,$bytes.Length)
    $process.StandardInput.Close()
    if (-not $process.WaitForExit($TimeoutMs)) { $process.Kill(); throw 'Code graph exceeded the local time budget.' }
    if ($process.ExitCode -ne 0) { throw "Code graph failed. $($errors.Result)" }
    $result = $output.Result | ConvertFrom-Json
} finally { $process.Dispose() }
$result
