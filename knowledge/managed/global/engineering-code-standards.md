# Global Engineering Code Standards

Scope: all repositories handled by the Development Agent Ecosystem. Technology-specific rules apply only where the language supports the construct. Repository rules may add stricter constraints. Business rules, domain behavior, API contracts, integration decisions, and product-specific behavior belong in repository-scoped knowledge instead of this file.

## Conditional blocks

Use braces for every `if`, `else if`, and `else` body, including a single statement. Apply this to C#, JavaScript, TypeScript, Java, and other brace-based languages. Do not convert unrelated legacy code solely to reformat it unless the task authorizes that scope.

Evidence: accepted ecosystem engineering standards. Private task, product and revision provenance is retained locally in knowledge/local/engineering-code-standards-provenance.md.

## Method organization by access and staticness

Within newly added or materially changed class members, order the access/static groups as follows:

1. `public static`
2. `public` instance
3. `protected static`
4. `protected` instance
5. `private static`
6. `private` instance

Keep changes local to task-owned members; do not create an unrelated whole-file reorder. When a language or repository uses another access level such as `internal` or package visibility and no accepted ordering rule exists, preserve its repository convention or request a decision instead of inventing a position.

Evidence: accepted ecosystem engineering standards. Private task, product and revision provenance is retained locally in knowledge/local/engineering-code-standards-provenance.md.

## Fields and properties before constructors and methods

Within newly added or materially changed C# types, place every field and property before every constructor and method. This includes members declared with `private`, `public`, `protected`, `internal`, or combined access modifiers. Do not leave a field or property after a constructor or method. Keep the change local to task-owned members; do not perform an unrelated whole-file reorder.

Evidence: accepted ecosystem engineering standards. Private task, product and revision provenance is retained locally in knowledge/local/engineering-code-standards-provenance.md.

## Functional JavaScript belongs in external assets

Do not place functional JavaScript implementation in Razor, HTML, or template files. Move complete behavior to an external `.js` or `.ts` asset and include it through the repository-standard asset or build mechanism. A declarative script reference or configuration that contains no functional implementation is permitted. Within standalone JavaScript, use the repository-compatible namespace/IIFE pattern or a closure.

Applicability: all repositories using Razor, HTML, or template-hosted JavaScript. Follow stricter repository-specific asset-loading rules where they exist.

Evidence: accepted ecosystem engineering standards. Private task, product and revision provenance is retained locally in knowledge/local/engineering-code-standards-provenance.md.

## TypeScript model declarations use one correctly named file

For newly added or materially changed TypeScript model declarations, place one declared type or type alias in a correctly named file under the repository's model/type boundary. Update imports and add or maintain a focused source-layout guard when the component already uses one. Keep unrelated legacy declarations out of scope unless the task explicitly authorizes their migration.

Applicability: TypeScript repositories that organize models or shared types by file. Follow stricter repository-specific folder conventions where they exist.

Evidence: accepted ecosystem engineering standards. Private task, product and revision provenance is retained locally in knowledge/local/engineering-code-standards-provenance.md.

## Readable C# composition and operational flow

In newly added or materially changed C# composition roots and operational methods, use blank lines to separate meaningful stages: create/configure, service registration, build, middleware, and endpoint mapping in startup; and work, logging, and return/throw transitions in methods. Preserve a compact sequence when no distinct stage exists. Do not make a whitespace-only sweep through unrelated legacy code.

Example:

```csharp
var receipt = await allocator.AllocateAsync(request, cancellationToken);

logger.LogInformation("Committed allocation {AllocationId}", receipt.Id);

return ToResponse(receipt);
```

Applicability: C# services and applications. This is a local readability rule, not authority to change execution order.

## C# named production types have discoverable files

For newly added or materially changed C# production records and enums, keep one named production type in a file named for that type. Keep a type beside its feature or layer owner rather than creating a universal folder taxonomy. Preserve established exceptions for generated code, framework-required colocation, or local test fixtures.

Applicability: C# production code where filename navigation is part of the repository convention. This does not require migrating unrelated legacy declarations.

## Thin .NET HTTP endpoints and explicit application/data boundaries

When a .NET HTTP endpoint has business orchestration, validation, authorization-derived decisions, or persistence interaction, keep the endpoint focused on HTTP binding, authorization, response mapping, and translating expected failures. Put use-case orchestration behind an injectable Application service. Put application-facing persistence ports in the Application/Data boundary and provider- or SQL-specific implementations in the Data layer, following existing feature and dependency-injection conventions. Do not add a port, layer, or dependency merely for a trivial operation or when the repository has a stricter established boundary.

When FluentValidation is already an accepted dependency, put request rules in a named validator and inject it into the Application service rather than embedding field-policy logic in the endpoint. Do not introduce FluentValidation solely to satisfy this rule.

For HTTP APIs, use named framework status-code constants instead of numeric literals. When problem-type identifiers are part of the API contract, keep them in a named shared constant surface and assert their literal wire values independently in contract tests; the tests must not import those production constants.

Applicability: .NET HTTP APIs with an existing Application/Data split or an evidence-backed need for it. Preserve product-specific authentication, domain rules, error vocabulary, and storage choices within repository-scoped knowledge.

## Promotion policy

Knowledge Keeper evaluates every confirmed review comment about code organization, formatting, naming, access modifiers, member ordering, braces, testing style, maintainability, and engineering principles for inclusion here or in a technology-scoped section. Promotion requires successful implementation when a change was requested and a later clean review. Bypassed, deferred, rejected, unresolved, speculative, or explicitly task-only guidance is not promoted.
