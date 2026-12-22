# Task code graph

Use the graph to choose files to inspect and tests to consider. Confirm relationships against the current source, build and test output. The host never promotes these hints to verified knowledge or uses them to pass a review gate.

## How agents receive it

During an active dispatch, the host uses the repository map, task name, selector, recipient-visible artifact summaries and changes since the workspace base. It returns up to three matches, three incoming and three outgoing file links, and three candidate test paths per repository. The preview is in `context-pack.json` under `repositoryMaps[].codeGraph` and in the signed `get_context_pack` response under `codeGraphs`. The latter contains only the permitted repository IDs, revisions, source fingerprints and previews.

One assigned repository is enough. A task limited to a client repository still discovers the shared library and API if their repositories are enabled in the same project. Paths are prefixed with the repository ID in multi-repository results. The host checks the complete assignment before indexing. A mixed-project task, a substituted clone path, an origin mismatch or a lost lease cannot contribute files.

The host resolves read-only siblings from the task project's repository IDs, excluding the actual assignment. It reads committed blobs from the configured clone source or local Git object database, never from another task or the developer's working tree. Remote repositories require an exact canonical origin match and the local `refs/remotes/origin/<baseBranch>`. Local-only repositories require the configured local origin path and `refs/heads/<baseBranch>`. The configured default base branch applies when omitted. This does not fetch or update branches. The locally available base commit can lag the remote. Missing or mismatched sources are marked `unavailable`. Never infer a clean impact assessment from a partial snapshot.

Only `codeGraphBinding.repositoryIds` can have task workspaces. The separate `readOnlyRepositoryIds` collection grants graph inspection only. No new checkout, lease, build, edit, delivery or write permission follows. The first preview's `projectSources` lists the revisions, status and provenance. Edits to a dependency need their own authorized scope.

The host selects Requirements Analyst, Developer, Reviewer, Review Verifier and Knowledge Keeper. Other roles, ordinary chat and background jobs receive no graph through this interface. This feature adds no role permissions. The preview is pinned at dispatch. A Developer can refresh impact after editing using the local command below when their tooling permits it.

When there are few or no matches for task terms or changed files, a multi-repository preview fills the remaining slots with a small sample of cross-repository package and HTTP links. Matches with `reason: project-contract` are navigation suggestions. They do not imply that this task changes those contracts. Use `-ProjectScope -Mode preview` without a query for this automatic selection.

## Focused queries

Use the assigned execution context in PowerShell 7 with Git and Node.js 22+. Run from the ecosystem checkout. Use the actual bound profile and task values.

```powershell
$binding = @{
    TaskId = $taskId
    RepositoryId = $repositoryId
    RunId = $runId
    LeaseId = $leaseId
    ConfigPath = $configPath
}
& ./scripts/Get-TaskCodeGraph.ps1 @binding -Mode status
& ./scripts/Get-TaskCodeGraph.ps1 @binding -Mode search -Query PriceCalculator
& ./scripts/Get-TaskCodeGraph.ps1 @binding -Mode context -Query src/PriceCalculator.cs -Depth 1
& ./scripts/Get-TaskCodeGraph.ps1 @binding -Mode impact -Query PriceCalculator -Depth 2 -Limit 8
& ./scripts/Get-TaskCodeGraph.ps1 @binding -Mode impact
```

Search returns matching files with a best matching declaration where available. Context walks both directions. Impact walks dependents and collects likely tests. Without a query, impact starts at indexed changed and untracked files relative to the workspace base. A deleted file has no current definitions. Check the original diff separately. Depth ranges from 1 to 3 and the limit from 1 to 20 per list. Each edge points from the consuming file and its line to the referenced file. The result is a file neighborhood, not an exhaustive list of call sites.

To investigate contracts across the assigned repositories and read-only siblings, omit `RepositoryId` and use the explicit project scope.

```powershell
$projectBinding = $binding.Clone()
$projectBinding.Remove('RepositoryId')
& ./scripts/Get-TaskCodeGraph.ps1 @projectBinding -ProjectScope -Mode context -Query 'Example.Shared'
& ./scripts/Get-TaskCodeGraph.ps1 @projectBinding -ProjectScope -Mode impact -Query 'OrdersController.cs'
& ./scripts/Get-TaskCodeGraph.ps1 @projectBinding -ProjectScope -Mode impact
```

