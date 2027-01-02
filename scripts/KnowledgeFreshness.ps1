# Compare committed content. A developer's checkout, its uncommitted files and
# a cached origin ref are not evidence of the published branch's current head.
function Invoke-KnowledgeGit {
    param([string]$Root,[string[]]$GitArguments)
    $info = [Diagnostics.ProcessStartInfo]::new()
    $info.FileName = (Get-Command git -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
    $info.WorkingDirectory = $Root
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.StandardOutputEncoding = [Text.Encoding]::UTF8
    $info.EnvironmentVariables['GIT_TERMINAL_PROMPT'] = '0'
    $info.EnvironmentVariables['GIT_NO_LAZY_FETCH'] = '1'
    $info.EnvironmentVariables['GIT_OPTIONAL_LOCKS'] = '0'
    foreach ($arg in @('--no-replace-objects','--literal-pathspecs','-c','credential.interactive=false') + $GitArguments) {
        $info.ArgumentList.Add($arg)
    }
    $process = [Diagnostics.Process]::Start($info)
    try {
        $out = $process.StandardOutput.ReadToEndAsync()
        $err = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(45000)) {
            $process.Kill($true)
            throw 'Knowledge Git check timed out.'
        }
        if ($process.ExitCode -ne 0) { throw 'Knowledge Git check failed.' }
        return $out.GetAwaiter().GetResult().TrimEnd("`r","`n")
    }
    finally { $process.Dispose() }
}

function New-KnowledgeSourceContext {
    param($Config,[string]$CodexHome,[hashtable]$RepositoryRoots=@{},[object[]]$Candidates=@())
    $repos = @{}
    foreach ($repo in @(Get-KnowledgeProperty $Config 'repositories' @())) {
        if ($repo.enabled) { $repos[[string]$repo.id] = $repo }
    }
    $paths = @{}
    foreach ($item in $Candidates) {
        if ($item.status -ne 'verified') { continue }
        foreach ($binding in @(Get-KnowledgeProperty $item 'sourceBindings' @())) {
            $id = [string](Get-KnowledgeProperty $binding 'repositoryId' '')
            $path = ([string](Get-KnowledgeProperty $binding 'path' '')).Replace('\','/')
            if (-not $id -or -not (Test-KnowledgeRelativePath $path)) { continue }
            if (-not $paths.ContainsKey($id)) { $paths[$id]=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal) }
            [void]$paths[$id].Add($path)
        }
    }
    return @{ config=$Config; home=$CodexHome; repos=$repos; overrides=$RepositoryRoots; paths=$paths
              heads=@{}; objects=[Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal) }
}

function Test-KnowledgeRelativePath([string]$Path) {
    return $Path.Length -gt 0 -and $Path.Length -le 2048 -and $Path -notmatch '(^|/)(\.{1,2}|\.git|)($|/)|[:\x00-\x1f]'
}

function Test-KnowledgeOrigin {
    param([string]$Expected,[string]$Actual)
    if (-not $Expected -or -not $Actual) { return $false }
    if ($Expected.TrimEnd('/') -ceq $Actual.TrimEnd('/')) { return $true }
    # Azure Git clones can carry a username before the hostname. A different
    # transport, port, organization or repository is never interchangeable.
    if ($Expected -notmatch '^https://' -or $Actual -notmatch '^https://') { return $false }
    $left,$right = [uri]$Expected,[uri]$Actual
    $leftPath,$rightPath = $left.AbsolutePath.TrimEnd('/'),$right.AbsolutePath.TrimEnd('/')
    # GitHub's HTTPS clone URL adds an optional suffix to the repository URL.
    # Do not apply this equivalence to arbitrary servers or local paths.
    if ($left.Host -eq 'github.com' -and $right.Host -eq 'github.com' -and
        $leftPath -cmatch '^/[A-Za-z0-9_-]+/[A-Za-z0-9._-]+$' -and
        $rightPath -cmatch '^/[A-Za-z0-9_-]+/[A-Za-z0-9._-]+$') {
        $leftPath = $leftPath -creplace '\.git$',''
        $rightPath = $rightPath -creplace '\.git$',''
    }
    return $left.Host -eq $right.Host -and $left.Port -eq $right.Port -and
        $leftPath -ceq $rightPath -and
        -not ($left.Query -or $right.Query -or $left.Fragment -or $right.Fragment)
}

