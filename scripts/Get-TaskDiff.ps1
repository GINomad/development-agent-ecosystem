[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9._-]+$')][string] $TaskId,
    [string] $RepositoryId,
    [string] $FilePath,
    [switch] $IndexOnly,
    [switch] $SnapshotPatches,
    [ValidateSet('reviewed-commit','all-task-changes')][string] $Scope = 'all-task-changes',
    [string] $ConfigPath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'config\agents.json'),
    [string] $CodexHome
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'AgentEcosystem.psm1') -Force
$config = Get-EcosystemConfig -ConfigPath $ConfigPath -CodexHome $CodexHome
$taskRoot = Join-Path (Get-EcosystemStateRoot -Config $config -CodexHome $CodexHome) "tasks\$TaskId"
$taskPath = Join-Path $taskRoot 'task.json'
if (-not (Test-Path -LiteralPath $taskPath -PathType Leaf)) { throw "Task '$TaskId' was not found." }
$task = Get-Content -LiteralPath $taskPath -Raw -Encoding UTF8 | ConvertFrom-Json
$taskRepositoryIds = @(if ($task.PSObject.Properties['repositoryIds']) {
    @($task.repositoryIds | ForEach-Object { [string]$_ })
}
elseif ($task.PSObject.Properties['repositoryId'] -and $task.repositoryId) {
    @([string]$task.repositoryId)
}
else { @() })
if (-not $taskRepositoryIds.Count) { throw "Task '$TaskId' does not persist a repository scope." }
if ($RepositoryId -and $RepositoryId -notin $taskRepositoryIds) { throw "Repository '$RepositoryId' is not part of task '$TaskId'." }
# Some dashboard tasks bind a repository that exists only in their task-specific configuration.
$enabledIds = @($config.repositories | Where-Object enabled | ForEach-Object id)
if (@($taskRepositoryIds | Where-Object { $_ -notin $enabledIds }).Count) {
    $launch = & (Join-Path $PSScriptRoot 'Resolve-TaskLaunchConfig.ps1') -TaskId $TaskId -HostConfigPath $ConfigPath -CodexHome $CodexHome
    $config = $launch.Config
    $ConfigPath = $launch.ConfigPath
}
$diffSnapshot = $null
$diffSnapshotPath = Join-Path $taskRoot 'diff-snapshots\dashboard-diff.json'
if (Test-Path -LiteralPath $diffSnapshotPath -PathType Leaf) {
    $diffSnapshot = Get-Content -LiteralPath $diffSnapshotPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ([string]$diffSnapshot.schemaVersion -ne '1.0.0' -or [string]$diffSnapshot.taskId -ne $TaskId) {
        throw "Task diff snapshot is invalid: $diffSnapshotPath"
    }
}

$reviewedCommit = $null
if ($Scope -eq 'reviewed-commit') {
    $reviewResultPath = Join-Path $taskRoot 'review-result.json'
    if (Test-Path -LiteralPath $reviewResultPath -PathType Leaf) {
        $reviewResult = Get-Content -LiteralPath $reviewResultPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $reviewedRevision = [string]$reviewResult.reviewedRevision
        if ($reviewedRevision -match '^(?:git:)?([0-9a-fA-F]{40,64})(?:;|$)') { $reviewedCommit = $Matches[1].ToLowerInvariant() }
    }
}

function Invoke-GitText {
    param(
        [Parameter(Mandatory)][string] $Workspace,
        [Parameter(Mandatory)][string[]] $Arguments,
        [int[]] $AllowedExitCodes = @(0)
    )
    $previousErrorActionPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        # stderr warnings are not part of NUL-delimited name-status or numstat.
        $diagnostics = [Collections.Generic.List[string]]::new()
        $output = @(& git -C $Workspace @Arguments 2>&1 | ForEach-Object {
            if ($_ -is [Management.Automation.ErrorRecord]) { $diagnostics.Add($_.ToString()) }
            else { [string]$_ }
        })
        $exitCode = [int]$LASTEXITCODE
    }
    finally { $ErrorActionPreference = $previousErrorActionPreference }
    if ($exitCode -notin $AllowedExitCodes) {
        $diagnostic = ((@($output) + $diagnostics.ToArray()) | Select-Object -Last 8) -join [Environment]::NewLine
        throw ("Git command failed with exit code {0} in '{1}': git {2}{3}{4}" -f $exitCode,$Workspace,($Arguments -join ' '),[Environment]::NewLine,$diagnostic)
    }
    return @($output)
}

