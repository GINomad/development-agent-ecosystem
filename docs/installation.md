# Installation

## Choose where knowledge lives

Ask **“Would you like Obsidian (recommended) or normal Markdown folders on this PC?”** Explain that the same versioned sources, diagrams, guide index and read-only MCP tools work in both. Save `knowledge.storageMode` in the local instance as `obsidian` (default) or `folders`. In folders mode skip desktop installation, show the `knowledge-files/Agent Knowledge/Published` directory under the state root and demonstrate a local file link. In Obsidian mode ask separately about desktop installation and show the vault link. On an upgrade preserve the existing library and preference. Regenerate the new publication from the catalog before switching readers. Do not remove the previous library.

## Choose how tasks start

When the chat client has the routing instructions, it offers to work in the conversation or start the full ecosystem for a task URL or problem report. Start with `ask`. Ask whether to set an explicit default now or leave this question for later. Use `scripts/Set-ChatExecutionMode.ps1` with the selected configuration and `-Mode chat`, `-Mode ecosystem` or `-Mode ask`. Show the saved setting. A project exception uses `-ProjectId` and can be removed with `-Mode inherit`. Current instructions override saved preferences for one request. A route grants no additional permissions. Explain that five tasks can run concurrently by default. Each has an isolated clone and one active workflow role. Additional tasks wait in FIFO order. Keep explicit operator limits on upgrades.

### Connect monitoring for every project

Run this interview at first setup and **every time a project or repository is added**, even if another project has a configured pipeline policy. Ask “Which service hosts your code, and which username receives review requests?” Then ask “Which CI/CD service runs the checks for each repository? Please share the pipeline links, one per line, or choose no monitoring.” Distinguish the Git host, PR/MR reviewer, CI provider, build URLs, and deployments. An installation can use several CI systems across its repositories. Ask for the read-only adapter address if the service lacks native support. Never infer a provider from a different project's settings.

Use [the adapter guide](monitor-adapters.md) and `scripts/Get-PipelinePolicySetup.ps1`. Record the URL-to-repository mapping in the private instance. Check access by listing assigned reviews and observing an existing run. Never start a build for a test. Show any unavailable integrations as pending. Do not enable queueing, deployment or PR comments from a URL.

## Check the installation

The full installer runs `Invoke-SetupDiagnostics.ps1 -Regression` and then exercises the selected storage mode on an isolated project with synthetic verified and proposed knowledge. Require `Ready`, both cleanup checks, and successful diagnostics. Verify that disposable test data disappeared. Repairs may rebuild derived indexes and refresh generated files. For an unresolved error inspect the failed check, repair the approved configuration or dependency, retry the failing step and rerun diagnostics. Ask only for missing decisions or credentials via the official login flow. Never announce readiness while a required check is failing. Explain which components were declined or remain unverified. For standalone installations report readiness only for the selected agents and skills.

## Prerequisites

Start with [the first-project tour](getting-started.md) and [the guided setup](../SETUP_WITH_LLM.md). For standalone agents use [the provider-specific guide](../INSTALL-CHAT-ONLY-AGENTS.md). The following steps cover the complete Windows runtime.

Use PowerShell 7.4+, Git, Node.js 22+ and the selected runners. [Create a private profile](portable-runners.md) after confirming the model names. Verify sign-in, storage, clone access and disk space. Choose Wiki, review and recovery independently. Those jobs can use the native Codex path or a reviewed adapter.

## 1. Configure your private instance

For a new host, replace all sample projects and repositories in a private `config/setup-input.local.json` based on `config/agents.json`. Follow [profile generation](portable-runners.md) to create the ignored `config/agents.local.json`. Choose available models for the selected runner before installing. On upgrade, back up your existing private profile and keep its settings. Verify the following items.

- `pipeline.policy.configurationStatus` and `pipeline.policy.mode`; run `scripts/Get-PipelinePolicySetup.ps1` and choose `disabled`, `observe-only`, or `guarded-delivery` before installation;

