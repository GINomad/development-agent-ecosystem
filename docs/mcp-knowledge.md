# MCP knowledge and skills

`knowledge.storageMode` chooses `obsidian` (default) or `folders`. Both use the same validated snapshot and role scopes. Chat responses include `sourceUri`. Folder publications open as local Markdown files under `knowledge-files/Agent Knowledge/Published` and require no desktop application. References to the Obsidian snapshot below apply to this same published folder in local mode.

All eight workflow roles, including Developer, use `ecosystem-read` for task context and skills. Shared knowledge is available through the configured MCP reader. This is a task/run/lease-bound read-only server, not a code editor or publishing tool. Health recovery explicitly suppresses MCP to avoid depending on the service being repaired.

Start with `get_context_pack`, `list_knowledge`, and `list_skills`. Select the relevant catalog IDs and pass them as `name` to `read_knowledge` or `read_skill`. Catalog calls accept `query`, `offset`, and `limit` (1–50). Reads accept `startLine` and `maxLines` (1–200); follow `nextOffset` or `nextLine` when necessary. Each response includes its source, revision, retrieval time, and truncation state. Sources larger than 4 MiB require a focused entry or a smaller publication.

The signed session catalogs configured global knowledge, the domain knowledge of enabled projects matching the task's repositories, and configured role/project skills. Callers cannot supply arbitrary filesystem paths. Reads reject changed source revisions and reparse points. Private checkpoints are not public artifacts; Reviewer cannot access `review-verification.json`, including through context-pack artifact summaries. Existing verification, human approval, comment routing, and publication gates still apply.

If MCP is unavailable, the note is missing or its revision has changed, request a refreshed publication and session. Hold decisions that depend on the missing evidence. Never open managed knowledge files, vault files, authoring records or their backups as an agent fallback. Code inspection, authorized task evidence, skills, tests and trusted publication continue within the normal role policy. Record permitted non-knowledge file fallbacks in the activity log.

Local server call metrics are the authoritative source for actual usage across supported runners. Successful knowledge/skill reads also emit observed `read` events with source revisions to `knowledge-usage.jsonl`; catalog selection alone is not a content read. Role metrics count calls from the current attempt, distinguish configured from effective mode, and include recorded fallback reasons. Merely connecting the server is never counted as a call. Historical role metrics are not rewritten.

Validate with `tests/Test-McpKnowledge.ps1`, `tests/Test-McpResilience.ps1`, and `scripts/Test-AgentEcosystem.ps1`. The knowledge test sends real JSON-RPC calls to a PowerShell server process for all eight roles and checks scoped sources, pagination, revisions, rejected paths, Reviewer isolation, and per-call metrics.

The signed `get_context_pack` response can include [code graph previews](code-graph.md) for the current role and project repositories. The host generates these before dispatch. MCP accepts `graphMode` and `query` for pinned search, context, impact or an indexed read-only sibling source excerpt. It returns no cache path, accepts no checkout path and cannot rebuild an index. `codeGraphsOmitted` indicates that the previews would exceed the response budget.

## Ordinary chats and background jobs

| Reader | What it receives | Where to check |
|---|---|---|
| Connected chat | `ecosystem-chat` discovers enabled projects, aliases, skills, roles and the published library | `get_overview`, `find_guides`, `read_guide`, `list_knowledge`, `read_knowledge` |
| Managed workflow | `ecosystem-read` applies role, repository and session boundaries | Signed task session and its per-role tool inventory |
| Wiki Curator | Pinned shared skills and a snapshot of approved sources | Wiki input manifest and the resulting guide citations |
| PR Review Monitor | Shared reviewer skills and verified, eligible Obsidian records for the repository | Local review context pack for the exact commit |