function Get-KnowledgeSourceHead {
    param($Context,[string]$Id)
    if ($Context.heads.ContainsKey($Id)) { return $Context.heads[$Id] }
    $Context.heads[$Id] = $null
    try {
        $local = $Context.overrides.ContainsKey($Id)
        if ($local) { $root = $Context.overrides[$Id] }
        else {
            if (-not $Context.repos.ContainsKey($Id)) { return }
            $repo = $Context.repos[$Id]
            $root = Resolve-EcosystemPath -Value $repo.localWorkspace -Config $Context.config -CodexHome $Context.home
        }
        if (-not $root -or -not (Test-Path -LiteralPath (Join-Path $root '.git'))) { return }
        $root = [IO.Path]::GetFullPath($root)
        if ($local) {
            # Explicit offline roots are a diagnostic/test override only.
            $ref = 'HEAD'
            $sha = Invoke-KnowledgeGit $root @('rev-parse','--verify','HEAD^{commit}')
        } else {
            $url = [string](Get-KnowledgeProperty $repo 'url' '')
            $origin = Invoke-KnowledgeGit $root @('remote','get-url','origin')
            if (-not (Test-KnowledgeOrigin $url $origin)) { return }
            $branch = [string](Get-KnowledgeProperty $repo 'knowledgeValidationBranch' '')
            if ($branch) {
                if ($branch -notmatch '^[a-zA-Z0-9][a-zA-Z0-9._/-]*$' -or $branch.Contains('..')) { return }
                $ref = 'refs/heads/' + $branch
                $line = Invoke-KnowledgeGit $root @('ls-remote','--exit-code','--refs','origin',$ref)
                if ($line -cnotmatch ('^([0-9a-f]{40})\t'+[regex]::Escape($ref)+'$')) { return }
                $sha = $Matches[1]
            } else {
                $line = Invoke-KnowledgeGit $root @('ls-remote','--symref','origin','HEAD')
                if ($line -cnotmatch '^ref: (refs/heads/[^\s]+)\tHEAD\r?\n([a-f0-9]{40})\tHEAD$') { return }
                $ref,$sha = $Matches[1],$Matches[2]
            }
            try { $null = Invoke-KnowledgeGit $root @('cat-file','-e',"$sha^{commit}") }
            catch {
                # Fetch only the observed commit. Do not move a branch, alter
                # the index, write FETCH_HEAD, or race an active task checkout.
                $null = Invoke-KnowledgeGit $root @('fetch','--no-tags','--no-recurse-submodules','--no-write-fetch-head','--no-auto-maintenance','--no-prune','origin',$sha)
                $null = Invoke-KnowledgeGit $root @('cat-file','-e',"$sha^{commit}")
            }
        }
        if ($sha -cnotmatch '^[a-f0-9]{40}$') { return }
        $Context.heads[$Id] = [pscustomobject]@{id=$Id;root=$root;ref=$ref;revision=$sha}
        return $Context.heads[$Id]
    } catch { return }
}

function Get-KnowledgeSourceBlob {
    param($Context,$Head,[string]$Revision,[string]$Path)
    $prefix = $Head.root + "`0" + $Revision + "`0"
    $key = $prefix + $Path
    if (-not $Context.objects.ContainsKey($key)) {
        # Batch literal paths per revision, with room for Windows quoting.
        $batch = [Collections.Generic.List[string]]::new()
        $batch.Add($Path)
        $length = $Path.Length
        foreach ($other in $Context.paths[$Head.id]) {
            if ($other -ceq $Path -or $Context.objects.ContainsKey($prefix+$other)) { continue }
            if ($length + $other.Length + 3 -gt 12000) { break }
            $batch.Add($other)
            $length += $other.Length + 3
        }
        $output = Invoke-KnowledgeGit $Head.root (@('ls-tree','--full-tree','-z',$Revision,'--') + $batch.ToArray())
        foreach ($name in $batch) { $Context.objects[$prefix+$name] = '' }
        foreach ($line in $output.Split([char]0)) {
            if ($line -cmatch '^100(?:644|755) blob ([a-f0-9]{40})\t(.+)$' -and $batch.Contains($Matches[2])) {
                $Context.objects[$prefix+$Matches[2]] = $Matches[1]
            }
        }
    }
    return $Context.objects[$key]
}

function Test-KnowledgeSourceBindings {
    param($Context,$Entry)
    $reasons = [Collections.Generic.List[string]]::new()
    $targets = @{}
    $bindings = @(Get-KnowledgeProperty $Entry 'sourceBindings' @())
    $policy = Get-KnowledgeProperty $Entry 'revalidation'
    $due = Get-KnowledgeProperty $policy 'nextReviewAtUtc' ''
    if (-not $bindings.Count -or -not ([string](Get-KnowledgeProperty $Entry 'owner' '')).Trim() -or
        -not @(Get-KnowledgeProperty $policy 'triggers' @()).Count) { $reasons.Add('contract-metadata-missing') }
    if ($due) {
        try {
            $date = ConvertTo-KnowledgeTimestamp $due
            if (-not $date) { throw 'Invalid schedule' }
            if ([DateTimeOffset]::Parse($date) -le [DateTimeOffset]::UtcNow) { $reasons.Add('scheduled-review-due') }
        } catch { $reasons.Add('invalid-next-review-date') }
    }
    foreach ($binding in $bindings) {
        $id = [string](Get-KnowledgeProperty $binding 'repositoryId' '')
        $path = ([string](Get-KnowledgeProperty $binding 'path' '')).Replace('\','/')
        $rev = ([string](Get-KnowledgeProperty $binding 'revision' '')) -creplace '^git:',''
        if (-not $id -or -not $rev -or -not (Test-KnowledgeRelativePath $path)) {
            $reasons.Add('invalid-source-binding')
            continue
        }
        if ($rev -notmatch '^[a-f0-9]{40}$') { $reasons.Add("unsupported-revision:$id"); continue }
        $head = Get-KnowledgeSourceHead $Context $id
        if (-not $head) { $reasons.Add("repository-unavailable:$id"); continue }
        $targets[$id] = @{ref=$head.ref;revision=$head.revision}
        try {
            $current = Get-KnowledgeSourceBlob $Context $head $head.revision $path
            if (-not $current) { $reasons.Add("source-file-missing:$id/$path"); continue }
            $original = Get-KnowledgeSourceBlob $Context $head $rev $path
            if (-not $original -or $original -ne $current) { $reasons.Add("source-revision-changed:$id/$path") }
        } catch { $reasons.Add("source-revision-unavailable:$id/$path") }
    }
    $status = if (-not $reasons.Count) { 'current' }
        elseif ($reasons -match '^invalid-|^contract-') { 'metadata-missing' }
        elseif ($reasons -contains 'scheduled-review-due') { 'review-due' }
        elseif ($reasons -match '^source-') { 'stale' }
        else { 'unvalidated' }
    [pscustomobject]@{status=$status;reasons=@($reasons | Select-Object -Unique);targets=$targets}
}
