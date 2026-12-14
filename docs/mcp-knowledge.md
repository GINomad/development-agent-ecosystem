# MCP knowledge and skills

All eight workflow roles, including Developer, use `ecosystem-read` as the priority source for task context, knowledge and skills. This is a task/run/lease-bound read-only server, not a code editor or publishing tool. Health recovery explicitly suppresses MCP to avoid depending on the service being repaired.

Start with `get_context_pack`, `list_knowledge`, and `list_skills`. Select the relevant catalog IDs and pass them as `name` to `read_knowledge` or `read_skill`. Catalog calls accept `query`, `offset`, and `limit` (1–50). Reads accept `startLine` and `maxLines` (1–200); follow `nextOffset` or `nextLine` when necessary. Each response includes its source, revision, retrieval time, and truncation state. Sources larger than 4 MiB require a focused entry or an explicit file fallback.

The signed session catalogs configured global knowledge, the domain knowledge of enabled projects matching the task's repositories, and configured role/project skills. Callers cannot supply arbitrary filesystem paths. Reads reject changed source revisions and reparse points. Private checkpoints are not public artifacts; Reviewer cannot access `review-verification.json`, including through context-pack artifact summaries. Existing verification, human approval, comment routing, and publication gates still apply.

If MCP is disabled, unavailable, missing the required source, or unable to return sufficient bounded evidence, log `Write-AgentActivity.ps1 -Operation mcp-file-fallback -Target '<tool/source>' -Details '<specific reason>'` before the narrow file read. Repository code search, edits, tests, and trusted state-changing scripts continue through their existing tools. Recoverable source/tool rejections are counted as failed calls but do not by themselves open the server circuit; transport failures retain the existing recovery path.

Local server call metrics are the authoritative source for actual usage across Codex, Claude, and Copilot. Successful knowledge/skill reads also emit observed `read` events with source revisions to `knowledge-usage.jsonl`; catalog selection alone is not a content read. Role metrics count calls from the current attempt, distinguish configured from effective mode, and include recorded fallback reasons. Merely connecting the server is never counted as a call. Historical role metrics are not rewritten.

Validate with `tests/Test-McpKnowledge.ps1`, `tests/Test-McpResilience.ps1`, and `scripts/Test-AgentEcosystem.ps1`. The knowledge test sends real JSON-RPC calls to a PowerShell server process for all eight roles and checks scoped sources, pagination, revisions, rejected paths, Reviewer isolation, and per-call metrics.

## Indexed project knowledge

The /knowledge dashboard is the independent project catalog. Run scripts/Update-KnowledgeCatalog.ps1 once for initial indexing and after an explicit knowledge import. Normal Knowledge Keeper publication refreshes the index automatically before completion. It includes configured global/project roots, exact-hash published task artifacts and repository maps. Private checkpoints, failed/unpublished task artifacts, project skills and exported instruction bundles are excluded. Old files are not rewritten. The coverage report identifies excluded unreadable or oversized sources and missing roots.

Catalog records live under STATE_ROOT/knowledge-catalog, outside Git. IDs are stable per project and knowledge ID (or document path); immutable content versions and task/discussion provenance are retained. Repeated unchanged indexing does not create versions. Legacy documents are labelled unreviewed, inferred classifications are identified, and code-bound knowledge remains unvalidated until source evidence is rechecked; a matching file hash alone is not semantic verification. Source-missing and superseded knowledge remains auditable.

MCP 1.3 extends existing list_knowledge with projectId, category, tags (all requested tags must match), freshness and status. query searches indexed title, description, tags and content. entry/ IDs return readable paginated content plus metadata, knowledge version and provenance. Sessions remain task/role/project scoped, signed and revision bound. Refresh a session after publication to see new versions. Legacy file IDs and existing tools remain valid. No write-capable MCP tool is introduced.

New knowledge-update artifacts use schemaVersion 2.0 with title, description, applicability, category, tags and discussionIds. Legacy artifacts remain readable and valid; missing provenance is never inferred as verified evidence. Category labels are architecture & design, coding standards and practices, and business. Tags such as tech-debt, coding-standard, discussion, proposals and business-flow/<name> are derived from existing content and maintained by Knowledge Keeper.

Every new final or partial publication binds the exact knowledge-update SHA-256. The index must contain that artifact before a knowledge-indexed receipt is emitted, and final closure requires the receipt for the exact outcome and artifact hash. Old completed tasks with only a bound completed summary may be imported as unreviewed when the knowledge file predates that publication. Their original claimed status is preserved in provenance; legacy import never promotes an unbound statement into verified guidance. Unpublished current-task artifacts, including failed or running work, remain excluded.

## Obsidian navigation

An enabled local Agent Knowledge vault can add a navigation link to an indexed
`read_knowledge` result at `data.knowledge.obsidianUri`. The signed session
records the link only when the published marker matches the catalog index
and the scoped card exists. The card is a live projection. For reproducible
evidence retain the revision and provenance returned by MCP. A refresh after
session creation can move the link to a newer version. Personal notes are
outside the MCP catalog. The desktop application can remain closed.

Workspace Insights shows publications, last successful export and last check,
catalog and Wiki coverage, and the selected project's observed MCP reads with
a link. A read counts a returned page, including pagination. It does not
measure desktop opens, time spent reading, or approval of unverified claims.
