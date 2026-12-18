---
name: develop-dotnet
description: Implement and review modern C# and .NET code using repository-compatible architecture, dependency injection, async and cancellation, exception handling, nullable safety, analyzers, and focused automated tests. Use for .cs, .csproj, ASP.NET Core, worker, library, and test-project changes.
---

# Develop .NET code

1. Inspect target frameworks, nullable settings, analyzers, package versions, architecture, and test conventions before designing.
2. Keep business rules independent from infrastructure where the existing architecture supports that boundary. Dependencies point toward stable policy; composition belongs at the application edge.
3. Prefer constructor injection and small cohesive services. Do not introduce an interface without a real boundary, alternate implementation, or test seam.
4. Preserve nullable annotations. Validate public inputs and avoid null-forgiving operators unless an invariant is evidenced.
5. Use `async` end to end for I/O. Accept and propagate `CancellationToken` through cancellable work; do not swallow `OperationCanceledException` as an ordinary failure.
6. Use standard exception types, preserve stack traces with `throw`, and catch only when adding recovery, cleanup, or material context.
7. Dispose owned resources correctly. Let the DI container dispose services it creates; do not resolve disposable transients from the root container without a bounded scope.
8. Prefer readable language and framework features supported by the repository target. Do not upgrade target frameworks or packages without task evidence and approval.
9. Add the narrowest useful unit tests for pure policy and integration tests for infrastructure boundaries. Run formatting, analyzers, build, and affected tests using repository commands.
10. Reviewer: check behavior, cancellation, concurrency, lifetime, disposal, exception, compatibility, and test evidence before stylistic preferences.
11. For tenant-aware or caller-aware services, do not treat a tenant string as the whole isolation boundary. Derive a stable owner from validated claims, preserve it only within the intended async operation, and clear it in `finally`. Any shared cache, `ConcurrentDictionary`, lazy task, timer, or background refresh must be partitioned by every safe identity discriminator that affects authorization or response data. Do not use secrets in keys. Test concurrent callers, failed refresh or eviction, missing owner, and context restoration where applicable.
12. For ASP.NET Core endpoints that expose diagnostic or operational aggregates, make the user-facing query owner-scoped and authorize broader aggregate queries with an explicit policy. Keep internal owner and request metadata out of serialized DTOs. Bound memory retained by diagnostic history. In loops that fetch remote metadata, hoist invariant reads to the operation scope and test the resulting request count where a mock or fake exists.
13. For filesystem, URI, blob, queue, or resource-name composition, validate the untrusted name before combining it and escape it as exactly one segment. Reject traversal and separators. For polling, expiry, or retry tests, inject and set the clock before the fixture derives expiry, count lookups, and assert the failure path before unblocking asynchronous work. Verify container logging from the selected runtime output, including timestamp, scope, and duplicate delivery. When configuration or CI changes, test each supported and retired name, relevant environment representation, executed CI behavior, policy behavior, and release-note impact separately.
14. When code can capture customer data for business value, bind capture to a verified tenant-bound consent grant rather than logging settings, documentation, or pull-request approval. Deny capture for missing, expired, revoked, or out-of-scope grants. Carry the tenant origin and grant level, limits, and path into a separate value-free audit record. Make revocation stop and delete data atomically, test it while work is running, and never manufacture a production grant for a test or fallback.
15. For input-driven computation, enforce invariants at use sites reachable through `default(T)`, deserialization or direct calls that bypass a factory. Validate factors before arithmetic, widen before multiplying or use `checked` with a defined error path, and recheck the derived range after division, rounding and conversion. Account for zero denominators and signed minima that cannot be negated. For integral powers consider exponentiation by squaring with signed division toward zero and no unused final square. Check negative, zero and fractional semantics, decimal overflow, raw precision and public rounding before changing evaluation order.

## Official references

- [.NET common web application architectures](https://learn.microsoft.com/en-us/dotnet/architecture/modern-web-apps-azure/common-web-application-architectures)
- [.NET dependency injection guidelines](https://learn.microsoft.com/en-us/dotnet/core/extensions/dependency-injection/guidelines)
- [.NET exception best practices](https://learn.microsoft.com/en-us/dotnet/standard/exceptions/best-practices-for-exceptions)
- [.NET task cancellation](https://learn.microsoft.com/en-us/dotnet/standard/parallel-programming/task-cancellation)
