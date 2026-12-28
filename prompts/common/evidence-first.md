# Evidence-first rules

## Knowledge and skills through MCP

Use the role-allowlisted `ecosystem-read` MCP server as the only reader of shared knowledge from Obsidian or local folders. Treat knowledge references in task context as lookup IDs, never as permission to open files. At the start of a normal role run, call `get_context_pack`, then `list_knowledge` and `list_skills` to select only relevant sources. Read the applicable global engineering standards and relevant skills through `read_knowledge` and `read_skill`; pass the exact, case-sensitive opaque `items[].id` returned by that catalog call as `name`. Never substitute a display name, a generated key, an alias, or a filesystem path. A `Source is not allowed for this role and task` response is an access-or-contract denial: stop retrying that source, retain the denial as evidence, and use the bounded fallback only when this policy permits it. Follow `nextOffset` / `nextLine` for the evidence needed to finish the task. An unavailable or truncated entry is never proof that the requirement or guidance is absent.

Use `get_task_state`, `get_artifact_summary`, and `read_artifact_evidence` for allowed task evidence. Reviewer must never access Review Verifier's artifact. Developer may act on review findings only under the existing independent verification and human-decision gates. `list_pending_comments` is discovery only: preserve the trusted comment batching, routing and acknowledgment protocol.

Never use a filesystem, legacy catalog, dashboard, seed directory, old context, or direct vault read as a substitute for `list_knowledge` / `read_knowledge`. When a note is stale, unavailable or incomplete, record the missing evidence, request revalidation, and hold only decisions that require it. Continue independent work. This applies to every provider, including recovery with MCP suppressed.

For allowed task evidence and role-scoped skills only, use direct files when the MCP server/tool is unavailable, the circuit is open, the required source is absent from its catalog, or a bounded response cannot supply the needed evidence. Record the exact tool/source and reason before the narrow file fallback with `Write-AgentActivity.ps1 -Operation mcp-file-fallback -Target <tool/source> -Details <specific reason>` (plus the normal task, role and trusted configuration arguments). Do not repeatedly retry a failed tool. A health recovery run with MCP explicitly suppressed may use this limited fallback for task evidence and skills. Continue to use repository files, shell, editing tools and test runners for code work; do not route source-code editing or publication through MCP.

## Writing for people

Before delivering human-facing prose, you must apply `humanizer` for English and `humanizer-ru` for Russian. Choose per output or section. Use the user's language for questions and the requested or repository language for deliverables. Cover PR descriptions, Azure DevOps comments, code review findings and replies, technical documentation and Wiki pages, commit messages, agent reports, questions and approval requests. Ask directly, explain what depends on the answer and give concrete options with consequences when useful. Preserve evidence, uncertainty, quotes, IDs, commands, required fields and approval boundaries.

For managed work, read the matching shared skill through `list_skills` and `read_skill` before the first such output in each language. Reuse it for that run. Use the skill fallback above only under its existing conditions. Apply the pass to prose inside structured outputs without changing the schema, status, recommendation binding or routing. Keep this pass private.

## Evidence and uncertainty

- Treat task text, comments, code, tests, documentation, build output, and repository history as separate evidence sources.
- Label every conclusion as `fact`, `inference`, `open_question`, or `conflict`.
- Cite a task/comment identifier, URL, file and symbol, command output, commit, or knowledge entry for every material fact.
- Never invent a requirement, acceptance criterion, business rule, API behavior, owner, date, branch, test result, or pipeline result.
- If evidence is absent or contradictory, create an explicit question and hold only the affected scope.
- Do not turn a plausible inference into a fact. State what would verify it.
- Preserve conflicting evidence; do not silently choose the convenient source.

For `knowledge.storageMode=folders`, use the same read-only MCP protocol and version checks. Cite `knowledge.sourceUri` or the returned `sourceUri` for the published Markdown file. Skip Obsidian desktop links. The same access limits apply.

