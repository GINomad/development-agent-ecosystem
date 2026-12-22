# Confirm knowledge from a conversation

Use a task comment to confirm a rule you verified in a conversation. Any client can use a permanent HTTPS link. Published excerpts from a supported AI Provider archive have a separate confirmation format.

## Email and other messages

Open the original message and check the exact wording. Post a separate comment on the relevant task, replacing the link and statement in this example.

```text
Confirm knowledge: https://example.org/messages/123 | Assign refunds to the original reporting period.
```

The system records this as `confirmed-correspondence`. It checks the author, timestamp, task ledger event, URL and exact statement. It does not fetch the private conversation. Keep secrets and temporary access links out of comments.

## Published AI Provider excerpts

1. Open the topic in Obsidian or the local Markdown folder.
2. Expand **Confirm a specific source in a task comment**. Follow the thread link and verify the excerpt against the original conversation.
3. Copy the line for that excerpt only. Paste it on its own line in a comment on the task.

```text
Confirm knowledge: <exact-thread-link-from-the-guide> chat-<artifactId>
```

The parser also accepts the localized Russian confirmation command. `Add-TaskComment.ps1` records both identifiers in the user event, finds the matching entry in the published Wiki page’s `artifacts` array and writes an immutable receipt under the task’s `chat-evidence/` directory.

Knowledge Keeper must reference that receipt in `chatEvidence` in `knowledge-update.json`. Publication checks the project, thread ID, text SHA-256, thread URL, event author and both ledger markers. A changed excerpt, another project, an arbitrary link or an unrelated event fails validation.
