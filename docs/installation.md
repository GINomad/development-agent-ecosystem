# Installation

## Prerequisites

- Windows PowerShell 5.1 or PowerShell 7;
- Codex CLI with plugin and custom-agent support;
- Git CLI with non-interactive access to every configured canonical clone URL;
- Azure CLI with access to the configured Azure DevOps organization;
- a local operator/reference working copy of every configured repository;
- a writable task-clone root with enough free space for every repository selected by active and resumable open tasks; finally closed summarized task clones are removed automatically.

The current configuration uses Azure CLI at `C:/Program Files/Microsoft SDKs/Azure/CLI2/wbin/az.cmd`. Secrets are not copied into this repository.

For a guided developer-specific installation, give the repository directory to an LLM with filesystem and terminal access and ask it to follow [`SETUP_WITH_LLM.md`](../SETUP_WITH_LLM.md). It must interview the developer, show a redacted preview, and obtain confirmation before installation or external actions.

## 1. Review the shared configuration

Open `config/agents.json` and verify:

- `pipeline.policy.configurationStatus` and `pipeline.policy.mode`; run `scripts/Get-PipelinePolicySetup.ps1` and choose `disabled`, `observe-only`, or `guarded-delivery` before installation;

- each canonical repository URL, its operator/reference `repositories[].localWorkspace`, and the Azure organization, project, repository, and reviewer; task execution uses only isolated clones under `workflow.workspaceScheduling.workspaceRoot`;
- `taskSources[]` for assigned work items;
- `credentialProfiles[]`, which must contain only CLI or environment authentication strategy, never tokens or passwords;
- `operation.mode`, set to `manual` or `automate`;
- `projects[]`, including exclusive repository membership and one `domainKnowledgeRoot` per project;
- `knowledge.technicalRoot`, `knowledge.globalStandardsPath`, and project-tagged `knowledge.seedSources[]`;
- `knowledge.wiki`: enabled, `Friday`, `18:00`, `Europe/Kyiv`, and its private runtime output root. The configured `wiki_curator` uses the existing Codex CLI authentication and does not require an API key;
- `workflow.workspaceScheduling`: `maxActiveTasks` is at least two, `queueWhenBusy=true`, `maxActiveAgentsPerTask=1`, and `workspaceRoot` plus `coordinatorStatePath` resolve outside every `repositories[].localWorkspace`;
- `leaseHeartbeatSeconds` and `staleLeaseGraceSeconds`; stale grace must be at least three heartbeat intervals and no more than one hour;
- `pipeline.ownership` and every `pipeline.repositories[]` observed, auto-queue, and deployment definition list; compare them with the [pipeline monitoring matrix](pipeline-monitoring.md).
- the separate read-only `reviewer` and `review_verifier` roles, the mandatory ten-dimension `reviewCoverage` matrix, exact review-SHA binding, and `new`/`unchanged`/`resolved`/`regressed` lifecycle contract.

## 2. Install the plugin and agents

```powershell
cd C:\Repos\development-agent-ecosystem
powershell -ExecutionPolicy Bypass -File .\scripts\Install-AgentEcosystem.ps1
```

The installer:

1. performs an idempotent, read-only import of the initial knowledge base;
2. compiles the configured custom agents, including the background Wiki Curator, from the latest JSON configuration; workflow startup or Health Check compiles the derived host-compatible profiles when needed by the standing execution policy;
3. creates a derived Review Monitor configuration under `%LOCALAPPDATA%`;
4. runs local validation;
5. registers this repository as a Codex marketplace and installs the plugin.

Configure the private seed source in ignored `config/agents.local.json`. Import is read-only and its managed copy stays under the selected project's local domain root. Import provenance is recorded locally in `.knowledge-import.json`; other projects cannot consume it.

## 3. Start the dashboard

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\Start-AgentDashboard.ps1
```

The UI is available only on loopback. Its URL contains a random session token, and API requests must also provide that token in a header.

## 4. Switch scheduled tasks after a dry run

```powershell
.\scripts\Install-EcosystemScheduledTasks.ps1 -Action Preview
.\scripts\Install-EcosystemScheduledTasks.ps1 -Action Install
```

`Install` first runs the new monitor with `-DryRun`. It then registers the review, dashboard, lifecycle, continuation, weekly-report, Wiki, and incident-health tasks, verifies that they exist, and only then disables the legacy `Codex PR Review - ...` tasks. Legacy task XML is saved under `%LOCALAPPDATA%\Codex\development-agent-ecosystem\scheduled-task-backup`.

To add or refresh only the Wiki schedule on a live ecosystem, without rewriting its other scheduled tasks, use:

```powershell
.\scripts\Install-WikiSchedule.ps1 -Action Preview
.\scripts\Install-WikiSchedule.ps1 -Action Install -Disabled
```

The task wakes hourly and calls `Invoke-WikiCurator.ps1 -DueOnly`; that script makes the Friday 18:00 decision in `Europe/Kyiv` and records one receipt per scheduled Friday period. The full installer also leaves Wiki disabled until a published generation exists. Authorize the configured model destination for private source data and run the first full catalog curation manually after installation:

The [Wiki guide](wiki.md) describes expected pages, citations, statuses, and recovery behavior.

```powershell
.\scripts\Invoke-WikiCurator.ps1
Enable-ScheduledTask -TaskName 'Development Ecosystem - Wiki Curator'
```

## Verify the installation

```powershell
.\scripts\Test-AgentEcosystem.ps1 | ConvertTo-Json -Depth 8
.\tests\Test-ReviewVerification.ps1 | ConvertTo-Json -Depth 8
codex plugin list
Get-ScheduledTask | Where-Object TaskName -like '*PR Review*' |
  Select-Object TaskName, State, @{n='Enabled';e={$_.Settings.Enabled}}
```

Before the first live workflow, confirm that the configured clone root is writable, each canonical repository URL can be reached with the approved Git credential flow, and available disk space covers the expected number of retained full clones. The test suite validates scheduler ranges and isolation contracts but intentionally does not perform authenticated network clones.

## Optional MCP setup

The installer validates the local read-only MCP probe. During the setup interview, choose any external read-only servers by registered name and role; do not place commands, URLs, credentials, or secrets in `agents.json`. Leave unknown or write-capable integrations disabled. Azure DevOps server selection follows [the adapter contract](mcp-azure-adapter-contract.md).

For a first interactive setup, run `Install-AgentEcosystem.ps1 -InteractiveProviderSetup`. It asks for each role's provider and can launch provider-owned Copilot or Claude login. The ecosystem stores no token. A valid selection with no Codex-assigned roles does not require Codex CLI, Codex MCP inventory, or the Codex plugin; the chosen provider CLIs remain required when those roles run. For a dashboard-free installation use `Install-AgentEcosystem.ps1 -ChatOnly -ChatProvider codex|copilot|claude`, or follow `INSTALL-CHAT-ONLY-AGENTS.md` to paste the installer request directly into provider chat.

External MCP adapters are referenced by registered name. Register every selected external server separately in each provider CLI that will execute an MCP-enabled role. Copilot enables the named server with the role tool allowlist; Claude verifies `claude mcp get <name>` before execution. A missing or failed external server is observable as an MCP failure and the bounded retry uses classic context rather than silently omitting the server.
