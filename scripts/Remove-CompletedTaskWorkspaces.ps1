[CmdletBinding(SupportsShouldProcess)]
param(
    [ValidatePattern('^[A-Za-z0-9._-]+$')][string] $TaskId,
    [string] $ConfigPath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'config\agents.json'),
    [string] $CodexHome
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'AgentEcosystem.psm1') -Force
$config = Get-EcosystemConfig -ConfigPath $ConfigPath -CodexHome $CodexHome
$stateRoot = Get-EcosystemStateRoot -Config $config -CodexHome $CodexHome
$workspaceRoot = [IO.Path]::GetFullPath((Resolve-EcosystemPath -Value ([string]$config.workflow.workspaceScheduling.workspaceRoot) -Config $config -CodexHome $CodexHome)).TrimEnd([char[]]@('\','/'))
$workspacePrefix = $workspaceRoot + [IO.Path]::DirectorySeparatorChar
$coordinatorPath = Resolve-EcosystemPath -Value ([string]$config.workflow.workspaceScheduling.coordinatorStatePath) -Config $config -CodexHome $CodexHome
$tasksRoot = Join-Path $stateRoot 'tasks'
$taskPaths = if ($TaskId) {
    @(Join-Path $tasksRoot "$TaskId\task.json")
}
else {
    @(Get-ChildItem -LiteralPath $tasksRoot -Directory -ErrorAction SilentlyContinue | ForEach-Object { Join-Path $_.FullName 'task.json' })
}
$results = [Collections.Generic.List[object]]::new()

function Resolve-SafeCleanupPath {
    param([Parameter(Mandatory)][string] $ClonePath)

    $resolvedClonePath = [IO.Path]::GetFullPath($ClonePath).TrimEnd([char[]]@('\','/'))
    if ($resolvedClonePath -eq $workspaceRoot -or -not $resolvedClonePath.StartsWith($workspacePrefix, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Refusing to remove workspace outside '$workspaceRoot': $resolvedClonePath"
    }

    if (Test-Path -LiteralPath $resolvedClonePath) {
        $relativePath = $resolvedClonePath.Substring($workspacePrefix.Length)
        $currentPath = $workspaceRoot
        foreach ($segment in @($relativePath -split '[\\/]' | Where-Object { $_ })) {
            $currentPath = Join-Path $currentPath $segment
            if (-not (Test-Path -LiteralPath $currentPath)) { break }
            $item = Get-Item -LiteralPath $currentPath -Force
            if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
                throw "Refusing to remove a workspace through a reparse point: $currentPath"
            }
        }
    }
    return $resolvedClonePath
}

# Windows PowerShell may run with legacy .NET path parsing. Use the Unicode
# file APIs in that host only, without changing process-wide compatibility flags.
function Remove-LegacyRetiredTree {
    param([Parameter(Mandatory)][string]$Literal)
    if (-not ('Ecosystem.RetiredTree' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
namespace Ecosystem {
    public static class RetiredTree {
        [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)]
        struct Entry {
            public uint Attributes;
            public System.Runtime.InteropServices.ComTypes.FILETIME Created, Accessed, Modified;
            public uint High, Low, Reserved0, Reserved1;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst=260)] public string Name;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst=14)] public string ShortName;
        }
        const uint DirectoryBit=16, Reparse=1024, ReadOnlyBit=1;
        [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
        static extern IntPtr FindFirstFileW(string path, out Entry file);
        [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
        static extern bool FindNextFileW(IntPtr handle, out Entry file);
        [DllImport("kernel32.dll")] static extern bool FindClose(IntPtr handle);
        [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
        static extern bool RemoveDirectoryW(string path);
        [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
        static extern bool DeleteFileW(string path);
        [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
        static extern bool SetFileAttributesW(string path, uint attributes);
        [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
        static extern uint GetFileAttributesW(string path);
        static void Check(bool success, string path) {
            if (!success) throw new Win32Exception(Marshal.GetLastWin32Error(), "Cleanup failed at "+path);
        }
        public static void Remove(string root) {
            if (!System.Text.RegularExpressions.Regex.IsMatch(root, @"^\\\\\?\\[A-Za-z]:\\.+\\\.retired-[0-9a-f]{32}\z"))
                throw new ArgumentException("Expected a detached workspace.");
            Visit(root);
        }
        static void Visit(string path) {
            uint attrs=GetFileAttributesW(path);
            if (attrs==uint.MaxValue || (attrs & (DirectoryBit|Reparse))!=DirectoryBit)
                throw new InvalidOperationException("Expected a plain directory at "+path);
            Entry item;
            IntPtr handle=FindFirstFileW(path+@"\*", out item);
            Check(handle!=new IntPtr(-1), path);
            try {
                do {
                    if (item.Name=="." || item.Name=="..") continue;
                    string child=path+@"\"+item.Name;
                    bool link=(item.Attributes & Reparse)!=0;
                    if ((item.Attributes & DirectoryBit)!=0) {
                        if (link) Check(RemoveDirectoryW(child),child);
                        else Visit(child);
                    } else {
                        if (!link && (item.Attributes & ReadOnlyBit)!=0)
                            Check(SetFileAttributesW(child,128),child);
                        Check(DeleteFileW(child),child);
                    }
                } while (FindNextFileW(handle,out item));
                int error=Marshal.GetLastWin32Error();
                if (error!=18) throw new Win32Exception(error);
            } finally { FindClose(handle); }
            Check(RemoveDirectoryW(path),path);
        }
    }
}
'@
    }
    [Ecosystem.RetiredTree]::Remove($Literal)
}

function Remove-RetiredDirectoryTree {
    param([Parameter(Mandatory)][IO.DirectoryInfo]$Directory)
    foreach ($item in $Directory.GetFileSystemInfos()) {
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            # Delete the link itself. Never descend into its target.
            $item.Delete()
        } elseif ($item -is [IO.DirectoryInfo]) {
            Remove-RetiredDirectoryTree -Directory $item
        } else {
            if ($item.IsReadOnly) { $item.IsReadOnly=$false }
            $item.Delete()
        }
    }
    $Directory.Delete()
}

function Remove-WorkspaceDirectoryWithRetry {
    param(
        [Parameter(Mandatory)][string] $Path,
        [ValidateRange(1, 10)][int] $MaximumAttempts = 5
    )

    for ($attempt = 1; $attempt -le $MaximumAttempts; $attempt++) {
        if (-not (Test-Path -LiteralPath $Path)) { return }
        try {
            $literal=Resolve-SafeCleanupPath -ClonePath $Path
            if ((Split-Path -Leaf $literal) -cnotmatch '^\.retired-[a-f0-9]{32}$') { throw 'Unexpected retirement directory.' }
            # The root can be short while a descendant exceeds MAX_PATH under Windows PowerShell.
            if ($literal -match '^[A-Za-z]:\\') { $literal='\\?\'+$literal }
            if ($PSVersionTable.PSVersion.Major -lt 7) {
                Remove-LegacyRetiredTree -Literal $literal
            } else {
                Remove-RetiredDirectoryTree -Directory ([IO.DirectoryInfo]::new($literal))
            }
            return
        }
        catch {
            if ($attempt -eq $MaximumAttempts) { throw }
            Start-Sleep -Milliseconds (200 * $attempt)
        }
    }
}

function Get-WorkspaceCleanupPlan {
    param(
        [Parameter(Mandatory)][string] $CandidateTaskId,
        [Parameter(Mandatory)][string] $CandidateTaskPath
    )

    $task = Get-Content -LiteralPath $CandidateTaskPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $finalClosure = [string]$task.status -eq 'completed' -and $task.PSObject.Properties['closure'] -and [string]$task.closure.status -eq 'completed'
    if (-not $finalClosure) { return [pscustomobject]@{ TaskId=$CandidateTaskId; Status='retained'; Targets=@(); Entries=@(); Reason='task-not-finally-closed' } }

    $summaryPath = Join-Path (Split-Path -Parent $CandidateTaskPath) 'task-summary.json'
    if (-not (Test-Path -LiteralPath $summaryPath -PathType Leaf)) { return [pscustomobject]@{ TaskId=$CandidateTaskId; Status='retained'; Targets=@(); Entries=@(); Reason='task-summary-missing' } }
    $summary = Get-Content -LiteralPath $summaryPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ([string]$summary.taskId -ne $CandidateTaskId -or [string]$summary.status -ne 'completed') { return [pscustomobject]@{ TaskId=$CandidateTaskId; Status='retained'; Targets=@(); Entries=@(); Reason='task-summary-not-completed' } }

    $coordinator = if (Test-Path -LiteralPath $coordinatorPath -PathType Leaf) { Get-Content -LiteralPath $coordinatorPath -Raw -Encoding UTF8 | ConvertFrom-Json } else { [pscustomobject]@{ leases=@() } }
    if (@($coordinator.leases | Where-Object { [string]$_.taskId -eq $CandidateTaskId }).Count) { return [pscustomobject]@{ TaskId=$CandidateTaskId; Status='retained'; Targets=@(); Entries=@(); Reason='active-workspace-lease' } }

    $entries = [Collections.Generic.List[object]]::new()
    $targets = [Collections.Generic.List[string]]::new()
    $manifestRoot = Join-Path (Split-Path -Parent $CandidateTaskPath) 'workspaces'
    foreach ($manifestPath in @(Get-ChildItem -LiteralPath $manifestRoot -Filter '*.json' -File -ErrorAction SilentlyContinue)) {
        $manifest = Get-Content -LiteralPath $manifestPath.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
        if ([string]$manifest.taskId -ne $CandidateTaskId) { throw "Workspace manifest task mismatch: $($manifestPath.FullName)" }
        if ([string]$manifest.lifecycle -eq 'cleaned') { continue }
        if ([string]$manifest.lifecycle -ne 'released') { return [pscustomobject]@{ TaskId=$CandidateTaskId; Status='retained'; Targets=@(); Entries=@(); Reason="workspace-not-released:$([string]$manifest.repositoryId)" } }
        $clonePath = Resolve-SafeCleanupPath -ClonePath ([string]$manifest.clonePath)
        $entries.Add([pscustomobject]@{
            ManifestPath = $manifestPath.FullName
            ManifestSha256 = Get-EcosystemFileSha256 -Path $manifestPath.FullName
            Document = $manifest
            ClonePath = $clonePath
            RepositoryId = [string]$manifest.repositoryId
        })
        $targets.Add($clonePath)
    }
    return [pscustomobject]@{
        TaskId = $CandidateTaskId
        Status = 'eligible'
        TaskSha256 = Get-EcosystemFileSha256 -Path $CandidateTaskPath
        SummarySha256 = Get-EcosystemFileSha256 -Path $summaryPath
        Targets = @($targets)
        Entries = @($entries)
        Reason = 'task-finally-closed'
    }
}

function Test-WorkspaceCleanupPlanMatches {
    param(
        [Parameter(Mandatory)] $Expected,
        [Parameter(Mandatory)] $Actual
    )

    if ([string]$Actual.Status -ne 'eligible' -or
        [string]$Actual.TaskSha256 -ne [string]$Expected.TaskSha256 -or
        [string]$Actual.SummarySha256 -ne [string]$Expected.SummarySha256 -or
        @($Expected.Entries).Count -ne @($Actual.Entries).Count) { return $false }
    foreach ($expectedEntry in @($Expected.Entries)) {
        $actualEntry = @($Actual.Entries | Where-Object { [string]$_.ManifestPath -eq [string]$expectedEntry.ManifestPath } | Select-Object -First 1)
        if (-not $actualEntry.Count -or
            [string]$actualEntry[0].ManifestSha256 -ne [string]$expectedEntry.ManifestSha256 -or
            [string]$actualEntry[0].ClonePath -ne [string]$expectedEntry.ClonePath -or
            [string]$actualEntry[0].RepositoryId -ne [string]$expectedEntry.RepositoryId) {
            return $false
        }
    }
    return $true
}

foreach ($taskPath in $taskPaths) {
    if (-not (Test-Path -LiteralPath $taskPath -PathType Leaf)) {
        if ($TaskId) { throw "Task '$TaskId' was not found." }
        continue
    }
    $candidateTaskId = Split-Path -Leaf (Split-Path -Parent $taskPath)
    # Retain managed clones for checkpoint transfer and verified follow-up packages.
    if (Test-Path -LiteralPath (Join-Path $stateRoot "operator/ownership/$candidateTaskId.json")) { continue }
    try {
    $plan = Invoke-EcosystemFileLock -LockPath "$coordinatorPath.lock" -TimeoutSeconds ([int]$config.workflow.workspaceScheduling.lockTimeoutSeconds) -Action {
        Get-WorkspaceCleanupPlan -CandidateTaskId $candidateTaskId -CandidateTaskPath $taskPath
    }
    if ([string]$plan.Status -ne 'eligible') {
        $results.Add([pscustomobject]@{ TaskId=$candidateTaskId; Status='retained'; Targets=@(); Removed=@(); Reason=[string]$plan.Reason })
        continue
    }
    if ($WhatIfPreference) {
        $results.Add([pscustomobject]@{ TaskId=$candidateTaskId; Status='planned'; Targets=@($plan.Targets); Removed=@(); Reason='task-finally-closed' })
        continue
    }
    if (@($plan.Entries).Count -gt 0) {
        $snapshotParameters = @{ TaskId=$candidateTaskId; ConfigPath=$ConfigPath; CodexHome=$CodexHome }
        # A legacy cleanup may have removed .git before hitting a long path.
        # Without a trusted digest of the original diff we cannot certify the
        # remaining files. Never overwrite the old snapshot or delete the remnants.
        $incomplete=@($plan.Entries | Where-Object { -not (Test-Path -LiteralPath (Join-Path $_.ClonePath '.git')) })
        if ($incomplete.Count) {
            $reason='incomplete-workspace-preserved'
            $noticePath=Join-Path (Split-Path -Parent $taskPath) 'workspace-cleanup-retained.json'
            $notice=[ordered]@{taskId=$candidateTaskId;reason=$reason;targets=@($incomplete.ClonePath);action='Verify the partial workspace independently before disposal.'}
            $noticeText=($notice|ConvertTo-Json -Depth 4)+[Environment]::NewLine
            if (-not (Test-Path -LiteralPath $noticePath) -or [IO.File]::ReadAllText($noticePath) -cne $noticeText) {
                Write-Utf8NoBomAtomic -Path $noticePath -Content $noticeText
                Write-Warning "Incomplete workspace retained for $candidateTaskId. See $noticePath"
            }
            $results.Add([pscustomobject]@{TaskId=$candidateTaskId;Status='retained';Targets=@($incomplete.ClonePath);Removed=@();Reason=$reason})
            continue
        }
        $snapshot = & (Join-Path $PSScriptRoot 'Save-TaskDiffSnapshot.ps1') @snapshotParameters
        if (-not $snapshot -or -not (Test-Path -LiteralPath ([string]$snapshot.SnapshotPath) -PathType Leaf)) {
            throw "Refusing to clean task '$candidateTaskId' before its dashboard diff snapshot is durable."
        }
    }
    $retired = [Collections.Generic.List[string]]::new()
    try {
    $result = Invoke-EcosystemFileLock -LockPath "$coordinatorPath.lock" -TimeoutSeconds ([int]$config.workflow.workspaceScheduling.lockTimeoutSeconds) -Action {
        $revalidatedPlan = Get-WorkspaceCleanupPlan -CandidateTaskId $candidateTaskId -CandidateTaskPath $taskPath
        if (-not (Test-WorkspaceCleanupPlanMatches -Expected $plan -Actual $revalidatedPlan)) {
            return [pscustomobject]@{ TaskId=$candidateTaskId; Status='retained'; Targets=@(); Removed=@(); Reason='cleanup-plan-changed' }
        }
        $removed = [Collections.Generic.List[string]]::new()
        foreach ($entry in @($revalidatedPlan.Entries)) {
            if ($PSCmdlet.ShouldProcess([string]$entry.ClonePath, "Remove finally closed task workspace '$candidateTaskId'")) {
                # Detach under the lock so a later lease can safely reuse the original name.
                $sourcePath=Resolve-SafeCleanupPath -ClonePath $entry.ClonePath
                $detachedPath=$null
                if (Test-Path -LiteralPath $sourcePath -PathType Container) {
                    $destination=Join-Path (Split-Path -Parent $sourcePath) ('.retired-'+[guid]::NewGuid().ToString('N'))
                    $detachedPath=Resolve-SafeCleanupPath -ClonePath $destination
                    # Windows also reports a transient open child handle as access denied.
                    # Keep the coordinator lock and recheck ownership before every retry.
                    for ($moveAttempt=1; ; $moveAttempt++) {
                        try {
                            [IO.Directory]::Move($sourcePath,$detachedPath)
                            break
                        } catch [IO.IOException], [UnauthorizedAccessException] {
                            $code = $_.Exception.GetBaseException().HResult -band 65535
                            if ($moveAttempt -ge 5 -or $code -notin 5,32,33 -or
                                [Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) { throw }
                            Start-Sleep -Milliseconds (50 * $moveAttempt)
                            $fresh = Get-WorkspaceCleanupPlan -CandidateTaskId $candidateTaskId -CandidateTaskPath $taskPath
                            if ($fresh.Status -ne 'eligible' -or $fresh.TaskSha256 -ne $plan.TaskSha256 -or
                                $fresh.SummarySha256 -ne $plan.SummarySha256 -or
                                @($fresh.Entries | Where-Object { $_.ManifestPath -eq $entry.ManifestPath -and
                                    $_.ManifestSha256 -eq $entry.ManifestSha256 -and $_.ClonePath -eq $sourcePath }).Count -ne 1 -or
                                (Test-Path -LiteralPath $detachedPath)) { throw 'Workspace ownership changed while retiring a closed clone.' }
                        }
                    }
                } elseif (Test-Path -LiteralPath $sourcePath) {
                    throw "Expected a workspace directory: $sourcePath"
                }
                $cleanedAtUtc = [DateTime]::UtcNow.ToString('o')
                $entry.Document | Add-Member -NotePropertyName lifecycle -NotePropertyValue 'cleaned' -Force
                $entry.Document | Add-Member -NotePropertyName cleanupReason -NotePropertyValue 'task-finally-closed' -Force
                $entry.Document | Add-Member -NotePropertyName cleanedAtUtc -NotePropertyValue $cleanedAtUtc -Force
                $entry.Document | Add-Member -NotePropertyName updatedAtUtc -NotePropertyValue $cleanedAtUtc -Force
                try {
                    Write-Utf8NoBomAtomic -Path ([string]$entry.ManifestPath) -Content (($entry.Document | ConvertTo-Json -Depth 16) + [Environment]::NewLine)
                } catch {
                    if ($detachedPath) { [IO.Directory]::Move($detachedPath,$sourcePath) }
                    throw
                }
                if ($detachedPath) { $retired.Add($detachedPath) }
                $removed.Add([string]$entry.ClonePath)
            }
        }
        [pscustomobject]@{ TaskId=$candidateTaskId; Status='cleaned'; Targets=@($revalidatedPlan.Targets); Removed=@($removed); Reason='task-finally-closed' }
    }
    } finally {
        # Only paths moved by this invocation can be removed. Never scan siblings,
        # follow a junction, or revisit the original live workspace path.
        $retirementErrors=[Collections.Generic.List[string]]::new()
        foreach ($path in $retired) {
            try {
                $safePath=Resolve-SafeCleanupPath -ClonePath $path
                if ((Split-Path -Leaf $safePath) -cnotmatch '^\.retired-[a-f0-9]{32}$') { throw 'Unexpected retirement path.' }
                Remove-WorkspaceDirectoryWithRetry -Path $safePath
            } catch { $retirementErrors.Add("$path - $($_.Exception.Message)") }
        }
        if ($retirementErrors.Count) { throw ('Retired clone retained. ' + ($retirementErrors -join ' | ')) }
    }
    $results.Add($result)
    } catch {
        if ($TaskId) { throw }
        $results.Add([pscustomobject]@{TaskId=$candidateTaskId;Status='failed';Targets=@();Removed=@();Reason=$_.Exception.Message})
    }
}
$cleanupErrors = @($results | Where-Object Status -eq 'failed')
if ($cleanupErrors.Count) {
    $details = @($cleanupErrors | ForEach-Object { "$($_.TaskId) - $($_.Reason)" })
    throw ('Workspace cleanup incomplete. ' + ($details -join ' | '))
}
return @($results)
