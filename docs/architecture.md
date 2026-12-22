# Architecture and responsibilities

## Starting a task and finding knowledge

```mermaid
flowchart TD
  A[Message] --> B{Work request?}
  B -->|Question| C[Search published knowledge over MCP]
  C --> D{Configured library}
  D --> E[Obsidian]
  D --> F[Local Markdown folders]
  B -->|Task| G[Current instruction, then project preference, then default]
  G --> H{Chosen mode}
  H -->|Ask| I[Offer both options]
  I --> H
  H -->|Chat| J[Work in this conversation]
  H -->|Ecosystem| K[Resume existing task or join queue]
  K --> L[Five parallel tasks by default]
  L --> M[Review and permitted delivery]
  M --> N[Watch exact branch and commit on configured CI]
  O[Git host] --> P[Independent assigned review monitor]
```

See [CI and review adapters](monitor-adapters.md) for the API contracts.

The editable vector overview is available below and as a standalone file: [ecosystem-architecture.svg](assets/ecosystem-architecture.svg).

![Development Agent Ecosystem architecture](assets/ecosystem-architecture.svg)

## Code discovery in a task clone

The [task code graph](code-graph.md) adds symbol locations, inferred references, project dependencies and candidate tests to the repository map. Five code-reading roles receive a preview tied to assigned workspaces and read-only base commits of enabled sibling repositories in the same project. Siblings never join the workspace lease or delivery scope. The graph stays outside the published knowledge catalog.

## Repository composition

The repository-level diagram shows how source-controlled configuration, prompts, skills, scripts, generated agents, runtime state, and external services interact: [repository-architecture.svg](assets/repository-architecture.svg).

![Development Agent Ecosystem repository architecture](assets/repository-architecture.svg)

