# Commit privacy

Never put real project or workplace information in this repository. This applies
to every commit, including temporary fixes, automatic recovery, merge messages,
file names, deleted files in earlier commits, tests, fixtures, diagrams, logs,
branch names and tags. It also applies to pull request titles and descriptions.

Use fictional examples only. Never include customer, employer, project or private
repository names, internal URLs or paths, work item or pipeline identifiers,
reviewer identities, business records, screenshots of real data or credentials.
Describe the behavior being changed in generic terms. Keep all real bindings
in ignored local profiles and private knowledge outside tracked content.

Before committing, inspect the staged diff and the complete message. Enable
the repository hooks with `scripts/Install-PublicationGuards.ps1`. Stop on a
failed check. Correct the cause without disabling the hooks or adding private
terms to tracked exclusion lists. If a previous commit contains private data,
stop publication and arrange a coordinated cleanup of the affected history.
Passing automated checks never replaces manual review of staged content.
