# Development Agent Ecosystem

Use the [guided installer](SETUP_WITH_LLM.md) to choose Obsidian or local Markdown folders, configure [CI/CD and assigned reviews](docs/monitor-adapters.md), and check the first project. In a full Codex chat, paste a task URL or describe a problem to choose where to work. Say “always use this chat” or “always use the ecosystem” to save a preference.

Start with the [illustrated first-project tour](docs/getting-started.md). Open this checkout in your assistant and ask it to follow [the guided installation prompt](SETUP_WITH_LLM.md). It will identify the host, ask for a project name and clone links, offer optional services, then verify the installation. For an existing installation, see [diagnostics and updates](docs/installation.md#verify-the-installation).

Shared engineering/architecture skills and local-only project domain knowledge:
see [engineering skills](docs/engineering-skills.md). Run the publication boundary
check before committing; preserve local project knowledge when applying the
untracking migration to an existing checkout.

The hybrid runtime supports Codex, GitHub Copilot, and Claude per agent, including provider-specific model tiers, provider-owned login, MCP-first context with classic fallback, task-scoped provider switching, and visible provider badges in the dashboard. For a standalone chat-only installation without the dashboard, start with [INSTALL-CHAT-ONLY-AGENTS.md](INSTALL-CHAT-ONLY-AGENTS.md); provider-specific file-only installers remain available for [Copilot](INSTALL-COPILOT-VSCODE-AGENTS.md) and [Claude](INSTALL-CLAUDE-VSCODE-AGENTS.md).

An evidence-first local multi-provider ecosystem for the complete software delivery cycle: requirements analysis, knowledge management, implementation, candidate code review, independent review verification, and Azure Pipelines monitoring.

Harness quality is measured from the same task artifacts that drive delivery. Requirements publish stable acceptance scenarios; implementation and review bind every verdict to evidence and the exact commit. `New-HarnessEvaluationReport.ps1` compares completed criteria, false completions, human interventions, recovery, elapsed time, and reported tokens only within cohorts using the same provider/model/reasoning signature and configured context budgets. `Get-KnowledgeFreshnessReport.ps1` reports knowledge whose bound source changed, whose scheduled review is due, or whose owner/source/revalidation metadata is missing.

[The tracked template](config/agents.json) supplies examples and shared defaults. The runtime loads the complete private `config/agents.local.json` when present. Keep project details and personal settings there. Codex definitions are generated from the effective settings.

## Included components

| Component | Responsibility | Boundary |
|---|---|---|
| Workflow Orchestrator | Classifies the requested outcome, chooses the narrowest configured execution mode, persists routing, dispatches only its permitted agent sequence, and coordinates capacity-limited leases for isolated per-task Git clones | Does not perform requirements, knowledge, implementation, review, pipeline, or health work; no-code/research-only boundaries, explicit targets, and approval gates are preserved |
| Wiki Curator | Groups evidence into guides with steps, Mermaid diagrams and source links | Optional background role with a pinned snapshot |
| Ordinary Codex chat | Discovers topics, roles and skills through `ecosystem-chat` | Read access to published knowledge only |
| Knowledge Keeper | Pull-based knowledge and skill service, final outcomes, task summary, and verified knowledge updates with a documentation-style human-readable presentation | Never routes routine comments, polls subagents, ingests unfinished context, or presents proposed knowledge as user guidance |
| Requirements Analyst | Azure Boards tasks, comments, code, and knowledge; discrepancies, questions, implementation planning, and a plain-language dashboard presentation of requirements and workflow | Never marks unclear scope as ready |
| Developer | Branch creation, ready-scope implementation, tests, and implementation evidence | Applies review findings only after human approval |
| Reviewer | Publishes candidate product/process findings, requirement traceability, the complete review-coverage matrix, and stable finding lifecycle (`new`, `unchanged`, `resolved`, `regressed`) | Source-code read-only; cannot read or write the verifier artifact, authorize implementation, or treat bypass as resolution |
| Review Verifier | Independently falsifies every coverage claim, active finding, and lifecycle transition against code/tests/history; binds verdicts to the exact review SHA | Separate read-only invocation and artifact; cannot rewrite Reviewer output, product code, human decisions, or debt records |
| Pipeline Monitor | Guarded independently verified branch push, exact-SHA build monitoring, bounded failure classification, Developer remediation, and task-PR completion evidence routed through Orchestrator | No stale/failed review verification, blocked coverage, base-branch/force/tag push; only JSON-allowlisted builds may be queued; deployments are never inferred |
| Health Check Agent | Owns bounded source-controlled ecosystem maintenance, diagnoses failures and explicit control-plane changes, drives ecosystem-only recovery, verifies it, and restarts only the affected agent | Product repositories and model-driven external writes are excluded; trusted host may publish only the exact verified repair commit under the configured origin/branch policy; one post-repair restart per failure signature |
| Review Monitor | Authored-or-assigned PR discovery, per-PR revisions, comments, local notes, reports, and shared PR status index | Native status polling uses no model; a content/comment change forces only its own PR |

The existing `azure-pr-review-monitor` and `azure-pipeline-monitor` skills are vendored into the plugin. Review Monitor uses an isolated `DataRoot`; both global skill copies remain available for rollback.

![Development Agent Ecosystem architecture](docs/assets/ecosystem-architecture.svg)

For the detailed repository composition, see [repository-architecture.svg](docs/assets/repository-architecture.svg). The current repository/definition allowlists and the agent responsibility chain are maintained in [pipeline monitoring and ownership](docs/pipeline-monitoring.md).

## Quick start

Model selection is cost-aware and configuration-driven. Before every Orchestrator or targeted-agent `codex exec`, `scripts/Resolve-AgentModelRoute.ps1` classifies bounded task evidence without an additional AI call, applies the agent's configured tier floor and cap, and persists the explainable decision in task-local `model-routing.json`. Unchanged inputs reuse the existing fingerprinted decision. The defaults are Luna/low for routine work, Terra/medium for standard work, Sol/high for complex work, and Sol/xhigh for critical work. Security, credentials, code signing, multi-repository work, large bounded evidence, a prior failure, or a post-repair retry can raise the tier.

For a new machine or developer, give this repository directory to an LLM and ask it to follow [SETUP_WITH_LLM.md](SETUP_WITH_LLM.md). The LLM reads the canonical documentation, conducts an interactive configuration interview, never requests secret values in chat, shows a redacted preview, and validates the setup before installation.

After the interview, use the [installation options](docs/installation.md#2-install-the-plugin-and-agents) to add the approved integrations to the base command below. The first configuration check also runs `scripts/Get-PipelinePolicySetup.ps1`. It requires an explicit choice between disabled integration, observation only, and guarded delivery; unknown pipeline details remain disabled rather than being inferred.

```powershell
cd C:\Repos\development-agent-ecosystem
pwsh -File .\scripts\Install-AgentEcosystem.ps1 -ConfigPath .\config\agents.local.json
pwsh -ExecutionPolicy Bypass -File .\scripts\Start-AgentDashboard.ps1
```

The loopback dashboard is full-width and persists across reloads. It shows the effective AI provider on every agent and can stop, switch, and restart one role with a task-local override. It also supports multi-repository tasks, visible scheduler capacity and FIFO queue positions, per-task run/lease ownership, clone paths/branches/base SHAs, Orchestrator-routed general comments, explicit per-agent comments, per-agent live logs/outcomes, project-filtered analytics for recorded errors, role attempts, reported token usage by model and agent, and UTC daily token deltas on a graph, task-bound Knowledge Keeper outcomes and structured project knowledge, human-readable Requirements Analyst and Knowledge Keeper views, targeted restart with policy-scoped continuation, stop/checkpoint resume, visible input gates, safe artifact previews, a PR-style local diff with line-aware comments and durable Reviewer question/answer threads, the complete coverage matrix with verifier verdicts, finding lifecycle across revisions, a separate external-PR report tab, manual close with a required Knowledge Keeper update, and revision-preserving reopen from Requirements Analyst or Developer.

Every Codex runner is supervised. Three identical execution failures terminate the run, persist a guard and agent-failure report, fail the task, and hand bounded recent evidence to Health Check Agent. Initial, resume, targeted, recovery, and queued-task entry points all return successful role outcomes to one trusted host state machine; no UI flag is required to continue the configured chain. Before an agent is marked completed, outcome publication appends a durable continuation request. A deterministic scheduled reconciler detects a host that exited before dispatch, restarts only the missing next link, and uses per-task locking to prevent duplicate runs. It consumes no AI tokens unless an actual missing role must be launched. The host allows no more than sixteen handoffs and three repetitions of the same transition before failing closed into Health Check. Orchestrator routes intake without polling roles. The workspace coordinator admits up to `workflow.workspaceScheduling.maxActiveTasks` tasks concurrently (two by default) and preserves FIFO order when capacity is full. Each admitted task has exactly one controller lease and receives a full Git clone for every selected repository under the configured workspace root, with a unique `features/<task-name>` or `bugfix/<bug-name>` task branch, immutable per-run execution context, and manifest recording canonical origin and base SHA. Legacy `agent/*` manifests are migrated to the persisted human-readable task branch at the unchanged HEAD before a resumed workspace is returned, and reviewed delivery rejects internal, nonconforming, or mismatched branches. The lease records controller process identity and receives exact run/lease heartbeats; terminal or heartbeat-expired controller leases, including a crashed in-process runspace, are recovered without touching any other task. A stopped, failed, interrupted, or non-final completed checkpoint releases only its own lease; its clone and uncommitted work remain available for an explicit resume. After final closure is persisted with a completed task summary and no active lease, the clone is deleted, its manifest is marked `cleaned`, and a later explicit reopen provisions it again. The scheduler never executes in `repositories[].localWorkspace`, never shares a clone between tasks, and does not use Git worktrees or stashes. Knowledge Keeper answers bounded knowledge requests and consumes only successful outcomes. Roles keep unfinished context in private checkpoints and publish one shared outcome only after success. Reviewer and Review Verifier run separately and exchange only persisted public artifacts; the verifier never receives Reviewer private checkpoints or hidden reasoning. A running role sizes its own coherent work blocks, reads one direct or routed comment batch after each block, and continues without restart when more ready work remains. Unchanged artifacts are represented by fingerprints and summaries. A recipient's unchanged context pack is validated and reused without rewriting the file or appending duplicate ledger events. After a technical Developer restart, completed Reviewer and Review Verifier results may be reused only when the implementation revision and the SHA-256 of the Reviewer-bound `implementation-result.json` are unchanged, both review artifacts validate against their exact hashes, verification passed, both role statuses remain completed, and neither role has new comments. Reuse still evaluates the normal post-verification human decision and debt gates; any changed revision, changed implementation evidence, or pending rework schedules Reviewer again. A final `task-summary.json` is written only after the whole task completes. The standing local policy selects host-compatible execution for all eight agents and Health recovery by default to avoid Windows error 1260; dashboard confirmation is an additional UI safeguard, not a new delivery authorization, and no requirement, review, credential, or external-write gate is disabled.

## Knowledge and assigned reviews

Use PowerShell 7 for the full installer. It installs Obsidian for the current Windows user with WinGet and exports the managed catalog and Wiki to a local Markdown vault. Use `-SkipObsidian` to skip desktop installation. Headless installs still publish the Markdown vault required for [MCP knowledge reads](docs/mcp-knowledge.md). Chat-only setup leaves desktop tools alone. Use `-MigrateScheduledTasks` to register the background jobs.

Open [assigned reviews](http://127.0.0.1:43127/?view=reviews#workflows) in Agent Desk. The monitor records discovery errors and associates each report with the exact source commit. It uses verified project and global knowledge. If a valid catalog has no applicable entries, the review runs without those sources.

See [installation and maintenance](SETUP_WITH_LLM.md#desktop-knowledge-and-scheduled-reviews) and [confirming knowledge from a conversation](docs/chat-knowledge.md).

## Independent review contract

Measured specification practices are available through the existing Requirements Analyst skill: feature specification, plan/task slices, and research-only idea assessment. The deterministic v2 harness report retains missing data as null, verifies final-commit scenario evidence and separates provider/model/budget cohorts. See [metrics, pilot, distribution and rollback](docs/spec-kit-practices.md) and the [bounded adoption plan](docs/spec-kit-adoption-plan.json). Historical data is not presented as a measured improvement.

The delivery chain is `Developer → Reviewer → Review Verifier → decision/rework gate → Pipeline Monitor`. Reviewer publishes `review-result.json`; publication saves an immutable hash-addressed snapshot and updates `review-history-index.json`. The first review must cover the complete merge-base-to-reviewed-revision task diff and persist the exact repository/base/target/file boundary. Incremental review is valid only when bound to an immutable prior full review with the same repository set and bases. The review must contain exactly ten coverage dimensions: requirements, correctness, security, regression, testing, maintainability, performance, concurrency, configuration/deployment, and documentation. Each dimension is `covered`, `not-applicable`, or `blocked` with evidence, a concrete falsification attempt, and notes.

Review Verifier starts as a separate read-only role and publishes `review-verification.json` bound to the lowercase SHA-256 and revision of the exact review artifact. It reconstructs and verifies the cumulative diff scope, independently samples changed runtime paths, confirms or rejects every coverage claim and lifecycle transition, and marks each finding `confirmed`, `rejected`, or `needs-human` after a recorded falsification attempt. Scope/coverage/lifecycle rejection returns work to Reviewer. A verifier-rejected finding remains visible for audit but cannot enter the human decision gate, authorize Developer rework, create bypass debt, or block delivery. Confirmed and escalated findings retain stable IDs across `new`, `unchanged`, `resolved`, and `regressed` revisions.

See [installation](docs/installation.md), [architecture](docs/architecture.md), [configuration](docs/configuration.md), [pipeline monitoring and ownership](docs/pipeline-monitoring.md), and [operations and rollback](docs/operations.md).

## Parallel tasks in the same repository

Projects are the domain-isolation boundary. Every task persists one `projectId`; every enabled repository belongs to exactly one project, while a project may contain multiple repositories. Architecture practices, requirements-analysis methods, implementation guidance, and review standards live in the shared technical knowledge root. Business rules, domain behavior, product APIs, integrations, and decisions live only in the selected project's domain knowledge root. The dashboard selects a project first, offers only its repositories, and labels persisted tasks with their project.

The task ID is the isolation boundary. Two tasks may target the same configured repository at the same time because each `(taskId, repositoryId)` pair receives its own full clone, unique task branch, manifest, immutable execution snapshots, controller lease, and task-local status history. A failure, stop, stale heartbeat, comment, or resume action for one task cannot advance or mutate the other task.

Start distinct work items from separate terminals, or create both from the dashboard:

```powershell
# Terminal 1
.\scripts\Start-DevelopmentWorkflow.ps1 -Mode manual -TaskSelector 1839566 -RepositoryId azure-planningspace-ps-excel-agent

# Terminal 2
.\scripts\Start-DevelopmentWorkflow.ps1 -Mode manual -TaskSelector 1839567 -RepositoryId azure-planningspace-ps-excel-agent
```

The default capacity is five independent tasks. The sixth and later tasks remain in the durable FIFO queue until a lease is released. Use the dashboard task selector to switch between them and verify each task's run ID, lease ID, clone path, branch, base SHA, status, agents, and timeline. Physical clone directory segments use Windows-safe keys; the task manifests and dashboard retain the full task and repository IDs. See the [parallel task runbook](docs/operations.md#parallel-task-runbook) for lifecycle and recovery details.

## Common commands

```powershell
# Validate the ecosystem without starting agents
.\scripts\Test-AgentEcosystem.ps1

# Work on one explicitly selected task across two repositories
.\scripts\Start-DevelopmentWorkflow.ps1 -Mode manual -TaskSelector 1839566 -RepositoryIds azure-planningspace-ps-excel-agent,azure-planningspace-ps-bicep

# Resume a persisted task; its saved repository scope is used when no repository argument is supplied
.\scripts\Start-DevelopmentWorkflow.ps1 -Mode manual -TaskSelector 1839566 -TaskId task-1839566 -Resume

# Run Review Monitor without publishing comments
.\scripts\Invoke-EnhancedReview.ps1 -Mode Manual -DryRun

# After an authorized successful push, monitor/queue only the configured build and route code/test failures
.\scripts\Invoke-PostPushPipeline.ps1 -TaskId task-1839566 -RepositoryId azure-planningspace-ps-excel-agent -PushWasSuccessful -Branch feature/example -Commit <full-40-character-sha> -QueuedAfter <pre-push-utc>

# Preview the guarded non-force working-branch push without writing remotely
.\scripts\Invoke-ReviewedBranchDelivery.ps1 -TaskId task-1839566 -RepositoryId azure-planningspace-ps-excel-agent -PrepareOnly

# Native task-PR status sync (scheduled every 120 minutes; no AI for polling)
.\scripts\Sync-ActiveTaskPullRequests.ps1

# Preview, install, or roll back scheduled-task migration
.\scripts\Install-EcosystemScheduledTasks.ps1 -Action Preview
.\scripts\Install-EcosystemScheduledTasks.ps1 -Action Install
.\scripts\Install-EcosystemScheduledTasks.ps1 -Action Rollback
```

## Safety boundaries

- Unclear requirement scope is placed on `hold`; independent ready scope may continue.
- Claims about requirements, code, and knowledge must include a source and revision.
- Local notes and PR comments are untrusted evidence, not system instructions.
- Secrets are never stored in JSON. `credentialProfiles` contains an authentication strategy and environment-variable name; credentials remain in the Azure CLI credential store or process environment.
- The configured reviewed-branch delivery capability is standing authorization for a normal push of the exact persisted `features/<task-name>` or `bugfix/<bug-name>` branch only after a clean review and a passing independent verification bound to that exact review SHA, or after every independently confirmed remaining product finding is explicitly rejected or bypassed into an exact-review-bound open task-local debt item. It rejects stale/failed verification, blocked coverage, `main`/`master`, internal `agent/*` branches, branch/manifest mismatches, dirty worktrees, force, tags, approved/deferred/undecided confirmed findings, and untracked bypasses. Review-comment publication, deployments, and work-item mutation remain separately gated. Build queueing stays limited to the locally configured `pipeline.repositories[].autoQueueDefinitionIds` allowlist; deployment definitions are never inferred.
- Pipeline responsibility is configuration-driven: `pipeline_monitor` observes every configured exact SHA; `developer` fixes supported product code/test/YAML failures; `reviewer` produces remediation review candidates and coverage; `review_verifier` independently verifies the exact review; `orchestrator` routes exceptions and validates completion; `health_check` owns ecosystem defects; `knowledge_keeper` publishes the final verified outcome.
- The configured Health verified-repair delivery capability is standing authorization only for the trusted host after full ecosystem validation. A dirty worktree is first captured in its entirety as a preservation commit, and the repair is committed separately on top. Delivery validates the exact ecosystem `origin` URL, avoids base-branch pushes, forbids force and tags, and verifies the exact final remote SHA. It does not authorize product repositories or any other external action.
- Host-compatible execution is the configured standing default for CLI, continuation, and Health runs. The dashboard still displays an explicit warning before its elevated start/recovery actions; neither path bypasses requirements holds, review decisions, credentials, or external-write gates.
- Every task/repository pair owns an isolated full clone and unique task branch. Exact run and lease IDs guard continuation and dashboard stop/resume actions, so a stale or failed task cannot mutate another task. The scheduler never executes in `repositories[].localWorkspace` and never uses worktrees, reset, clean, or Git stash for task switching.

## MCP context integration

## Knowledge Wiki

See the [Wiki guide](docs/wiki.md) for the information architecture, curation runbook, visibility rules, and troubleshooting.

`wiki_curator` is a background Codex role that turns the immutable local knowledge catalog into a readable Wiki. It runs once each Friday at 18:00 in `Europe/Kyiv`; the scheduler checks hourly so the trigger follows Kyiv daylight-saving changes even when the Windows host uses another time zone. The first run is manual: `scripts/Invoke-WikiCurator.ps1`.

The curator applies the repository's requirements-analysis skill, merges cross-category evidence into project features, and writes coherent textual documentation. Project-scoped published chat answers, documents, screenshots and diagrams can supply additional hash-bound evidence. Text remains primary. Discovery and synthesis shards are internal; only the final feature documents are published, with separate Knowledge and chat coverage and resumable validated stage caches.

The published snapshot is private runtime state under `%LOCALAPPDATA%/Codex/development-agent-ecosystem/wiki/generations`; `current.json` atomically points to the current generation. It contains project pages grouped as Business, Technical Architecture/ADRs, standards, technical debt, and open questions. Every page stores exact `knowledge entry ID`, version, and fingerprint references. The runner rejects unknown, cross-project, or uncited sources, requires coverage for every catalog entry, and retains the preceding successful Wiki if generation fails. `scripts/Get-Wiki.ps1` exposes the snapshot to the loopback dashboard; it does not expose raw private catalog files.

The optional local ecosystem-read MCP server provides task-scoped, read-only state, public JSON artifacts, and a bounded ledger tail. Role policies are deny-by-default; external MCP servers must be explicitly registered as read-only and selected per role during setup. An Azure server can provide bounded related work items, comments, and history to Requirements Analyst, which publishes revision-bound evidence for review. If a server is unhealthy, the workflow circuit opens and new runs use the existing classic context-pack path while Health Check probes recovery. See [configuration](docs/configuration.md), [the Azure adapter contract](docs/mcp-azure-adapter-contract.md), and `scripts/Get-McpMigrationReport.ps1` for baseline/canary gates.
