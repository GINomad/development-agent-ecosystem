# Choose the assistant and the runner

The client that reads the installation prompt can differ from the programs that perform work. Ask which client should receive instructions, which models the developer can actually use and which optional background services they want. Keep an existing working profile unless the developer requests a change.

```mermaid
flowchart TD
    Start[Identify client, OS and available tools] --> Mode{What should run?}
    Mode -->|Conversation only| Pack[Create a portable Markdown package]
    Mode -->|Managed workflow| Host[Prepare the Windows host and choose a runner]
    Host --> Builtin[Supported native AI Provider]
    Host --> Bridge[Reviewed local driver for another agent]
    Builtin --> Profile[Create local profile and choose model tiers]
    Bridge --> Profile
    Profile --> Services{Select background jobs}
    Services -->|Enabled| Probe[Verify the native runner or adapter capabilities]
    Services -->|Disabled| Tests[Run isolated regression and setup tests]
    Probe --> Tests
    Tests --> Desk[Verify the dashboard and clean up]
    Desk --> Connect[Optional chat MCP registration and live read]
    Pack --> Client[Import instructions and check role discovery]
    Connect --> Client
```

## Bring a different chat client

A client that reads Markdown can use the standalone pack. With Node.js 22 or later, preview it, install it in a dedicated directory and check every file. The same commands work without a Windows host. Replace the client and path with the developer's choices.

```sh
node scripts/Install-PortableAgent.cjs "My assistant" ./my-assistant
node scripts/Install-PortableAgent.cjs "My assistant" ./my-assistant --install
node scripts/Install-PortableAgent.cjs "My assistant" ./my-assistant --check
```

Import the guide named in `manifest.json` and the desired skills through the client's supported settings. Claude receives `CLAUDE.md`, Gemini receives `GEMINI.md` and other clients receive `AGENTS.md`. Where the host uses another convention, ask where it reads instructions and merge the guide there with consent. The eight conversational roles and 27 shared skills come from the release inventory. Script-backed skills still need their host dependencies. Wiki Curator is a separate scheduled role. Existing differing files stop the copy. For updates use a fresh destination and compare the old pack first.

Without a terminal, use the Markdown files in the release through the client's import feature. Verify actual discovery in a new chat. A client with no local file, command or MCP access needs a separate host for automation.

## Create a managed profile

The full host currently uses Windows, PowerShell 7.4+, Git, Node.js 22+ and ripgrep. Run the package preview in [machine setup](setup-environment.md). Ask for the model name reported by the selected account. For an empty installation omit `SourcePath` in the example below or set `NoProject=$true` in its place. Leave Wiki, review and recovery off until the first project is connected. For one or more projects, use the [guided interview](../SETUP_WITH_LLM.md) to prepare an ignored `config/setup-input.local.json` from the template with the real repositories, projects, source roots, CI settings and account references. Remove every demonstration project. Choose storage and optional services explicitly. Existing `agents.local.json` files take precedence and are never overwritten by the profile generator.

```powershell
$chosenModel = Read-Host 'Model ID available in your account'
$choices = (Get-Content ./config/agents.json -Raw | ConvertFrom-Json).providerRouting.providers.PSObject.Properties.Name
$chosenRunner = Read-Host "Native AI Provider ID ($($choices -join ', '))"
$client = Read-Host 'Target chat client'
$profile = @{
    Provider=$chosenRunner
    Model=$chosenModel
    SourcePath='./config/setup-input.local.json'
    Storage='folders'
}
./scripts/New-AgentProfile.ps1 @profile -WhatIf
./scripts/New-AgentProfile.ps1 @profile
# If requested, configure the fallback below before continuing.
$options = @{ Client=$client; EnableChatKnowledge=$true }
if ((Read-Host 'Does this client require a portable pack? [y/n]') -eq 'y') {
    $options.ChatInstallRoot = Read-Host 'New directory for the portable pack'
}
./scripts/Install-AgentEcosystem.ps1 @options
```

Use `-TierModels @{routine=$small; critical=$large}` to override individual tiers. The example uses a single task runner. The unselected driver presets are removed from the local output. For an external worker, follow the adapter steps below before creating the profile. Existing mixed installations keep their assignments. To add a runner explicitly, include its preset, confirm all four models and sign in before changing a role. Automatic fallback is off in new profiles. Enabling it requires a named configured runner. A missing executable never triggers an unapproved provider change.

To connect another ordinary chat client, pass `-Client` with its name, `-ChatInstallRoot` with a dedicated directory and `-EnableChatKnowledge`. The host verifies the local server and writes `ecosystem-chat.json`. Merge only the named server into the client after checking its actual MCP format. A generated descriptor verifies the host side only. Reopen the target client and check project discovery, a guide and a source version before reporting chat integration complete. Never register the task server as an ordinary chat server.

