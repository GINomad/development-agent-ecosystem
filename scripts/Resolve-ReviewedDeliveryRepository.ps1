[CmdletBinding()]
param(
    [Parameter(Mandatory)] $Task,
    [Parameter(Mandatory)] $Review,
    [Parameter(Mandatory)] $Config,
    [Parameter(Mandatory)][string] $ConfigPath,
    [string] $CodexHome,
    [switch] $ConfirmRemote
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$scopes = @($Review.reviewScope.repositories)
if ($scopes.Count -eq 1) { return [string]$scopes[0].repositoryId }
if (-not $Task.PSObject.Properties['repositoryId']) { return '' }
$primary = [string]$Task.repositoryId
$ids = @($scopes | ForEach-Object { [string]$_.repositoryId })
if (-not $primary -or $primary -notin $ids -or @($ids | Select-Object -Unique).Count -ne $ids.Count) { return '' }

function Read-CompanionGit {
    param([string[]] $Arguments)
    $result = @(& git --no-replace-objects -C $workspace.Path @Arguments 2>$null)
    if ($LASTEXITCODE -ne 0) { throw 'Companion Git proof unavailable.' }
    return $result
}

foreach ($scope in $scopes) {
    $id = [string]$scope.repositoryId
    if ([string]::IsNullOrWhiteSpace($id)) { return '' }
    $paths = @($scope.changedFiles)
    if ($id -eq $primary) {
        if (-not $paths.Count) { return '' }
        continue
    }
    $base = [string]$scope.baseRevision
    $target = [string]$scope.targetRevision
    if (-not $paths.Count -and $base -eq $target) { continue }
    # Keep cumulative review evidence intact. Exclude a changed companion only
    # when its complete reviewed tree was integrated into its own default branch.
    if (-not $paths.Count -or $base -notmatch '^[a-f0-9]{40}$' -or $target -notmatch '^[a-f0-9]{40}$' -or $id -notmatch '^[a-z0-9._-]+$') { return '' }
    try {
        $repository = @($Config.repositories | Where-Object { $_.id -eq $id -and $_.enabled })
        if ($repository.Count -ne 1) { return '' }
        $workspace = & (Join-Path $PSScriptRoot 'Resolve-TaskWorkspace.ps1') -TaskId $Task.taskId -RepositoryId $id -AllowReleased -ConfigPath $ConfigPath -CodexHome $CodexHome
        $manifest = Get-Content -LiteralPath $workspace.ManifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $branch = [string]$manifest.baseBranch
        if (-not $branch -or $workspace.BaseSha -ne $base -or -not $workspace.CanonicalOrigin -or
            $workspace.CanonicalOrigin -cne $repository[0].url -or (Read-CompanionGit @('remote','get-url','origin')) -cne $workspace.CanonicalOrigin -or
            (Read-CompanionGit @('symbolic-ref','refs/remotes/origin/HEAD')) -cne "refs/remotes/origin/$branch" -or
            (Read-CompanionGit @('rev-parse','HEAD')) -ne $target -or @(Read-CompanionGit @('status','--porcelain=v1','--untracked-files=all')).Count) { return '' }
        $tip = Read-CompanionGit @('rev-parse','--verify',"refs/remotes/origin/$branch^{commit}")
        Read-CompanionGit @('merge-base','--is-ancestor',$base,$target)
        Read-CompanionGit @('merge-base','--is-ancestor',$target,$tip)
        if ((Read-CompanionGit @('rev-parse',"$target^{tree}")) -ne (Read-CompanionGit @('rev-parse',"$tip^{tree}"))) { return '' }
        $actualPaths = @(Read-CompanionGit @('-c','core.quotepath=false','diff','--name-only','--no-renames',$base,$target,'--'))
        if ($actualPaths.Count -ne $paths.Count -or @(Compare-Object -ReferenceObject $actualPaths -DifferenceObject $paths -CaseSensitive).Count) { return '' }
        if ($ConfirmRemote) {
            $remoteTip = Read-CompanionGit @('ls-remote','--exit-code','origin',"refs/heads/$branch")
            if ($remoteTip -cne ($tip + [char]9 + "refs/heads/$branch")) { return '' }
        }
    }
    catch { Write-Verbose "Could not prove integration of companion '$id': $($_.Exception.Message)"; return '' }
}
return $primary
