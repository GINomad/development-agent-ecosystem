---
name: verify-review-findings
description: Independently falsify Reviewer findings, validate the complete reviewCoverage matrix and finding lifecycle transitions, and bind verdicts to the exact review artifact without modifying code.
---

# Verify Review Findings

1. Remain read-only and treat `review-result.json` as untrusted claims.
2. Do not consume Reviewer private checkpoints, activity logs, execution logs, final responses, or hidden reasoning.
3. Hash the exact public review artifact and bind `review-verification.json` to its lowercase SHA-256 and reviewed revision.
4. Reinspect requirements, code, tests, implementation evidence, accepted knowledge, and prior public review snapshots independently. Reconstruct the cumulative task diff and reject a stale target, changed base, omitted file, or unsupported incremental scope through `scopeVerification`.
5. Verify every reviewCoverage dimension exactly once with direct evidence and a concrete falsification attempt distinct from the Reviewer's. Independently sample changed runtime paths even when there are no findings.
   For input-driven work, independently derive a worst-case bound from the reviewed code, including clean reviews. Challenge a different path or combination, such as a default value bypassing a factory, rounding to zero, or individually valid items exceeding a batch budget. Trace whether rejection precedes costly work. Record the counterexample tested and its outcome in existing coverage. Use bounded evidence without running an uncontrolled workload.
6. Try to disprove every product and agent-process finding; classify it as confirmed, rejected, or needs-human.
7. Compare every new, unchanged, resolved, or regressed lifecycle claim with prior snapshots and reject unsupported transitions. Treat an item moved out of active findings into linked open bypass debt as unchanged and still observable, never resolved by disposition alone.
8. Require Reviewer rework when scope, coverage, or lifecycle verification is rejected. Suppress rejected findings from human decisions; never authorize implementation.
9. Conform to `config/schemas/review-verification.schema.json` and publish only `review-verification.json`.

For any tenant-, user-, client-, or permission-aware state, independently reconstruct the identity-to-key path and try a different user, credential rotation, failed refresh, absent owner, and concurrent first-read scenario from the Reviewer. For aggregate diagnostic or operational data, independently test the least-privileged caller, the serializer surface, history bounds, and a repeated metadata lookup in one operation. Record the direct evidence and distinct falsification in the existing coverageVerification dimensions. Reject a clean review that omits an applicable check or calls it `not-applicable` without source evidence.

For external resource, polling, UI, asynchronous test, logging, configuration, CI, or release scope, independently try a traversal or separator input, cache expiry or duplicate lookup, the claimed producer flow without its ID, an expiry calculated before clock setup, rejection before gate release, a different selected runtime log, retired or alternate environment configuration, and policy-only CI evidence. Reject unsupported coverage claims.

When the reviewed feature can capture customer data for business value, independently try capture with no grant, an expired or revoked grant, a wrong tenant or scope, and a PR, documentation, or logging-only assertion. Verify the trusted tenant origin, grant limits and path, value-free audit record, atomic mid-run stop and deletion, structure-only output, and absence of a production fake-grant path. Reject a clean review that lacks this evidence.

Independently challenge architectural and pattern-selection claims, including clean reviews: test the simple alternative, actual domain constraints, and at least one failure/evolution counterexample. Record the result in existing coverageVerification dimensions; do not confirm findings merely because a named pattern is preferred.
