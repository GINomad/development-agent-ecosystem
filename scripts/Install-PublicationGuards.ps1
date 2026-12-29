[CmdletBinding(SupportsShouldProcess)]
param()
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
$top=git -C $root rev-parse --show-toplevel
if($LASTEXITCODE -or [IO.Path]::GetFullPath($top) -ne [IO.Path]::GetFullPath($root)){throw 'Use the dedicated ecosystem checkout.'}
foreach($hook in 'pre-commit','commit-msg','pre-push'){
    $path=Join-Path $root ".githooks/$hook"
    if(-not (Test-Path $path -PathType Leaf)){throw "Missing $hook guard."}
}
if(-not (Get-Command node -CommandType Application -ErrorAction SilentlyContinue) -or
   -not (Test-Path -LiteralPath (Join-Path $root 'scripts/Test-PublicationContent.cjs') -PathType Leaf)){
    throw 'Node.js and the publication content check are required.'
}
$existing=git -C $root config --get core.hooksPath
if($LASTEXITCODE -notin @(0,1)){throw 'Cannot determine configured Git hooks.'}
if($existing -and $existing -ne '.githooks'){throw 'Preserving custom Git hooks. Integrate both ecosystem guards with the existing hooks before publishing.'}
if(-not $existing){
    $gitDir=git -C $root rev-parse --absolute-git-dir
    if($LASTEXITCODE){throw 'Cannot locate checkout metadata.'}
    if(@(Get-ChildItem (Join-Path $gitDir 'hooks') -File -ErrorAction SilentlyContinue|Where-Object Extension -ne '.sample').Count){throw 'Preserving existing Git hooks. Integrate the privacy checks manually.'}
    if($PSCmdlet.ShouldProcess($root,'Enable repository-local privacy checks')){
        & git -C $root config --local core.hooksPath .githooks
        if($LASTEXITCODE){throw 'Failed to enable repository hooks.'}
    }
}
$enabled=(git -C $root config --get core.hooksPath) -eq '.githooks'
[pscustomobject]@{Enabled=$enabled;Scope='ecosystem checkout'}
