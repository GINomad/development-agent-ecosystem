# One executor per task

Discussion is free. A link, number, incident report or mention of an agent is context. Wait until the user instructs you to work. Reuse the conversation and ask only for genuinely missing decisions. An explicit choice applies to this task alone. When the executor is undecided, ask once and wait.

**Как выполнить задачу — в обычном чате или через Оркестратора?**

Offer “В обычном чате” and “Через Оркестратора”. Translate for other languages. In chat mode no workflow runs. With a connected host, bind the choice to the same stable task ID for future transfers. Never infer permission from material, silence, defaults or another task.

## Connect an operator client

The host accepts one UTF-8 JSON object via PowerShell 7 on stdin, a PowerShell object passed as `-Request`, or a JSON POST to `/api/task-control` on the local dashboard with its existing `X-Ecosystem-Token`. Use the authorized host account and profile. Keep the session token local. Never expose the listener outside loopback or pass credentials to a model. Knowledge MCP stays read-only. Managed role sessions cannot submit operator commands. The local account and its host tools remain the trust boundary. A client with unrestricted shell access can act outside this interface. The ledger audits interface activity and cannot attest to unrelated operating system activity.

```powershell
$control = './scripts/Invoke-TaskControl.ps1'
$profilePath = './config/agents.local.json'
$request | ConvertTo-Json -Depth 24 -Compress | pwsh -NoProfile -File $control -ConfigPath $profilePath
```

Find the existing task by project and selector with `Get-AgentTasks.ps1` or the dashboard before allocating a new ID. Reuse its exact ID, repository scope and selector. An already running legacy controller must finish or pause first. For ambiguous input ask which task. Keep the request ID across transport retries. A repeated accepted command returns its receipt. The same ID with changed content fails. Wait for `accepted`, `taskId` and `version`. A receipt acknowledges handoff. It does not assert completion.

```json
{
  "action": "start",
  "mode": "ecosystem",
  "taskId": "example-review",
  "requestId": "example-intake",
  "selector": "Explain the example behavior",
  "projectId": "fictional",
  "repositoryIds": ["sample"],
  "handoff": {
    "goal": "Explain the behavior without changing code",
    "decisions": ["Analysis only"],
    "materials": [{"source": "user attachment", "content": "Example observations"}],
    "constraints": ["Read only"],
    "acceptance": ["Reproduce the observed behavior or document the missing evidence"],
    "permissions": [], "deliverables": ["analysis"],
    "questions": [], "results": [], "versions": [], "failures": []
  }
}
```

Replace fictional IDs with local scope only at runtime. Keep materials, old results and failures separate from the user's decisions. For a new unowned task omit `mode` to request the two choices and reuse `promptId` to avoid repeating the question. `discuss` starts nothing. For `chat` supply only action, mode, task ID and request ID. Use a separate request ID for each new command.

| Action | Context and result |
| --- | --- |
| `status` | Supply taskId. Read the latest confirmed state without starting a check or a workflow. |
| `sync` | Supply taskId and the last consumed cursor. Store the new cursor after displaying unseen event IDs. An empty cursor replays all operator events. Current questions are included even after a disconnect. |
| `followup` | Supply text, taskId, version and requestId. Corrections and clarifications return to the same owner. A completed task reopens a revision. Discuss a question about causes without sending a correction. |
| `answer` | Include questionId, revision, version, taskId, requestId and text. The question identifies the recipient. A text client can send any explicit answer. A formal review decision still requires the existing approval interface. |
| `package` | Supply formats such as `["zip","patch","replit"]`, taskId, version and requestId. Only approved delivery scope can produce a code package. |
| `result` | Read accepted artifact URIs and SHA-256 digests for a completed task. The files are local to the authorized host. No public uploads are implicit. |
| `pause` | Supply taskId, version and requestId. Stop chat work first and include `stopped=true` and a structured checkpoint in handoff format. Workflow workers stop cooperatively at role boundaries and leave edits in place. Wait for paused and sync the checkpoint. |
| `switch` | Supply the new mode, taskId, current version and requestId. Transfer to the ecosystem also needs the scope and updated handoff. Only the stopped owner can transfer. |
| `revalidate` | Recheck an installed repair once per failed attempt. The host schedules this automatically for a matching clean installation. For a manual request supply `decision` equal to `validate-installed-repair`, taskId, version, requestId, taskRevision, failureSignature, the failed attemptId and the exact installed sourceRevision. Both paths use the same checkpoint and attempt limit. |
| `resume` | Supply taskId, current version and requestId. Recover a stopped worker or continue a paused task. Normal failure recovery, leases, approvals and retry limits still apply. |
| `finish` | Publish knowledge and close chat-owned work. The managed workflow alone completes its tasks. |

