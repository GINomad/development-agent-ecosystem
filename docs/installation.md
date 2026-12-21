# Installation

## Choose where knowledge lives

Ask **“Would you like Obsidian (recommended) or normal Markdown folders on this PC?”** Explain that the same versioned sources, diagrams, guide index and read-only MCP tools work in both. Save `knowledge.storageMode` in the local instance as `obsidian` (default) or `folders`. In folders mode skip desktop installation, show the `knowledge-files/Agent Knowledge/Published` directory under the state root and demonstrate a local file link. In Obsidian mode ask separately about desktop installation and show the vault link. On an upgrade preserve the existing library and preference. Regenerate the new publication from the catalog before switching readers. Do not remove the previous library.

## Choose how tasks start

In a full Codex installation the managed chat instructions offer “work in this chat” or “start the full ecosystem” for task URLs and problem reports. Start with `ask`. Ask whether to set an explicit default now or leave this question for later. Use `scripts/Set-ChatExecutionMode.ps1` with the selected configuration and `-Mode chat`, `-Mode ecosystem` or `-Mode ask`. Show the saved setting. A project exception uses `-ProjectId` and can be removed with `-Mode inherit`. Current instructions override saved preferences for one request. A route grants no additional permissions. Explain that five tasks can run concurrently by default. Each has an isolated clone and one active workflow role. Additional tasks wait in FIFO order. Keep explicit operator limits on upgrades.

### Connect monitoring for every project

Run this interview at first setup and **every time a project or repository is added**, even if another project has a configured pipeline policy. Ask “Which service hosts your code, and which username receives review requests?” Then ask “Which CI/CD service runs the checks for each repository? Please share the pipeline links, one per line, or choose no monitoring.” Distinguish the Git host, PR/MR reviewer, CI provider, build URLs, and deployments. An installation can use several CI systems across its repositories. Ask for the read-only adapter address if the service lacks native support. Never infer a provider from a different project's settings.

Use [the adapter guide](monitor-adapters.md) and `scripts/Get-PipelinePolicySetup.ps1`. Record the URL-to-repository mapping in the private instance. Check access by listing assigned reviews and observing an existing run. Never start a build for a test. Show any unavailable integrations as pending. Do not enable queueing, deployment or PR comments from a URL.

## Check the installation

The full installer runs `Invoke-SetupDiagnostics.ps1 -Regression` and then exercises the selected storage mode on an isolated project with synthetic verified and proposed knowledge. Require `Ready`, both cleanup checks, and successful diagnostics. Verify that disposable test data disappeared. Repairs may rebuild derived indexes and refresh generated files. For an unresolved error inspect the failed check, repair the approved configuration or dependency, retry the failing step and rerun diagnostics. Ask only for missing decisions or credentials via the official login flow. Never announce readiness while a required check is failing. Explain which components were declined or remain unverified. For standalone installations report readiness only for the selected agents and skills.

## Prerequisites

Start with [the first-project tour](getting-started.md) and [the guided setup](../SETUP_WITH_LLM.md). For standalone agents use [the provider-specific guide](../INSTALL-CHAT-ONLY-AGENTS.md). The following steps cover the complete Windows runtime.

Use PowerShell 7, Git, Node.js and the CLIs selected for your roles. Check WinGet if the desktop app is requested. Confirm sign-in, repository access, writable private storage, disk space for isolated full clones and a free loopback port. Install only the Git provider tools you need. Codex is required for Wiki Curator, automated model-based PR review and ordinary Codex chat discovery. If you have only Copilot or Claude, assign every role to an available provider and turn off both background services.

## 1. Configure your private instance

Start from `config/agents.json` only when there is no existing local configuration. Save the complete edited copy as ignored `config/agents.local.json`. Replace all sample repositories and related settings. Preserve any existing private files and settings. Verify the following items.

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

