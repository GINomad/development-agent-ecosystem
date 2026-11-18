---
name: implement-approved-plan
description: Create a feature branch, implement only evidence-supported ready scope, test changes, and report exact implementation evidence while preserving held requirements. Use after requirements analysis or for human-approved review fixes.
---

# Implement Approved Plan

1. Verify that each plan step maps to a `ready` requirement.
2. Verify the base branch and protect unrelated work before creating a feature branch.
3. Write `implementation-plan.json` before editing product code.
4. Actually use apply-engineering-principles, architecture-and-pattern-selection and design-patterns for every implementation block, scaled to scope. Before editing, inspect suitable analogous first-party code and relevant tests; record the concrete file, symbol or test, adopted convention, direct/simple alternative and decision in existing implementation evidence. If no suitable analogue exists, record the bounded search and generic-guidance rationale. Explicit requirements, security, correctness, ownership and compatibility constraints prevail; a direct/simple implementation with no named pattern is valid. Preserve the mandatory DI, data-access, type-layout and disposable-ownership checks without adding an approval gate or changing schemas/practiceVersion.
5. If an evidenced complex-design choice emerges and no explicit scoped human decision already selects it, stop only that affected scope and call `Open-AgentQuestion.ps1` before implementation. Present the repository-consistent simple option, demonstrated need/tradeoff, scope impact, and recommendation. Continue independent ready work; do not add a routine approval gate or a new workflow mechanism.
6. Implement the smallest coherent change for ready scope only.
7. Run proportionate tests and record exact commands and results. Immediately before Developer outcome publication, use `scripts/New-DeveloperPublicationEvidence.ps1` so passed Pester counts and Git branch divergence come from the final command results and carry their publication evidence IDs.
8. Stop newly ambiguous scope and return it to the requirements analyst through the knowledge keeper.
9. Apply review fixes only for finding IDs with human decision `approved`.
10. Write `implementation-result.json` and return it to the knowledge keeper.