After workflow acceptance, the conversation only discusses, relays, syncs and presents confirmed results. Forward omissions and requests for archives, screenshots, reports or further checks. Do not clone, inspect, test, edit, review, prepare files, publish or close the task in parallel. If a capability is missing, surface the recorded blocker and owner action.

### Closing work owned by chat

Supply `projectId` and `repositoryIds` with a chat start. A transferred task keeps its existing scope. Supply the scope at finish for older chat tasks without it. Only unscoped work outside a project may finish with `noProject=true`.

Prepare a concise account of the decision, results, evidence, and remaining limits. Keep raw correspondence and credentials out. Use `verified` for substantiated facts or decisions and `proposed` for recommendations. Bind each source to an actual repository file and full commit. For example, with the current task version and a reviewed revision available:

```powershell
$request = @{
    action='finish'; taskId='books'; requestId='close-books'; version=$version
    knowledge=@{
        id='library-holds'; owner='Librarians'; kind='decision'; status='verified'
        title='Hold expiry'; description='Collect held books before closing.'
        statement='Holds expire at closing time.'; applicability='Books on hold'
        category='business'; tags=@('holds'); discussionIds=@()
        evidence=@('Desk policy review and expiry test')
        sourceBindings=@(@{repositoryId='library-app';path='src/Holds.cs';revision=$commit})
    }
}
```

For a correction, look up the current record with `Get-KnowledgeCatalog.ps1` using the project and catalog ID. Reuse its `knowledgeId` as `knowledge.id` and pass its numeric version as top-level `knowledgeVersion`. Only the originating task may revise that record. This also repairs a previously closed chat task with a fresh request ID and its current task version.

The host saves an immutable publication under operator state, checks the exact indexed version and exports the active library before completing the task. Check `result.orchestration.knowledge` for the entry ID, version, artifact and catalog hashes. If export fails, restore the library and retry the identical request. A pending request ID is visible through `status`. The chat path runs no workflow and supplies no managed completion evidence.

If a host check failed and a different release is now installed, an operator can request one full check of the new code. Use `revalidate` with decision `validate-updated-repair`, `previousRevision` from the failed receipt and `sourceRevision` from the clean installation. The existing attempt, task revision and failure signature must still match. Both the commit and the content must have changed. The host keeps both receipts and verifies the earlier one again after the suite. This option never starts a repair model or an automatic retry.

The host checks for an eligible repair when work stops and during continuation scans. New and existing profiles default to `health.automaticRecovery.revalidateInstalledRepair = true`. Set it to `false` for manual revalidation only. Automatic revalidation requires the exact source fingerprint from the failed attempt. A different installation needs an explicit decision. Outstanding questions, active workers, leases and changed evidence block the check.

The host runs the full suite and checks the source and task again before resuming. If the remote base advanced during publication, it also verifies the original diagnosis and the two most recent failure records before returning control to the coordinator. Stale delivery evidence still requires integration and fresh independent review. Revalidation never launches a repair model, changes the retry budget, replaces the failed result or pushes a commit.

An Orchestrator can relay a finished, hash-bound Markdown handoff with `Set-WorkflowInputRoute.ps1 -SourceEventId <handoff> -RelayOutcomeEventId <outcome> -Rationale <reason>`. The specialist's published outcome must reference its own handoff and identify each local document with its path and SHA-256. The receipt preserves the active execution policy. The operator reads `interimArtifacts` through `result` while the task stays open. Final artifacts and code packages still require successful delivery checks.

An explicit `resume` can request a first Health Check for a later failure when the preceding, unrelated diagnosis failed. The host checks both incident signatures, revision, timestamps and attempt history. The original retry limits, validation and targeted resume checks still apply.
If an older host misclassified a forbidden specialist target as a provider login failure, the operator can repeat that request once after upgrading. The host must confirm a local relay error and zero recorded attempts for the incident. A separate authentication or network failure still blocks recovery.

When a delivery check cannot read the remote branch, restore connectivity or access and use `resume`. A failed probe reports the Git exit code without logging raw diagnostics. On tasks where an earlier host attributed a nested probe failure to the coordinator, the owner verifies the latest failure and completed diagnosis, then reads every configured base ref again before resuming coordination. The normal integration, review and delivery checks still apply. A failed probe never authorizes a push.