- each repository’s Git URL, reference checkout, provider-specific identifiers and selected reviewer. Tasks run only in isolated clones under `workflow.workspaceScheduling.workspaceRoot`.
- `taskSources[]` for assigned work items;
- `credentialProfiles[]`, which must contain only CLI or environment authentication strategy, never tokens or passwords;
- `operation.mode`, set to `manual` or `automate`;
- `projects[]`, including exclusive repository membership and one `domainKnowledgeRoot` per project;
- `knowledge.technicalRoot`, `knowledge.globalStandardsPath`, and project-tagged `knowledge.seedSources[]`;
- `knowledge.wiki.enabled` and, if selected, the private output root and schedule. The suggested schedule is Friday at 18:00 in `Europe/Kyiv`. Confirm that the runner can process an isolated snapshot.
- `workflow.workspaceScheduling`: `maxActiveTasks` is five by default and at least two, `queueWhenBusy=true`, `maxActiveAgentsPerTask=1`, and `workspaceRoot` plus `coordinatorStatePath` resolve outside every `repositories[].localWorkspace`;
- `leaseHeartbeatSeconds` and `staleLeaseGraceSeconds`; stale grace must be at least three heartbeat intervals and no more than one hour;
- `pipeline.ownership` and every `pipeline.repositories[]` observed, auto-queue, and deployment definition list; compare them with the [pipeline monitoring matrix](pipeline-monitoring.md).
- the separate read-only `reviewer` and `review_verifier` roles, the mandatory ten-dimension `reviewCoverage` matrix, exact review-SHA binding, and `new`/`unchanged`/`resolved`/`regressed` lifecycle contract.

## 2. Install the plugin and agents

