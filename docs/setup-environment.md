# Prepare a new machine

Start with the [guided installation](../SETUP_WITH_LLM.md). Tell the assistant which client is open, what you want to automate, and whether it can run commands. The client conducting the interview can differ from the programs that perform the work.

```mermaid
flowchart TD
    Start[Identify client, OS and available tools] --> Kind{Installation}
    Kind -->|Standalone| Files[Preview skills for the current client]
    Kind -->|Full Windows installation| Choices[Choose role runners, storage and optional services]
    Choices --> Links[Name the project and connect Git and CI URLs]
    Files --> Plan[Preview packages and file destinations]
    Links --> Plan
    Plan --> Approve[Confirm proposed changes and install missing dependencies]
    Approve --> Install[Apply chosen profile]
    Install --> Probe{Full runtime?}
    Probe -->|Yes| Exercise[Temporary project, knowledge, MCP and dashboard checks]
    Probe -->|No| Pack[Check provider and every installed skill]
    Exercise --> Cleanup[Remove diagnostic data]
    Cleanup --> Pass{All selected checks passed?}
    Pack --> Pass
    Pass -->|No| Fix[Resolve reported problem and retry]
    Fix --> Plan
    Pass -->|Yes| Ready[Show verified components and first steps]
```

## Preview on Windows

Run the bootstrap from the repository root. It works in Windows PowerShell 5.1 before PowerShell 7 is installed. No packages are installed during a preview. If automatic detection is uncertain, provide the client explicitly.

```powershell
.\scripts\Initialize-SetupEnvironment.ps1
$client = Read-Host 'Target client'
$runner = Read-Host 'Selected runner (use adapter for a reviewed local driver)'
$plan = @{ Client=$client; Providers=@($runner) }
(.\scripts\Initialize-SetupEnvironment.ps1 @plan).Packages
# After approving the preview
.\scripts\Initialize-SetupEnvironment.ps1 @plan -InstallMissing
```

If the developer chose [automatic switching](portable-runners.md#automatic-switch-on-usage-limits), include the selected fallback in `Providers` before previewing packages. Use only the switches that match the selected components. For the file-only Gemini route, preview with `-Standalone -Client gemini`. For a Gemini-led full installation or any additional assistant, [select a native runner or a local adapter](portable-runners.md). The package preview reports `RequiresAdapter`. Check the driver before enabling a background job. Restricted editors can use [file-only installation](../INSTALL-CHAT-ONLY-AGENTS.md). Without terminal access, explicitly mark system checks pending.

| Selected capability | Dependencies and evidence |
|---|---|
| Full workflow and Agent Desk | [PowerShell 7.4+](https://learn.microsoft.com/en-us/powershell/scripting/install/install-powershell-on-windows), Git, ripgrep and Node.js 22+ for verification. The local dashboard serves the checked-in assets. |
| AI Provider with native plugin support | Install the CLI selected by the [environment preview](../scripts/Initialize-SetupEnvironment.ps1) and verify the signed-in account. The full installer handles plugin and MCP configuration. |
| Claude or Copilot roles | [Claude Code](https://code.claude.com/docs/en/setup) or [Copilot CLI](https://docs.github.com/en/copilot/how-tos/copilot-cli/install-copilot-cli) and the selected provider login. |
| Gemini CLI as a standalone skill host | [Gemini CLI](https://geminicli.com/docs/get-started/installation/) and [user skills](https://geminicli.com/docs/cli/using-agent-skills/). Eight role skills and fifteen portable engineering skills are checked on disk. |
| Azure DevOps or GitHub discovery | Azure CLI with the Azure DevOps extension or GitHub CLI. For other providers see [monitor adapters](monitor-adapters.md). |
| Knowledge library | Obsidian is the default. The full installer offers the desktop app. Local Markdown folders use the same MCP tools without the app. |

The bootstrap uses WinGet and npm. If WinGet is missing, install Windows App Installer through the approved software channel. If Node is present without npm, repair the Node.js installation. Review package agreements in the official installer if non-interactive installation cannot finish. Start a fresh terminal and repeat the preview. Never request secrets in chat.

## Confirm installation

Keep role prompts, shared skills, scripts, schemas and dashboard assets in Git. Place project knowledge and skills in the ignored project directory, typically `knowledge/managed/projects/<id>/skills/<name>/SKILL.md` for skills. Keep configuration overrides in `config/agents.local.json`. Back up these files separately. The dedicated checkout uses local Git hooks to verify the index and outgoing history. Existing custom hooks require explicit integration.

The full installer starts Agent Desk on loopback if it is stopped and checks the health response, session marker and installed assets. A pre-existing unrelated service is left alone. Confirm that diagnostics removed the temporary project and proposed and verified entries. Use `scripts/Test-DeveloperSetup.ps1 -CheckDashboard` to recheck the system. Add `-CheckObsidian`, `-CheckChatKnowledge` and `-CheckSchedules` for the features selected. Test provider access separately with a read-only request. Show which features were checked, skipped or need sign-in before reporting readiness.
