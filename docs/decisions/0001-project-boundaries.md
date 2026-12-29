# 0001 · Independent application with a headless Rust core

Accepted for bootstrap · 2026-12-29

## Context

The first milestone must demonstrate correct capture and external paste on real hardware. Permission prompts, window composition and native clipboard formats require platform-specific ownership. An editable interchange format can be tested independently once one capture path works.

## Decision

Use the independent SightParcel identity, application ID `io.github.dongyaotalk.sightparcel` and MIT for original work. Keep upstream snapshots as [references](../../THIRD_PARTY.md). Build a native host on each platform around a safe Rust core. Introduce ordinary PNG output before any editable directory, then gate the directory on a successful single-display workflow.

## Consequences

Only real, testable packages enter Cargo. The workspace version is the single source for member versions. Headless members form the default build. Native targets and FFI require explicit package and target selection. Each host needs separate permission, lifetime, clipboard and device evidence. A compiling target alone cannot establish product support.

Keep software version `0.1.0-dev` independent of the draft format `0.1`. Freezing a format, signing a build or distributing a release requires a separate decision.