Start in the repository root with your existing private profile and the confirmed chat target. This base command runs the managed installer and its diagnostics. Add only the [options you chose](#optional-components) to that invocation.

```powershell
$cfg = (Resolve-Path ./config/agents.local.json).Path
$client = Read-Host 'Target chat client'
./scripts/Get-PipelinePolicySetup.ps1 -ConfigPath $cfg
$install = ./scripts/Install-AgentEcosystem.ps1 -ConfigPath $cfg -Client $client
$install.Ready
```

For a portable client, add `-ChatInstallRoot` with a dedicated new directory for the pack. With `-EnableChatKnowledge`, import `ecosystem-chat.json` through the target client’s settings. Verify a fresh chat can call `get_overview`. A successful local host check cannot prove the client imported its settings.

### Example with Codex and scheduled tasks

Use this variant only if you chose Codex, both MCP integrations and migration of the scheduled jobs. Review the schedule preview before proceeding.

```powershell
$cfg = (Resolve-Path .\config\agents.local.json).Path
.\scripts\Get-AgentProviderAuth.ps1 -ConfigPath $cfg
.\scripts\Get-PipelinePolicySetup.ps1 -ConfigPath $cfg
.\scripts\Install-EcosystemScheduledTasks.ps1 -Action Preview -ConfigPath $cfg
$install = .\scripts\Install-AgentEcosystem.ps1 -ConfigPath $cfg -Client codex `
    -ConfirmMcpRegistration -EnableChatKnowledge -MigrateScheduledTasks
$install.Tests.Passed
```

The installer imports configured seeds, publishes the local library, generates any selected client files, prepares the chosen services and runs the regression suite. Keep provider assignments confirmed in chat. Use `-InteractiveProviderSetup` if the developer prefers the terminal interview.

### Optional components

| Component | Enable | Decline or defer |
|---|---|---|
| Usage limits | [Choose an approved fallback](portable-runners.md#automatic-switch-on-usage-limits), verify its account and include it in dependency checks. | Leave off for a new profile or use `Set-ProviderFallback.ps1 -Disable`. |
| Wiki Curator | `knowledge.wiki.enabled = true` and a runner with Wiki support (native Codex or a compatible snapshot driver) | Set the flag to false. Existing publications stay available. |
| Review Monitor | `review.monitorEnabled = true` with approved remote repositories and a compatible review runner | Set it to false. Poll, Daily and the review dashboard register disabled on migration. Manual task review remains available. |
| Obsidian desktop | Offered on Windows for Obsidian storage | Pass `-SkipObsidian`. The published Markdown library still works. |
| Managed task MCP | Approve `-ConfirmMcpRegistration` for the Codex `ecosystem-read` registration. Other runners use the task session supplied by the host. | Omit for an existing registration or a setup without Codex roles. |
| Chat knowledge | Choose `-EnableChatKnowledge`. Codex registers `ecosystem-chat` locally. Other clients use `-ChatInstallRoot` and import the descriptor. | Omit the switch. Existing registrations remain untouched. |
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

When Review Monitor is enabled, `Install` first runs it with `-DryRun`. It then registers the review, dashboard, lifecycle, continuation, weekly-report, Wiki, and incident-health tasks, verifies that they exist, and only then disables the legacy `Codex PR Review - ...` tasks. Legacy task XML is saved under `${STATE_ROOT}/scheduled-task-backup`.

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

Run diagnostics for the features you selected. The example below covers the native Codex chat registration, Obsidian, dashboard and schedules. For portable chat replace the registration check with `-CheckChatKnowledge -PortableChatRoot $pack` using the installed pack directory. Omit `-CheckObsidian` in folder mode and any unselected service checks. Verify sign-in, actual client discovery and repository access separately.

```powershell
$report = .\scripts\Test-DeveloperSetup.ps1 -ConfigPath $cfg `
    -CheckChatKnowledge -CheckObsidian -CheckDashboard -CheckSchedules
$report.Checks | Format-Table -AutoSize
$report.Passed
```

For standalone skill packs use `node scripts/Install-PortableAgent.cjs "My assistant" ./my-assistant --check` with the original client and destination. Native standalone installs use `./scripts/Test-DeveloperSetup.ps1 -ChatOnly -ChatProvider <provider>` with the same `-ChatInstallRoot` if customized.

Confirm the installer returned a successful full suite. The suite validates the instance and uses example repositories for synthetic cases. Exercise the selected real project with a manual `Start-DevelopmentWorkflow.ps1 -PrepareOnly` check. Confirm the new chat can locate a feature, open its guide and verify a source. If no records are available, report an empty library. Inspect the next scheduled run, the selected account and the last outcome for enabled jobs. Record failed or untested steps separately.

Before the first live workflow, confirm that the configured clone root is writable, each canonical repository URL can be reached with the approved Git credential flow, and available disk space covers the expected number of retained full clones. The test suite validates scheduler ranges and isolation contracts but intentionally does not perform authenticated network clones.

## Optional MCP setup

The installer validates the local read-only MCP probe. During the setup interview, choose any external read-only servers by registered name and role; do not place commands, URLs, credentials, or secrets in `agents.json`. Leave unknown or write-capable integrations disabled. Azure DevOps server selection follows [the adapter contract](mcp-azure-adapter-contract.md).

After [creating a profile](portable-runners.md), the optional `-InteractiveProviderSetup` terminal interview lists the configured providers for each role. Sign in through the selected CLI or driver. Install Codex CLI, its plugin and its MCP registration only for integrations that use them. For standalone skills follow [chat-only setup](../INSTALL-CHAT-ONLY-AGENTS.md) or generate the [portable pack](portable-runners.md).

External MCP adapters are referenced by registered name. Register every selected external server separately in each provider CLI that will execute an MCP-enabled role. Copilot enables the named server with the role tool allowlist; Claude verifies `claude mcp get <name>` before execution. A missing or failed external server is observable as an MCP failure and the bounded retry uses classic context rather than silently omitting the server.
