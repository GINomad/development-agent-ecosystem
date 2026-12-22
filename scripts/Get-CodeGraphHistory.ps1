[CmdletBinding()]
param([Parameter(Mandatory)] $Session, [AllowEmptyCollection()][object[]] $Graphs)

# Match only public, signed project sources already readable by this role.
# A common historical record is not a call edge or proof of a current contract.
if ('read_knowledge' -notin $Session.allowedTools -or !$Session.codeGraphProject -or !$Graphs.Count) { return }
$paths = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
$multi = @($Session.codeGraphRepositories).Count -gt 1
foreach ($item in $Graphs) {
    $graph = $item.codeGraph
    if (!$graph.PSObject.Properties['matches']) { continue }
    $prefix = if ($multi) { '' } else { $item.repositoryId+'/' }
    foreach ($match in $graph.matches) { [void]$paths.Add($prefix+$match.path) }
    foreach ($edge in (@($graph.dependents)+@($graph.dependencies))) {
        [void]$paths.Add($prefix+$edge.from)
        [void]$paths.Add($prefix+$edge.to)
    }
    foreach ($test in $graph.tests) { [void]$paths.Add($prefix+$test) }
}
if (!$paths.Count) { return }
$emitted = 0
foreach ($source in $Session.sources) {
    if ($source.kind -ne 'knowledge' -or $source.projectId -cne $Session.codeGraphProject -or
        $source.status -ne 'verified' -or $source.id -notmatch '^entry/kn-[a-f0-9]{24}$') { continue }
    $related = @()
    $hit = $false
    foreach ($binding in @($source.sourceBindings)) {
        if (!$binding -or !$binding.PSObject.Properties['repositoryId'] -or !$binding.PSObject.Properties['path'] -or
            $binding.repositoryId -cnotin $Session.codeGraphRepositories) { continue }
        $relative = ([string]$binding.path).Replace('\','/')
        if (!$relative -or $relative.Length -gt 420 -or $relative -match '(^/|:|(^|/)\.|\p{Cc})') { continue }
        $key = $binding.repositoryId+'/'+$relative
        if ($paths.Contains($key)) { $hit = $true }
        if ($related.Count -lt 6) { $related += $key }
    }
    if (!$hit) { continue }
    $tasks = @($source.provenance | Where-Object { $_ -and $_.PSObject.Properties['taskId'] -and $_.taskId -match '^[A-Za-z0-9._-]{1,120}$' } |
        ForEach-Object { $_.taskId } | Select-Object -Unique -First 3)
    [ordered]@{
        name=$source.id; version=$source.version; freshness=$source.freshness; revision=$source.sha256
        priorTasks=$tasks; relatedPaths=$related
    }
    if (++$emitted -ge 8) { break }
}
