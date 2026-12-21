# Install the agents without the dashboard

The standalone profile installs eight development agents, the portable engineering skills and the Requirements Analyst specification/idea-assessment guides without the dashboard, scheduler, task ledger, or automatic continuation. It is suitable when the agents will be selected directly in a provider chat. Assessments return inline in standalone mode; a go verdict does not authorize implementation. See [measured specification practices](docs/spec-kit-practices.md) for the native practice bundle and pilot.

Start with [the first-project tour](docs/getting-started.md) if you need help choosing a host or connecting existing repositories. For ordinary chat access to the published ecosystem library, scheduled reviews or Wiki generation choose [the full setup](SETUP_WITH_LLM.md). A standalone pack only installs files.

## Any client with Markdown support

Use the [portable pack](docs/portable-runners.md) for a dedicated client folder with eight role guides and 25 shared skills. Import the guide using the client’s supported settings and verify discovery in a new conversation. The native installers below use their own destination layouts and a smaller engineering skill set.

## Gemini CLI

Choose `-Provider gemini`. Installation puts 15 portable skills and eight standalone role instructions in `~/.gemini/skills/` as user skills. Existing `GEMINI.md` settings remain untouched. Review the [Gemini skill discovery rules](https://geminicli.com/docs/cli/using-agent-skills/). These instructions do not start scheduled jobs or supply managed agent credentials.

## File-based installation

Preview the exact destinations first, then repeat without `-Preview`:

```powershell
.\scripts\Install-ChatOnlyAgents.ps1 -Provider codex -Preview
.\scripts\Install-ChatOnlyAgents.ps1 -Provider copilot -Preview
.\scripts\Install-ChatOnlyAgents.ps1 -Provider claude -Preview
.\scripts\Install-ChatOnlyAgents.ps1 -Provider gemini -Preview
```

Use `-DestinationRoot` for project scope. Without it, the script targets the current user's `.codex`, `.copilot`, or `.claude` directory. Existing identical files are preserved; a differing file is reported as a conflict and is never overwritten.

After installation, run `./scripts/Test-DeveloperSetup.ps1 -ChatOnly -ChatProvider codex` with the selected provider. For a custom destination pass the same directory as `-ChatInstallRoot`. Confirm that the target chat can see the agents and skills after a reload.

Authentication remains provider-owned. Codex uses the application account session. For the other CLIs run:

```powershell
.\scripts\Start-AgentProviderLogin.ps1 -Provider copilot
.\scripts\Start-AgentProviderLogin.ps1 -Provider claude
```

The ecosystem never reads or stores provider tokens.

## Installation by pasting one request into chat

- GitHub Copilot: paste the request in `INSTALL-COPILOT-VSCODE-AGENTS.md` into Copilot Chat.
- Claude: paste the request in `INSTALL-CLAUDE-VSCODE-AGENTS.md` into Claude Code.
- Codex: ask Codex to read this file and run `Install-ChatOnlyAgents.ps1 -Provider codex -Preview`, report conflicts, and continue without `-Preview` only after you approve the destinations.

Standalone agents do not claim dashboard/runtime capabilities. Their knowledge directories remain outside product repositories.
