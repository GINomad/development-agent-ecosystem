# Shared engineering and local project skills

The common plugin is project-independent. Requirements Analyst, Developer, Reviewer,
Review Verifier and Knowledge Keeper share architecture-and-pattern-selection,
design-patterns, API/interface design, domain modeling, ADR, Angular, data/database
design, messaging/reliability and testing/observability, alongside the existing
.NET, TypeScript, React and engineering-principles skills. Availability does not
mean loading every skill for every task: use source evidence and relevant scope.

These are original ecosystem adaptations of the sources linked in each skill,
reviewed on 2026-10-21. No third-party runtime, hooks, commands or payloads are
installed. Source popularity aids discovery, while applicability, ownership and
maintenance decide selection. Reassess upstream API guidance against installed
versions; repository-compatible implementation takes precedence over migrations.

## Writing for people

Every role applies [humanizer](../plugins/development-agent-ecosystem/skills/humanizer/SKILL.md) to English and [humanizer-ru](../plugins/development-agent-ecosystem/skills/humanizer-ru/SKILL.md) to Russian. A Russian question and an English PR in the same task use different skills. These MIT adaptations include the original sets of examples as optional references. The entry points contain all required instructions for managed and background runs.

Ask for the decision first. Explain what depends on it and what each practical option means. Keep the recommended option identical to its structured value. In PRs, Azure DevOps comments, commit messages, reviews, reports, documentation and Wiki pages, edit only prose. Preserve facts, unknowns, technical identifiers, citations, templates and approval gates. A writing skill grants no publication rights.

For existing local profiles, include both shared `skillPaths` from `config/agents.json` in each role, preserving other paths. Refresh generated agent definitions and the enabled Review Monitor configuration and update the local plugin. Wiki Curator reads the skills from its next snapshot.

## Decisions across roles

Analyst compares the direct/simple implementation with realistic alternatives,
including domain invariants, consistency, ownership, complexity, tests and revisit
conditions. The comparison extends the existing Spec Kit-derived planning guide.
It preserves task practiceVersion, requirementIds, SCN scenarios, ready/held scope
and existing schemas. Small fixes keep this inline.

Developer implements the justified option and reports material deviations.
Reviewer challenges unnecessary abstractions and missed useful boundaries with
concrete observable consequences. Verifier independently falsifies these claims,
including clean reviews, through existing maintainability/correctness/concurrency
coverage. Pattern names alone do not justify a finding. Folder taxonomies follow
evidenced repository conventions rather than a universal layered template.

## Security checks for input-driven work

Use `numerical-calculation-safety` for the detailed procedure and a bounded batch example.
Use existing security and performance coverage when an input controls computation,
allocation or fan-out. A short request can still select a large amount of work.

| Stage | Evidence to record |
| --- | --- |
| Analysis and API design | Trace inputs, units, defaults and derived values to the work they control. Identify allowed values, the total budget and the error contract. |
| Implementation | Show where validation precedes expensive work, how arithmetic stays in range and why iteration terminates. Cover direct calls and alternate constructors. |
| Tests | Exercise the largest accepted case and the first rejected case. Count operations or derive a bound. Compare raw and rounded numerical results independently. |
| Review and verification | Map each affected caller to its guard. Independently try a different path or combination that could invalidate the bound, including a clean review. |

For example, a batch of 100 items with up to 50 solver steps each can invoke a
helper 5,000 times. Include the helper's own cost in the estimate. A per-item
limit alone does not establish that the request fits its budget. Determine limits
from the actual contract and measured capacity. Keep product values in local skills.

## Chat discovery and background readers

The plugin includes `find-project-knowledge`, `analyze-requirements` and `keep-task-knowledge` for ordinary project conversations. The chat server lists skills, roles and published topics. It does not export private skill text. The Wiki host supplies shared analysis, knowledge and architecture guidance. Review Monitor resolves the configured reviewer's shared skills and pairs them with Obsidian evidence scoped to each repository and commit. The installer checks the selected services separately.

Keep project-specific instructions under the private project root. Only eligible task roles receive the skills for their assigned project. The common plugin, portable editor skills and cross-project background jobs must stay independent of these local instructions.

## Local domain layer

Each configured project uses its domainKnowledgeRoot/skills/<skill-name>/SKILL.md.
Keep domain rules, repository-specific conventions, integration contracts, source
bindings, private examples and task evidence there. Get-ProjectSkillPaths.ps1
discovers these optional skills for the task's repositoryIds; an unrelated or
disabled project contributes nothing. Context packs carry paths and SHA-256
bindings. Revalidate stale facts against the exact repository and revision.
An absent local directory contributes no guessed rules.

Managed roles can use project skills available within their assigned scope. They
must consume only task-matched sources. Native AI Provider compatibility profiles use the same
selection. External PR review uses common reviewer skills and separately prepared,
verified per-PR project context. Standalone installers distribute common skills
only; separately provision local domain skills in the provider's private knowledge
location. Never copy them into a published agent pack.

Project directories are intentionally absent from a fresh remote clone. Restore
them from the owner's local backup or configured local seed source before tasks
that depend on their knowledge. The existing knowledge.versionedRoots name means
revision-bound knowledge sources; it does not authorize Git publication.

## Publication boundary and local migration

The [commit privacy rule](../AGENTS.md) applies to all manual and automated
changes. Only fictional bindings belong in `config/agents.json`. Keep actual organizational URLs,
repository locations, reviewer identities and installation settings in ignored
config/agents.local.json. The default runtime resolves that private file when it
exists; an explicitly selected custom configuration remains authoritative.
Private configuration is backed up with local project knowledge before history
cleanup. Do not copy it into a plugin or published bundle.

.gitignore excludes knowledge/managed/projects, knowledge/local, artifacts and
local JSON. Test-PublicationBoundary.ps1 checks the index or a supplied revision
and rejects private paths even if force-added. The content check reads the
staged Git objects and the commit message guard checks the subject and body.
Pre-push checks cover the destination ref and reachable history. The scanner
uses identifiers from ignored `config/agents.local.json`. Put additional aliases
and client names in an ignored `config/publication.local.json` JSON array of
strings. Never put the actual blocked terms in a tracked file. Changing the
fictional bindings requires an explicit review of the template digest in
`scripts/Test-PublicationContent.cjs`. Trusted recovery hosts run the
guard after staging and before committing. Run it before any manual publication:

```powershell
./scripts/Test-PublicationBoundary.ps1
./scripts/Test-PublicationBoundary.ps1 -Revision HEAD
./scripts/Test-PublicationBoundary.ps1 -Revision HEAD -History
```

Previously tracked private trees are removed from the index with git rm --cached;
local files are preserved. Before pulling that migration into another existing
checkout, back up its local project trees and restore them after the fast-forward:
Git otherwise removes previously tracked files. Never use git clean -x on the
local knowledge directory. Standard Git deletion does not erase historical
commits; history cleanup is a separate coordinated operation.

After an approved history cleanup, enable the repository-local pre-push guard
with `git config core.hooksPath .githooks`. It checks full ancestry for every
outgoing ref and rejects reintroduction from an old clone even if its tip is
clean. Preserve any existing custom hook configuration before installing.
Other clones must move to the rewritten history before contributing again;
keep private knowledge in a separate backup while doing so.

Validate with tests/Test-ArchitectureSkills.ps1 (role generation, repository
isolation, disabled/unknown projects and a private-publication negative control),
tests/Test-CopilotAgentPack.ps1, tests/Test-SpecificationPractices.ps1 and the full
scripts/Test-AgentEcosystem.ps1 suite.
