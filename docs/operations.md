# Operations and rollback

## Automatic knowledge checks

Every catalog publication checks the bound Git files of verified entries. The scheduled Wiki job refreshes the catalog when the index reaches 24 hours of age. Each run checks the configured repository against its origin without switching branches or modifying the working tree. Set `repositories[].knowledgeValidationBranch` to a short branch name such as `main` to pin the comparison. Otherwise the remote default branch supplies the comparison commit.

The index stores the inspected branch, revision and reasons in `sourceValidation`. All bound files must match their reviewed Git blobs to earn `current`. An unrelated merge preserves that result. Changed or deleted files are `stale`, an expired review is `review-due`, and an unavailable origin or unsupported revision remains `unvalidated`. A content change requires a new evidence-backed review through Knowledge Keeper. Rechecking the same content does not increment the knowledge version.

For an immediate refresh, run `scripts/Update-KnowledgeCatalog.ps1` with the installed configuration. Use `scripts/Get-KnowledgeFreshnessReport.ps1` for diagnostics on individual task artifacts, including older revisions. Its explicit `-RepositoryRoots` override compares offline fixture commits at HEAD. The published catalog always uses the configured remote. These jobs use PowerShell 7 and require noninteractive Git access.

## Installation and service diagnostics

Use [the setup report](installation.md#verify-the-installation) after installation or an upgrade. Check the returned list before starting a live task. If a chat cannot find project knowledge, check the selected profile, the installed plugin and the enabled `ecosystem-chat` registration. Run `./scripts/Invoke-EcosystemChat.ps1 -Tool get_overview`. A changed receipt requires a fresh publication. An empty library needs its first verified source. A chat opened before installation may need a new conversation for native discovery.

For the background services inspect `knowledge.wiki.enabled`, `review.monitorEnabled` and the scheduled task settings. Check the latest successful Wiki generation, the publication receipt, the PR discovery timestamp and provider errors separately. The host passes shared role skills and verified sources to both jobs. Interactive MCP access remains disabled for scheduled review. Never use an ordinary chat server to repair a failed task session.

To undo a setup, restore private settings from the user's backup. Reconcile scheduled jobs with the approved preview or use the rollback steps below. Remove the ordinary chat server and only its managed user instruction block as described in [Wiki operations](wiki.md#project-questions-in-ordinary-chats). Preserve personal notes and local skills. Removing a registration leaves the published library intact.

## Daily use

Start the main dashboard:

```powershell
.\scripts\Start-AgentDashboard.ps1
```

From the dashboard:

- switch between **Local Developer review** (PR-style task diff and line-aware local comments) and **External PR reviews** (a compact list of active authored or assigned PRs with Azure links and direct links to the Review Monitor HTML UI);
- use **Close task and update knowledge** with a reason to stop delivery and run only the final Knowledge Keeper scope;
- select a completed task under **All** and use **Reopen as new revision** to archive the previous revision and continue from Requirements Analyst or Developer;
- select one or more repositories; the scheduler creates or resumes a full task-specific clone for each selection, using the first clone as the primary workspace and the rest as additional writable workspaces;
- select manual or automate mode;
- in manual mode, enter a task ID or URL, or select a task from the assigned-task inbox;
- add an optional instruction for the current run;
- track scheduler capacity, active leases, FIFO queue positions, clone path/branch/base SHA, active or completed tasks, every agent status, generated artifacts, and the append-only event timeline;
- treat `queued` as a durable capacity wait, not a failed start; the oldest queued task starts when any configured task slot is released;
- use **View outcome** on an agent card to inspect that role's configured required artifacts and exact persisted status without inferring a result from live logs;
- click an agent card to open its persistent live activity log; it refreshes every `ui.agentLogRefreshSeconds` (30 seconds by default) and shows the material operation, target, evidence-based progress, bounded evidence, and next action when the agent supplied them;
- write a comment directly to the selected agent; if its content exceeds that role's configured authority, the agent returns it to Orchestrator and the trusted host automatically runs the rerouting chain after the current successful block;
- use **Stop workflow** to stop only the selected task's validated process tree or tracked runspace while preserving task history, completed agents, and artifacts;
- select any supported text artifact to preview JSON, JSONL, Markdown, text, logs, TOML, YAML, XML, HTML source, or CSV in the read-only viewer (limited to 1 MiB);
- inspect the yellow **Input required** panel whenever any agent is waiting for information;
- choose **Answer this question**, enter the answer or corrective command, and send it; the answer is linked to that exact question in the append-only ledger;
- add a general task comment for Orchestrator to classify and route to the smallest sufficient agent set without falsely resolving a question;
- resume an existing task without creating a duplicate history directory;
- use **Resume workflow elevated** to force the host-compatible profile for an existing interrupted task; the standing configuration already selects this profile for ordinary starts and continuations;
- attach a Reviewer note to a repository, PR, or task;
- select **Run review** to read active PR code, user comments, and local notes.

The task badge in the list and the detail view describes the whole task. Hover over it to see the stored workflow status. Agent badges and workflow actions continue to use their own stored states.

| Task badge | Meaning |
|---|---|
| Waiting for Merge | Delivery is ready and the PR merge is still pending. The task stays in **Active** and does not require an answer. |
| Waiting for Author | An agent needs your input or a review finding needs your decision. Check **Needs attention**. |
| Interrupted | An error stopped progress and no automatic repair is underway. Active recovery shows as running, and a routed repair shows as a handoff. |
| Closed | Manual closure finished or the workflow completed final knowledge publication. A successful build alone leaves the task open. |

The task action guide also appears directly below the buttons.

- **Send comment** appends an operator instruction to the task ledger. A general comment is queued for Orchestrator classification; a selected agent or question target remains direct. At the next checkpoint Orchestrator writes an idempotent route, and the selected agent reads the routed batch after its current coherent block. A stopped workflow remains stopped until Resume.
- **Resume workflow** computes `resume-plan.json` and continues only unfinished agents with the configured execution profile; the current standing policy resolves it to the host-compatible profile, and completed agents and their artifacts are not rerun.
- With the native Windows runner, **Resume workflow elevated** applies the checkpoint plan without the AI Provider’s outer OS sandbox. All delivery gates remain active.
- **Restart agent with comment** saves an addressable `targetAgentId` comment and schedules only the selected agent in the default elevated mode used on this machine. If scheduler capacity is full, this task remains `queued` in FIFO order and starts when a slot is released.
- **Stop workflow** marks running agents `waiting` and the task `interrupted` after stopping its validated process tree or tracked in-process runspace.
- **Approve elevated repair** gives Health Check one elevated ecosystem-repair attempt; it neither resumes implementation nor authorizes product-code changes.

The task monitor refreshes every five seconds and reconstructs its state from `${STATE_ROOT}/tasks`, so page reloads and dashboard restarts do not erase status. Dashboard and live-log polling are ordinary local HTTP/file reads and consume no AI tokens. A selected agent log refreshes every `ui.agentLogRefreshSeconds` (30 seconds by default). Orchestrator handles new intake, general comments, and durable authority handoffs in one batch per checkpoint and never idle-polls. Each delivery role similarly reads only its direct and routed comment batch; `Request-OrchestratorCommentRouting.ps1` atomically forwards and acknowledges comments outside that role's JSON responsibilities. The successful role handoff automatically prioritizes Orchestrator, so no operator restart is required. Any role that needs information calls `Open-AgentQuestion.ps1`; detailed unfinished context stays in `agent-checkpoints/<agent-id>.json`. Knowledge Keeper remains pull-based and consumes only successful outcomes.

Dashboard workflow and review actions run as tracked in-process PowerShell runspaces. They do not spawn nested `powershell.exe -EncodedCommand` children, so host security products can evaluate the stable dashboard process instead of blocking an encoded bootstrap before `task.json` and the Health Check failure envelope exist. The standing runtime policy resolves starts to the host-compatible profile; the dashboard also presents a warning before its elevated start control. Neither mechanism disables CrowdStrike or bypasses delivery gates.

Task execution is capacity-limited rather than globally serialized. `workspace-coordinator.json` records up to `maxActiveTasks` exact task/run/lease records and admits overflow work by creation time and task ID. Each `(taskId, repositoryId)` runs only in its full clone under `workspaceRoot/task-<task-key>/repo-<repository-key>`; `tasks/<task-id>/workspaces/<repository-id>.json` records the canonical origin, base SHA, unique branch, lifecycle, run ID, and lease ID. One controller/agent chain may run per task. Stop, failure, interruption, and non-final completion release only that task lease, retain its clone and uncommitted work for resume, and then admit the oldest queued task. Final summarized closure deletes the released clone, marks its manifest `cleaned`, and leaves task history available for a reopen that provisions a new clone. A live runner refreshes its exact lease heartbeat; the next admission recovers terminal leases or any exact heartbeat expired beyond the configured grace, uses PID/start identity to classify an exited host versus a dead in-process runspace, marks a non-terminal orphan `interrupted`, and retains its clone. Exact run/lease/revision checks reject stale dashboard actions. The scheduler never executes in `repositories[].localWorkspace`, shares a clone, uses worktrees or stashes, or resets/cleans another task's work.

Every human-input gate is self-explanatory: it records the requested action, why automation cannot continue safely, concrete options, one recommended option, and the rationale for preferring it. The dashboard receives the same structured guidance as the durable task ledger.

## Parallel task runbook

Use a different task ID for every independent work item, even when both tasks target the same repository. Start them from separate terminals or create them from the dashboard. With the default `maxActiveTasks=5`, the first five eligible tasks own independent leases. Later tasks remain queued without starting an agent. A newly queued task has only planned workspace paths, while a resumed queued task may already have retained clones from an earlier run.

In the dashboard, select each task separately and compare its run ID, lease ID, controller PID/start time, heartbeat, clone path, branch, and base SHA. Actions are scoped to the selected task revision and exact run/lease. If an old browser view submits a stale action, reload or reselect the task instead of editing coordinator or task files.

| Task state | Capacity and workspace behavior |
|---|---|
| `created` | Transient state before admission. No agent chain has started. |
| `queued` | Owns no active lease. FIFO position is durable; a first run has no clone yet, while a resume can retain its existing released clone. |
| `running` | Owns one exact controller lease. Every selected repository has a task-specific full clone and manifest; only one agent chain runs for this task. |
| `waiting_for_input`, `held`, or `review_pending` | Delivery is stopped at a gate. The workflow host releases its lease on exit, while clones, changes, artifacts, and task history remain. |
| `interrupted` | A selected stop or stale-controller recovery ended only this task's run. Its clone remains available for explicit resume. |
| `failed` | The failed task releases only its lease. Other active tasks and their statuses continue unchanged; failed task evidence and clone remain. |
| `completed` | The lease is released and the final state is retained. Reopen creates a new task revision rather than mutating another task. |

Inspect scheduler and workspace state without starting an agent. Replace `task-101` and `library-app` with your own task and repository IDs.

```powershell
# Task status plus global capacity, active count, queue position, and exact lease
.\scripts\Get-AgentTasks.ps1 -TaskId task-101 -IncludeCompleted |
  ConvertTo-Json -Depth 12

# Manifest-backed workspace details; -AllowReleased is required after the lease exits
.\scripts\Resolve-TaskWorkspace.ps1 -TaskId task-101 `
  -RepositoryId library-app -AllowReleased |
  Format-List

# Global lease registry (read-only inspection)
Import-Module ./scripts/AgentEcosystem.psm1 -Force
$config = Get-EcosystemConfig
$registry = Resolve-EcosystemPath -Value $config.workflow.workspaceScheduling.coordinatorStatePath -Config $config
Get-Content -LiteralPath $registry -Raw |
  ConvertFrom-Json | ConvertTo-Json -Depth 12

# Deterministically release terminal or expired leases while preserving every clone
.\scripts\Repair-StaleTaskWorkspaceLeases.ps1 |
  ConvertTo-Json -Depth 12
```

Do not delete a retained clone to clear a queue, copy one task manifest into another task, or start work from `repositories[].localWorkspace`. If a task is recovered as `interrupted`, inspect its last event and manifest, then resume that task explicitly. Admission also runs stale-lease repair before granting capacity, so manual repair is primarily a diagnostic and recovery command.

## Post-push pipeline and Developer remediation

The canonical owners and current definition IDs are listed in [pipeline monitoring and ownership](pipeline-monitoring.md). In short, Pipeline Monitor owns all configured exact-SHA observation; Developer, Reviewer, and Review Verifier own the bounded product remediation loop; Orchestrator owns exceptional and terminal routing; Health Check owns ecosystem defects; Knowledge Keeper owns final publication.

After an authorized push succeeds, Developer passes the exact repository ID, branch, full pushed SHA, and the UTC timestamp recorded immediately before the push to Pipeline Monitor. `Invoke-PostPushPipeline.ps1` verifies that the local `origin/<branch>` tracking ref equals that SHA, then runs the native watcher once. The watcher performs its own deterministic polling, so no model turn is spent on every status refresh.

The watcher discovers only runs whose full `sourceVersion` equals the pushed SHA. If canonical JSON contains an ordered approved build sequence, it queues each definition only after the previous definition succeeds. Earlier runs cannot satisfy a later sequence step. Deployment definitions are never inferred or auto-queued unless the local allowlist explicitly classifies them as build-only.

Failed task logs are reduced to the configured tail and byte limit, then classified without an AI call:

- `code` and `test`: write a deduplicated `pipeline-remediation-<signature>.json`, set Developer, Reviewer, Review Verifier, and Pipeline Monitor back to `pending`, and append a targeted `pipeline-remediation-request`; this preserves prior artifacts while ensuring the new commit is reviewed, independently verified, and monitored;
- `infrastructure`, credentials, `unknown`, or `no-run`: keep the result visible for Knowledge Keeper, Health Check, or operator action; do not ask Developer to guess;
- after three remediation cycles: write `limit-reached` and stop the loop.

Developer fixes only supported code/test evidence, runs local validation, and sends the change through Reviewer and then the independent Review Verifier. A later push still requires explicit authorization and a passing verification bound to the exact current review SHA. After that push, Pipeline Monitor validates the new exact SHA; completed unrelated agents and artifacts are not restarted.

Manual invocation after a successful push:

```powershell
.\scripts\Invoke-PostPushPipeline.ps1 `
  -TaskId task-101 `
  -RepositoryId library-app `
  -PushWasSuccessful `
  -Branch feature/example `
  -Commit 0123456789abcdef0123456789abcdef01234567 `
  -QueuedAfter '2026-08-08T12:00:00Z'
```

## Automatic agent health recovery

Ecosystem maintenance is physically isolated from product repositories. When Orchestrator selects `ecosystem-repair`, the trusted workflow launcher automatically uses the development-agent-ecosystem repository as the working directory for the selected runner. Product task clones remain read-only context and are not passed as writable additional directories; only task runtime state is added for outcome publication. A copied launcher still fails before execution when its own ecosystem root equals or is contained by a configured product `repositories[].localWorkspace`. Ecosystem code, configuration, prompts, skills, tests, documentation, temporary files, and recovery artifacts must never be created or modified beneath a product repository.

The scheduled task **Development Ecosystem - Task PR Lifecycle** runs every `pipeline.pullRequests.pollIntervalMinutes` (120 minutes by default). It uses PowerShell 7 to check PR status without a model. Run `Sync-ActiveTaskPullRequests.ps1` for an immediate check.

The poller also picks up delivery runs recorded as `completed` before the PR merged. It checks the task scope, delivery stages and successful build against the delivered repository, branch and commit. Active work, existing closures and final summaries for the current revision stay untouched. An open PR restores the normal wait. An abandoned PR requires the author's input.

When a matching PR has merged, even on the first check, the poller requests closure once. Orchestrator validates the build and PR and routes final publication to Knowledge Keeper. The task closes after publication. On older Windows installations, check that the scheduled action runs `pwsh.exe` because Windows PowerShell 5.1 can misread UTF-8 scripts.

The scheduled task **Development Ecosystem - Continuation Recovery** starts one hidden resident PowerShell host at logon instead of creating a new console process every interval. The host reloads configuration and reads only local task state every `workflow.automaticContinuation.recoveryPollIntervalMinutes` (one minute by default). When a successful outcome has no live owner and no completed downstream dispatch after `recoveryGraceSeconds`, it resumes exactly the missing next role. Existing human gates, a live host, or a completed downstream outcome are recorded as reconciled and never restarted. This polling uses no AI tokens; tokens are consumed only when recovery actually launches a role.

Every failed agent handoff includes a structured failure artifact with the agent, stage, exit code, diagnostic, evidence paths, and stable failure signature. Orchestrator hands that bounded failure envelope to Health Check Agent; a root workflow crash uses the same path from the host wrapper.

The built-in AI Provider runners with a shared watchdog use the same failure limits. Copilot uses `Invoke-CopilotRole.ps1`. For a custom runner, check the [driver contract](portable-runners.md) and its timeout separately. For the native watchdog the following limits apply. The same normalized failure signature may occur at most three times in one run. Waiting, changing shells, or re-emitting the same native-process error does not reset the counter. At the third occurrence the supervisor terminates the child process, marks the task failed, persists the execution-guard and agent-failure artifacts, and routes those artifacts to Health Check Agent. This prevents an agent from entering an execution or wait loop.

For the native Windows plugin, a `CreateProcessWithLogonW 1260` error triggers Health Check verification of the host-compatible agent definitions. Health Check regenerates missing or stale definitions with the same prompts and skills, compatibility instructions and the approved sandbox setting. It marks the task `interrupted` at `os_policy_compatibility_ready`. The next targeted resume follows the saved policy. The dashboard also offers **Resume workflow elevated** and launches the AI Provider directly from a tracked PowerShell runspace. Windows security controls, repository permissions and approval gates remain in effect.

Health recovery runs in three bounded phases:

1. deterministic checks and safe repairs through `Invoke-EcosystemHealthCheck.ps1`;
2. read-only diagnosis by `development_health_check`;
3. an ecosystem-only recovery coordinator when source repair is supported by evidence, or a bounded handoff to the configured agent that owns a non-ecosystem correction.

The recovery coordinator cannot access product repositories or perform external writes. It may edit the ecosystem repository and, after complete validation, the trusted host creates one commit containing only the verified repair. With `pushVerifiedRepairs=true` and `mergeVerifiedRepairsToMain=true`, the trusted host fast-forwards that exact validated commit to configured `origin/main`: force and tags are forbidden, source fingerprints before and after the complete suite must match, the post-commit current content fingerprint and HEAD must match the validation proof, publication boundary history must pass, remote main must be an ancestor, and the final remote ref must still contain the repair. The receipt separately records the repair commit and delivered main ref. The recovery model itself never commits or pushes. For a failure it receives `health-diagnostic-context.json`, containing only the configured workflow-log, ledger, and final-response tails. For an explicit ecosystem maintenance request it receives the routed request and relevant ecosystem files. Health Check owns changes to ecosystem scripts, JSON configuration and schemas, prompts, skills, dashboard, generated-agent contracts, tests, documentation and diagrams, scheduling, and control-plane behavior; Orchestrator routes that scope to Health Check instead of product Developer.

When a completed Health Check diagnosis already exists, the coordinator reuses it instead of spending another model pass on the same evidence. The recovery and targeted restart budgets are separate. The example allows two attempts per failure signature, configurable from zero to three for each mode. A clean exit without final status for an analyst, developer, reviewer or verifier may retry that checkpoint before source repair. Knowledge Keeper can also retry a pending final closure when the current attempt validated both unchanged artifacts and has no indexing receipt. Catalog updates and vault exports share one publication lock with a fifteen-minute wait limit. Each waiting publisher checks the requested revision again after acquiring the lock. Set `health.automaticRecovery.targetedResume.retryMissingTerminalStatus` to false to disable this path. The current task, lease, run, attempt and host failure must agree. The check never retries a deployment or a pipeline action. Source repairs return `validation-pending` after a focused check. The trusted host runs `Test-AgentEcosystem.ps1` and checks the source fingerprint before publication. Re-entering recovery with an unchanged interrupted candidate resumes validation without spending a repair attempt. A real repair must still pass validation before the affected role restarts. A non-ecosystem correction is routed once to its owner: Orchestrator for routing decisions without source mutation, Developer for product code/tests/product pipeline YAML, Requirements Analyst for requirements evidence, Knowledge Keeper for persisted task knowledge, Reviewer for candidate review/coverage/lifecycle work, Review Verifier for independent exact-artifact verification, or Pipeline Monitor for provider-side diagnosis. Credentials, approvals, external authority, and ambiguous evidence stop at `waiting_for_input`.

Standing user policy selects the host-compatible `danger-full-access` profile for every workflow and Health recovery run to avoid Windows process-creation error 1260. Role, review, credential, and external-write gates still apply. Before Health repair, the trusted host commits every tracked and untracked non-ignored ecosystem change as a separate preservation commit, records `health-recovery-preservation.json`, and starts repair from that clean HEAD. After complete validation it commits any repair on top and may push the final chain under the exact-origin policy.

For a task interrupted in the native Windows runner, use **Resume workflow elevated** only if you approved Windows host-compatible execution. It changes the outer sandbox. The same execution guard, scope, human decisions and delivery gates still apply. For other runners, inspect their own failure report and capability settings before resuming.

Manual health check:

```powershell
.\scripts\Invoke-EcosystemHealthCheck.ps1 -TaskId task-1854726 -Repair
```

## Review approval gate

The local task review diff includes the complete persisted Reviewer summary, product findings, held-scope violations, agent-process suggestions, requirement-to-code traceability, all ten review-coverage dimensions, independent coverage verdicts, and finding lifecycle across revisions. The code pane has its own vertical and horizontal scroll. Select a diff row to reveal the comment editor directly below that row; click the same selected row again to close it, or click another row to move it. No editor overlays an unselected file. Source-specific Reviewer findings are rendered inline at their structured `codeLocation`; cards also show `new`, `unchanged`, `resolved`, or `regressed` plus `confirmed`, `rejected`, or `needs-human`. Requirement Traceability records one entry per analyzed requirement and exposes exact repository-relative files and one-based line ranges; selecting a reference navigates to that diff line when it is part of the current patch. Each finding has a durable reply thread backed by `task-ledger.jsonl`. **Send to Reviewer** requests clarification or correction from Reviewer; **Send to Developer** is disabled for verifier-rejected findings and otherwise queues the same item as implementation input without authorizing it. Neither action restarts an agent or approves a finding. Use the separate restart and review-decision controls when those actions are intended.

Reviewer records candidates but does not authorize changes. Review Verifier independently tests the complete matrix, findings, and lifecycle in a separate read-only invocation. Human decisions are accepted only for `confirmed` or `needs-human` findings in a passing `review-verification.json` bound to the exact current review SHA. Record the decision separately:

```powershell
.\scripts\Set-ReviewDecision.ps1 -TaskId task-101 -FindingId REV-001 -Decision approved -DecidedBy user -Note 'Fix before merge'
```

Allowed decisions are `approved`, `rejected`, `deferred`, and `bypassed`. Developer must not apply a finding without an `approved` exact-review-bound decision. `deferred` remains blocking. `bypassed` requires a non-empty reason and atomically creates or reuses `TD-REV-NNN` in task-local `tech-debt-items.json`; both decision and debt record retain the reviewed revision, review SHA, and verification evidence. The finding remains unresolved but Pipeline Monitor may continue. A stale verification, verifier-rejected finding, blocked coverage dimension, or missing/closed/mismatched debt item fails the gate.

## Scheduled tasks

- `Development Ecosystem - PR Review Updates`: polls active assigned PRs;
- `Development Ecosystem - PR Review Daily`: performs the complete daily pass;
- `Development Ecosystem - PR Review Dashboard`: starts the loopback report server at logon;
- `Development Ecosystem - Task PR Lifecycle`: synchronizes task PR state every `pipeline.pullRequests.pollIntervalMinutes` without model polling;
- `Development Ecosystem - Continuation Recovery`: keeps one hidden resident host that reconciles missing durable continuations;
- `Development Ecosystem - Knowledge Weekly Report`: renders the configured weekly evidence report without invoking AI.
- `Development Ecosystem - Wiki Curator` checks the schedule hourly when enabled. The default publication time is Friday at 18:00 in `Europe/Kyiv`. The configured runner receives a snapshot. Generation or validation failure leaves the previous Wiki in place.
- `Development Ecosystem - Daily Incident Health Check`: at 23:55 local, scans the preceding bounded 24-hour failure window and runs local ecosystem-only recovery only when incidents exist.

Review reports are local by default. The monitor writes Markdown and interactive HTML reports to `reports` under the configured `review.monitorDataRoot`; `latest-summary.md` points to the newest run state. Comment hashes are tracked per PR. A changed comment forces only that PR, and `pending-review-changes.json` keeps the change visible as `pending-ai-review` or `requires-human-intervention` until a successful review consumes it. Nothing is emailed or posted to Azure DevOps automatically; publishing a selected finding remains an explicit, approval-gated action.

**Open HTML review** in Agent Desk forwards the selected report to the local PR Review Dashboard. That service loads the current review session. A stored HTML file or a preview with the service offline is read-only. After a server restart, reload the report and confirm the finding again. The client never retries a publication automatically.

Use **Findings** (`J` for next, `K` for previous) to visit comments, including findings without an inline location. **Changes** (`[` and `]`) moves through diff hunks independently. Drag the divider between line numbers and code to adjust the width, or double-click to reset. See the [interactive review guide](../plugins/development-agent-ecosystem/skills/azure-pr-review-monitor/references/interactive-dashboard.md).

For a review that needs ecosystem knowledge, prepare a per-PR context pack before invoking the monitor. It is a read-only handoff from managed versioned knowledge, not a live agent conversation. The pack records each selected source and SHA-256 digest; the monitor recomputes them before review and retains provenance in the report, summary, review state, and rendered local board. Provider PR comments remain a separate untrusted input. Task artifacts are not accepted until an explicit public-artifact exposure contract exists. For example:

The monitor presently supports only `mcp.mode=disabled`. An allowlist is denied until it can provide the full inventory transport and a bound read-only session; this preserves the no-tools review boundary.

```powershell
$pack = .\scripts\New-PrReviewContextPack.ps1 `
  -RepositoryId example-repository `
  -PullRequestId 123 `
  -SourceCommit <exact-source-commit> `
  -RelationNote 'Use the verified local requirements for this review.' `
  -AutoSelectVerified
.\scripts\Invoke-EnhancedReview.ps1 -Mode Manual -RepositoryId example-repository -PullRequestId 123 -ForceReview -VerifiedContextPath $pack.Path -ManualMaxFilesPerReview 100 -ManualMaxDiffCharacters 600000
```

## Rollback

```powershell
.\scripts\Install-EcosystemScheduledTasks.ps1 -Action Rollback
```

For an upgrade with legacy PR review jobs, review the rollback preview before re-enabling those jobs. Keep the existing data root, local skills and backups. On a new installation there may be no legacy jobs to restore.

After the new ecosystem is stable, the global `azure-pr-review-monitor` and `azure-pipeline-monitor` copies may be removed manually as a separate decision. They are never deleted automatically.

## Diagnostics

```powershell
.\scripts\Test-AgentEcosystem.ps1
.\scripts\Invoke-EnhancedReview.ps1 -Mode Manual -DryRun
.\scripts\Sync-ReviewMonitorConfig.ps1
.\scripts\Get-AgentTasks.ps1 -IncludeCompleted | ConvertTo-Json -Depth 12
.\scripts\Repair-StaleTaskWorkspaceLeases.ps1 | ConvertTo-Json -Depth 12
```

| Symptom | Check and action |
|---|---|
| A task remains `queued` | Compare `Scheduler.activeTaskCount` with `Scheduler.capacity` and inspect older queue positions. Do not create a duplicate task; allow a running task to release its lease or stop the intended task from its current dashboard view. |
| Start reports that the task already has an active controller | Inspect that task's scheduler lease and controller identity. Switch to the existing task in the dashboard; do not start a second controller for the same task. |
| A dashboard action reports stale revision, run, or lease ownership | Reload or reselect the task and retry only if the newly displayed state still permits the action. The rejection protects another or newer run. |
| A stale lease was recovered | The task is marked `interrupted`, an event records the reason, and its clone is retained. Inspect the task and manifest, then use explicit resume. |
| A clone path or origin is unexpected | Resolve the task workspace with `-AllowReleased` and compare its manifest with the configured canonical repository URL. Do not move, reset, clean, or repurpose the clone. |

If the new review dry run fails, legacy scheduled tasks remain enabled. If installation fails after partially disabling legacy tasks, the installation script re-enables every legacy task it already disabled.

## Daily incident health scan

`Invoke-DailyHealthIncidentScan.ps1 -Repair` scans only the previous 24 hours of bounded workflow/failure tails. With no incident it performs a true no-op and writes no report. On matched failures, capacity/quota errors, or MCP errors it records bounded evidence, runs deterministic repair, and may create a validated local ecosystem recovery commit. It never pushes or restarts a product task from the nightly schedule.

## Switch the runner for one role

To change an agent during a task, use the dashboard's **Switch and restart** control. It confirms and stops an active workflow first, then persists a task-scoped override and schedules only that role. For the command line, set `$selectedProvider` to a configured provider ID, stop the workflow and run `Switch-TaskAgentProvider.ps1 -TaskId <id> -AgentId <agent> -Provider $selectedProvider`; then use the normal targeted resume path. Other agents and task artifacts are preserved.

A new profile has automatic provider fallback disabled. Use [the fallback settings](portable-runners.md#automatic-switch-on-usage-limits) to check, change or turn off switching at any time. A usage limit leaves diagnostic evidence for the affected role. If you explicitly enable `providerRouting.limitFallback` with a different configured runner, the host can restart that role on the selected fallback and record `provider-limit-fallback`. Verify the effective runner on the task card before resuming.

## Choose an executor for each task

Discuss freely. Choose an executor only when the user instructs the chat to begin independent work. Each new task requires its own explicit choice. The [task control guide](task-control.md) covers owner selection, reconnecting, safe handoff, decisions and verified files. An upgrade preserves old preferences for compatibility and ignores them for routing. Keep the configured capacity limit and FIFO scheduling.
