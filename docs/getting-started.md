# A first project, from setup to a checked answer

Pick Obsidian or local Markdown folders, then decide whether to enable chat search, Wiki Curator and assigned reviews. For each repository provide [pipeline links](monitor-adapters.md) or decline monitoring. Once the installation reports that checks passed and test data was removed, try a task URL. Pick this chat or the full workflow. Say “always use the ecosystem for this project” to remember your choice.

A project is the product you work on. A repository holds one part of its code. A project can have several repositories, one shared name and a private knowledge folder. Agent Desk shows tasks, reviews and the Wiki. Obsidian lets you browse published notes. You can ask a question without starting a development task.

![From installation to a verified answer](assets/first-project.svg)

## Start in your usual chat

Open the ecosystem checkout and send this request in your language.

> Follow [SETUP_WITH_LLM.md](../SETUP_WITH_LLM.md). I am new here. Explain my options, help me connect my first project and run the checks with me.

Tell the assistant which client should receive the setup. [Choose a portable pack or a managed host](portable-runners.md). A Markdown-capable client can import the roles and skills. The full workflow runs on Windows with PowerShell 7.4+ and a configured runner. For file-only setup in VS Code use the [Claude](../INSTALL-CLAUDE-VSCODE-AGENTS.md) or [Copilot](../INSTALL-COPILOT-VSCODE-AGENTS.md) instructions. For standalone agents in a supported terminal, follow [chat-only setup](../INSTALL-CHAT-ONLY-AGENTS.md).

## Connect projects now or later

You can install without a repository. The installer exercises a temporary project, checks the dashboard, roles and knowledge access, then removes the sample data. When you are ready, say “Connect my first project” and provide its name and Git links. The assistant adds it to the same installation. With projects supplied during setup, the installer checks each project and its repositories.

### For each project

1. Give the product a familiar name, such as **Library**. Confirm the suggested ID, such as `library`. Keep that ID stable if you later change the displayed name.
2. Share a clone link for each repository. Find it under **Code** or **Clone** in your Git provider. Remove any credentials. If the project lives only on your computer, use the location of the Git directory.
3. Review the grouping. A website and its API can belong to Library together. Check the owner, branch and reference folder of each one. An older name for the same product can be an alias in the Wiki. Grouping articles never grants another task access.
4. Choose a folder for private source notes or start empty. The assistant should offer to connect another project. Personal settings and project skills stay outside the shared Git tree.

## Decide what should run

| I want to… | Choose | How to tell it works |
|---|---|---|
| Ask about decisions in a connected chat | Project knowledge | Ask what material exists for Library. An empty project should still appear. |
| Browse notes on the desktop | Obsidian | Open **Agent Knowledge** and follow a link from **Published → Home**. Keep personal notes in **Personal**. |
| Read illustrated feature guides | Wiki Curator | Check the first successful build under **Wiki**. A guide should explain the user flow and link its evidence. |
| Track assigned pull requests | Review Monitor | Look under **Reviews** for the last successful discovery, account and time. An empty inbox alone proves nothing about connectivity. |
| Run routine checks automatically | Scheduled tasks | Review the account, selected jobs, next run and enabled state. |
| Continue after a usage limit | Choose an optional [fallback runner](portable-runners.md#automatic-switch-on-usage-limits) | Check the selected target or confirm switching is off. |
| Make a code change | Managed workflow | Review the proposed task scope, repository and readiness before implementation. |

[Choose the assistant and the runner](portable-runners.md) independently. Wiki Curator and model-based PR review require native support or a compatible background adapter. The local library works with or without the desktop app. Confirm any plugin or scheduled task before installation.

## Try it once

Ask **“What do we know about book returns in Library, and where was that decided?”** Replace the example with your feature. A useful answer explains the rule and what happens next. Check the linked article and its versioned record. A pending proposal or an old discussion can point you to the right question. Only rely on what the evidence supports.

If the library is empty, ask the Knowledge Keeper to prepare a draft from a named source. Confirm the evidence before publication. Ask again after publication. Wiki Curator can include the verified record in a subsequent guide.

Finish with [installation diagnostics](installation.md#verify-the-installation). Keep the results and the location of your private backup. A provider login or an untested first scheduled run should be listed separately from working features.
