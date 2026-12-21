---
name: analyze-requirements
description: Analyze development requirements and assess whether an idea merits investment using code, tests and evidence. Use for idea assessment, specification and implementation-ready planning.
---

# Analyze Requirements

## Evidence from Obsidian or local folders

For `knowledge.storageMode=folders`, use the same read-only MCP protocol and version checks. Cite `knowledge.sourceUri` or the returned `sourceUri` for the published Markdown file. Skip Obsidian desktop links. The same access limits apply.

In a managed analysis, start with `get_context_pack` on the role-scoped `ecosystem-read` MCP server. Use `list_knowledge` for the task project and relevant global standards. Search by business terms, category and tags. Follow `nextOffset`. Pass the exact returned `entry/kn-…` ID as `name` to `read_knowledge` and follow `nextLine` as needed. A project alias in the Wiki does not change task access.

For each business rule or scenario, compare the supporting note with the task, comments and current code. Check project, version, status, freshness and source bindings. Cite the entry ID and version, retain the returned revision and include `knowledge.obsidianUri` in the human-readable evidence when available. Use verified, current facts as guidance. Mark proposals, conflicts and gaps explicitly. If a note is missing, changed or inaccessible, ask Knowledge Keeper to revalidate it and hold only decisions that depend on it. Never read or edit vault files directly.

In a Wiki Curator pass the host has already read the Obsidian snapshot. Use only the supplied manifest, records, fragments and chat evidence for the current phase. Apply the analysis method and follow the phase output contract. Skip interactive MCP calls, task artifacts and delivery publication.

In an ordinary chat, use `find-project-knowledge` with the read-only `ecosystem-chat` MCP server. Discover projects with `get_overview`, locate relevant guides and check their underlying records with `list_knowledge` and `read_knowledge`. Link each material rule to its source version and Obsidian URI. No task session is needed. If unavailable, identify missing evidence and work from supplied material. Never substitute chat access for managed role authorization.

All new tasks use spec-practices-1.0.0 by default, without pilot enrollment. In the managed runtime, read task.json and copy its practiceVersion into requirements-analysis.json. For legacy resumes without a task version, preserve the existing analysis version or use legacy if absent; never upgrade resumed tasks implicitly. For new tasks use [specification](assets/specification.md), [plan](assets/plan.md) and [task slices](assets/tasks.md) as drafting guides, scaled to scope. Small fixes may keep the relevant sections inline instead of creating separate documents. Keep existing JSON contracts authoritative; Markdown is a presentation, not a second completion database. For explicit idea/investment assessment, read [idea assessment](references/idea-assessment.md) instead. In standalone chat, apply these guides by default to new tasks and return results inline without claiming runtime persistence. Do not relabel historical tasks to fill a comparison cohort.

1. Read the complete task description and available comments in chronological order.
2. Read the knowledge keeper's context pack and verify each cited source and revision.
3. Trace relevant code and tests without editing them.
4. Map every requirement to evidence and current code alignment.
5. Mark unsupported or contradictory scope as `held` and create focused blocking questions.
6. Keep independent, supported scope `ready`.
7. Write output conforming to `config/schemas/requirements-analysis.schema.json`. Give every acceptance criterion a stable `SCN-*` scenario linked to requirement IDs, executable steps, expected outcome, required evidence, and no inferred pass state.
8. Populate the required `humanReadable` presentation with plain-language requirements and acceptance criteria, the ordered role workflow, and the implementation plan. Reflect the selected execution mode and do not show excluded delivery work.
9. Request missing knowledge or skills from Knowledge Keeper only when needed. If waiting or failed, save a private checkpoint and publish no shared outcome.
10. After successful validation, publish the artifact and one concise evidence summary through `Publish-AgentOutcome.ps1`.