## Automatic switch on usage limits

Ask whether a workflow role should stop at a usage limit or retry with a specific runner. The second account may receive the role’s task context and incur charges. New profiles start with switching off. Preserve the existing choice on upgrades. Only a recognized provider limit triggers this rule. A missing executable, authentication error or timeout requires investigation.

After creating the private profile, check the current setting. Replace the example variables with the approved runner and model. Keep the existing mappings if the runner already appears under `Configured`.

```powershell
$cfg = (Resolve-Path ./config/agents.local.json).Path
$policy = ./scripts/Set-ProviderFallback.ps1 -ConfigPath $cfg
$policy
$target = Read-Host 'Approved fallback runner'
$change = @{ ConfigPath=$cfg; Provider=$target }
if ($target -notin $policy.Configured) {
    $change.Model = Read-Host 'Confirmed model for the new native runner'
}
./scripts/Set-ProviderFallback.ps1 @change -WhatIf
# After approval
./scripts/Set-ProviderFallback.ps1 @change
./scripts/Set-ProviderFallback.ps1 -ConfigPath $cfg
```

Add both native runners to the package preview. To select a local adapter, first configure the verified driver and its model tiers. For a newly added native runner the model initially applies to all four tiers. Complete sign-in and verify the runner’s permissions, task MCP and installation diagnostics before use. The terminal interview also offers `off` or a configured target. Enter preserves the current setting.

To disable automatic switching, run `./scripts/Set-ProviderFallback.ps1 -ConfigPath $cfg -Disable` and check for `Enabled = False`. This leaves the account, role assignments and existing task overrides intact. If a role already runs on the target, it stops at the limit. Switching does not loop. The task records the change in its provider override and event history.

## Connect an additional managed runner

Use `-Provider adapter` for an external worker. For a different native task runner, a bridge can also supply just the optional Wiki, PR review and recovery jobs via `-Wiki`, `-Review` and `-Recovery`. The native plugin runner supports these background jobs directly. Other clients need a compatible bridge for selected jobs. The managed host does not assume Gemini or any arbitrary executable is compatible. Inspect the client's supported non-interactive interface and permissions. If a driver is missing, offer to implement a local one against that interface, or offer standalone operation. Never activate an unverified bridge.

A driver is executable, trusted software. Keep it outside repositories controlled by tasks, in a directory writable only by the operator. Review the file, its dependencies, the model endpoint, data handling and permissions with the developer. Supply the approved file and digest to the generator. The digest check detects later changes. It does not sandbox a driver.

```powershell
$profile.Provider='adapter'
$profile.AdapterPath=$reviewedDriver
$profile.AdapterSha256=$approvedDigest
./scripts/New-AgentProfile.ps1 @profile -Wiki -Review
```

### Driver protocol 1

A self-contained local CommonJS module exports the number `protocol = 1`, a string array `capabilities` and an asynchronous `run(request)`. The host checks the approved SHA-256 before discovery and execution. The probe loads the module without running a task. Keep module initialization free of side effects. Write no output to stdout. Return `{id: request.id, status: 'completed', text: finalText}` only when finished. Throw on errors, unsupported constraints or incomplete work. Never pass credentials, prompt content or untrusted task text as executable code.

| Job | Required capabilities and contract |
|---|---|
| Managed role | `role`, `task-mcp`, `server-allowlist`, `read-only`, `workspace-write`. Enforce the supplied mode, working directory, additional directories and server allowlist. Use only the temporary role session and return the final response after producing the required artifacts. |
| Wiki | `wiki`, `snapshot-only`, `workspace-write`. Read only the supplied snapshot. Write the requested stage outputs inside the working directory. Return a short completion message. |
| PR review | `review`, `read-only`, `no-tools`. Use the supplied patch and evidence. Return the complete Markdown report with the required status line. |
| Recovery | `health`, `workspace-write`. Restrict edits to the recovery workspace. Return JSON matching the supplied result schema. Publication remains a separate host decision. |

The request contains `id`, `kind`, `role`, `model`, `prompt`, `workingDirectory`, `directories`, `readOnly`, `session`, `servers`, `required`, `timeoutMinutes` and `outputSchema`. Treat task session paths as sensitive and short-lived. Reject unrestricted tools whenever the request asks for a narrower policy. The host checks the response identity, process status and existing artifact validation. [The offline contract test](../tests/Test-PortableRunners.ps1) shows the exchange without contacting a model. Test the actual driver against a disposable project and its read-only boundaries before enabling any schedule.
