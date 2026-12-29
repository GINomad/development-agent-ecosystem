# Development Agent Ecosystem

Browse [role prompts and shared skills](docs/roles-and-skills.md) or jump to the [Developer’s 17 skills and 4 prompts](docs/roles-and-skills.md#developer).

Use the [guided installer](SETUP_WITH_LLM.md) to choose storage, review and delivery settings. Discuss freely. Choose an executor only when the user instructs the chat to begin independent work. Each new task requires its own explicit choice. The [task control guide](docs/task-control.md) covers owner selection, reconnecting, safe handoff, decisions and verified files. An upgrade preserves old preferences for compatibility and ignores them for routing. Keep the configured capacity limit and FIFO scheduling.

Start with the [illustrated first-project tour](docs/getting-started.md). Open this checkout in your assistant and ask it to follow [the guided installation prompt](SETUP_WITH_LLM.md). It will identify the host, offer to connect zero or more projects now, offer optional services, then verify the installation. Without projects, setup removes the temporary project after diagnostics and waits for your first real request. For an existing installation, see [diagnostics and updates](docs/installation.md#verify-the-installation).

Contribute changes to this ecosystem through a pull request. Only the repository owner can push directly to `main`. This rule grants no delivery access to product repositories.

Shared engineering/architecture skills and local-only project domain knowledge:
see [engineering skills](docs/engineering-skills.md). Run the publication boundary
check before committing; preserve local project knowledge when applying the
untracking migration to an existing checkout.

Start with [the client and runner guide](docs/portable-runners.md). Any Markdown-capable client can import the release package. The Windows host runs the selected AI Provider through a supported native runner or a compatible local adapter. The installer asks which model to use before starting a managed job. You can [choose a fallback runner](docs/portable-runners.md#automatic-switch-on-usage-limits) for usage limits or leave automatic switching off. Upgrades preserve existing choices.

The host coordinates requirements, project knowledge, implementation, review, independent verification and CI/CD monitoring. A standalone client can use the instructions and skills without installing the host.

Harness quality is measured from the same task artifacts that drive delivery. Requirements publish stable acceptance scenarios; implementation and review bind every verdict to evidence and the exact commit. `New-HarnessEvaluationReport.ps1` compares completed criteria, false completions, human interventions, recovery, elapsed time, and reported tokens only within cohorts using the same provider/model/reasoning signature and configured context budgets. `Get-KnowledgeFreshnessReport.ps1` reports knowledge whose bound source changed, whose scheduled review is due, or whose owner/source/revalidation metadata is missing.

[The tracked template](config/agents.json) supplies examples and shared defaults. The runtime loads the complete private `config/agents.local.json` when present. Keep project details and personal settings there. The host generates the files needed by each selected runner.

## Included components

| Component | Responsibility | Boundary |
|---|---|---|
| Workflow Orchestrator | Classifies the requested outcome, chooses the narrowest configured execution mode, persists routing, dispatches only its permitted agent sequence, and coordinates capacity-limited leases for isolated per-task Git clones | Does not perform requirements, knowledge, implementation, review, pipeline, or health work; no-code/research-only boundaries, explicit targets, and approval gates are preserved |
| Wiki Curator | Groups evidence into guides with steps, Mermaid diagrams and source links | Optional background role with a pinned snapshot |
| Connected chat | Discovers topics, roles and skills through `ecosystem-chat` | Read access to published knowledge only |
| Knowledge Keeper | Pull-based knowledge and skill service, final outcomes, task summary, and verified knowledge updates with a documentation-style human-readable presentation | Never routes routine comments, polls subagents, ingests unfinished context, or presents proposed knowledge as user guidance |
| Requirements Analyst | Task descriptions, comments, code, and knowledge; discrepancies, questions, implementation planning, and a plain-language dashboard presentation of requirements and workflow | Never marks unclear scope as ready |
| Developer | Branch creation, ready-scope implementation, tests, and implementation evidence | Applies review findings only after human approval |
| Reviewer | Publishes candidate product/process findings, requirement traceability, the complete review-coverage matrix, and stable finding lifecycle (`new`, `unchanged`, `resolved`, `regressed`) | Source-code read-only; cannot read or write the verifier artifact, authorize implementation, or treat bypass as resolution |
| Review Verifier | Independently falsifies every coverage claim, active finding, and lifecycle transition against code/tests/history; binds verdicts to the exact review SHA | Separate read-only invocation and artifact; cannot rewrite Reviewer output, product code, human decisions, or debt records |
| Pipeline Monitor | Guarded independently verified branch push, exact-SHA build monitoring, bounded failure classification, Developer remediation, and task-PR completion evidence routed through Orchestrator | No stale/failed review verification, blocked coverage, base-branch/force/tag push; only JSON-allowlisted builds may be queued; deployments are never inferred |
| Health Check Agent | Owns bounded source-controlled ecosystem maintenance, diagnoses failures and explicit control-plane changes, drives ecosystem-only recovery, verifies it, and restarts only the affected agent | Product repositories and model-driven external writes are excluded; trusted host may publish only the exact verified repair commit under the configured origin/branch policy; one post-repair restart per failure signature |
| Review Monitor | Authored-or-assigned PR discovery, per-PR revisions, comments, local notes, reports, and shared PR status index | Native status polling uses no model; a content/comment change forces only its own PR |

The shared skills include pipeline monitoring and assigned PR review. The historical `azure-pipeline-monitor` and `azure-pr-review-monitor` directory names remain for compatibility. See [supported providers and adapters](docs/monitor-adapters.md) for what each integration can do.

![Development Agent Ecosystem architecture](docs/assets/ecosystem-architecture.svg)

For the detailed repository composition, see [repository-architecture.svg](docs/assets/repository-architecture.svg). The current repository/definition allowlists and the agent responsibility chain are maintained in [pipeline monitoring and ownership](docs/pipeline-monitoring.md).

## Quick start

Choose an [installation path](docs/portable-runners.md) for your current assistant. For instructions and skills alone, preview the package with `node scripts/Install-PortableAgent.cjs "My assistant" ./my-assistant`. For managed work, select a runner and an available model. The host uses `scripts/Resolve-AgentModelRoute.ps1` to choose between routine, standard, complex and critical tiers. Each tier uses your local mapping. The host saves the decision in `model-routing.json` and reuses it while the input fingerprint matches.

For a new machine or developer, give this repository directory to an LLM and ask it to follow [SETUP_WITH_LLM.md](SETUP_WITH_LLM.md). The LLM reads the canonical documentation, conducts an interactive configuration interview, never requests secret values in chat, shows a redacted preview, and validates the setup before installation.

After the interview, use the [installation options](docs/installation.md#2-install-the-plugin-and-agents) to add the approved integrations to the Windows host command below. Run it from the repository root with the client name chosen during setup. If you connect another chat client, supply a fresh `-ChatInstallRoot` for the package. The first configuration check also runs `scripts/Get-PipelinePolicySetup.ps1`. It requires an explicit choice between disabled integration, observation only, and guarded delivery; unknown pipeline details remain disabled rather than being inferred.

```powershell
$client = Read-Host 'Target chat client'
pwsh -File ./scripts/Install-AgentEcosystem.ps1 -ConfigPath ./config/agents.local.json -Client $client

```

Agent Desk shows the active runner, queue position, workspace and latest results for each task. Use it to stop and resume work, switch a role, answer questions, inspect evidence and review token usage where the runner reports it. The [operations guide](docs/operations.md) covers recovery and rollback.

### What happens after launch

The host admits five tasks by default. Others wait in FIFO order. Each task has one active controller and a separate full clone per repository. The host records the branch, base revision, execution settings and lease. A stopped task retains its work for resume. Final closure releases the clone after saving the summary.

Roles exchange validated artifacts. Reviewer and Review Verifier work independently. Reuse requires an unchanged implementation revision and evidence, valid review artifacts, completed statuses and no pending rework. Human decisions and debt gates still apply. The host bounds repeated transitions and reconciles missing continuations. See [workflow and recovery details](docs/architecture.md).

## Knowledge and assigned reviews

The Windows host publishes the catalog and Wiki to your chosen storage. Obsidian is the suggested option. In folder mode, read the same Markdown files directly. The [read-only MCP tools](docs/mcp-knowledge.md) work with either. Use `-SkipObsidian` for a vault without the desktop app. Enable background jobs separately and preview schedule migration before using `-MigrateScheduledTasks`.

Open [assigned reviews](http://127.0.0.1:43127/?view=reviews#workflows) in Agent Desk. The monitor records discovery errors and associates each report with the exact source commit. It uses verified project and global knowledge. If a valid catalog has no applicable entries, the review runs without those sources.

See [installation and maintenance](SETUP_WITH_LLM.md#choose-optional-components) and [confirming knowledge from a conversation](docs/chat-knowledge.md).

## Independent review contract

Measured specification practices are available through the existing Requirements Analyst skill: feature specification, plan/task slices, and research-only idea assessment. The deterministic v2 harness report retains missing data as null, verifies final-commit scenario evidence and separates provider/model/budget cohorts. See [metrics, pilot, distribution and rollback](docs/spec-kit-practices.md) and the [bounded adoption plan](docs/spec-kit-adoption-plan.json). Historical data is not presented as a measured improvement.

The delivery chain is `Developer → Reviewer → Review Verifier → decision/rework gate → Pipeline Monitor`. Reviewer publishes `review-result.json`; publication saves an immutable hash-addressed snapshot and updates `review-history-index.json`. The first review must cover the complete merge-base-to-reviewed-revision task diff and persist the exact repository/base/target/file boundary. Incremental review is valid only when bound to an immutable prior full review with the same repository set and bases. The review must contain exactly ten coverage dimensions: requirements, correctness, security, regression, testing, maintainability, performance, concurrency, configuration/deployment, and documentation. Each dimension is `covered`, `not-applicable`, or `blocked` with evidence, a concrete falsification attempt, and notes.

Review Verifier starts as a separate read-only role and publishes `review-verification.json` bound to the lowercase SHA-256 and revision of the exact review artifact. It reconstructs and verifies the cumulative diff scope, independently samples changed runtime paths, confirms or rejects every coverage claim and lifecycle transition, and marks each finding `confirmed`, `rejected`, or `needs-human` after a recorded falsification attempt. Scope/coverage/lifecycle rejection returns work to Reviewer. A verifier-rejected finding remains visible for audit but cannot enter the human decision gate, authorize Developer rework, create bypass debt, or block delivery. Confirmed and escalated findings retain stable IDs across `new`, `unchanged`, `resolved`, and `regressed` revisions.

See [installation](docs/installation.md), [architecture](docs/architecture.md), [configuration](docs/configuration.md), [pipeline monitoring and ownership](docs/pipeline-monitoring.md), and [operations and rollback](docs/operations.md).

## Parallel tasks in the same repository

The examples below use a fictional library project. Substitute the task and repository IDs from your private configuration.

Projects are the domain-isolation boundary. Every task persists one `projectId`; every enabled repository belongs to exactly one project, while a project may contain multiple repositories. Architecture practices, requirements-analysis methods, implementation guidance, and review standards live in the shared technical knowledge root. Business rules, domain behavior, product APIs, integrations, and decisions live only in the selected project's domain knowledge root. The dashboard selects a project first, offers only its repositories, and labels persisted tasks with their project.

The task ID is the isolation boundary. Two tasks may target the same configured repository at the same time because each `(taskId, repositoryId)` pair receives its own full clone, unique task branch, manifest, immutable execution snapshots, controller lease, and task-local status history. A failure, stop, stale heartbeat, comment, or resume action for one task cannot advance or mutate the other task.

Start distinct work items from separate terminals, or create both from the dashboard:

```powershell
# Terminal 1
.\scripts\Start-DevelopmentWorkflow.ps1 -Mode manual -TaskSelector 101 -RepositoryId library-app

# Terminal 2
.\scripts\Start-DevelopmentWorkflow.ps1 -Mode manual -TaskSelector 102 -RepositoryId library-app
```

The default capacity is five independent tasks. The sixth and later tasks remain in the durable FIFO queue until a lease is released. Use the dashboard task selector to switch between them and verify each task's run ID, lease ID, clone path, branch, base SHA, status, agents, and timeline. Physical clone directory segments use Windows-safe keys; the task manifests and dashboard retain the full task and repository IDs. See the [parallel task runbook](docs/operations.md#parallel-task-runbook) for lifecycle and recovery details.

## Common commands

```powershell
# Validate the ecosystem without starting agents
.\scripts\Test-AgentEcosystem.ps1

# Work on one explicitly selected task across two repositories
.\scripts\Start-DevelopmentWorkflow.ps1 -Mode manual -TaskSelector 101 -RepositoryIds library-app,library-api

# Resume a persisted task; its saved repository scope is used when no repository argument is supplied
.\scripts\Start-DevelopmentWorkflow.ps1 -Mode manual -TaskSelector 101 -TaskId task-101 -Resume

# Run Review Monitor without publishing comments
.\scripts\Invoke-EnhancedReview.ps1 -Mode Manual -DryRun

# After an authorized successful push, monitor/queue only the configured build and route code/test failures
.\scripts\Invoke-PostPushPipeline.ps1 -TaskId task-101 -RepositoryId library-app -PushWasSuccessful -Branch features/example -Commit <full-40-character-sha> -QueuedAfter <pre-push-utc>

# Preview the guarded non-force working-branch push without writing remotely
.\scripts\Invoke-ReviewedBranchDelivery.ps1 -TaskId task-101 -RepositoryId library-app -PrepareOnly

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
- Store credential references in `credentialProfiles`. Use the selected provider’s sign-in flow or approved environment variables. Keep secret values out of configuration and chat.
- The configured reviewed-branch delivery capability is standing authorization for a normal push of the exact persisted `features/<task-name>` or `bugfix/<bug-name>` branch only after a clean review and a passing independent verification bound to that exact review SHA, or after every independently confirmed remaining product finding is explicitly rejected or bypassed into an exact-review-bound open task-local debt item. It rejects stale/failed verification, blocked coverage, `main`/`master`, internal `agent/*` branches, branch/manifest mismatches, dirty worktrees, force, tags, approved/deferred/undecided confirmed findings, and untracked bypasses. Review-comment publication, deployments, and work-item mutation remain separately gated. Build queueing stays limited to the locally configured `pipeline.repositories[].autoQueueDefinitionIds` allowlist; deployment definitions are never inferred.
- Pipeline responsibility is configuration-driven: `pipeline_monitor` observes every configured exact SHA; `developer` fixes supported product code/test/YAML failures; `reviewer` produces remediation review candidates and coverage; `review_verifier` independently verifies the exact review; `orchestrator` routes exceptions and validates completion; `health_check` owns ecosystem defects; `knowledge_keeper` publishes the final verified outcome.
- The configured Health verified-repair delivery capability is standing authorization only for the trusted host after full ecosystem validation. A dirty worktree is first captured in its entirety as a preservation commit, and the repair is committed separately on top. Delivery validates the exact ecosystem `origin` URL, avoids base-branch pushes, forbids force and tags, and verifies the exact final remote SHA. It does not authorize product repositories or any other external action.
- Review the selected runner’s permissions before installation. Windows compatibility options apply only to runners that support them. Requirements, review and external-write approvals remain in force.
- Every task/repository pair owns an isolated full clone and unique task branch. Exact run and lease IDs guard continuation and dashboard stop/resume actions, so a stale or failed task cannot mutate another task. The scheduler never executes in `repositories[].localWorkspace` and never uses worktrees, reset, clean, or Git stash for task switching.

## MCP context integration

The optional local ecosystem-read MCP server provides task-scoped, read-only state, public JSON artifacts, and a bounded ledger tail. Role policies are deny-by-default; external MCP servers must be explicitly registered as read-only and selected per role during setup. An Azure server can provide bounded related work items, comments, and history to Requirements Analyst, which publishes revision-bound evidence for review. If a server is unhealthy, the workflow circuit opens and new runs use the existing classic context-pack path while Health Check probes recovery. See [configuration](docs/configuration.md), [the Azure adapter contract](docs/mcp-azure-adapter-contract.md), and `scripts/Get-McpMigrationReport.ps1` for baseline/canary gates.

## Knowledge Wiki

See the [Wiki guide](docs/wiki.md) for the information architecture, curation runbook, visibility rules, and troubleshooting.

`wiki_curator` is a background documentation role that turns the immutable local knowledge catalog into a readable Wiki. When scheduled, it runs once each Friday at 18:00 in `Europe/Kyiv`; the scheduler checks hourly so the trigger follows Kyiv daylight-saving changes even when the Windows host uses another time zone. The first run is manual: `scripts/Invoke-WikiCurator.ps1`.

The curator applies the repository's requirements-analysis skill, merges cross-category evidence into project features, and writes coherent textual documentation. Project-scoped published chat answers, documents, screenshots and diagrams can supply additional hash-bound evidence. Text remains primary. Discovery and synthesis shards are internal; only the final feature documents are published, with separate Knowledge and chat coverage and resumable validated stage caches.

The published snapshot is private runtime state under `%LOCALAPPDATA%/development-agent-ecosystem/wiki/generations`; `current.json` atomically points to the current generation. It contains project pages grouped as Business, Technical Architecture/ADRs, standards, technical debt, and open questions. Every page stores exact `knowledge entry ID`, version, and fingerprint references. The runner rejects unknown, cross-project, or uncited sources, requires coverage for every catalog entry, and retains the preceding successful Wiki if generation fails. `scripts/Get-Wiki.ps1` exposes the snapshot to the loopback dashboard; it does not expose raw private catalog files.