## Reviewed source with checks deferred to Replit

Use this option only when the operator explicitly requests the reviewed changes and assigns remaining validation to Replit. The Orchestrator can package a stopped, blocked single-repository task with a completed developer outcome, full review, independent verification and no open decisions or findings. A confirmed statement that coverage is blocked remains blocked. The ordinary delivery, release, publishing and task completion rules are unchanged.

1. Preview with the current owner version. Use a new request ID for the actual handoff.
2. Check the reviewed base and head against the operator's request. Supply the exact preview binding through its confirmation value, together with the scope, constraints, acceptance criteria and outstanding checks. Use only information intended for the recipient. Never include credentials.
3. Follow the Orchestrator with `sync`. On success, read `result.orchestration.sourceHandoff`. The original task stays blocked. The receipt has `releaseApproved=false` and links to a ZIP containing the binary-safe patch and a single English prompt, also available separately. A new work request invalidates the current handoff. Do not present earlier interim files as the new result.

```powershell
$request = @{action='package';purpose='reviewed-source';prepareOnly=$true;formats=@('zip','replit')
    taskId='sample-task';version=1;requestId='source-preview-one'}
$preview = & $control -ConfigPath $profilePath -Request $request
$request.prepareOnly = $false
$request.requestId = 'source-transfer-one'
$request.base = $preview.binding.base
$request.head = $preview.binding.head
$request.confirmation = $preview.confirmation
$request.decision = 'defer-to-replit'
$request.scope = @('Update catalog sorting.')
$request.constraints = @('Keep independent changes to the search filters.')
$request.acceptance = @('Check ties and empty results.')
$request.deferredChecks = @('Run the integration suite in the target environment.')
& $control -ConfigPath $profilePath -Request $request
```

The handoff reproduces the specific reviewed snapshot. It makes no claim about the latest remote branch. The host checks the configured origin, clean checkout, commit ancestry, historical review receipts and latest role outcomes before and after packaging. A later operator message can request the same snapshot, but cannot turn the earlier review into approval of a new version. The host verifies patch application and reversal in a temporary index and checks the archive entries and their hashes. It performs no push or deployment.

## Responsibility and evidence

| Stage | Owner and completion evidence |
| --- | --- |
| Intake and coordination | Workflow Orchestrator records scope and assignments, consolidates decisions and selects the narrowest permitted sequence. |
| Integration | Developer fetches the configured base, resolves conflicts in the isolated clone, preserves unrelated changes and repeats clean setup and regressions. |
| Acceptance | Reviewer checks the integrated diff. A separate Review Verifier reproduces user scenarios with disposable data, verifies coverage and records independent evidence on the reviewed target. |
| Delivery checks | The trusted host checks the configured origin and current base, clean tree, role attempts, scope, hashes and coverage. A changed base or invalidated proof triggers bounded rework. Unresolved gates prevent release. Pipeline Monitor retains existing external delivery permissions. |
| Files | The host produces a change archive containing the binary-safe patch and optional Replit instructions. It verifies the entry set and hashes, applies the patch to a fresh base index, compares the integrated tree and reverses the patch to the base tree. A later package request repeats these checks. |
| Publication | Knowledge Keeper publishes where the route calls for it. The host binds selected outputs, verified revisions and digests in the report before returning links. |

Analysis, knowledge and other limited routes omit unrelated work. No new specialist is needed. The workflow host runs independently of an open conversation. Clients without push receive events on their next sync. A sleeping or offline host cannot deliver or run jobs. After a host failure sync first and recover interrupted work with resume. Preserve the task state, operator ownership records and task clones together when backing up or migrating. Managed clones are retained for later packaging and handoff.

## Installation and verification

Update the host scripts, regenerate role definitions and rerun `Install-ChatRouting.ps1` for each ordinary operator home. It replaces only its managed block. Restart an idle dashboard to load the updated API and reload client instructions. Existing profiles acquire the single-owner policy in memory. Saved legacy choices cannot start work. Portable installs use `--host` for control alone or `--mcp` for control and read-only knowledge. `--upgrade` updates only files matching the previous manifest. Preserve local edits and import a fresh profile if validation fails.

Run `tests/Test-TaskOwnership.ps1` with an isolated output root. It uses actual PowerShell stdin, authenticated loopback HTTP, durable worker processes, a temporary Git origin, real conflict resolution and ZIP verification. The model role host and review documents are fixtures. The test covers execution through the defined adapters. It makes no claim about live provider conversations, remote builds or third-party notifications.
