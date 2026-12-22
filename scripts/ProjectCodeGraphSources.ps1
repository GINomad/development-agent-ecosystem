# The host chooses each sibling from the task project. Never grant a worktree
# or follow a submodule, agent-supplied path, URL, branch or task manifest.
function Get-ProjectGraphPeers {
    param($Config,[string]$ProjectId,[string[]]$Assigned,[string]$CodexHome)
    $project = @($Config.projects | Where-Object { $_.enabled -and $_.id -ceq $ProjectId })
    if ($project.Count -ne 1 -or !$Assigned.Count -or @($Assigned | Where-Object { $_ -cnotin $project[0].repositoryIds }).Count) {
        throw 'Missing or mixed project graph scope.'
    }
    foreach ($id in @($project[0].repositoryIds | Select-Object -Unique)) {
        if ($id -cin $Assigned) { continue }
        $repo = @($Config.repositories | Where-Object { $_.enabled -and $_.id -ceq $id })
        if (!$repo.Count) { continue }
        if ($repo.Count -ne 1 -or $id -cnotmatch '^[a-z0-9][a-z0-9-]*$') { throw 'Ambiguous project repository.' }
        $repo = $repo[0]
        try {
            $source = if ($repo.PSObject.Properties['workspaceCloneSource'] -and $repo.workspaceCloneSource) { $repo.workspaceCloneSource } else { $repo.localWorkspace }
            $root = Resolve-EcosystemPath -Value $source -Config $Config -CodexHome $CodexHome
            $dir = Join-Path $root '.git'
            foreach ($path in @($root,$dir)) {
                $item = Get-Item -Force -LiteralPath $path -ErrorAction Stop
                if (!$item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Not an independent Git object store.' }
            }
            $local = $repo.provider -eq 'local-git'
            if ($local -and [IO.Path]::GetFullPath($repo.url) -ne $root) { throw 'Unexpected local repository.' }
            $branch = if ($repo.PSObject.Properties['baseBranch'] -and $repo.baseBranch) { $repo.baseBranch } else { $Config.runtime.defaultBaseBranch }
            if ($branch -notmatch '^[a-zA-Z0-9_][a-zA-Z0-9_./-]*$' -or $branch.Contains('..')) { throw 'Invalid project base branch.' }
            $ref = if ($local) { "refs/heads/$branch" } else { "refs/remotes/origin/$branch" }
            $entry = [ordered]@{repositoryId=$id;gitDir=$dir;ref=$ref}
            if (!$local) {
                $url = [string](& git "--git-dir=$dir" remote get-url origin 2>$null)
                if ($LASTEXITCODE -or !$url -or (Get-SetupRemoteIdentity $url) -cne (Get-SetupRemoteIdentity $repo.url)) { throw 'Unexpected origin.' }
            }
            $sha = [string](& git --no-replace-objects "--git-dir=$dir" rev-parse --verify --quiet "$ref^{commit}" 2>$null)
            if ($LASTEXITCODE -or $sha -cnotmatch '^([a-f0-9]{40}|[a-f0-9]{64})$') { throw 'Base ref unavailable.' }
            $entry.revision = $sha
            [pscustomobject]$entry
        } catch {
            [pscustomobject]@{repositoryId=$id;status='unavailable'}
        }
    }
}