| Repository area | Role in the system |
|---|---|
| `config/agents.json` and ignored `config/agents.local.json` | Example and private instance settings for agents, repositories, workspaces, credential strategy, modes, pipeline ownership/definition policy, health policy, knowledge paths, and approval gates |
| `prompts/common` | Evidence, task-protocol, and approval rules shared across roles |
| `prompts/roles` | Role-specific behavior for Orchestrator, Keeper, Analyst, Developer, Reviewer, independent Review Verifier, Pipeline Monitor, Health Check Agent and background Wiki Curator |
| `plugins/development-agent-ecosystem/skills` | Workflow and health-diagnostics skills plus vendored Azure PR and pipeline monitors |
| `scripts/AgentEcosystem.psm1` | JSON loading, semantic validation, path expansion, and TOML generation primitives |
| `scripts/Start-DevelopmentWorkflow.ps1` | Fresh-config startup, multi-repository workspace selection, task creation/resume, knowledge import, and Orchestrator launch |
| `scripts/Resolve-AgentProviderRoute.ps1` | Resolve task overrides, role providers and available models for native runners and local drivers |
| `scripts/Switch-TaskAgentProvider.ps1` | Task-scoped provider override for one stopped role; the dashboard can stop, switch, and targeted-resume that role without discarding other completed artifacts |
| `scripts/Install-ChatOnlyAgents.ps1` | Install standalone agents into supported client directories and check conflicts |
| `scripts/Install-PortableAgent.cjs` | Build and verify a Markdown pack for another client with an optional chat MCP descriptor |
| `scripts/New-AgentProfile.ps1` | Save selected models, services and storage to a new private profile |
| `scripts/Invoke-AgentAdapter.ps1` | Check driver identity and capabilities and dispatch scoped requests |
| `scripts/Set-WorkflowInputRoute.ps1` | Idempotent task/comment routing plus a durable intent-scoped execution policy backed by `workflow-routing.jsonl` |
| `scripts/Request-OrchestratorCommentRouting.ps1` | Durable, idempotent return of out-of-scope targeted comments to Orchestrator with original-event traceability |
| `scripts/Switch-TaskWorkspace.ps1` | Capacity/FIFO admission, exact run/lease ownership, stale-lease reconciliation, and isolated full-clone provisioning for each task/repository pair |
| `scripts/Update-TaskWorkspaceLeaseHeartbeat.ps1` | Exact task/run/lease heartbeat renewal; lost ownership fails the active runner closed |
| `scripts/Repair-StaleTaskWorkspaceLeases.ps1` | Releases terminal or heartbeat-expired controller leases while preserving clones, manifests, and task-local evidence for resume |
| `scripts/Start-NextQueuedTask.ps1` | Oldest-first continuation whenever a capacity slot is released, without bypassing an older queued task |
| `scripts/Continue-AgentChain.ps1` | Event-driven next-link selection after successful targeted execution; uses a per-task exclusive lock, prioritizes authority handoffs to Orchestrator, normalizes repository scope, and preserves human, review, delivery, and failure gates |
| `scripts/Repair-AgentContinuations.ps1` | Deterministic reconciliation of durable successful outcomes whose trusted host exited before dispatch; never bypasses human gates and never duplicates a live continuation |
| `scripts/Invoke-ReviewedBranchDelivery.ps1` | Clean-review, clean-worktree, non-base, non-force branch push followed by exact-SHA monitoring |
| `scripts/Invoke-PostPushPipeline.ps1` | Exact pushed-ref verification, allowlisted build queueing, native run monitoring, result publication, and bounded Developer remediation routing |
| `scripts/Sync-TaskPullRequestStatus.ps1` | One-shot task-branch PR correlation; completed PR triggers final Keeper work, abandoned PR opens a question |
| `scripts/Sync-ActiveTaskPullRequests.ps1` | Shared model-free PR lifecycle index on a configurable schedule (120 minutes by default) |
| Native runner supervisor | Monitors the AI Provider process, normalizes UTF-8 logs, enforces failure limits and records execution evidence. See [runner operations](operations.md). |
| `scripts/Invoke-CopilotRole.ps1` | Copilot CLI supervision with provider model/effort mapping, least-privilege tools, MCP session injection, and final response extraction |
| `scripts/Invoke-EcosystemHealthCheck.ps1` | Deterministic diagnostics, safe derived-state repairs, and OS-policy compatibility profile generation |
| `scripts/Start-AgentHealthRecovery.ps1` | One-attempt, ecosystem-only automatic source recovery using a bounded recent-log diagnostic bundle |
| `scripts/Save-AgentCheckpoint.ps1` | Private per-role context for running, waiting, or failed attempts; not shared with Knowledge Keeper |
| `scripts/Update-RepositoryKnowledgeMap.ps1` | Revision-bound structural graph of files, components, entry points, tests, and dependency edges; unchanged fingerprints are reused without another full scan |
| `scripts/Invoke-WikiCurator.ps1` | Guarded background job that snapshots every catalog record, validates page citations and coverage, then atomically publishes the private project Wiki |
| `scripts/Get-Wiki.ps1` | Scoped read model for the dashboard Wiki index and page details; only published snapshots are returned |
| `scripts/Finalize-RepositoryKnowledgeMaps.ps1` | Final Knowledge Keeper publication hook that atomically records verified knowledge references against each task repository map |
| `scripts/Publish-AgentOutcome.ps1` | Validates configured artifacts, completes the role, and only then publishes its shared outcome |
| `scripts/Save-ReviewArtifactSnapshot.ps1` | Persists an immutable hash-addressed Reviewer snapshot and deterministic lifecycle index before Review Verifier starts |
| `scripts/New-DeveloperPublicationEvidence.ps1` | Runs final Pester and read-only Git checks and records machine-readable Developer publication evidence |
| `scripts/Test-AgentOutcomeArtifact.ps1` | Rejects incomplete coverage, invalid lifecycle transitions, stale verifier hashes, and contradictory outcome evidence before an agent result can be published |
| `scripts/Invoke-EnhancedReview.ps1` | Per-PR comment fingerprints, pending AI-processing state, and targeted Review Monitor invocation |
| `dashboard` | Full-width loopback UI with local diff review, coverage/verifier matrix, finding lifecycle, external PR reports, persisted statuses, live logs, interventions, manual closure, revision reopen, and tracked elevated runspaces |
| `knowledge/managed/global` | Shared technical knowledge: architecture practices, requirements analysis, implementation, testing, and code-review standards |
| `knowledge/managed/projects/<project-id>` | Project-scoped domain, business, API, integration, and product knowledge shared by all repositories in that project |
| `runtime.stateRoot` | Mutable task ledgers, review prompts, notes, reports, and scheduler backups |

### Extension points shown on the diagram

## Who can read project knowledge

```mermaid
flowchart TD
    K[Knowledge Keeper] --> I[Validated catalog]
    I --> P[Published Obsidian records]
    P --> H[Host checks receipt and file hashes]
    H --> C[Ordinary chat · ecosystem-chat]
    C --> Q[Project map, guide and source version]
    H --> T[Managed task · ecosystem-read]
    T --> A[Task, role and repository scope]
    H --> W[Wiki Curator · pinned input]
    W --> G[Feature guides and diagrams]
    G --> C
    H --> R[Review Monitor · eligible records]
    R --> V[Local report for the reviewed commit]
    S[Shared role skills] --> W
    S --> R
    D[Private project skills] --> A
```