The following example assumes the developer chose all Codex integrations, the desktop app and migration of all scheduled jobs. Review the [option table](#optional-components) first. Omit unapproved switches.

```powershell
$cfg = (Resolve-Path .\config\agents.local.json).Path
.\scripts\Get-AgentProviderAuth.ps1 -ConfigPath $cfg
.\scripts\Get-PipelinePolicySetup.ps1 -ConfigPath $cfg
.\scripts\Install-EcosystemScheduledTasks.ps1 -Action Preview -ConfigPath $cfg
$install = .\scripts\Install-AgentEcosystem.ps1 -ConfigPath $cfg `
    -ConfirmMcpRegistration -EnableChatKnowledge -MigrateScheduledTasks
$install.Tests.Passed
```

The installer imports configured seeds, publishes the local library, generates Codex definitions where applicable, prepares the selected services and runs the regression suite. It uses the chosen Codex profile for plugin and MCP setup. If providers were already confirmed in chat, keep their saved assignments. Use `-InteractiveProviderSetup` to choose providers in the terminal instead.

### Optional components

| Component | Enable | Decline or defer |
|---|---|---|
| Wiki Curator | `knowledge.wiki.enabled = true` and the Codex curator role | Set the flag to false. Existing publications stay available. |
| Review Monitor | `review.monitorEnabled = true` with approved remote repositories and Codex | Set it to false. Poll, Daily and the review dashboard register disabled on migration. Manual task review remains available. |
| Obsidian desktop | Included by default on Windows | Pass `-SkipObsidian`. The published Markdown library still works. |
| Managed task MCP | Approve `-ConfirmMcpRegistration` for `ecosystem-read` | Omit for an existing registration or a setup without Codex roles. |
| Ordinary Codex knowledge | Approve `-EnableChatKnowledge` to register `ecosystem-chat` and its guidance | Omit the switch. Existing registrations remain untouched. |
| Schedules | Preview and approve `-MigrateScheduledTasks` | Omit the switch for manual operation. Review existing jobs on upgrades. |

Configure the private seed source in ignored `config/agents.local.json`. Import is read-only and its managed copy stays under the selected project's local domain root. Import provenance is recorded locally in `.knowledge-import.json`; other projects cannot consume it.

## 3. Verify the dashboard

Full setup starts the local Agent Desk when needed and checks the health response, session marker, page and JavaScript against the installed revision. It never replaces a different listener. Use `-SkipDashboard` only for an explicitly headless installation. To start the service manually after a shutdown, run the following command.

```powershell
pwsh -File .\scripts\Start-AgentDashboard.ps1
```

The UI is available only on loopback. Its URL contains a random session token, and API requests must also provide that token in a header.

## 4. Switch scheduled tasks after a dry run

```powershell
.\scripts\Install-EcosystemScheduledTasks.ps1 -Action Preview
.\scripts\Install-EcosystemScheduledTasks.ps1 -Action Install
```

When Review Monitor is enabled, `Install` first runs it with `-DryRun`. It then registers the review, dashboard, lifecycle, continuation, weekly-report, Wiki, and incident-health tasks, verifies that they exist, and only then disables the legacy `Codex PR Review - ...` tasks. Legacy task XML is saved under `%LOCALAPPDATA%\Codex\development-agent-ecosystem\scheduled-task-backup`.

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

Run diagnostics with the switches for the features you selected. The checks use the configured profiles and report local failures individually. CLI detection alone cannot confirm sign-in. Verify the approved accounts and repository access separately.

```powershell
$report = .\scripts\Test-DeveloperSetup.ps1 -ConfigPath $cfg `
    -CheckChatKnowledge -CheckObsidian -CheckDashboard -CheckSchedules
$report.Checks | Format-Table -AutoSize
$report.Passed
```

A standalone user can run `./scripts/Test-DeveloperSetup.ps1 -ChatOnly -ChatProvider claude` with the selected provider. Supply the same `-ChatInstallRoot` when you chose a custom destination.

Confirm the installer returned a successful full suite. The suite validates the instance and uses example repositories for synthetic cases. Exercise the selected real project with a manual `Start-DevelopmentWorkflow.ps1 -PrepareOnly` check. Confirm the new chat can locate a feature, open its guide and verify a source. If no records are available, report an empty library. Inspect the next scheduled run, the selected account and the last outcome for enabled jobs. Record failed or untested steps separately.

Before the first live workflow, confirm that the configured clone root is writable, each canonical repository URL can be reached with the approved Git credential flow, and available disk space covers the expected number of retained full clones. The test suite validates scheduler ranges and isolation contracts but intentionally does not perform authenticated network clones.

## Optional MCP setup

The installer validates the local read-only MCP probe. During the setup interview, choose any external read-only servers by registered name and role; do not place commands, URLs, credentials, or secrets in `agents.json`. Leave unknown or write-capable integrations disabled. Azure DevOps server selection follows [the adapter contract](mcp-azure-adapter-contract.md).

For a first interactive setup, run `Install-AgentEcosystem.ps1 -InteractiveProviderSetup`. It asks for each role's provider and can launch provider-owned Copilot or Claude login. The ecosystem stores no token. A selection with no Codex roles, Codex chat integration or Codex background jobs does not require Codex CLI, Codex MCP inventory, or the Codex plugin; the chosen provider CLIs remain required when those roles run. For a dashboard-free installation use `Install-AgentEcosystem.ps1 -ChatOnly -ChatProvider codex|copilot|claude`, or follow `INSTALL-CHAT-ONLY-AGENTS.md` to paste the installer request directly into provider chat.

External MCP adapters are referenced by registered name. Register every selected external server separately in each provider CLI that will execute an MCP-enabled role. Copilot enables the named server with the role tool allowlist; Claude verifies `claude mcp get <name>` before execution. A missing or failed external server is observable as an MCP failure and the bounded retry uses classic context rather than silently omitting the server.
