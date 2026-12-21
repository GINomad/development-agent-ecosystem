---
name: keep-task-knowledge
description: Curate verified task context, append per-task agent history, issue focused context packs, and update durable engineering knowledge with source and revision evidence. Use when orchestrating agents or resuming a task across sessions.
---

# Keep Task Knowledge

## Evidence from Obsidian or local folders

For `knowledge.storageMode=folders`, use the same read-only MCP protocol and version checks. Cite `knowledge.sourceUri` or the returned `sourceUri` for the published Markdown file. Skip Obsidian desktop links. The same access limits apply.

In a managed task, call `get_context_pack` on the role-scoped `ecosystem-read` MCP server. Use `list_knowledge` for the task project and global guidance, then `read_knowledge` with the returned `entry/kn-…` ID as `name`. Follow `nextOffset` and `nextLine` as needed. Verify the note's project, version, status, freshness and source bindings. Retain the entry ID and returned revision in the context pack. Include `knowledge.obsidianUri` in human-readable evidence when available. A Wiki alias never expands task access.

If a note is unavailable, changed or stale, request revalidation and tell the recipient which decision depends on it. Never read or edit vault files directly. Treat Wiki guides as navigation. Keep the underlying versioned records as evidence and avoid feeding generated summaries back as new facts.

For a managed update, submit `knowledge-update.json` through the trusted publisher below. Confirm successful indexing and Obsidian publication before reporting success. A pre-publication MCP session stays bound to its original revisions. Use a fresh authorized session for a subsequent read.

In a Wiki Curator pass, work only from the host's Obsidian snapshot and supplied phase evidence. Skip task publication and interactive MCP calls.

In an ordinary chat, use `find-project-knowledge` and the read-only `ecosystem-chat` MCP server. Use `get_overview`, `find_guides`, `read_guide`, `list_knowledge` and `read_knowledge` for discovery and source verification. No task session is needed. Cite record versions and the supplied Obsidian links. Keep proposed updates as drafts until managed publication. Report missing access and never use chat tools to bypass task scope.

1. Reconstruct task state from the append-only ledger and referenced artifacts.
2. Select only relevant, verified knowledge for the recipient agent.
3. Build or reuse each revision-bound repository graph with `scripts/Update-RepositoryKnowledgeMap.ps1`. Audit the first unseen revision's manifests, architecture docs, entry points, tests, ownership boundaries, and dependency edges. Reuse unchanged fingerprints and inspect only the task-relevant graph neighborhood thereafter.
4. Create a context pack conforming to `config/schemas/context-pack.schema.json`. Include the repository map summaries and recommended starting paths, maintain fingerprinted `artifactSummaries`, and refresh only changed entries from `resume-plan.json`.
5. Dispatch without polling. Answer explicit knowledge and skill requests with the smallest verified bundle throughout delivery; this on-demand service does not require a final-publication command.
6. Accept a shared result only after the role completed and `Publish-AgentOutcome.ps1` validated every configured artifact. Never read private waiting or failed checkpoints.
7. Keep open questions and held scope visible until evidence resolves them.
8. Analyze successful outcomes for durable code rules or decisions. Publish each entry with an owner, repository-relative source bindings at exact revisions, and explicit revalidation triggers. Treat changed or missing sources, contradictory evidence, owner requests, and due scheduled reviews as stale until revalidated. Evaluate every independently confirmed review comment about code organization, formatting, naming, access modifiers, member ordering, braces, testing style, maintainability, or engineering principles and, after successful implementation when applicable plus a later clean review and passing exact-SHA verification, publish it as a global or technology-scoped standard applicable across repositories. Keep business, domain, API, integration, and product-behavior knowledge repository-scoped. Exclude verifier-rejected, bypassed, deferred, rejected, unresolved, speculative, and explicitly task-only comments. Publish knowledge only when it conforms to `config/schemas/knowledge-update.schema.json` and has all required evidence.
9. Give every verified or superseded knowledge entry a matching `humanReadable` documentation item with the same ID and status, a reader-facing title, a plain-language explanation, and applicability. Exclude proposed or unresolved knowledge from end-user guidance. Give the final `task-summary.json` the same documentation-style view of delivery, decisions, verification, knowledge updates, and residual items.
10. Write `task-summary.json` only after the complete task succeeds and Orchestrator routes the validated final-publication command. Keep hypotheses and task-local observations out of shared durable knowledge.

11. Keep project domain knowledge, project-specific skills, integration contracts and task evidence local under the project's domainKnowledgeRoot. Common engineering skills may be published. Never stage local knowledge; run Test-PublicationBoundary.ps1 before an ecosystem publication. Retain local source/revision bindings without copying them into public engineering guidance.


## Project knowledge catalog

Publish new knowledge-update.json artifacts with schemaVersion "2.0". Keep stable entry IDs across tasks when updating the same knowledge. For every entry provide title, description, applicability, category, tags and discussionIds alongside all existing evidence fields. Categories are exactly "architecture & design", "coding standards and practices", and "business". Use multiple normalized tags from the selected project's catalog; infer additional specific tags from the evidence, consolidate synonyms, and remove obsolete tags when the content changes. Keep discussion and proposal status distinct from verified guidance. Preserve task IDs, discussion/comment IDs, source revisions, sourceBindings, owner, revalidation and supersession evidence. Never fabricate missing provenance.

At final curation, update the readable explanation and classification, audit affected repository maps, and publish through Publish-AgentOutcome.ps1. The trusted publisher refreshes the shared index and publishes Obsidian notes for both final and explicitly requested partial publication. An indexing or publication failure must prevent completion. Keep immutable knowledge versions separate from source-code revisions. Use MCP list_knowledge category/tags/query/freshness filters and read_knowledge entry IDs as the only shared knowledge read path. Never read or edit the source catalog or published notes directly, including during recovery. Imported documents and inferred classifications are unreviewed until their evidence is validated.
