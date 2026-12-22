# Validate the complete task scope before reading source, even for a single-repo query.
function Assert-TaskCodeGraphScope {
    param($Config, [string]$TaskRoot, [object[]]$Workspaces, [string]$RunId, [string]$LeaseId, [string]$CodexHome)
    $task = Get-Content -LiteralPath (Join-Path $TaskRoot 'task.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $project = @($Config.projects | Where-Object { $_.enabled -and $_.id -ceq $task.projectId })
    $allowed = @(if ($task.PSObject.Properties['repositoryIds']) { $task.repositoryIds } else { $task.repositoryId })
    if ($task.taskId -cne (Split-Path -Leaf $TaskRoot) -or $project.Count -ne 1 -or !$allowed.Count -or !$Workspaces.Count) {
        throw 'Missing or ambiguous code graph project binding.'
    }
    foreach ($id in $allowed) {
        if ($id -cnotin $project[0].repositoryIds -or !@($Config.repositories | Where-Object { $_.enabled -and $_.id -ceq $id }).Count) {
            throw 'Cross-project or disabled code graph repository.'
        }
    }
    $base = Resolve-EcosystemPath -Value $Config.workflow.workspaceScheduling.workspaceRoot -Config $Config -CodexHome $CodexHome
    foreach ($ws in $Workspaces) {
        $id = $ws.RepositoryId
        if ($id -cnotin $allowed -or $ws.ManifestPath -ne (Join-Path $TaskRoot "workspaces/$id.json")) {
            throw 'Code graph repository is outside this task.'
        }
        $manifest = Get-Content -LiteralPath $ws.ManifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $expected = (Get-TaskWorkspaceLayout -WorkspaceRoot $base -TaskId $task.taskId -RepositoryId $id -RunId $RunId).ClonePath
        if ($ws.Path -ne $expected -and $ws.Path -notmatch ('^'+[regex]::Escape($expected)+'-recovery-[a-zA-Z0-9._-]+$')) {
            throw 'Code graph clone belongs to a different task or repository.'
        }
        if ($manifest.lifecycle -ne 'active' -or $manifest.runId -cne $RunId -or $manifest.leaseId -cne $LeaseId -or
            $manifest.taskId -cne $task.taskId -or $manifest.repositoryId -cne $id -or
            [IO.Path]::GetFullPath($manifest.clonePath) -ne $ws.Path -or $manifest.baseSha -ne $ws.BaseSha) {
            throw 'Code graph requires the active task run and workspace lease.'
        }
        foreach ($dir in @((Split-Path -Parent $ws.Path),$ws.Path,(Join-Path $ws.Path '.git'))) {
            if ((Get-Item -LiteralPath $dir -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Unexpected linked graph workspace.' }
        }
        $configured = @($Config.repositories | Where-Object id -CEQ $id)[0].url
        $origin = [string](& git -C $ws.Path remote get-url origin 2>$null)
        if ($LASTEXITCODE -ne 0 -or !$origin -or $origin -cne $manifest.canonicalOrigin -or
            (Get-SetupRemoteIdentity $origin.Replace('\','/')) -cne (Get-SetupRemoteIdentity $configured.Replace('\','/'))) {
            throw 'Code graph repository origin mismatch.'
        }
    }
    return [string]$task.projectId
}
