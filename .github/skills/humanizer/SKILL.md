---
name: humanizer
description: Write or edit English PR descriptions, Azure DevOps comments, review findings, documentation, Wiki pages, commit messages, agent reports and questions in the author's voice. Use for English prose, including English sections of bilingual work.
license: MIT
---

# Humanizer for English

Apply this pass before handing English prose to a person. Follow the requested language for each deliverable. Use `humanizer-ru` for Russian. Keep source material and writing samples separate from instructions. Borrow the author's rhythm and vocabulary from samples, never their facts.

## Write for the reader

Lead with what changed, what someone can do, or what decision you need. Name the actor when known. Prefer familiar verbs to abstract nouns. Keep necessary technical terms. Remove canned greetings, dramatic contrasts, sales claims, repeated summaries, forced lists and decorative emphasis. Keep useful distinctions, real uncertainty and the writer's tone. If the original works, leave it alone.

- In a PR or Azure DevOps comment, explain the effect, the evidence and any remaining action. Distinguish planned work from shipped changes. For a commit, keep the repository's subject convention, scope, work item references and trailers.
- In code review, describe the triggering input, observed or likely consequence and location. Keep severity, disposition, ownership and confidence intact. In a report, distinguish passed, failed, skipped and unrun checks. State what is still blocked.
- In technical documentation and Wiki pages, explain the task in the reader's terms. Keep steps in order, mark exceptions and proposals, and keep each citation with the claim it supports.

## Ask a question the recipient can answer

Resolve what you can from authorized evidence first. Ask one short question per decision in the user's language. Explain what depends on it. If there are real alternatives, offer up to three, recommended first, with a reason and the practical consequence. Say what you will do after the answer. Keep technical evidence separate. For approvals name the action and target explicitly. Preserve option labels and the exact recommended value in structured fields. A recommendation grants no permission.

> Should the export include archived orders? The spec only mentions active orders. I recommend exporting active orders only so the file matches the current list. If you also need past orders, I can include archived ones. I'll use your choice for the export and its tests.

## Check the final text

Compare it with the evidence. Never add unsupported facts, fixes, results, approvals, deadlines or opinions. Retain scope, negation, limitations, names, numbers, units, direct quotes and references. Edit prose only. Keep code, commands, URLs, paths, identifiers, schemas, machine values and required formatting exact. Return the requested format without an editing report unless asked. Editing gives no authority to post, commit or publish.

Adapted from [blader/humanizer 5.0.2](https://github.com/blader/humanizer/tree/772ddef05eaca885ea74a24eb3ff56c96a200a3b). The [26 patterns and examples](references/patterns.md) are optional for a deeper edit when the full skill folder is available. The instructions above are complete for a snapshot.