## Signed reads

Start with `{"graphMode":"contracts"}` in `get_context_pack` to enumerate cross-repository links touching the assignment. Use `offset` with the returned `nextOffset`, and optionally filter via `query` on package, route or path. The limit defaults to eight and cannot exceed twenty. Entries with `reason: path-only` in file searches can be opened by path, but their symbols have not been analyzed. A read-only sibling index keeps up to 80,000 eligible file paths even when the more expensive symbol extraction budget is exhausted.

The five code-reading roles can use `get_context_pack` without any shell or sibling working directory. Use no arguments for the normal preview. For a graph-only read, use `{"graphMode":"context","query":"Example.Shared"}`. Other supported modes are `search` and `impact` with a query. To inspect a sibling use `{"graphMode":"source","query":"library/src/SharedSdk.cs","startLine":1,"maxLines":40}` with the exact returned repository ID and path. Only indexed regular source files from the signed sibling commit are eligible. The server verifies the graph digest and Git tree entry and returns at most 80 lines and 8,000 characters. These requests never refresh a cache. Renew the dispatch after a snapshot changes.

## From source to project history

1. Start from the package, endpoint, symbol or changed paths. Regular symbol-name matches stay inside a single checkout. The graph joins repositories only through recognized contracts.
2. A NuGet edge joins a project file containing a literal `PackageReference Include` to a unique producer by `PackageId`, with `AssemblyName` or the project filename as a labelled fallback. Check central versions and actual feed publication separately. A directory ownership edge is an inference. It is not proof of MSBuild inclusion.
3. HTTP candidates match verb and normalized path. The extractor recognizes common ASP.NET controller attributes and minimal APIs, literal client calls and interpolated path parameters. It ignores query strings. Confirm the service address, route prefix, API version and runtime configuration. An ambiguous handler is skipped. Routes built at runtime can be missed.
4. The signed `get_context_pack` response includes up to eight `codeGraphHistory` pointers. Only validated catalog metadata for verified records visible to the role, matching the exact project and a preview path, can contribute. Check each record's freshness, version and source bindings with `read_knowledge`. Use `list_knowledge` for prior decisions when a symbol has moved or the preview is empty. Private transcripts and unpublished task files are excluded.
5. The agents validate both ends in source. Knowledge Keeper records supported findings and both repository revisions through the existing publication process. Later tasks can link the published evidence back to current code. A shared record alone does not establish a dependency.

## Evidence and limits

- C#, JavaScript/TypeScript including JSX/TSX, Python and PowerShell use bounded lexical extraction. A resolved JS/TS relative import has confidence `relative-import`. Calls and type references are `inferred` from names within a language family. Ambiguous names are skipped unless a single direct import disambiguates them. This cannot resolve dynamic dispatch, reflection, complex aliases or all multiline signatures.
- The index skips hidden paths, generated output, dependencies, links, binary files and files over 512 KiB. It stops near 20,000 files, 96 MiB of source or 400,000 extracted facts per repository. The host allows up to 100 seconds for the Node process and stops starting sibling scans after 60 seconds. Unsupported languages remain visible through the assigned structural map. `partial`, `truncated`, `ambiguous` and `skipped` report different limitations. An empty result never proves there are no callers or affected tests.
- A single disposable JSON cache per task and repository lives under the task state directory in `code-graph/<project-id>/`. It holds paths, digests, identifiers, package and route metadata, and relationships, without source bodies or queries. Unchanged source fingerprints reuse the index. On a changed fingerprint the index checks file digests, reparses changed files and reconnects edges. Changing the generator invalidates the cache. Task workspaces and product branches are never modified by graph discovery.
- The command checks project membership, repository scope and the active manifest run and lease, then verifies the source fingerprint again. If the optional preview fails, the host returns `unavailable`. Continue with authorized targeted code inspection. Keep normal evidence and validation requirements. Invalid scope is rejected before source access.
- Run `tests/Test-TaskCodeGraph.ps1` for the Git fixture and `tests/Test-McpKnowledge.ps1` for signed context delivery and role isolation.
