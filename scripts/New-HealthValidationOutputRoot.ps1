[CmdletBinding()]
param(
    [string] $BaseRoot = (Join-Path ([IO.Path]::GetTempPath()) 'dae')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# The review-verification fixture adds 173 characters below this root.  Keep a
# margin below the legacy Windows 260-character limit while retaining a unique
# root for concurrent health checks.
$resolvedBaseRoot = [IO.Path]::GetFullPath($BaseRoot).TrimEnd('\','/')
$validationRoot = Join-Path $resolvedBaseRoot ('hv-' + [guid]::NewGuid().ToString('N').Substring(0, 12))
if ($validationRoot.Length + 173 -ge 260) {
    throw "Health validation root is too long for nested review-history artifacts (length=$($validationRoot.Length); maximum=86): $validationRoot"
}

$validationRoot