function Get-GitObjectId {
    param([object[]] $Output)
    foreach ($line in @($Output)) {
        $candidate = ([string]$line).Trim()
        if ($candidate -match '^[0-9a-fA-F]{40,64}$') { return $candidate.ToLowerInvariant() }
    }
    return $null
}

function Get-RepositoryDiffState {
    param([Parameter(Mandatory)] $Repository)
    $snapshotRepository = if ($diffSnapshot) { @($diffSnapshot.repositories | Where-Object { [string]$_.id -eq [string]$Repository.id }) | Select-Object -First 1 } else { $null }
    $snapshotScope = if ($snapshotRepository -and $snapshotRepository.scopes -and $snapshotRepository.scopes.PSObject.Properties[$Scope]) { $snapshotRepository.scopes.PSObject.Properties[$Scope].Value } else { $null }
    $manifestBaseSha = $null
    try {
        $resolvedWorkspace = & (Join-Path $PSScriptRoot 'Resolve-TaskWorkspace.ps1') -TaskId $TaskId -RepositoryId ([string]$Repository.id) -AllowReleased -ConfigPath $ConfigPath -CodexHome $CodexHome
        $workspace = [IO.Path]::GetFullPath([string]$resolvedWorkspace.Path)
        $manifestBaseSha = [string]$resolvedWorkspace.BaseSha
        if (-not (Test-Path -LiteralPath (Join-Path $workspace '.git'))) { throw "Task workspace is not a Git repository: $workspace" }
    }
    catch {
        if (-not $snapshotScope) { throw }
        return [pscustomobject][ordered]@{
            id = [string]$snapshotRepository.id
            repository = [string]$snapshotRepository.repository
            workspace = $null
            branch = [string]$snapshotRepository.branch
            head = [string]$snapshotRepository.head
            baseRef = [string]$snapshotScope.baseRef
            diffBase = [string]$snapshotScope.diffBase
            diffTarget = [string]$snapshotScope.diffTarget
            scope = $Scope
            revisionSource = 'snapshot'
            files = @($snapshotScope.files)
            patches = @($snapshotScope.patches)
        }
    }
    $head = Get-GitObjectId -Output @(Invoke-GitText -Workspace $workspace -Arguments @('rev-parse','HEAD'))
    if (-not $head) { throw "Git HEAD in '$workspace' did not resolve to an object ID." }
    $branch = (Invoke-GitText -Workspace $workspace -Arguments @('rev-parse','--abbrev-ref','HEAD') | Select-Object -First 1).Trim()
    $diffTarget = $null
    $revisionSource = 'task-branch'
    if ($Scope -eq 'reviewed-commit') {
        $diffTarget = $head
        $revisionSource = 'current-head'
        if ($reviewedCommit) {
            $verifiedCommitOutput = @(Invoke-GitText -Workspace $workspace -Arguments @('rev-parse','--verify',"$reviewedCommit^{commit}") -AllowedExitCodes @(0,128))
            $verifiedCommit = Get-GitObjectId -Output $verifiedCommitOutput
            if ($verifiedCommit) {
                $diffTarget = $verifiedCommit
                $revisionSource = 'review-result'
            }
        }
        $parentOutput = @(Invoke-GitText -Workspace $workspace -Arguments @('rev-parse',"$diffTarget^") -AllowedExitCodes @(0,128))
        $diffBase = Get-GitObjectId -Output $parentOutput
        if (-not $diffBase) { throw "Reviewed commit '$diffTarget' has no resolvable first parent." }
        $baseRef = "$diffTarget^"
    }
    else {
        if ($manifestBaseSha) {
            $manifestCommit = Get-GitObjectId -Output @(Invoke-GitText -Workspace $workspace -Arguments @('rev-parse','--verify',"$manifestBaseSha^{commit}") -AllowedExitCodes @(0,128))
            if (-not $manifestCommit) { throw "Workspace manifest baseSha '$manifestBaseSha' is not a commit in '$workspace'." }
            $mergeBase = Get-GitObjectId -Output @(Invoke-GitText -Workspace $workspace -Arguments @('merge-base',$manifestCommit,'HEAD') -AllowedExitCodes @(0,1))
            if ($mergeBase -ne $manifestCommit) { throw "Workspace manifest baseSha '$manifestCommit' is not an ancestor of task HEAD '$head'." }
            $baseRef = "manifest-baseSha:$manifestCommit"
            $diffBase = $manifestCommit
        }
        else {
            $baseBranch = if ($Repository.PSObject.Properties['baseBranch'] -and -not [string]::IsNullOrWhiteSpace([string]$Repository.baseBranch)) { [string]$Repository.baseBranch } else { [string]$config.runtime.defaultBaseBranch }
            $baseRef = $null
            foreach ($candidate in @("refs/remotes/origin/$baseBranch", "refs/heads/$baseBranch")) {
                $null = Invoke-GitText -Workspace $workspace -Arguments @('show-ref','--verify','--quiet',$candidate) -AllowedExitCodes @(0,1)
                if ($LASTEXITCODE -eq 0) { $baseRef = $candidate; break }
            }
            if (-not $baseRef) { $baseRef = 'HEAD' }
            $mergeBaseOutput = @(Invoke-GitText -Workspace $workspace -Arguments @('merge-base',$baseRef,'HEAD') -AllowedExitCodes @(0,1))
            $mergeBase = Get-GitObjectId -Output $mergeBaseOutput
            $diffBase = if ($mergeBase) { $mergeBase } else { 'HEAD' }
        }
    }

    $files = [Collections.Generic.List[object]]::new()
    $range = @($diffBase)
    if ($diffTarget) { $range += $diffTarget }
    # NUL-delimited Git output keeps renames, whitespace and binary-file statistics unambiguous.
    $statusText = (Invoke-GitText -Workspace $workspace -Arguments (@('diff','--name-status','--find-renames','-z') + $range + '--')) -join "`n"
    $statText = (Invoke-GitText -Workspace $workspace -Arguments (@('diff','--numstat','--find-renames','-z') + $range + '--')) -join "`n"
    $stats = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $records = ([string]$statText).Split([char]0)
    for ($i = 0; $i -lt $records.Length -and $records[$i]; $i++) {
        $fields = $records[$i] -split "\t", 3
        $path = $fields[2]
        if (-not $path) { $i += 2; $path = $records[$i] }
        $stats[$path] = $fields
    }
    $records = ([string]$statusText).Split([char]0)
    for ($i = 0; $i -lt $records.Length -and $records[$i]; $i++) {
        $status = $records[$i]
        $i++
        $path = $records[$i]
        $oldPath = $null
        if ($status -match '^[RC]') { $oldPath = $path; $i++; $path = $records[$i] }
        $fields = $stats[$path]
        if ($null -eq $fields -or $fields.Count -ne 3 -or
            ($fields[0] -ne '-' -and $fields[0] -notmatch '^[0-9]+$') -or
            ($fields[1] -ne '-' -and $fields[1] -notmatch '^[0-9]+$')) {
            throw "Incomplete Git statistics for '$path'. Workspace preservation stopped."
        }
        $binary = $null -ne $fields -and $fields[0] -eq '-'
        $additions = if ($fields -and -not $binary) { [int]$fields[0] } else { 0 }
        $deletions = if ($fields -and -not $binary) { [int]$fields[1] } else { 0 }
        $files.Add([pscustomobject][ordered]@{
            path = $path
            oldPath = $oldPath
            status = $status
            additions = $additions
            deletions = $deletions
            binary = $binary
            untracked = $false
        })
    }
    $knownPaths = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($file in $files) { $null = $knownPaths.Add([string]$file.path) }
    foreach ($path in @(if ($Scope -eq 'all-task-changes') { Invoke-GitText -Workspace $workspace -Arguments @('ls-files','--others','--exclude-standard') } else { @() })) {
        if ([string]::IsNullOrWhiteSpace($path) -or $knownPaths.Contains($path)) { continue }
        $files.Add([pscustomobject][ordered]@{
            path = [string]$path
            oldPath = $null
            status = 'A'
            additions = $null
            deletions = 0
            binary = $false
            untracked = $true
        })
    }
    return [pscustomobject][ordered]@{
        id = [string]$Repository.id
        repository = [string]$Repository.repository
        workspace = $workspace
        branch = $branch
        head = $head
        baseRef = $baseRef
        diffBase = $diffBase
        diffTarget = $diffTarget
        scope = $Scope
        revisionSource = $revisionSource
        files = @($files | Sort-Object path)
        patches = @()
    }
}

