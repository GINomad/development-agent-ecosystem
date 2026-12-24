# Interactive Review Dashboard

In Agent Desk, select **Open HTML review** for the assigned PR. This opens the interactive server for that report. If the service is offline, you can still read the preview. From the ecosystem checkout, start the server with the same data directory the monitor uses.

```powershell
Import-Module ./scripts/AgentEcosystem.psm1
$config = Get-EcosystemConfig -ConfigPath ./config/agents.local.json
$data = Resolve-EcosystemPath -Value $config.review.monitorDataRoot -Config $config
$skill = Resolve-EcosystemPath -Value $config.review.monitorSkillRoot -Config $config
& (Join-Path $skill 'scripts/open_review_dashboard.ps1') -DataRoot $data
```

The dashboard listens only on `127.0.0.1:47831`. Its hidden server process remains available after the launching console closes.

## Read the diff

- **Changes** moves between diff hunks with `[` and `]`.
- **Findings** moves between finding cards in document order with `K` and `J`. The two counters are independent. Unplaced findings appear at the end.
- Drag the divider just before the code to change its width for every file. The browser remembers this setting when local storage is available. Double-click to reset. With the divider focused, use Left and Right to adjust, Home or End to reach a limit, and Enter to reset.

## Act on a finding

After a session expires, reload the report and confirm the action again. The client never replays a publication. Available actions include the following.

- `Bypass`: suppress matching rule and file findings for repository or PR scope.
- `False positive`: record an audited false-positive disposition.
- `Restore`: make the finding actionable again.
- `Publish to PR`: create one real inline comment in Azure DevOps or GitHub after exact finding-ID confirmation.

State-changing local requests use a per-process session token. Publication is never automatic, and duplicate publication for the same provider, repository, finding, and source commit is blocked.

After you confirm, you can continue reading or close the tab. The local dashboard queues comments and sends one at a time. Each finding shows its queue or publication status and elapsed time. Reloading the report checks the status without resending the comment. The Publish button stays disabled while work is pending and after a successful publication.

Keep the dashboard server running until the queue is empty. The queue lives in memory. Confirmed publications are saved in `published-comments.json`. If publication fails or the server stops unexpectedly, check the PR before confirming another attempt.