The ordinary chat server has five read tools. It sees published material for enabled projects. A managed task keeps its own session. The background hosts select skills and evidence through their local MCP readers before invoking a model. Personal notes are outside these readers. Review Monitor and Wiki Curator can be enabled independently in [setup](installation.md#optional-components).

## Wiki curation boundary

```mermaid
flowchart LR
    Schedule[Friday 18:00 Europe/Kyiv] --> Curator[Background Wiki Curator]
    Catalog[Versioned knowledge catalog] --> Snapshot[Immutable source snapshot]
    Snapshot --> Curator
    Curator --> Validation[Citations, project scope and coverage]
    Validation --> Published[Atomic generation pointer]
    Published --> Reader[Project Wiki reader]
    Reader --> Sources[Exact original entry versions]
```

The Wiki Curator is a ninth configured role outside the task delivery chain. It pins the complete catalog, configured project chat evidence, role prompts and the shared curator skills. Bounded discovery shards read full evidence; a project reducer consolidates them into a semantic feature plan across existing categories. Small features produce one document directly; large features map evidence into cited notes and reduce them into one narrative document. Shards remain internal. Feature IDs are namespaced by project and the previous feature map provides continuity. Each stage cache binds its complete immutable input, prompts, skill and model contract and verifies output hashes and validation before reuse.

Knowledge coverage and chat artifact coverage are independent. Pages retain exact Knowledge versions/fingerprints and hash-bound chat evidence; selected screenshot files must be content-addressed and signature-checked. The authenticated media endpoint serves only images referenced by published pages. Text explains the feature before supplemental tables, diagrams and screenshots. A failed, interrupted, or overlapping run leaves the previous atomically published Wiki available.

The scheduler calls the runner hourly with `-DueOnly`. The runner converts UTC to `Europe/Kyiv`, runs at most once for the Friday `18:00` local date, and records a weekly-period receipt. This avoids a Windows task trigger becoming an hour early or late at the DST boundary.

Dashed green `+` badges identify supported extension points:

| Badge | How to extend it |
|---|---|
| `+ REPOSITORIES` | Add an enabled object to `repositories[]`; the dashboard and Review Monitor pick it up on their next start |
| `+ PROMPT PATHS` | Add a Markdown file and reference it from the target agent's `promptPaths[]` |
| `+ SKILL.MD` | Add a shared `SKILL.md`, reference it from `skillPaths[]` and update the portable inventory and client metadata |
| `+ KNOWLEDGE ROOT` | Add a seed source, managed component knowledge, or a verified decision root under `knowledge` |
| `+ UI / DOCS` | Add maintained operator guidance or dashboard assets without changing agent contracts |
| `+ VALIDATORS` | Extend semantic checks in `AgentEcosystem.psm1` and the corresponding JSON schema together |
| `+ COMPILE STEPS` | Extend profile generation for the chosen runner while keeping shared settings in `config/agents.json` |
| `+ WORKFLOWS` | Add a guarded runtime script and expose its responsibility through Orchestrator or the dashboard |
| `+ REVIEW INPUTS` | Add a trusted adapter that normalizes evidence before it enters the untrusted review context |
| `+ UI ROUTES` | Add a loopback API route with session-token validation and a matching dashboard control |
| `+ AGENT ROLE` | Add an agent object, role prompt, skills, handoffs, required artifacts, and schema coverage |
| `+ ARTIFACT SCHEMA` | Add a versioned JSON schema and include the artifact in the producer and consumer contracts |
| `+ AUTH` | Add a credential profile that references a CLI or environment-variable name, never a plaintext secret |

## Component interaction

Agent progression is host-driven and event-based: Orchestrator classifies task intake and general comments from the current JSON responsibility directory, then every successful initial, resume, or targeted run returns to the trusted host, which starts the next eligible role directly. Successful publication first appends a durable `continuation-requested` event. If the host exits before the next dispatch, a local non-AI reconciler resumes only the missing transition after the configured grace period; a global recovery lock and per-task chain lock make this idempotent. Roles never poll one another or remain alive to wait for the next role. Developer completion may cross `review_pending` only to start Reviewer; Reviewer completion may cross it only to start the separate Review Verifier. Coverage/lifecycle rejection returns only Reviewer and Review Verifier to pending; confirmed or escalated findings reach the human gate, while verifier-rejected findings remain audit-only. A machine-readable Pipeline remediation may cross its waiting gate only to start Developer. All other human-input and approval gates stop the chain. A per-run bound allows at most sixteen handoffs and at most three repetitions of one role-to-role transition; exceeding either bound persists a failure and hands it to Health Check. A global workspace coordinator admits up to the configured task capacity and grants exactly one controller lease per task. Every selected repository is a separate full clone scoped to that task; overflow work is a durable FIFO queue. Per-task state locks, exact run/lease identifiers, and immutable execution snapshots prevent status, context, and stop/resume actions from crossing task boundaries. Failed execution and explicit source-controlled ecosystem maintenance are handed to Health Check; its bounded `ecosystem_recovery` coordinator may change only the ecosystem repository, validates the result, and gets one affected-agent-only retry. Product code remains Developer-owned. Review Monitor owns authored/assigned PR discovery and the shared status index, while Pipeline Monitor owns exact task-branch correlation, build/remediation, and the completion gate.

Routing and knowledge are separate. Orchestrator owns task/comment classification and dispatch but performs no delivery work. Persisting a route appends an addressable input and never rewrites the selected agent's existing status. When new input changes work owned by a completed, waiting, interrupted, or failed role, Orchestrator may request its targeted restart; only trusted host continuation starts it after Orchestrator succeeds. `pipeline.ownership` makes the pipeline chain explicit: monitoring belongs to Pipeline Monitor, supported product remediation to Developer, candidate remediation review to Reviewer, exact-artifact verification to Review Verifier, exceptions to Orchestrator, ecosystem recovery to Health Check, and final publication to Knowledge Keeper. Reviewer and Review Verifier are separate invocations with separate prompts, activity, checkpoints, and outcomes; the verifier receives the persisted review, requirements, source/tests, accepted knowledge, and immutable prior review snapshots, but never Reviewer private checkpoints or hidden reasoning. A completed-PR signal follows `Pipeline Monitor -> Orchestrator -> Knowledge Keeper`: Orchestrator verifies the persisted terminal gate and routes one final-publication command. Knowledge Keeper issues a minimal context on request and answers explicit knowledge or skill requests throughout delivery; it never loops over `wait` or polls role logs. Each role autonomously sizes coherent work blocks and reads only direct or Orchestrator-routed comments once per checkpoint. Working details remain private until the role succeeds. Only a validated terminal outcome enters shared context, where Knowledge Keeper decides whether it changes task decisions, coding rules, or managed knowledge. After all applicable roles complete, it writes `task-summary.json`. The repository/definition policy is summarized in [pipeline monitoring and ownership](pipeline-monitoring.md).

The latest persisted routing record is also the task's active execution policy. It contains the requested mode, permitted agent sequence, code-change permission, and automatic-continuation flag. The trusted host defaults legacy records to `full-delivery`, but a new `research-only` or other narrow decision stops after its configured roles and leaves excluded pending roles skipped.

Before dispatch, the trusted host rebuilds `context-pack.json` for the exact recipient from the resume plan. Every referenced stable artifact receives a concise summary and SHA-256 fingerprint, and the host validates those fingerprints before the model starts. If a scheduled agent has already failed, the continuation reconciler will not restart it merely because its previous host disappeared: an exact-signature `health-recovery-result.json` with status `repaired` is required first.

```mermaid
flowchart LR
    U[Developer / Dashboard] -->|new task + general comments| O[Workflow Orchestrator]
    U -->|explicit target or linked answer| T[Selected agent]
    O -->|routing question + waiting status| U
    O --> W{Capacity + FIFO coordinator}
    W -->|slot admitted| GW[(Per-task full clones + manifests)]
    W -->|capacity full| Q[(Oldest-first task queue)]
    Q -->|slot released| W
    A[Azure Boards + comments] --> O
    O --> RA[Requirements Analyst]
    O --> K[Knowledge Keeper]
    C[Codebase] --> RA
    KB[(Versioned Knowledge)] <--> K
    S[(Engineering skills: common + stack-specific)] --> K
    K -->|initial minimal context| RA
    RA -->|knowledge / skill request| K
    K -->|bounded answer| RA
    RA -->|successful validated outcome only| K
    O --> D[Developer]
    K -->|context pack + selected engineering skills| D
    RA --> D
    D -->|plan, code, tests, evidence| K
    O --> R[Reviewer]
    K --> R
    K -->|same selected engineering skills| R
    RA --> R
    PR[Active PR code + user comments + local notes] --> R
    RH[(Immutable review snapshots + lifecycle index)] <--> R
    R -->|candidates + reviewCoverage + findingLifecycle| V[Independent Review Verifier]
    RH --> V
    K -->|public standards + stack skills| V
    V -->|exact-SHA verification artifact| K
    V -->|rejected coverage or lifecycle claim| R
    V -->|confirmed / needs-human findings only| G{Review decision gate}
    V -->|rejected finding: audit only| AU[(Audit trail)]
    U -->|approve / reject / defer / bypass| G
    G -->|approved findings only| D
    G -->|bypass + linked open debt| TD[(Task tech-debt items)]
    TD --> P
    O --> P[Azure Pipeline Monitor]
    P -->|passing exact-SHA review verification: guarded push| AZP[Azure Pipelines]
    AZP -->|exact SHA result| P
    RM[Review Monitor: authored + assigned PRs] --> IDX[(Shared PR status index)]
    IDX -->|active / completed / abandoned| P
    P -->|exact commit status + bounded failed logs| K
    P -->|completed PR closure evidence| O
    O -->|validated final-publication command| K
    P -->|code/test only; max 3 cycles| D
    O -->|failure or ecosystem maintenance request| H[Health Check Agent]
    X[Guarded runner: stop after 3 identical failures] -->|guard + failure artifacts| O
    H -->|diagnosis, verified maintenance + recovery status| O
    H -->|non-ecosystem correction only| D
    H -->|bounded ecosystem repair + one affected-agent restart| ES[(Ecosystem runtime)]
    K --> KB
```

## Task lifecycle

```mermaid
sequenceDiagram
    participant U as Developer
    participant O as Workflow Orchestrator
    participant W as Workspace Coordinator
    participant K as Knowledge Keeper
    participant A as Requirements Analyst
    participant D as Developer Agent
    participant R as Reviewer Agent
    participant V as Review Verifier
    participant P as Pipeline Monitor
    participant H as Health Check Agent
    participant G as Execution Guard

    U->>O: task ID / URL / selected repositories / instruction
    O->>W: request capacity lease for exact task/run
    alt capacity full or an older task is queued
        W-->>O: queued with FIFO position; do not start agents
    else slot is admitted
        W->>W: provision or reuse one full clone per repository
        W-->>O: exact run/lease plus clone manifests
    end
    O->>O: classify task against current responsibilities
    O->>A: routed task intake
    A->>K: bounded knowledge / skill request
    K-->>A: verified context pack
    A-->>O: ready scope, held scope, questions, sources
    alt independent ready scope exists
        O->>D: approved implementation context
        D-->>K: successful implementation outcome
        D-->>O: completed status and artifact references
        O->>R: requirements + held scope + implementation
        R-->>K: candidates, complete coverage matrix, lifecycle
        R-->>O: exact review artifact reference
        O->>V: persisted review + public evidence + prior snapshots
        V-->>K: successful exact-SHA verification outcome
        alt coverage or lifecycle claim rejected
            V-->>O: review-rework-required
            O->>R: correct rejected review claims
        else confirmed / needs-human finding exists
            V-->>O: verified human-decision gate
            U->>O: approve / reject / defer / bypass finding
            O->>D: approved confirmed findings only
        else clean or verifier-rejected findings only
            V-->>P: verified clean delivery gate
        end
        P->>P: guarded branch push bound to review SHA
        P-->>K: successful exact-SHA outcome for shared knowledge
        P-->>O: delivery status
        alt code or test failure and cycle remains
            P-->>O: pipeline-remediation-request
            O->>D: only the failed code/test scope
            D->>R: locally verified remediation
            R-->>O: remediation review
            U->>D: approve remediation finding when required
            D->>P: new pushed SHA + remediation cycle
        else infrastructure / unknown / no run / limit reached
            P-->>O: terminal evidence for Health or operator gate
        end
        P-->>O: completed PR closure evidence
        O->>K: validated final-publication command
        K->>K: publish verified knowledge and task history
    else an agent or workflow fails
        G->>G: count normalized identical failures
        G-->>O: third failure + persisted guard artifact
        O->>H: failure signature + bounded recent tails
        H-->>O: diagnosis and deterministic repair result
        O->>H: one bounded ecosystem-only recovery attempt
        H-->>O: repaired / waiting / failed + validation
        O-->>U: live recovery status and Resume action
    else all scope is blocked by unanswered questions
        A-->>U: question-opened + waiting status + explicit hold
        U->>A: linked answer
        U->>O: general corrective command
        O->>A: routed correction
    end
```

### Workspace lease lifecycle

Task status, controller lease lifecycle, and clone lifecycle are separate. A task can wait, fail, or be interrupted without lending its context or clone to another task.

```mermaid
stateDiagram-v2
    [*] --> Provisioning: capacity admitted
    Provisioning --> Active: all task clones ready
    Provisioning --> Released: provisioning failed
    Active --> Released: gate, stop, failure, completion, or stale recovery
    Released --> Provisioning: explicit resume
```

`queued` tasks have no controller lease. The coordinator admits the oldest eligible queued task only after capacity is available. `Released` preserves the full clone for ordinary resume while the task remains open. Once final closure, the completed task summary, and lease release are all durable, cleanup deletes only the task clone and marks its manifest `cleaned`; task artifacts and history remain, and explicit reopen provisions a new clone. A failed first-time provision removes only its own incomplete clone and lease.

| Isolation boundary | Durable owner | Cross-task protection |
|---|---|---|
| Capacity lease | Global coordinator record keyed by exact task/run/lease | One controller per task; stale release targets only the matching lease. |
| Task status and timeline | `tasks/<task-id>/task.json` and `task-ledger.jsonl` | Status, comments, failures, and revisions are read and written under one task lock. |
| Repository workspace | Task-local manifest plus one full clone per `(taskId, repositoryId)` | A task never uses another task's clone or the operator/reference checkout. |
| Model context | Immutable execution configuration/context plus per-agent checkpoints | A run consumes its own snapshots and task artifacts; unfinished role context is not published across tasks. |
| Dashboard action | Task revision plus exact run/lease ownership | A stale tab cannot stop, resume, or mutate a newer or different run. |

## Per-task artifacts

The host stores task history under `${STATE_ROOT}/tasks/<task-id>`. Resolve `${STATE_ROOT}` from the active `runtime.stateRoot` so an upgrade continues to use its original files.

- `task.json`: task identity, ordered `repositoryIds[]`, backward-compatible primary `repositoryId`, and current state;
- `task-ledger.jsonl`: append-only communication, workflow and agent status, `question-opened` / `question-resolved`, and user intervention comments;
- `workflow-routing.jsonl`: idempotent Orchestrator decisions linking each task/comment input to one or more agent owners;
- `workspaces/<repository-id>.json`: clone manifest with task/repository identity, absolute path, canonical origin, base SHA, unique branch, lifecycle, run ID, and lease ID;
- `execution-config-<run-id>.json` and `execution-context-<run-id>.json`: immutable configuration and context snapshots used by that run;
- `agent-activity.jsonl`: append-only factual per-agent progress used by the configurable live dashboard view;
- `resume-plan.json`: the checkpoint snapshot listing only agents permitted to run and completed agents that must be preserved;
- `resume-artifact-index.json`: per-agent SHA-256 fingerprint baselines used to identify changed artifacts without model rereads or cross-role consumption;
- `agent-checkpoints/<agent-id>.json`: private unfinished-role context, never consumed by Knowledge Keeper or the dashboard outcome viewer;
- `context-pack.json`: context selected by Knowledge Keeper;
- `requirements-analysis.json`: ready scope, held scope, gaps, and questions;
- `implementation-plan.json` and `implementation-result.json`;
- `review-result.json`: exact cumulative review scope, candidate findings, exact requirement traceability, complete ten-dimension `reviewCoverage` with falsification attempts, and stable `findingLifecycle` records;
- `review-history/review-<sha256>.json` plus `review-history-index.json`: immutable prior review artifacts used to validate `new`, `unchanged`, `resolved`, and `regressed` transitions;
- `review-verification.json`: separate verifier verdicts for every coverage dimension, active finding, and lifecycle record, bound to the exact review SHA and revision;
- `review-decisions.json` and `tech-debt-items.json`: human decisions and bypass debt bound to that same exact review; a `bypassed` decision is non-resolution and is deliverable only while its linked `TD-REV-NNN` item is open;
- `delivery-result.json`, `pipeline-result.json`, `pull-request-status.json`, optional `pipeline-remediation-<signature>.json`, `knowledge-update.json`, and final `task-summary.json`;
- `task-closure.json` plus `revisions/revision-<n>/` snapshots for manual closure and bug/rework reopen.
- `agent-failure-*.json`, `health-check-result.json`, `health-recovery-result.json`, and health recovery logs.
- `health-repair-routing.json` records a bounded, single-owner correction handoff when Health Check cannot perform the repair inside the ecosystem recovery workspace.

The global `${STATE_ROOT}/workspace-coordinator.json` records active task leases up to `maxActiveTasks`; its lock file serializes admission, heartbeat, recovery, and release. Each lease records the controller PID and process-start identity. Before admission, terminal leases and leases whose exact heartbeat is older than `staleLeaseGraceSeconds` are released without deleting their clone; PID/start identity distinguishes an exited host from an expired in-process runspace while active runners refresh exact task/run/lease ownership every `leaseHeartbeatSeconds`. Full clones live below `workflow.workspaceScheduling.workspaceRoot/task-<task-key>/repo-<repository-key>`, while manifests live in the task directory. A released clone is retained for explicit resume while its task remains open and is never reused by another task; final summarized closure deletes it and records the manifest as `cleaned`. No scheduler path executes in `repositories[].localWorkspace` or uses worktrees, reset, clean, or Git stash for task switching.

`task.json` is a current-state projection used for fast dashboard rendering. `task-ledger.jsonl` remains the durable public history. Open questions are reconstructed by subtracting every `question-resolved` evidence reference from `question-opened` events; a targeted dashboard answer closes only its selected question. Applicable comments are coalesced at end-of-block checkpoints, so saving comments does not restart a running role. Agents do not poll while a block is running and perform a final comment check before outcome publication. General resume computes a checkpoint and dispatches only unfinished roles; explicit targeted restart dispatches exactly one stopped or completed role. Per-agent baselines in `resume-artifact-index.json` let each role reuse summaries for artifacts it previously consumed without allowing another role to advance its baseline. Only the resume plan supplied to an agent advances that agent's baseline; post-outcome bookkeeping preserves every baseline so the next chained role receives every hash-divergent artifact as changed. The dashboard polling itself is deterministic and does not invoke a model. Health recovery receives configured tails rather than complete historical logs. PR comment fingerprints are stored per PR; only that PR is forced, while `pending-review-changes.json` records `pending-ai-review` or `requires-human-intervention` until AI processing succeeds. Pipeline Monitor uses low reasoning effort and lets its native monitor perform repeated status polling without repeated model turns. Post-push classification is also deterministic: only code/test failures create a deduplicated Developer request, while infrastructure/no-run/unknown states remain at their proper gate and the cycle stops after three attempts.

`Get-DashboardInsights.ps1` builds one project-filtered, read-only projection for `/api/insights`. It aggregates the root cumulative token and role-attempt journals exactly once, groups timestamped reported token usage into chronological UTC-day deltas, keeps legacy undated usage observable, and includes durable `agent-failure` events plus Knowledge Keeper artifacts across current and archived task revisions. Knowledge artifacts are read only from task roots and immediate `revisions/revision-*` snapshots, never by recursively enumerating task workspaces. The HTTP host serves the last successful project projection immediately during background refreshes after 30 seconds, retaining its original generation timestamp. Derived repository-scan summaries are cached under the state root in `dashboard-cache/repository-scans`, bound to transcript path/size/write time, knowledge records, repository roots, and parser source; changed inputs rebuild the projection and cache failures fall back to source records. The browser renders analytics, a dependency-free daily token graph, and project knowledge from that projection; it does not rescan source repositories or invoke an agent. Every knowledge card retains the originating task, selector, status, timestamp, evidence revision, and target path so the displayed outcome remains attributable.

The standalone `/analytics` page consumes independently requested, project-filtered sections from that projection and presents the complete read-only telemetry surface: existing token, role-attempt, failure, and Knowledge Keeper metrics together with MCP call health and knowledge/skill/repository-map usage. Each section reads only the telemetry it needs and is rendered independently; skills and the overview therefore do not wait for provider-transcript scan analysis. Section and project form the existing runspace/cache key; the legacy complete projection remains available to existing callers. Knowledge usage is recorded in task-local `knowledge-usage.jsonl` with source revisions and cache/reuse modes; agents can declare material reads/uses through `Record-AgentKnowledgeUse.ps1`, while host-generated map and context events remain observed evidence. Repository-map reuse is authoritative from the content-addressed map builder; broad repository enumeration is additionally detected from provider transcripts as a labelled heuristic, so the page never presents heuristic scan avoidance as a provider guarantee. The page keeps project scope explicit and does not merge task records from other projects when a project is selected. Scan avoidance is the event ratio `covered map reuse/build events / (covered map reuse/build events + full-scan events)`, not a fraction of tasks, a token-saving estimate, or proof that a map caused a scan to be avoided. Only attempts identified in successful knowledge-access telemetry participate. Transcript commands must belong to such an attempt through the workflow header (or an explicit attempt ID); old unbound records remain excluded even after a task gains telemetry. Only `item.completed` command events count, deduplicated by attempt, thread and item ID. Filtered file-name discovery, scoped subdirectory enumeration and downstream file-name filtering are reported as targeted searches rather than full scans. Parsing is read-only; ambiguous syntax/dynamic paths are reported as unclassified and excluded. The page exposes coverage and exclusion counts. The existing Map reuse metric retains its independent reuse/build definition.

Every context pack has an `engineeringGuidance` section. Knowledge Keeper derives the stack from repository evidence, always selects pragmatic DRY, KISS, SOLID, YAGNI, separation-of-concerns, testability, and maintainability guidance, and adds only the applicable .NET, JavaScript/TypeScript, and React skills. Developer implements against that selection; Reviewer uses it to produce evidence-backed candidates and coverage; Review Verifier uses the same public guidance independently to try to falsify those claims.

The shared runtime state stores content-addressed repository knowledge maps under `repository-maps/`, so tasks using the same revision and worktree content reuse one index. The deterministic index records every relevant file and directory, project/package manifests, inferred entry points, test paths, project references, dependency names, lookup hints, and recommended starting paths. Its fingerprint combines the exact Git revision with tracked and untracked worktree content. An unchanged fingerprint reuses the existing map without enumerating the repository again; a changed revision or dirty content creates a new map. Knowledge Keeper audits the first unseen fingerprint's semantic responsibilities against selected source evidence, then supplies only the task-relevant graph neighborhood through `context-pack.json.repositoryMaps`. At successful final publication, the trusted publisher atomically marks each task repository map's semantic audit `verified` and records the exact task, repository revision, durable knowledge IDs, and source bindings used; a failed map finalization prevents the Knowledge Keeper outcome from being published.

Schemas are stored under `config/schemas`. Knowledge Keeper may publish only evidence-backed claims with all required evidence fields.

Acceptance traceability remains inside the existing task artifact chain. `requirements-analysis.json` owns stable `SCN-*` scenarios and their requirement links; `implementation-result.json` records execution evidence at the final commit; `review-result.json` independently verifies the same scenario IDs at the reviewed commit. No parallel acceptance database or mutable completion flag is introduced. A completed status without verified scenario coverage is observable as a false completion in the harness evaluation report.

Harness evaluations are read-only projections of persisted task state. `New-HarnessEvaluationReport.ps1` derives criteria completion, false completion, human intervention, failure/recovery, duration, and token metrics, then forms comparable cohorts only for identical provider/model/reasoning selections and the same configured context-limit signature. Tasks created before the scenario contract remain visible as `contract-metadata-missing` and are excluded from evidence-backed completion claims.

Version 2 additionally records source and collector hashes, explicit observation denominators, nullable missing values, per-role durations, requirement linkage and current document/context bytes. Pilot snapshots name their practice version and a human-selected difficulty cohort, and split by project, repositories, task type and execution mode. `Compare-HarnessEvaluationReport.ps1` compares disjoint completed cohorts from the same collector; no gain is reported from missing historical observations. See [the measured specification practices](spec-kit-practices.md) for formulas and thresholds. Idea assessment is an optional field of the existing requirements-analysis artifact in research-only mode; the host does not infer delivery authorization from a go verdict.

Knowledge freshness also remains artifact-derived. Each new knowledge entry names its owner, repository-relative source bindings with exact revisions, and revalidation triggers. `Get-KnowledgeFreshnessReport.ps1` compares those bindings with current source workspaces and scheduled review dates, reporting `current`, `stale`, or `contract-metadata-missing` without rewriting knowledge automatically.

## Resilient MCP context path

```text
role dispatch -> policy + circuit -> MCP read tools
                              | failure/open circuit
                              v
                    classic context pack + Health Check probe
```

The local `ecosystem-read` session is bound to one task, role, run, and lease. An explicitly allowlisted Azure DevOps adapter may return current work-item details, bounded relations, comments, history, and linked PR context. All external text remains untrusted; every fact retains ID, provider revision, and retrieval time. Requirements Analyst publishes that evidence as the review input, preserving the Reviewer/Verifier boundary.

The circuit transitions `healthy → suspect → open → half-open → healthy`. In `open`, a new role run starts in classic context mode immediately; it does not wait for repair. Health Check starts an MCP-disabled asynchronous repair/probe lane. Only configured consecutive read-only probes permit a canary role run after half-open; security or isolation failures require human review. MCP supplies evidence only. The trusted PowerShell host retains leases, workflow transitions, artifact validation, commits, delivery and all write approvals.

## AI provider routing

The trusted host resolves a provider independently for every role run. Precedence is: task-scoped override, agent default, then the configured default provider. The selected complexity tier is mapped through `providerRouting.providers.<provider>.models`, so equivalent routine, standard, complex, and critical work can use provider-specific model IDs and supported reasoning effort. Each decision is appended to `provider-routing.json`; secrets and OAuth tokens are never written there.

[Native runners and local adapters](portable-runners.md) share the same task lease, scoped evidence and artifact validation. The adapter receives only a temporary task session when needed. Background Wiki jobs use a snapshot and PR review receives a read-only patch. The dashboard uses the local runner inventory. Usage limits change a provider only under an explicitly configured fallback policy.

When [automatic switching](portable-runners.md#automatic-switch-on-usage-limits) is enabled, a confirmed usage limit can restart the affected role on the configured fallback. A role already on that runner stops. This setting does not affect the choice of chat client.

At runtime, the dashboard shows the effective provider on every agent card. **Switch and restart** stops the current workflow after confirmation, writes only a task-local override, and schedules only the selected role. Completed upstream roles and artifacts remain unchanged.

The scheduled daily incident scan runs at `health.dailyIncidentScan.localTime` (23:55 local by default). A clean 24-hour window is a true no-op. When bounded logs contain incidents, Health Check records analysis, applies deterministic repairs, and may create a locally validated ecosystem-only recovery commit. The nightly path never pushes that commit and never restarts a product task automatically.
