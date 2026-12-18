---
name: apply-engineering-principles
description: Apply and review pragmatic DRY, KISS, SOLID, YAGNI, separation-of-concerns, testability, and maintainability principles. Use for implementation planning, code changes, refactoring, and code or agent-work review across any supported technology.
---

# Apply engineering principles

## Repository-native precedence

For every analysis or implementation block, first inspect suitable analogous first-party code and its relevant tests. Record the concrete file, symbol or test and the convention it demonstrates; apply that convention before generic engineering or style guidance. If no suitable analogue exists, record the bounded search and why the generic guidance is the appropriate fallback. Explicit requirements, security, correctness, ownership and compatibility constraints prevail over an analogue. This is evidence, not a blanket approval gate. A direct/simple solution with no named pattern is correct when it is the smallest option consistent with the observed convention and current requirement.

## Complex-design decision gate

Do not require approval for a direct/simple, repository-consistent change. Before implementation, require an existing explicit scoped human decision—or open the existing `Open-AgentQuestion.ps1` `waiting_for_input` gate—for only the affected scope when a proposed design is materially complex because it changes a public boundary, persistent ownership, concurrency/transaction semantics, asynchronous/distributed failure behavior, or introduces a cross-cutting abstraction or technology. This applies even when evidence appears to leave one feasible design; state why the repository-consistent simple option cannot satisfy the requirement. An explicit task or owner decision that names the chosen option and affected scope satisfies this gate; do not ask again. The question must present the repository-consistent simple option, the demonstrated need and tradeoff, the affected scope, and a recommended option. If this is discovered during implementation, stop only that scope, preserve independent work, and open the same gate before adding the complex design. Record the decision or gate reference with the analogue, alternatives, and requirement/security/correctness rationale. Reviewer and Verifier must independently check that evidence; never create a routine approval gate or new workflow mechanism.

1. Preserve observed repository conventions unless a requirement or measured defect justifies changing them.
2. Prefer the smallest design that satisfies current requirements and tests. Do not add speculative extension points.
3. Apply KISS before patterns: reduce states, branches, indirection, and hidden control flow.
4. Apply DRY to duplicated knowledge or behavior, not merely similar syntax. Keep duplication when abstraction would couple unrelated change reasons.
5. Apply SOLID at real change boundaries:
   - keep one cohesive reason to change;
   - extend through a stable seam only when another implementation is evidenced;
   - preserve substitutability and caller contracts;
   - keep interfaces consumer-focused;
   - make policy depend on stable abstractions when infrastructure variation or test isolation requires it.
6. Keep side effects explicit and dependencies visible. Separate pure decision logic from I/O where practical.
7. Refactor only within ready scope. Preserve behavior with focused tests before structural change.
8. In review, cite the concrete maintenance, correctness, or testing cost. Do not report principle names as findings without an observable consequence.

## Mandatory repository engineering checks

Apply every check below to every new or resumed task, planning block, implementation block, review, and independent verification. These checks are mandatory even when the task text does not mention them. Record direct repository evidence for each applicable check. A check may be `not-applicable` only when the evidence explains why the changed scope cannot exercise it; an exception requires a recorded user decision, never a silent bypass.

1. **Dependency injection.** Inspect new or changed `IServiceProvider` resolution and service-locator patterns. Prefer constructor injection for consumers, with lifetime and ownership proven against the repository's composition root. Allow `IServiceProvider` only in an evidenced composition-root registration or factory delegate, or at a runtime boundary such as `NoInlining`, reflective/dynamic loading, plugin activation, or equivalent loading fallback; record the concrete boundary, lifetime/ownership, and why direct constructor injection cannot serve that use.
2. **Data access.** Keep every database operation in the repository's established data-access project and its existing repository/framework abstraction. Do not introduce database access in web, controller, business, or adapter layers. Establish the repository convention from direct code/project evidence before planning or implementation.
3. **Type layout.** Establish the repository's actual organization of interfaces, implementations, DTOs, request models, response models, view models, domain data holders and enums. Preserve evidenced conventions and one-type-per-file rules where applicable. `Interfaces`, `Implementations`, `Models`, and `Enums` are an optional repository convention, not a universal architecture. Do not create folders, interfaces or injected services solely to satisfy a generic layout. Record justified deviations and compatibility/generated-code constraints; escalate only a conflict with an explicit project requirement.
4. **Stream and disposable ownership.** Trace `MemoryStream` and every changed `IDisposable` from creator through returned value and consumer. Prove ownership and disposal on success, failure, and cancellation. Do not dispose a returned stream before its consumer has finished; make the owner and disposal point explicit.
5. **Identity-scoped state and delegated reads.** When a component caches, refreshes, deduplicates in-flight work, or records diagnostics for tenant, user, client, token, certificate, or permission-filtered data, trace the full identity boundary from validated authentication to every key, read path, background refresh, and response. Cache and in-flight keys must contain every non-secret discriminator that can change the result or authorization, such as endpoint, tenant, client identity, authentication mode, and certificate identity. Never key by raw credentials. A caller-bound or bearer-backed operation without a verified owner must use a live, non-shared path or fail closed. Clear and restore ambient caller context across asynchronous and background boundaries, including exceptions and cancellation. Prove concurrent first-read, credential rotation or refresh failure, missing-owner, and interleaving-user behavior with focused tests when the changed scope can exercise them.
6. **Aggregate diagnostic and operational data.** For endpoints or messages returning accumulated activity, counters, traces, URLs, request data, or cross-user information, prove authorization for each aggregate scope. End-user paths must be owner-scoped from a validated identity. Tenant-wide and global views need an explicit privileged policy. Serialize only response fields required by the contract and never expose an internal ownership key, raw credential, or incidental request data. Bound retained history by a deterministic size or time policy, and test eviction or expiry. For a batch or operation that repeatedly needs the same metadata, load it once at the smallest safe scope and pass it through instead of issuing a remote lookup per item.
7. **External resource, polling, and delivery contracts.** Bind untrusted resource names as one escaped path or URI segment and reject dot segments, separators, empty names, and alternate encodings before composition. For polling or repeated lookup, measure calls in the testable operation, use a short positive cache only when staleness is acceptable, and prove expiry or invalidation. Before a UI or downstream consumer claims an identifier, prove the actual producer supplies it on that exact flow. Set a controllable clock before constructing expiring fixtures, assert rejection before releasing async gates, and inspect the selected container's emitted log for timestamp, scope, and duplicate delivery. Treat supported configuration names, retired aliases, environment representations, CI execution, policy enforcement, and behavior-changing release notes as distinct contracts; test the applicable boundary directly.

In requirements analysis, identify the repository evidence needed to apply these checks and hold only the affected scope when it is absent. In implementation, report the check and outcome with changed-file evidence. In review and verification, publish separate coverage evidence and a distinct falsification attempt for dependency injection, data access, type layout, disposable ownership, identity-scoped state, aggregate operational data, and external resource or delivery contracts.

## Technology routing

- For C#, .NET, ASP.NET Core, or `.csproj`, also use `develop-dotnet`.
- For JavaScript, TypeScript, Node, or Office.js, also use `develop-javascript-typescript`.
- For React components or hooks, use both `develop-javascript-typescript` and `develop-react`.
- For Angular, use both `develop-javascript-typescript` and `develop-angular`.
- For architectural or abstraction decisions, use `architecture-and-pattern-selection` and `design-patterns`; compare the simplest alternative and look for both excess complexity and missing useful boundaries.
- If the stack is uncertain, ask Knowledge Keeper for repository evidence instead of guessing.
