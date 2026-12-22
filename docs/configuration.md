# Configuration

## First installation and upgrades

The tracked `config/agents.json` is a public example. Store the complete private configuration in ignored `config/agents.local.json`. The loader uses the private file in place of the example. It does not merge them. Preserve your local project IDs, repository bindings, private skills, credential profile names, schedules and publication paths during upgrades. See [guided installation](../SETUP_WITH_LLM.md).

Choose `knowledge.wiki.enabled` and `review.monitorEnabled` independently. Existing installations without the review field retain scheduled review. A new developer should be asked about both before enabling either. Changing a switch affects the next host invocation. Apply approved scheduler changes to reconcile the registered job settings. With scheduled monitoring off, explicit manual PR review remains available. Leave `review.mcp.mode` disabled. The host supplies verified, scoped evidence directly through its MCP reader.

Ordinary chat and task sessions have separate permissions. Opt in with `-EnableChatKnowledge`. For a portable client, provide `-Client` and `-ChatInstallRoot`, import the generated `ecosystem-chat` descriptor in that client and verify a read. For the native plugin, the installer registers the server and maintains a marked instruction block. Both storage modes work without an open desktop app. See [all options](installation.md#optional-components).

## Wiki documentation

`knowledge.wiki` configures the standalone `wiki_curator` background role, private output root, maximum guarded run time, and weekly publication schedule. The default is Friday at `18:00` in `Europe/Kyiv`; the runner converts the current UTC instant into that zone rather than assuming the host's local offset. `enabled: false` disables generation. `powershellExecutable` is optional: when present it must resolve to an existing executable and is used only by the Wiki scheduled action; omitted means the existing Windows PowerShell host remains the default for all actions. Use `scripts/Install-WikiSchedule.ps1` to preview or install only this task without changing existing delivery schedules. See [Project Wiki](wiki.md) for reading, classification, source references, manual updates, and recovery.

`knowledge.wiki.chatArtifacts` imports optional project-scoped evidence from supported AI Provider archives. Leave it off unless that source is available. For other clients, use [confirmed correspondence](chat-knowledge.md) with a permanent HTTPS link. Keep personal mappings in ignored `config/agents.local.json`: set `enabled: true` and `projects: [{projectId, threadIds: [], workspaceRoots: []}]`. An exact thread ID or a contained workspace binds a user chat to that project. Use narrow workspace roots belonging to the project; a parent containing unrelated projects is inappropriate. The collector refreshes the scope on every generation, reads local active and archived sessions in the native thread format (including `.jsonl.zst`, requiring Node 24 with Zstandard support), and exports published assistant answers and local documentation/screenshots under that chat's `outputs`, `output`, `artifacts`, or visualization directory. Service/guardian/subagent chats, hidden reasoning, developer instructions and tool output are excluded. Chat evidence has its own immutable ID and SHA-256; it never acquires an invented Knowledge Keeper source version.

Archive scanning is streamed: unrelated archives stop after their metadata. Defaults also cap a scan at 10,000 archives, 16 GiB of decoded bytes and 128 MiB of selected published answers; `maxArchiveCount`, `maxArchiveDecodedBytes`, and `maxArchivePublishedBytes` override these budgets. Exceeding a scan budget fails the run and preserves the preceding publication. Chat evidence limits are 128 MiB per session, 4 MiB per message line, 512 KiB per text artifact, 2 MiB of published answers per chat, 8 MiB per screenshot and 200 files per chat. Omitted oversized items are recorded in the immutable snapshot's `chat-artifacts/exclusions.json`; an unreadable archive fails the run rather than silently publishing incomplete input. Only signature-checked PNG, JPEG and WebP images can appear in Wiki. HTML visualizations contribute extracted text; their scripts are never served. The authenticated `/api/wiki-media` endpoint serves only hash-verified images explicitly referenced by a published page.

The tracked `config/agents.json` contains examples. Store real organizational
and repository settings in ignored `config/agents.local.json`; the default
runtime selects that file when present. Explicit custom configuration paths
are preserved. Keep private configuration and domain knowledge out of exports.

## Model routing

`modelRouting` is the live cost/quality policy for every agent execution. The host classifies bounded task evidence deterministically, so classification itself consumes no AI tokens. Four ordered tiers map complexity to a model and reasoning effort; `rolePolicies` define each agent's default, minimum, and maximum tier. The selected decision and its evidence signals are persisted in task-local `model-routing.json` and reused while its input fingerprint remains unchanged.

Increase role floors only when representative tasks show a measurable quality gap. Keep Pipeline Monitor and routine Orchestrator/Knowledge Keeper work on the routine tier; security, credential, signing, architecture, multi-repository, failed, and post-repair work escalates within the configured role cap. Changes are loaded from JSON at the next agent launch; an active run keeps the model it started with.

Use `config/agents.json` for shared defaults. The selected private profile supplies runtime settings, repository bindings, credential references, roles and delivery permissions for this computer. Use `runtime.stateRoot` to locate existing data. The default for a fresh installation is `%LOCALAPPDATA%/development-agent-ecosystem`.

`ui.taskRefreshSeconds` controls how often the dashboard reloads persisted task, per-agent, timeline, and artifact state. The default is five seconds.

`ui.agentLogRefreshSeconds` controls the selected agent live-log polling interval. The canonical default is 30 seconds; supported values are 2 through 300 seconds. The dashboard reloads this value from `config/agents.json` on startup.

The dashboard analytics and project-knowledge views are read-only projections of persisted task state and require no separate telemetry service. They refresh at least every 30 seconds and follow the selected project. Token totals include only provider records marked `reported` or `partial`; unavailable usage records are counted separately and are never estimated. Recorded errors come from durable `agent-failure` ledger events, while failed role attempts remain a separate reliability measure. Project knowledge is grouped by task from `knowledge-update.json` and the final Knowledge Keeper outcomes in `task-summary.json`, including preserved task revisions. A successful Knowledge Keeper publication also finalizes every scoped repository map with the current source fingerprint and the verified/superseded knowledge references; map finalization is atomic and is part of the publication gate. Legacy knowledge-only tasks without an isolated task workspace record map finalization as skipped, because the host must never scan a configured product workspace outside task isolation.

Every new `model-routing.json` decision snapshots `runtime.contextLimits` and its SHA-256 comparison signature. Two tasks are comparable only when the persisted budget signature and their exact provider/model/reasoning selections match; `-MinimumCohortSize` defaults to two. Legacy tasks without a persisted budget remain `contract-metadata-missing`. Token metrics include only provider-reported or partial usage and count unavailable records separately. The report path is optional, so running an evaluation does not create another source of workflow state.

`runtime.executionGuard` controls the native runner watchdog. For custom drivers, verify the [adapter timeout and capabilities](portable-runners.md). `maxIdenticalFailures` is fixed to three: the third identical failure stops the native process and produces `workflow-execution-guard.json` or `health-recovery-execution-guard.json`. `maxRunMinutes` limits total runtime, and `pollMilliseconds` controls JSONL observation frequency.

`runtime.contextLimits` bounds model-facing context. `maxSourceFiles` is the default first-party source inspection budget, `maxCommandOutputLines` and `maxCommandOutputBytes` trim tool output, and `workflowLogTailLines` plus `ledgerTailLines` define the recent slices supplied to Health Check. Deterministic dashboard and pipeline polling do not use these values because they do not invoke a model.

`runtime.defaultBaseBranch` is the base branch used when a repository does not declare its own `baseBranch`. A repository-level `baseBranch` is the explicit provision and all-task-diff base for that repository; use it for a repository whose integration branch differs from the global default. The task workspace manifest records the selected base branch and resolved base SHA for auditability.

`pipeline.policy` records the developer's explicit setup decision. `configurationStatus=unconfigured` is permitted only with `mode=disabled` and every monitoring, PR, delivery, and queue switch off. The first check and LLM-guided setup present `disabled`, `observe-only`, and `guarded-delivery`; installation is blocked until the developer supplies the required non-secret repository/definition information or explicitly disables the integration. Run `scripts/Get-PipelinePolicySetup.ps1` to inspect the current decision and choices.

`pipeline.postPush` controls the post-push delivery loop. `activityHeartbeatSeconds` controls how often the native Azure watcher refreshes its current stage in the dashboard; the default is 60 seconds and it does not invoke an AI model. `failureLogTailLines` and `failureLogMaxBytes` bound the failed-task evidence stored and supplied to agents. `maxRemediationCycles` is limited to three; reaching it produces a terminal `limit-reached` result instead of another Developer cycle. `autoQueueApprovedBuilds` enables only the build IDs explicitly listed per repository and only in `guarded-delivery` mode.

`pipeline.ownership` is the mandatory role map for pipeline work. Pipeline Monitor owns guarded delivery, exact-SHA observation, and PR state; Developer owns evidence-supported product code/test/YAML remediation; Reviewer owns candidate remediation review plus coverage/lifecycle reporting; Review Verifier independently falsifies that exact artifact; Orchestrator owns exception routing and terminal validation; Health Check owns ecosystem defects only; Knowledge Keeper owns final publication. Schema and semantic validation require all seven configured IDs and reject reassignment through ad hoc task text. See the [pipeline monitoring and ownership matrix](pipeline-monitoring.md).

`workflow.automaticContinuation` controls host-driven next-link execution after initial, resume, and targeted runs. `maxChainSteps` is a hard per-continuation bound (16 by default), and `maxTransitionRepeats` allows four occurrences of the same role-to-role transition so the initial delivery pass and all three permitted pipeline remediation cycles can complete; a fifth occurrence fails closed to Health Check. `useElevatedExecution` selects the host-compatible profiles on this machine. `recoveryGraceSeconds` prevents recovery from racing a healthy host, while `recoveryPollIntervalMinutes` controls the deterministic resident reconciler. The hidden at-logon host reloads this JSON after every pass, so interval changes need no task reinstall or host restart. Developer may cross `review_pending` only to Reviewer; Reviewer crosses it only to Review Verifier. The verifier may return rejected coverage/lifecycle claims to Reviewer, stop at blocked coverage or human decisions, or continue a verified clean outcome. Pipeline remediation may cross its waiting gate only to Developer.

`workflow.orchestration` configures the control plane. `agentId` identifies Orchestrator, `routeUntargetedComments` sends general dashboard comments to its queue, and `preserveExplicitTargets` keeps direct comments with the selected role for its first authority check. `executionModes` defines the permitted ordered agents, whether product code changes are allowed, and whether the trusted host may continue automatically. Orchestrator chooses the narrowest mode from the requested outcome; for example, `research-only` runs Requirements Analyst and stops without Developer, Reviewer, Review Verifier, or Pipeline Monitor, while `review-only` runs Reviewer followed by Review Verifier. Each route persists the selected mode and sequence in `workflow-routing.jsonl`; legacy routes default to `full-delivery`. With `forwardOutOfScopeComments` and `autoDispatchForwardedComments` enabled, a role durably returns any unowned portion through an `agent-routing-request`; trusted host continuation runs Orchestrator before the normal next role and then starts the earliest eligible routed owner without a manual restart. `dispatchPriority` selects that owner when one input spans distinct responsibilities. `fallbackAgentId` is used only when it belongs to the selected mode and the evidence is actionable but ownership remains unclear.

An explicit manual closure is a terminal knowledge-only transition. While `closure.kind` is `manual` and `closure.status` is `knowledge-update-pending`, the trusted host may dispatch only Knowledge Keeper even when the task's last persisted execution mode excluded it; the prior route remains unchanged, and excluded product-delivery agents remain ineligible.

`workflow.workspaceScheduling` controls capacity for independent task clones. `maxActiveTasks` is at least two (five by default), `queueWhenBusy` keeps overflow work in a durable FIFO `queued` state, and `maxActiveAgentsPerTask=1` enforces one controller chain per task. `workspaceRoot` contains one full clone per `(taskId, repositoryId)`. `coordinatorStatePath` stores active task leases with exact run/lease IDs, while each clone has a manifest containing its absolute path, canonical origin, base SHA, unique task branch, lifecycle, run ID, and lease ID. Task metadata persists `features/<task-name>` for implementation work and `bugfix/<bug-name>` for bugs. A legacy resume backfills missing metadata and migrates an `agent/*` manifest and checkout to that branch at the unchanged HEAD before returning the clone. Releasing a lease does not itself delete or reset the clone, so an explicit resume preserves uncommitted task work while the task remains open. Final summarized closure triggers guarded clone deletion and a later reopen provisions a new clone. `leaseHeartbeatSeconds` controls exact task/run/lease renewal by a live runner. `staleLeaseGraceSeconds` bounds missed-heartbeat recovery, including a crashed in-process runspace while the shared dashboard PID remains alive; terminal task leases are recoverable immediately. Recovery marks a non-terminal orphaned task `interrupted`, records an event, and preserves its clone. `lockTimeoutSeconds` bounds coordinator and per-task state locks. Runtime consumers resolve only the manifest path; they never execute in `repositories[].localWorkspace`, use Git worktrees, or stash/switch another task's checkout.

### Parallel workspace scheduler

The canonical defaults are:

```json
{
  "workflow": {
    "workspaceScheduling": {
      "enabled": true,
      "maxActiveTasks": 5,
      "queueWhenBusy": true,
      "lockTimeoutSeconds": 30,
      "leaseHeartbeatSeconds": 30,
      "staleLeaseGraceSeconds": 300,
      "coordinatorStatePath": "${STATE_ROOT}/workspace-coordinator.json",
      "workspaceRoot": "${STATE_ROOT}/workspaces",
      "maxActiveAgentsPerTask": 1
    }
  }
}
```

| Setting | Supported contract |
|---|---|
| `enabled` | Must remain `true`. |
| `maxActiveTasks` | Global concurrent task capacity, from 2 through 64. Increasing it also increases the possible number of retained full clones and concurrent Git/model processes. |
| `queueWhenBusy` | Must remain `true`; overflow tasks are ordered by creation time and then task ID. |
| `maxActiveAgentsPerTask` | Must remain `1`; roles for one task form one controller-owned chain even while different tasks run concurrently. |
| `leaseHeartbeatSeconds` | Exact task/run/lease renewal interval, from 5 through 300 seconds. |
| `staleLeaseGraceSeconds` | Recovery threshold, at least three heartbeat intervals and no more than 3600 seconds. |
| `lockTimeoutSeconds` | Coordinator and task-state lock timeout, from 5 through 120 seconds. |
| `coordinatorStatePath` | Durable global lease registry. It contains capacity ownership, not shared task context. |
| `workspaceRoot` | Root for full task clones. It must have enough free space and must not be a configured operator/reference checkout. |

For two task IDs that select the same repository ID, the scheduler creates two different physical clone paths below `workspaceRoot`. The Windows-safe directory keys may be hashed, but each task-local `workspaces/<repository-id>.json` manifest records the complete task ID, repository ID, absolute clone path, canonical origin, base SHA, branch, lifecycle, run ID, and lease ID. New workflow launches reload the canonical configuration; an admitted run uses its immutable `execution-config-<run-id>.json` and `execution-context-<run-id>.json` snapshots.

`pipeline.delivery` is the narrow standing authorization for reviewed working branches. It permits only `git push origin HEAD:refs/heads/<current-branch>`, requires a clean worktree and clean product review, forbids `main`/`master`, force, and tags, and never publishes review comments or deployments.

`pipeline.pullRequests.pollIntervalMinutes` controls the shared native PR lifecycle sync. The default is 120 minutes. Status discovery does not invoke AI; only a new/changed PR review fingerprint can launch Review Monitor. A completed task PR launches Orchestrator once; after it validates the terminal artifacts and persists a route, the host launches the final Knowledge Keeper update.

`pipeline.repositories[]` maps an ecosystem repository ID to optional monitored `definitionIds`, the standing ordered `autoQueueDefinitionIds` allowlist, and explicit `deploymentDefinitionIds`. An empty observed-definition list discovers all exact-SHA runs. Ordered queue entries run only after the preceding exact-SHA definition succeeds, and an earlier run cannot satisfy a later sequence step. Any overlap between deployment and auto-queue lists fails validation. The LLM setup collects this classification from the developer and never infers it from repository metadata.

### Windows compatibility for the native AI Provider runner

`runtime.elevatedFallback` defines host-compatible execution. The bundled compatibility profile requires `useByDefault=true`, `requiresDashboardApproval=false`, and `sandboxMode=danger-full-access`, so CLI, continuation, targeted resume, and Health paths select the compatible profile without waiting for an OS error. The dashboard still shows its own warning before explicit elevated start/recovery controls. This is an execution profile, not a general agent permission: all requirement, review, credential, and external-write gates remain active.

`runtime.elevatedFallback.agentProfileSuffix` names the derived agent variants, while `compatibilityPromptPath` supplies their additional security and scope rules. Workflow startup or Health Check compiles one host-compatible TOML beside every standard agent TOML. With the standing default, workflows select the suffixed profiles; standard definitions remain available for rollback and diagnostics.

`runtime.elevatedFallback.launchStrategy` is fixed to `in-process-runspace`. The dashboard does not create a nested encoded PowerShell process for the confirmed workflow, because enterprise endpoint policy may deny that parent-child pattern before the AI Provider process starts. Completed runspaces are disposed and recorded in `${STATE_ROOT}/dashboard-runspaces.jsonl`.

### Recovery policy

`health` controls automatic failure handling. `repairMode` is fixed to `safe-deterministic-only`. `automaticRecovery.workspace` must resolve to this ecosystem repository; `allowEcosystemSourceChanges=true` permits the bounded recovery coordinator to edit it, while product-code changes and model-driven external writes remain disabled. `preserveDirtyWorktreeChanges=true` makes the trusted host commit every tracked and untracked non-ignored dirty change before recovery and record the exact baseline. After complete validation, `commitVerifiedRepairs=true` creates a separate repair commit when needed. When `pushVerifiedRepairs=true` and `mergeVerifiedRepairsToMain=true`, the trusted host performs only a normal non-force, non-tag fast-forward publication of the validated commit to `targetBranch=main` at the exact `pushRemote=origin` and `pushRemoteUrl`; it refuses a dirty worktree, missing matching validation proof, unrelated remote main, or a race that does not retain the repair. Remote Git calls prohibit interactive prompts and, for the configured GitHub origin when available, select the existing `gh auth git-credential` helper per command without reading credentials or modifying global Git settings. The receipt records both `repairCommit` and `deliveredMainCommit`. `maxAttemptsPerFailureSignature` prevents recovery loops and defaults to one. Standing `elevatedFallback.useByDefault=true` selects `danger-full-access` for workflow and Health processes to avoid Windows process-creation error 1260; role and external-write gates remain enforced by the control plane.

For migration, absent `mergeVerifiedRepairsToMain` and `targetBranch` are interpreted as `true` and `main`, so older task snapshots and full local configuration copies receive the standing main-publication policy. An explicit `mergeVerifiedRepairsToMain=false` retains legacy repair-branch delivery during a controlled rollback.

## Knowledge scope

`knowledge.technicalRoot` is the common cross-project technical root for architecture, requirements analysis, implementation, testing, and review practices. `knowledge.globalStandardsPath` points to its canonical standards file. `projects[]` defines the domain boundary: every enabled repository belongs to exactly one project, while a project may contain several repositories and owns one `domainKnowledgeRoot`. Domain, business, API, integration, and product knowledge is shared only inside that project. Confirmed general engineering guidance may be promoted to the technical root after applicable implementation, clean review, and verification; unresolved or task-only comments are not promoted.

## Loading fresh changes at startup

When starting a managed workflow the host performs these steps.

1. Reload and validate the selected configuration.
2. Import seed changes while preserving local edits.
3. Resolve the provider, available model, access rules and task scope for the selected role.
4. Prepare the runner’s inputs for the selected client. The native plugin uses generated TOML profiles. Other runners receive their own prompt, arguments or [driver request](portable-runners.md).
5. Create or resume the task ledger and record the run’s settings.

Edit the effective configuration, prompts and shared skills at their source. Regenerate any derived profiles before testing.

## Adding repositories

Add one object to `repositories[]` for each local repository. Repository IDs must be unique. The dashboard and Review Monitor load every enabled entry from this array on their next start; no code change is required.

```json
{
  "id": "azure-project-repository",
  "enabled": true,
  "provider": "azure-devops",
  "url": "https://dev.azure.com/organization/project/_git/repository",
  "organizationUrl": "https://dev.azure.com/organization",
  "project": "project",
  "repository": "repository",
  "reviewer": "reviewer@example.com",
  "credentialProfile": "azure-default",
  "localWorkspace": "C:/Repos/repository",
  "baseBranch": "integration/demo",
  "workspaceCloneSource": "C:/Repos/repository",
  "includeAuthors": [],
  "excludeAuthors": []
}
```

`localWorkspace` remains an operator/reference checkout for setup discovery and review integrations; task execution never uses it. Runtime clones are created from `url` below `workflow.workspaceScheduling.workspaceRoot`. Multiple Azure DevOps organizations may reuse one Azure CLI credential profile when the signed-in identity has access to each organization.

`baseBranch` is optional. When set, task workspaces and all-task diffs for this repository use that branch; otherwise they use `runtime.defaultBaseBranch`.

`workspaceCloneSource` is optional and is intended for a verified local checkout when a large remote clone is unavailable. Provisioning clones from that local Git object store with `--no-hardlinks`, verifies its configured `origin` and selected base branch, then resets the task clone `origin` to the configured repository URL. This keeps the task clone isolated while retaining the canonical remote for later read-only and authorized delivery operations.

The dashboard repository control supports multiple selection. For an admitted task, the first selected repository clone is the primary workspace. The runner receives the other approved clones through its supported directory settings. New task state persists both `repositoryIds[]` and the first `repositoryId` for backward compatibility. All selected repositories share the task's controller lease but remain separate full clones with independent manifests. Reviewer notes and manual review starts are applied independently to every selected repository.

To enable post-push monitoring for that repository, also add a matching `pipeline.repositories[]` entry. Leave `autoQueueDefinitionIds` empty until a build-only definition has been explicitly approved; never list a deployment definition.

Do not add per-repository role overrides. All repositories use the validated global `pipeline.ownership` chain; only observed and auto-queued definition IDs vary per repository.

## Manual and automate modes

- `manual`: the UI or CLI requires a task selector. It can be an Azure Boards ID, URL, or an explicit task description.
- `automate`: the analyst loads every active work item assigned through configured `taskSources`, including comments, and limits one pass with `maxTasksPerRun`.

## Extending prompts and skills

Use `agents[].responsibilities` to describe a role’s authority, `promptPaths` for its instructions and `skillPaths` for its shared skills. Paths may use `${REPO_ROOT}`, `${STATE_ROOT}` and `${LOCALAPPDATA}`. Use a client home variable only where the selected AI Provider requires it. Shared skills include `SKILL.md` and the plugin metadata specified by the [engineering skills guide](engineering-skills.md). Keep the portable inventory in sync. Portable clients consume the Markdown.

Knowledge Keeper, Developer, Reviewer, and Review Verifier include `apply-engineering-principles`, `develop-dotnet`, `develop-javascript-typescript`, and `develop-react`. Knowledge Keeper records `engineeringGuidance.detectedStack`, `selectedSkills`, and the evidence-based selection reason in each context pack. The common principles skill is always supplied; technology skills are supplied only when repository files and configuration prove the stack.

Knowledge Keeper begins repository discovery from a revision-bound structural graph generated in shared runtime state. Tasks reuse the same content-addressed graph while its revision/worktree-content fingerprint is unchanged, including across separate task workspaces. Context packs carry only its hash, counts, revision, and recommended starting paths; agents open the full graph or source files only for the relevant component neighborhood.

## Credentials

The shared JSON stores only:

- provider;
- mode (`azure-cli`, `gh-cli`, or `environment`);
- CLI path;
- fallback environment-variable name.

Runtime validation rejects plaintext `token`, `password`, and `secret` fields. The Azure CLI credential cache or process environment remains the credential store.

## Review artifacts and lifecycle

`review-result.json` must contain all ten `reviewCoverage` dimensions exactly once: requirements, correctness, security, regression, testing, maintainability, performance, concurrency, configuration/deployment, and documentation. Every entry uses `covered`, `not-applicable`, or `blocked` plus direct evidence and notes. Reviewer also emits stable `findingLifecycle` records. The first appearance is `new`; an active repeated root cause is `unchanged`; disappearance after direct validation is `resolved`; reappearance after a recorded resolution is `regressed` and names the previous resolution revision.

Successful Reviewer publication saves an immutable `review-history/review-<sha256>.json` and updates `review-history-index.json`. Review Verifier runs separately, cannot consume Reviewer private checkpoints, and publishes `review-verification.json`. That artifact names the reviewed revision and exact lowercase SHA-256, verifies each coverage dimension and lifecycle record, and records one `confirmed`, `rejected`, or `needs-human` verdict with falsification evidence for every active finding. Coverage or lifecycle rejection sets `review-rework-required`. Verifier-rejected findings cannot enter human decisions, rework routing, bypass debt, or delivery blocking. `review-decisions.json` and `tech-debt-items.json` are bound to the same exact review revision and SHA.

An independently verified finding moved into linked open bypass debt is removed from active findings and decision counts, but its lifecycle remains `unchanged` with the original first-seen revision and current observation evidence. Disposition alone never produces a false `resolved` transition; the lifecycle becomes resolved only when the underlying defect no longer reproduces.

## Review comments

`includeActivePrComments` adds Azure DevOps PR threads or GitHub issue, review, and inline comments to the matching PR prompt only. `rerunWhenCommentsChange` compares a per-PR discussion fingerprint and forces only the changed PR. Notes entered through the dashboard are stored separately under `reviewer-notes`. Unprocessed changes remain in `pending-review-changes.json` as `pending-ai-review`; a failed model review changes that entry to `requires-human-intervention`.

`review.maxFilesPerReview` and `review.maxDiffCharacters` stop oversized PRs before a model call. The pending entry becomes `requires-human-intervention`, making the unprocessed change visible instead of silently consuming an unbounded context.

## MCP context access

`mcp` is deny-by-default. `ecosystem-read` is a local stdio server constrained to the current task root and public artifacts. External entries are registered runtime names only; canonical configuration never stores a URL, command, token, or secret. An external server is disabled unless a setup-confirmed role allowlist contains its registered name.

The canonical `defaultMode` is `allowlist`. Consequently, subsequent runs use MCP only for roles with an explicit `rolePolicies` entry: Knowledge Keeper, Requirements Analyst, Reviewer, and Review Verifier currently receive `ecosystem-read`; Orchestrator, Developer, Pipeline Monitor, and Health Check remain in classic mode. Setting `defaultMode` to `disabled` is the global rollback switch.

The local server exposes only task-state, public-artifact summary/evidence, and bounded role-filtered comments. It cannot enumerate another task or private checkpoints. The Azure mapping, relation limits, provenance contract, prompt-injection handling, and fallback rules are specified in [Azure DevOps MCP adapter contract](mcp-azure-adapter-contract.md).

For each role run the host resolves `classic`, `mcp`, or `classic-after-mcp-failure`. A circuit opens on transport, protocol, schema, or repeated timeout failures; new runs then start directly in classic mode. Health recovery is explicitly MCP-disabled, uses bounded deterministic probes, and returns through half-open state only after the configured number of successful read-only probes. Existing runs never change mode halfway through a role block.

MCP sessions are HMAC-signed by a key outside the task root and are checked against the active task, role, run, lease, and role-attempt identifier. The local server records successful and failed calls in `mcp-metrics.jsonl`, rejects responses over `maxResponseBytes`, and stops a role after `maxCallsPerRoleRun`. `configuredMode` describes the enabled transport, while `effectiveMode=mcp` requires at least one observed `ecosystem-read` call in that exact attempt. A role attempt writes one idempotent terminal record to `role-metrics.jsonl`; downstream continuation writes separately to `continuation-metrics.jsonl`, so a continuation failure cannot replace a successful role result.

MCP is evidence transport only. The trusted PowerShell host retains task leases, workflow transitions, artifact validation, commit and delivery control, Review Verifier isolation, and all write approvals. Use `scripts/Get-McpMigrationReport.ps1` after representative baseline and canary runs. The report reads production `role-metrics.jsonl` files only, excludes synthetic tasks and archived revisions, and returns every sample-size, quality, reliability, fallback, and latency gate independently. Historical `mode=mcp` records without observed call evidence are classified as `mcp-unverified` and cannot satisfy the canary sample. Missing comparable quality evidence is a `hold`; an applicable failed gate is still reported even when another gate is missing.

## Dashboard concurrency and session recovery

The dashboard runs `/api/insights` aggregation in background PowerShell runspaces so analytics cannot hold up the main HTTP loop or agent live activity. The optional `section` query accepts `overview`, `tokens`, `skills`, `knowledge`, `mcp`, `errors`, or `outcomes`. Omitting it (or using `all`) retains the complete legacy response. Section workers read only their required telemetry: skills do not parse workflow transcripts, and overview does not read token, MCP, error or Knowledge Keeper journals. Concurrent requests for the same project and section share one calculation and cache; other sections and projects remain independent. Pending work is bounded to eight calculations and 32 responses per calculation. Analytics worker errors return HTTP 500 to their own callers, while `/health` and agent-log requests continue to respond. Runspaces and pending responses are disposed when the server shuts down.

The standalone analytics page renders each section as it arrives, with at most three browser requests in flight. Each section has a loading indicator, its source generation time and an independent retry action. Refresh keeps previous data visible; project changes clear the old projection, abort outstanding requests, discard queued requests and suppress stale responses. One failed section never replaces other sections with zeroes or prevents them from rendering. The repository-scan calculation is scheduled after the lighter sections.

Both dashboard pages use `dashboard/api-client.js` to refresh an expired dashboard session once for read requests after a server restart. Mutating requests are never replayed automatically. Project responses and agent logs are checked against the current selection before rendering; switching agents cancels the old request.

`tests/Test-DashboardLiveActivity.cjs` exercises session recovery and overlapping project/agent requests. `tests/dashboard-analytics-sections.test.cjs` verifies progressive rendering, request limits, retries and project switching. `tests/Test-DashboardConcurrency.ps1` verifies the HTTP boundary with slow and failing analytics workers, including section-specific caches and coalescing. These checks are included in `scripts/Test-AgentEcosystem.ps1`.

## AI provider routing

[Create a local profile](portable-runners.md) with the selected provider and model names. The tracked configuration has no active provider assignment. `auto` and `choose-at-setup` are unresolved choices. Each confirmed role uses its runner's own tier mapping. The dashboard lists only configured runners.

MCP remains the preferred route for allowlisted roles. An unavailable runner cannot silently change providers. In a new profile automatic fallback is disabled. A classified usage limit records a diagnostic. When an operator explicitly enables `providerRouting.limitFallback`, a different configured runner may take over the affected role once. Task-local overrides remain in `provider-overrides.json`. [Select, change or disable the fallback](portable-runners.md#automatic-switch-on-usage-limits). The separate `modelRouting.capacityFallback` setting concerns model tiers within one runner.

## Choose where knowledge lives

Ask **“Would you like Obsidian (recommended) or normal Markdown folders on this PC?”** Explain that the same versioned sources, diagrams, guide index and read-only MCP tools work in both. Save `knowledge.storageMode` in the local instance as `obsidian` (default) or `folders`. In folders mode skip desktop installation, show the `knowledge-files/Agent Knowledge/Published` directory under the state root and demonstrate a local file link. In Obsidian mode ask separately about desktop installation and show the vault link. On an upgrade preserve the existing library and preference. Regenerate the new publication from the catalog before switching readers. Do not remove the previous library.

## Choose how tasks start

When the chat client has the routing instructions, it offers to work in the conversation or start the full ecosystem for a task URL or problem report. Start with `ask`. Ask whether to set an explicit default now or leave this question for later. Use `scripts/Set-ChatExecutionMode.ps1` with the selected configuration and `-Mode chat`, `-Mode ecosystem` or `-Mode ask`. Show the saved setting. A project exception uses `-ProjectId` and can be removed with `-Mode inherit`. Current instructions override saved preferences for one request. A route grants no additional permissions. Explain that five tasks can run concurrently by default. Each has an isolated clone and one active workflow role. Additional tasks wait in FIFO order. Keep explicit operator limits on upgrades.

## CI and review connections

See [monitor adapters](monitor-adapters.md) for per-repository URLs and credentials.