# Consume one Git stream for the full snapshot. Retain at most the configured
# preview size per tracked path. Quoted and untracked paths use the literal reader.
function Get-TrackedSnapshotPatches {
    param($State)
    $parts=[Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
    if (-not $State.workspace -or -not $State.files.Count) { return $parts }
    $range=@([string]$State.diffBase)
    if ($State.diffTarget) { $range += [string]$State.diffTarget }
    foreach ($revision in $range) {
        if ($revision -notmatch '^(HEAD|[0-9a-fA-F]{40,64})$') { throw 'Unexpected snapshot revision.' }
    }
    $context=[int]$config.ui.diffContextLines
    $limit=[int]$config.ui.diffMaxBytes
    $start=[Diagnostics.ProcessStartInfo]::new()
    $start.FileName=(Get-Command git -CommandType Application | Select-Object -First 1).Source
    $start.WorkingDirectory=$State.workspace
    $start.Arguments="diff --no-ext-diff --no-textconv --no-color --find-renames --src-prefix=a/ --dst-prefix=b/ --unified=$context "+($range -join ' ')+' --'
    $start.UseShellExecute=$false
    $start.CreateNoWindow=$true
    # Git must not inherit the PowerShell job's live remoting input pipe.
    $start.RedirectStandardInput=$true
    $start.RedirectStandardOutput=$true
    $start.RedirectStandardError=$true
    $start.StandardOutputEncoding=[Text.UTF8Encoding]::new($false)
    $proc=[Diagnostics.Process]::Start($start)
    try {
        $proc.StandardInput.Close()
        $diagnostics=$proc.StandardError.ReadToEndAsync()
        $buffer=[Text.StringBuilder]::new()
        $header=$null
        while ($null -ne ($line=$proc.StandardOutput.ReadLine())) {
            if ($line.StartsWith('diff --git ',[StringComparison]::Ordinal)) {
                if ($header) { $parts.Add($header,$buffer.ToString().TrimEnd([char]13,[char]10)) }
                $header=$line
                [void]$buffer.Clear()
            }
            if ($header -and $buffer.Length -le ($limit+2)) {
                [void]$buffer.AppendLine($line.Substring(0,[Math]::Min($line.Length,$limit+3-$buffer.Length)))
            }
        }
        if ($header) { $parts.Add($header,$buffer.ToString().TrimEnd([char]13,[char]10)) }
        $proc.WaitForExit()
        $detail=$diagnostics.GetAwaiter().GetResult()
        if ($proc.ExitCode -ne 0) { throw "Git snapshot failed ($($proc.ExitCode)): $detail" }
    }
    finally { $proc.Dispose() }
    return $parts
}

function Get-FilePatch {
    param($RepositoryState, $File, [string] $BatchPatch)
    $contextLines = [int]$config.ui.diffContextLines
    $maximumBytes = [int]$config.ui.diffMaxBytes
    if ($PSBoundParameters.ContainsKey('BatchPatch')) {
        $patch = $BatchPatch
    }
    elseif (-not $repositoryState.workspace) {
        $savedPatch = @($repositoryState.patches | Where-Object { [string]$_.path -ceq $file.path }) | Select-Object -First 1
        if (-not $savedPatch) { throw "Saved patch for '$($file.path)' is missing from the task diff snapshot." }
        $patch = [string]$savedPatch.patch
    }
    elseif ([bool]$file.untracked) {
        $patchLines = Invoke-GitText -Workspace $repositoryState.workspace -Arguments @('diff','--no-index','--no-ext-diff','--no-textconv','--no-color',"--unified=$contextLines",'--','/dev/null',[string]$file.path) -AllowedExitCodes @(0,1,-1)
        $patch = $patchLines -join [Environment]::NewLine
    }
    else {
        $patchArguments = [Collections.Generic.List[string]]::new()
        foreach ($argument in @('--literal-pathspecs','diff','--no-ext-diff','--no-textconv','--no-color','--find-renames',"--unified=$contextLines",[string]$repositoryState.diffBase)) { $patchArguments.Add($argument) }
        if ($repositoryState.diffTarget) { $patchArguments.Add([string]$repositoryState.diffTarget) }
        $patchArguments.Add('--')
        if ($file.oldPath) { $patchArguments.Add([string]$file.oldPath) }
        $patchArguments.Add([string]$file.path)
        $patchLines = Invoke-GitText -Workspace $repositoryState.workspace -Arguments @($patchArguments)
        $patch = $patchLines -join [Environment]::NewLine
    }
    $encoding = New-Object Text.UTF8Encoding($false, $false)
    $patchBytes = $encoding.GetBytes($patch)
    $truncated = $patchBytes.Length -gt $maximumBytes
    if ($truncated -and $repositoryState.workspace) {
        $patch = $encoding.GetString($patchBytes, 0, $maximumBytes) + [Environment]::NewLine + '[diff truncated at configured byte limit]'
    }
    [pscustomobject][ordered]@{
        TaskId = $TaskId
        GeneratedAtUtc = [DateTime]::UtcNow.ToString('o')
        RepositoryId = $repositoryState.id
        Repository = [string]$repositoryState.repository
        Branch = [string]$repositoryState.branch
        Head = [string]$repositoryState.head
        BaseRef = [string]$repositoryState.baseRef
        DiffBase = [string]$repositoryState.diffBase
        DiffTarget = [string]$repositoryState.diffTarget
        Scope = [string]$repositoryState.scope
        RevisionSource = [string]$repositoryState.revisionSource
        File = $file
        Patch = $patch
        Length = if ($repositoryState.workspace) { $patchBytes.Length } else { $savedPatch.length }
        Truncated = $truncated -or (-not $repositoryState.workspace -and $savedPatch.truncated)
    }
}

$repositories = [Collections.Generic.List[object]]::new()
foreach ($id in $taskRepositoryIds) {
    if ($RepositoryId -and $id -ne $RepositoryId) { continue }
    $repository = @($config.repositories | Where-Object { [string]$_.id -eq $id -and [bool]$_.enabled }) | Select-Object -First 1
    if (-not $repository) { throw "Enabled repository '$id' was not found." }
    $repositories.Add((Get-RepositoryDiffState -Repository $repository))
}

if ([string]::IsNullOrWhiteSpace($FilePath)) {
    # Keep large reviews navigable. Files outside the initial payload use the individual patch endpoint.
    $remainingBytes = 2MB
    $remainingFiles = 64
    foreach ($state in $repositories) {
        if ($SnapshotPatches) {
            # Resolve the full Git index once per scope, not once per file.
            $tracked = Get-TrackedSnapshotPatches -State $state
            $state.patches = @(foreach ($entry in $state.files) {
                $from = if ($entry.oldPath) { $entry.oldPath } else { $entry.path }
                $header = "diff --git a/$from b/$($entry.path)"
                if (-not $entry.untracked -and $tracked.ContainsKey($header)) {
                    $part = Get-FilePatch -RepositoryState $state -File $entry -BatchPatch $tracked[$header]
                }
                else { $part = Get-FilePatch -RepositoryState $state -File $entry }
                [pscustomobject]@{path=$entry.path;file=$part.File;patch=$part.Patch;length=$part.Length;truncated=$part.Truncated}
            })
            continue
        }
        if ($IndexOnly) { break }
        # Read ordinary tracked patches together on small reviews. Other paths use the same file reader as before.
        $batch = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
        $changedLines = ($state.files | Measure-Object -Property additions,deletions -Sum | Measure-Object -Property Sum -Sum).Sum
        if ($state.workspace -and $state.files.Count -and $state.files.Count -le $remainingFiles -and $changedLines -le 16000) {
            $arguments = @('diff','--no-ext-diff','--no-textconv','--no-color','--find-renames', '--src-prefix=a/', '--dst-prefix=b/', "--unified=$($config.ui.diffContextLines)", $state.diffBase)
            if ($state.diffTarget) { $arguments += $state.diffTarget }
            $raw = (Invoke-GitText -Workspace $state.workspace -Arguments ($arguments + '--')) -join [Environment]::NewLine
            foreach ($part in [regex]::Split([string]$raw, '(?m)(?=^diff --git )')) {
                if (-not $part) { continue }
                $header = ($part -split '\r?\n', 2)[0]
                $batch[$header] = $part.TrimEnd([char]13,[char]10)
            }
        }
        foreach ($entry in $state.files) {
            if ($remainingFiles -le 0 -or $remainingBytes -le 0) { break }
            $remainingFiles--
            try {
                $from = if ($entry.oldPath) { $entry.oldPath } else { $entry.path }
                $header = "diff --git a/$from b/$($entry.path)"
                if ($batch.ContainsKey($header)) {
                    $preview = Get-FilePatch -RepositoryState $state -File $entry -BatchPatch $batch[$header]
                }
                else { $preview = Get-FilePatch -RepositoryState $state -File $entry }
                $size = [Text.Encoding]::UTF8.GetByteCount($preview.Patch)
                if ($size -gt $remainingBytes) { continue }
                $remainingBytes -= $size
                $entry | Add-Member -NotePropertyName preview -NotePropertyValue ([pscustomobject]@{ patch=$preview.Patch; truncated=$preview.Truncated })
            }
            catch { Write-Verbose "Patch unavailable for $($entry.path): $_" }
        }
    }
    return [pscustomobject][ordered]@{
        TaskId = $TaskId
        GeneratedAtUtc = [DateTime]::UtcNow.ToString('o')
        Scope = $Scope
        Repositories = @($repositories | ForEach-Object {
            [pscustomobject][ordered]@{
                id = $_.id
                repository = $_.repository
                branch = $_.branch
                head = $_.head
                baseRef = $_.baseRef
                diffBase = $_.diffBase
                diffTarget = $_.diffTarget
                scope = $_.scope
                revisionSource = $_.revisionSource
                files = @($_.files)
                patches = if ($SnapshotPatches) { ,@($_.patches) } else { $null }
            }
        })
    }
}

if (-not $RepositoryId) { throw '-RepositoryId is required when requesting one file patch.' }
$repositoryState = @($repositories | Where-Object { [string]$_.id -eq $RepositoryId }) | Select-Object -First 1
if (-not $repositoryState) { throw "Repository '$RepositoryId' was not resolved." }
$file = @($repositoryState.files | Where-Object { [string]$_.path -ceq $FilePath }) | Select-Object -First 1
if (-not $file) { throw "File '$FilePath' is not present in the current task diff." }

Get-FilePatch -RepositoryState $repositoryState -File $file
