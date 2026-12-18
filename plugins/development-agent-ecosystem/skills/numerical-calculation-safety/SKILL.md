---
name: numerical-calculation-safety
description: Bound CPU and memory in numerical code and check precision and compatibility. Use when planning, implementing, testing or reviewing formulas, durations, rates, powers, iterative solvers or batches whose cost depends on inputs.
---

# Numerical calculation safety

## 1. Find what controls the work

Trace each public caller to the loop, allocation, repeated call or shared math helper. Include direct library use, deserialization, default values that bypass a factory, alternate constructors and elements late in a collection. A small input can encode a large count.

For each path, record the unit, accepted range, guard location, error contract and maximum work. Tie each limit to the operation's contract or capacity. Do not copy limits from another product. Keep technical limits distinct from business decisions.

## 2. Bound derived quantities before execution

- Treat counts, offsets, durations and frequencies separately. A zero count may mean no change for a balance, while a payment divisor must be positive. Check fractional offsets where allowed. Reject non-finite floating values before comparisons.
- Check both operands of ratios and products. Validate the denominator, widen before multiplying or use checked arithmetic with a defined failure path. Check conversions and the rounded result again. Reject values that round to an invalid count before taking any branch, including a zero-rate shortcut.
- Derive a maximum count from the supported horizon and the highest accepted frequency in compatible units. For nearest rounding with positive midpoints away from zero, a duration times frequency just below half a period yields zero. Exactly half yields one. Test both sides and avoid premature integer division.
- Account for batch size × solver steps × work per step, memory per result and concurrent fan-out. Check the cumulative budget using safe arithmetic. If any invalid item must reject the entire batch before work starts, validate all items first and execute the same validated values. Bound collection reads before materializing them.

## 3. Prove progress and preserve semantics

For each loop show a decreasing measure or a safe iteration ceiling. Check the counter's last increment, stalled floating-point progress and non-convergence. Give exhaustion a defined outcome. Cancellation and timeouts provide additional protection only.

For whole-number powers, consider exponentiation by squaring. Halving the signed exponent toward zero handles the most negative representable value without negating it. For a fixed-width signed exponent this takes at most its bit width in loop steps. Skip the unused final square to avoid spurious overflow. Account separately for the cost and size of each multiplication, especially with arbitrary precision.

Test zero, negative and fractional exponents against the existing contract. Check zero bases, reciprocals, overflow and underflow. Reuse an invariant factor when safe. A bound on one power does not establish a bound on the entire solver.

## 4. Verify with a bounded example

Suppose a batch allows 100 operations and charges the product of two positive factors per item. Two items costing 50 each fit. Items costing 50 and 51 must fail together. When invalid batches require zero execution, assert a zero call count even with the invalid item last. Also try individually legal factors whose product exceeds the storage type. Use a bounded fake that stops if the expected count is exceeded.

For the real contract, exercise each applicable minimum, maximum, nearest rejected value, extreme and bypass route. Include an accepted case that avoids trivial fast paths. Provide a count or mathematical bound instead of relying on elapsed time. Never use an uncontrolled stress test against a live service.

Compare unrounded results with an independent, higher-precision reference and explicit tolerance, then check consumer-visible rounding separately. Changing multiplication order can affect low digits. Check result metadata, formula version policy, error codes, documentation and callers when behavior changes.

In existing security and performance coverage, summarize each caller, the bound and the evidence. For independent verification, choose a different route or combination and try to disprove the claimed bound even after a clean review. Record any unverified aggregate limit explicitly.
