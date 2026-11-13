# Project Wiki

The Knowledge library has two complementary views. **Knowledge entries** shows original versioned evidence and its history. **Wiki documentation** brings that evidence together into pages for people: business capabilities, processes, architecture, decisions, standards, technical debt, and open questions.

Open [Wiki](http://127.0.0.1:43127/wiki) from the dashboard or the Knowledge library. Choose a project, expand its topic tree, or search page titles, paths, and summaries. The selected document has a table of contents, readable tables, and diagrams where the sources establish relationships. The layout adapts to large screens and phones.

## Documentation structure

The curator chooses meaningful topics from the evidence. Typical paths include:

```text
PlanningSpace
├── Business
│   └── ReportDesigner
├── Tech
│   ├── Architecture
│   │   └── ADRs
│   ├── Standards
│   └── Technical-debt
└── Open-questions
```

These are classification examples, not assertions that every project already has evidence for every page. Shared engineering knowledge has its own project group. A project's documents cannot cite another project's private entries.

## Evidence and reading

Every page lists the Knowledge Keeper entries used to write it, including their IDs, immutable versions, fingerprints, and evidence states. Inline citations open the corresponding source card; the card opens that exact version in the Knowledge reader. The version shown can differ from the latest catalog version after later updates.

Verified facts, imported or unreviewed information, proposals, superseded decisions, and open questions retain their different meanings. Generated documentation does not promote imported meeting notes into confirmed requirements. Unresolved questions remain questions. The original entries remain authoritative; Wiki is a derived reading view.

The reader supports headings, emphasis, code, nested lists, block quotations, tables, and safe links. Simple Mermaid `flowchart TD` / `flowchart LR` blocks with named nodes and arrows appear as diagrams with a text equivalent and expandable source. Unsupported diagram syntax remains readable code. HTML and executable diagram commands are displayed as text.

## Wiki Curator agent

`wiki_curator` is a separate background documentation role. It reads a complete immutable catalog snapshot, synthesizes pages from the full record content, and reports coverage. It uses the existing configured Codex CLI authentication and model configuration. It does not join the normal product delivery sequence or change source knowledge, products, tasks, or delivery approvals.

The role belongs to the full ecosystem runtime. Chat-only IDE packs contain the eight workflow roles; weekly Wiki curation uses the runtime's guarded runner and Windows schedule.

The host limits source groups by project and input size. Each group's generated pages and citations are validated before the complete generation is published. An entry can support several pages; coverage records one primary assignment or an explicit classification question. Unknown references, project boundary violations, missing coverage, and invalid output fail publication. The previous successful generation remains available during processing and after a failure.

Wiki output and source snapshots are private runtime data under the configured `knowledge.wiki.outputRoot`, normally `${STATE_ROOT}/wiki`. They do not belong in Git, the plugin package, or shared engineering standards. The repository contains the agent, runner, reader, and operational documentation.

## Schedule and manual operation

The weekly schedule is **Friday at 18:00, Europe/Kyiv**. The runner evaluates Kyiv time with daylight-saving adjustment. A lightweight scheduled check starts the model only when an update is due. A successful weekly receipt prevents duplicate runs; a process lock prevents overlapping scheduled and manual runs. A computer that was unavailable at the scheduled time catches up when the check next runs.

Preview or install only the Wiki schedule:

```powershell
.\scripts\Install-WikiSchedule.ps1 -Action Preview
.\scripts\Install-WikiSchedule.ps1 -Action Install -Disabled
```

This prepares the task without permitting it to run.

Windows requires an elevated PowerShell session to register this S4U task. Canceling UAC leaves the task unregistered; the agent definition and manual runner remain available. The installer reports a registration error rather than claiming that the schedule was installed.

After the model destination for private source data is authorized and the first full update succeeds, enable the prepared schedule:

```powershell
Enable-ScheduledTask -TaskName 'Development Ecosystem - Wiki Curator'
```

Run a full update immediately, or check whether a weekly update is due:

```powershell
.\scripts\Invoke-WikiCurator.ps1
.\scripts\Invoke-WikiCurator.ps1 -DueOnly
```

Inspect the published index or an individual page:

```powershell
.\scripts\Get-Wiki.ps1
.\scripts\Get-Wiki.ps1 -ProjectId planning-space
.\scripts\Get-Wiki.ps1 -ProjectId planning-space -Id <page-id>
```

Scripts accept `-ConfigPath` and `-CodexHome` for an alternate installation. The dashboard provides authenticated read endpoints at `GET /api/wiki` and `GET /api/wiki?projectId=...&id=...`; it does not start a model run through a read request. **Refresh Wiki** reloads published documentation and run status.

## Validation and recovery

The Wiki page shows the current processing or failure state and the time of the last successful publication. Run metadata and guarded model logs stay under the Wiki runtime root. Inspect the failed group and guard artifact before rerunning; do not edit source entry versions or invent references to satisfy coverage. Scheduled checks hold a failed weekly run for attention instead of repeatedly submitting the same data. To continue a retained run, use `Invoke-WikiCurator.ps1 -ResumeFromRunId <32-character-run-id>` with the `runId` from `wiki-run.json`.

The host saves the complete source snapshot before starting the model. Resume verifies record hashes and reuses completed groups only when their source versions, fingerprints, prompt, model, coverage, and citations still match. It generates remaining groups into new staging and publishes the complete result atomically. The five most recent staging directories are retained. A successful receipt uses the completion period, including when a manual run crosses Friday's cutoff.

On Windows, `knowledge.wiki.windowsSandboxImplementation` may be `configured` (the default) or `mxc`. The latter selects Codex's native MXC sandbox for this agent while retaining `workspace-write` permissions and managed policy. Use it with a compatible installed Codex runtime; unsupported runtimes fail without falling back to unrestricted execution. Other agents and the global Codex configuration remain unchanged.

Focused checks include `tests/Test-WikiCurator.ps1`, `tests/Test-WikiGeneration.ps1`, `tests/Test-WikiResume.ps1`, and `node --test tests/dashboard-wiki.test.cjs`. The normal complete ecosystem validation remains `scripts/Test-AgentEcosystem.ps1`. Browser acceptance includes first-generation loading, project navigation, reading, immutable source links, cancellation of stale page loads, and mobile layouts.

Remove only the Wiki schedule when needed:

```powershell
.\scripts\Install-WikiSchedule.ps1 -Action Rollback
```

Set `knowledge.wiki.enabled` to `false` to disable the subsystem. Preserve the last successful generation for inspection or later re-enablement.
