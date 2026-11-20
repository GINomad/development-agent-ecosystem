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

Every page lists the Knowledge Keeper entries used to write it, including their IDs, immutable versions, fingerprints, and evidence states. Inline citations open the corresponding source card; the card opens that exact version in the Knowledge reader. The version shown can differ from the latest catalog version after later updates. A page may instead be grounded solely in scoped immutable chat artifacts when no Knowledge entry supports that feature; the reader labels this provenance explicitly and never represents it as verified Knowledge Keeper evidence.

Verified facts, imported or unreviewed information, proposals, superseded decisions, and open questions retain their different meanings. Generated documentation does not promote imported meeting notes into confirmed requirements. Unresolved questions remain questions. The original entries remain authoritative; Wiki is a derived reading view.

The reader supports headings, emphasis, code, nested lists, block quotations, tables, and safe links. Simple Mermaid `flowchart TD` / `flowchart LR` blocks with named nodes and arrows appear as diagrams with a text equivalent and expandable source. Unsupported diagram syntax remains readable code. HTML and executable diagram commands are displayed as text.

## Wiki Curator agent

`wiki_curator` is a separate background documentation role. It reads a complete immutable catalog snapshot, synthesizes pages from the full record content, and reports coverage. It uses the existing configured Codex CLI authentication and model configuration. It does not join the normal product delivery sequence or change source knowledge, products, tasks, or delivery approvals.

Wiki v2 plans documentation by project feature before it generates pages. A feature may use evidence from several Knowledge categories and bounded synthesis shards, but it publishes one narrative page with a stable feature ID. The plan persists feature aliases and immutable dependency hashes so unchanged features can be reused after an interrupted run while affected features regenerate. Category and keyword matches only form candidates; the curator must review supplied evidence before membership is published.

Selected chat artifacts are a separate private input. They contain immutable text hashes and, where permitted, content-addressed PNG, JPEG, or WebP media under `chat-artifacts/media`. An artifact carries either exact Knowledge bindings or an explicit project/thread/workspace binding. Chat text and visuals may be the sole evidence for a feature when they are scoped and cited, but never promote an unverified claim into a verified Knowledge Keeper fact. Pages cite them as `[chat-… sha256:<at least 12 hash characters>]`; media paths are never arbitrary local or remote URLs.

Published pages retain only the selected artifacts in an `artifacts` list and selected image metadata in `media`. Before publication, the runner copies each declared `media/<sha256>.<extension>` into the generation root and checks its SHA-256, byte count, MIME signature, containment, and non-reparse path. The reader serves media only when that page declares the same item. This makes a readable screenshot available without turning the private chat directory into a file browser.

The role belongs to the full ecosystem runtime. Chat-only IDE packs contain the eight workflow roles; weekly Wiki curation uses the runtime's guarded runner and Windows schedule.

The host limits source groups by project and input size. Each group's generated pages and citations are validated before the complete generation is published. An entry can support several pages; coverage records one primary assignment or an explicit classification question. Unknown references, project boundary violations, missing coverage, and invalid output fail publication. The previous successful generation remains available during processing and after a failure.

Wiki output and source snapshots are private runtime data under the configured `knowledge.wiki.outputRoot`, normally `${STATE_ROOT}/wiki`. They do not belong in Git, the plugin package, or shared engineering standards. The repository contains the agent, runner, reader, and operational documentation.

## Schedule and manual operation

The weekly schedule is **Friday at 18:00, Europe/Kyiv**. The runner evaluates Kyiv time with daylight-saving adjustment. A lightweight scheduled check starts the model only when an update is due. A successful weekly receipt prevents duplicate runs; a process lock prevents overlapping scheduled and manual runs. A computer that was unavailable at the scheduled time catches up at the next due check after the user signs in.

Preview or install only the Wiki schedule:

```powershell
.\scripts\Install-WikiSchedule.ps1 -Action Preview
.\scripts\Install-WikiSchedule.ps1 -Action Install -Disabled
```

This prepares the task without permitting it to run.

The Wiki task runs with the signed-in Windows user's interactive, limited session so it can use that user's existing Codex/ChatGPT sign-in. Locking the session is fine; signing out pauses scheduled checks until the next sign-in. An administrator may be required to replace a task previously installed by an administrator. Canceling UAC leaves the task unregistered; the agent definition and manual runner remain available. The installer reports a registration error rather than claiming that the schedule was installed.

If an installation needs a newer PowerShell host for the Wiki task, set the optional `knowledge.wiki.powershellExecutable` to a configured executable path. Preview shows the exact executable selected. This setting is limited to the Wiki task; it does not change any other ecosystem scheduled action.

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