For [chat installation](installation.md#optional-components), use the same profile and stable checkout as the ecosystem. In chat search by a short product term. Follow `nextOffset` even for an empty full-text batch and pin the `revision` on continued reads. The guide returns up to 24 references, prioritizing inline citations. Compare `citedVersion` with the published `version` and inspect freshness. A discussion-only guide may have no primary record. Report an unresolved question when a source cannot be verified.

The background jobs receive selected input through the host. Keep interactive review MCP disabled. An ordinary chat registration never grants an agent additional access.

## Indexed project knowledge

The /knowledge dashboard is the independent project catalog. Run scripts/Update-KnowledgeCatalog.ps1 once for initial indexing and after an explicit knowledge import. Normal Knowledge Keeper publication refreshes the index automatically before completion. It includes configured global/project roots, exact-hash published task artifacts and repository maps. Private checkpoints, failed/unpublished task artifacts, project skills and exported instruction bundles are excluded. Old files are not rewritten. The coverage report identifies excluded unreadable or oversized sources and missing roots.

Catalog records live under STATE_ROOT/knowledge-catalog, outside Git. IDs are stable per project and knowledge ID (or document path); immutable content versions and task/discussion provenance are retained. Repeated unchanged indexing does not create versions. Legacy documents are labelled unreviewed, inferred classifications are identified, and code-bound knowledge remains unvalidated until source evidence is rechecked; a matching file hash alone is not semantic verification. Source-missing and superseded knowledge remains auditable.

MCP 1.3 extends existing list_knowledge with projectId, category, tags (all requested tags must match), freshness and status. query searches indexed title, description, tags and content. entry/ IDs return readable paginated content plus metadata, knowledge version and provenance. Sessions remain task/role/project scoped, signed and revision bound. Refresh a session after publication to see new versions. Legacy document IDs resolve only as aliases of scoped published cards. No write-capable MCP tool is introduced.

New knowledge-update artifacts use schemaVersion 2.0 with title, description, applicability, category, tags and discussionIds. Legacy artifacts remain readable and valid; missing provenance is never inferred as verified evidence. Category labels are architecture & design, coding standards and practices, and business. Tags such as tech-debt, coding-standard, discussion, proposals and business-flow/<name> are derived from existing content and maintained by Knowledge Keeper.

Every new final or partial publication binds the exact knowledge-update SHA-256. The index must contain that artifact before a knowledge-indexed receipt is emitted, and final closure requires the receipt for the exact outcome and artifact hash. Old completed tasks with only a bound completed summary may be imported as unreviewed when the knowledge file predates that publication. Their original claimed status is preserved in provenance; legacy import never promotes an unbound statement into verified guidance. Unpublished current-task artifacts, including failed or running work, remain excluded.

## Obsidian publication and reading

1. Knowledge Keeper audits repository maps and prepares a versioned update with sources, decisions, applicability, ownership and revalidation rules. A chat confirmation must link the exact discussion and evidence. See [chat evidence](chat-knowledge.md).
2. The trusted publisher validates the outcome, indexes the artifact, and publishes the matching Markdown generation. Final and partial publication require matching receipts. A failed export is retried using the indexed revision. Personal notes are outside the managed directory.
3. The exporter places one card per ID in `Published/Catalog`. Historical source links point to these cards. The vault index binds each body range to its card hash. A receipt outside the vault pins the index. The authoring index hash detects an unpublished revision. Keep both stores local and private.
4. MCP binds allowed entries to the task, role and project. Search and paginated reads verify the exact Markdown bytes. Read results include version, freshness, source evidence and `data.knowledge.obsidianUri`. Treat unreviewed, superseded or stale claims as evidence for investigation only.
5. The Wiki Curator and PR review monitor use the same MCP reader in their trusted hosts. They receive scoped inputs without arbitrary filesystem or server access. Wiki generation retains its evidence, incremental refresh and resume checks. An obsolete topic points to current evidence while awaiting regeneration.
6. In Obsidian start at `Published/Home.md`, use `Catalog.md` for current facts and project maps, and `Review.md` for the review queue. Search, backlinks and local graph navigation complement repository analysis. Keep personal notes in `Personal`. Editing managed files is unsupported. The next publication replaces them.

The desktop application can remain closed. Workspace Insights counts actual returned MCP knowledge pages for the selected project, separately from historical navigation links. Catalog selection, desktop opens and source validation are distinct events.
