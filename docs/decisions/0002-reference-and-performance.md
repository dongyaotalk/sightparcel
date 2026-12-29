# 0002 · Freeze evidence before measuring capture

Accepted for T01 · 2026-12-29

## Context

The [reference history](../development/baseline.md) spans a Zig application with native Windows and Mac sources and a later Windows C++ port. A build option, a historical archive size and a successful cross-build answer different questions. Reporting latency only for successful attempts could hide unusable behavior.

## Decision

Keep the four source identities immutable. Record new upstream work separately. Use original [synthetic patterns](../../tests/fixtures/README.md) and the [paired protocol](../development/benchmark.md) with anonymous device and build codes. Separate S0, the same-device B0 and the candidate, then split observations by condition. Keep commanded faults, permission denial and intentional cancellation outside normal trials.

Report every normal attempt in completion counts. Compute nearest-rank latency only on complete successes. An empty success set has no latency estimate. Never replace missing device evidence with fixture timings. Keep private raw records and publish only reviewed, non-sensitive summaries.

## Consequences

T02m and T02w each supply their first actual device evidence. T06 and T05 repeat the same baseline for the corresponding host. Preserve the original [candidate targets](../development/acceptance.md) even when results miss them. Changes to targets need separate evidence and a decision. Functional faults, privacy failures and ownership errors remain blocking regardless of speed.