The host saves the complete source and project-scoped chat snapshot before starting the model. Discovery reads bounded evidence shards and the repository's actual requirements-analysis skill; a project reducer merges their semantic findings into a persisted feature plan. Small features are written directly from their evidence. Large features first produce cited internal notes, then one feature document. Execution shards are never published as separate pages. Feature IDs include a project namespace, and published page IDs derive from the feature ID.

Resume verifies the saved record bytes, chat text hashes and selected media, then reuses discovery, planning, map and writing stages only when their immutable inputs, prompts, skill, model, output hashes, coverage and citations still match. The original prior-feature map is pinned for the interrupted run. It generates remaining stages into new staging and publishes the complete result atomically. The five most recent staging directories are retained. A successful receipt uses the completion period, including when a manual run crosses Friday's cutoff. Knowledge and chat coverage are reported separately, with explicit reasons for unclassified inputs.

At model invocation, the internal `feature-map` phase explicitly overrides the shared writer role's final-page output instructions: it writes only `output/notes.json`, never pages or coverage. Each map sees one shard; planned IDs outside its current manifest belong to other shards and must not be reported as missing from the run. The final `feature-page` phase retains the complete page/coverage contract. This execution clarification preserves the existing evidence, semantic prompt/cache contracts and validation, so completed validated stages can be reused when recovering an interrupted run. A successful model exit still does not count as success without the required, validated output files.

On Windows, `knowledge.wiki.windowsSandboxImplementation` may be `configured` (the default), `mxc`, or `elevated`. The explicit modes select that Codex Windows sandbox for Wiki model calls while retaining `workspace-write` permissions and managed policy. `elevated` uses Codex's administrator-assisted sandbox; it does not give the curator unrestricted filesystem access or change the scheduler principal. Unsupported runtimes fail without falling back to unrestricted execution. Other agents and the global Codex configuration remain unchanged.

Microsoft Store PowerShell application aliases cannot reliably run under a sandbox account and may produce Windows error 1260 before evidence files are read. Set `knowledge.wiki.sandboxPowerShellExecutable` to a compatible PowerShell 7 `pwsh.exe`, such as an MSI installation or the native PowerShell bundled with Codex. The host validates the executable, rejects Store aliases, and prepends only its directory to the model process PATH; it restores the parent PATH after success or failure. This setting is separate from `knowledge.wiki.powershellExecutable`, which selects the outer scheduled-task host. The chosen sandbox and shell are recorded in the source snapshot manifest.


An operator may explicitly opt only the Wiki curator into the existing host-compatible policy with `knowledge.wiki.useElevatedFallback: true` (absent/false by default). This requires `runtime.elevatedFallback.enabled`, its `danger-full-access` sandbox mode, and `requiresDashboardApproval: false`; a dashboard-bound approval policy is never silently bypassed. The model then runs as the signed-in Windows user without the Codex OS sandbox, using the existing OS-policy compatibility instructions. Windows security products and user permissions remain authoritative. Other agents and global Codex settings are unchanged. Evidence, coverage, citation and output validation remain mandatory; the host also rechecks the retained source-record, chat-bundle and screenshot hashes before publication. Changing only the execution profile can reuse completed, revalidated documentation stages.

Focused checks include `tests/Test-WikiCurator.ps1`, `tests/Test-WikiGeneration.ps1`, `tests/Test-WikiResume.ps1`, and `node --test tests/dashboard-wiki.test.cjs`. The normal complete ecosystem validation remains `scripts/Test-AgentEcosystem.ps1`. Browser acceptance includes first-generation loading, project navigation, reading, immutable source links, cancellation of stale page loads, and mobile layouts.

The reader fetches published screenshots through the authenticated media API and renders local blob URLs. The dashboard content security policy permits same-origin and blob images; external image origins remain blocked. Browser acceptance must verify decoded image dimensions, since a valid media hash and HTTP response alone do not prove that a screenshot is visible.

The semantic feature plan owns the documentation taxonomy. Paths begin with `Business/<capability>/` or `Tech/<cross-cutting concern>/`; a business capability has one canonical tree across all source categories. Distinct subworkflows may have separate pages beneath that capability, while duplicate narratives must be reconciled by the planner. The host rejects untyped roots and repeated document paths, then binds each final page's title, path and category to its validated plan. A writer cannot create a parallel Insurance/Taxes tree or split business and technical versions of the same feature.

For older generations, the read API reconciles the stored semantic category and legacy path into one canonical location and uses the document title as the final path segment. Summary and detail responses use the same location. This compatibility projection preserves page IDs, evidence, Markdown, source versions and the immutable generation files; it does not merge documents based on names or shared source counts. Existing links remain usable.

Remove only the Wiki schedule when needed:

```powershell
.\scripts\Install-WikiSchedule.ps1 -Action Rollback
```

Set `knowledge.wiki.enabled` to `false` to disable the subsystem. Preserve the last successful generation for inspection or later re-enablement.
