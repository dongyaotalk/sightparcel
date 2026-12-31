# Decision 0019: Approved workspace version `0.1.0-preview.1` and R03 Phase A boundary

**Status:** Accepted for R03 Phase A (`macos-intel-source-preview`) · **Date:** 2027-01-01

## Context

`R01` (`developer-preview`, PR #34 -> `4d8e89654626bec4b44eb6fcd080a54eac808f8c`) established verified headless Rust/CLI and macOS Intel (`x86_64`) single-platform source preview evidence while keeping the workspace at `0.1.0-dev` and `CaptureArtifact` experimental at `0.1`. Under the roadmap, promoting the workspace version from `0.1.0-dev` to an approved SemVer string requires `R03` (`release-authorized`) Phase A authorization and a separate decision record.

At this checkpoint:
- Headless libraries (`sightparcel-core`, `sightparcel-artifact`, `sightparcel-cli`) and the Intel macOS native host (`sightparcel-ffi` + `hosts/macos`) are built, tested, and verified on physical Intel macOS within documented single-display synthetic limits.
- Windows (`T02w`–`T09c`), Linux (`T14`), physical Apple Silicon GUI verification, and optional extensions (`T10`–`T15`) remain unimplemented or unverified.
- No Developer ID signing, notarization, installer packaging, or Phase B public release has been authorized.

The repository owner (`@dongyaotalk`) explicitly approved `R03` Phase A with workspace version `0.1.0-preview.1`, keeping `CaptureArtifact 0.1` unfrozen and limiting approved support strictly to headless Rust/CLI and macOS Intel source checkouts.

## Decision

### 1. Approved software version and explainable version mapping

- Set `[workspace.package] version = "0.1.0-preview.1"` in root `Cargo.toml` while keeping `publish = false`. All four workspace crates (`sightparcel-core`, `sightparcel-artifact`, `sightparcel-cli`, `sightparcel-ffi`) inherit `version.workspace = true` and reflect `0.1.0-preview.1` in `Cargo.lock` with zero third-party dependency changes.
- Retaining the `-preview.1` pre-release label communicates the single-platform macOS Intel source-preview scope accurately and avoids consuming final multi-platform `0.1.0` before Windows, Apple Silicon GUI, or cross-platform verification exists.
- At macOS build time, `scripts/build_macos.sh` derives the bundle plist values directly from `cargo metadata --locked`:
  - `CFBundleShortVersionString`: `"0.1.0"` (Apple numeric 3-segment short version extracted from `0.1.0-preview.1`).
  - `CFBundleVersion`: `"1"` (explicit numeric build number via `SIGHTPARCEL_BUILD_NUMBER`, defaulting to `"1"`).
  - `SightParcelVersion`: `"0.1.0-preview.1"` (preserves the full workspace SemVer pre-release label).
- `sightparcel-cli` contains no hardcoded version strings and inherits package version metadata from `[workspace.package]`.

### 2. Keep `CaptureArtifact 0.1` experimental and unfrozen

- Software SemVer (`0.1.0-preview.1`) remains strictly independent of the `CaptureArtifact` wire format version (`0.1`).
- Because Windows host exchange, ZIP portable containers (`T11`), and offline OCR (`T12`) are not yet implemented, `CaptureArtifact 0.1` remains unfrozen (`artifact_format_frozen: false`), and no `capture-artifact-1.0.json` schema or `1.0` migration paths are added in this task.

### 3. Coexistence of historical R01 and active R03 reports

- `docs/release/preview-report.md` remains preserved unmodified as the immutable `R01` (`0.1.0-dev`) historical candidate record.
- `docs/release/approved-version.md` is the authoritative `R03` Phase A release report for `0.1.0-preview.1`.
- `scripts/check_release.py` validates both workspace/lockfile alignment on `0.1.0-preview.1`, the historical R01 report's integrity, and `docs/release/approved-version.md`'s strict Phase A verdict and artifact-stage invariants.

### 4. Strict Phase A vs. Phase B separation

- Phase A covers only the approved version PR, post-merge `main` push CI and P3 revalidation on final squash commit `S`, and an internal unsigned build digest inventory explicitly tagged `phase-a-unsigned-internal-observation` (`public_distribution: "NO-GO"`).
- Remote GitHub Actions P3 (`release-check.yml`) requires the daily `03:17 UTC` scheduled `macos-compat.yml` workflow (`fs_macos`, `mac_x64`, `mac_arm64`) to complete on exact `S` before `workflow_dispatch` can pass remotely; local `CANDIDATE_SHA=<S> python3 scripts/ci_plan.py candidate` runs immediately on `S`.
- Code signing, notarization, stapling, installer packaging, git tagging, GitHub Release creation, public binary uploads, or repository visibility changes are **not** authorized by this decision. Any future byte-modifying packaging step requires separate artifact-preparation authorization and fresh digest/signature verification before Phase B approval.

## Consequences

- Every workspace crate, `Cargo.lock`, generated macOS `Info.plist`, documentation page, and P3 release check agrees on `0.1.0-preview.1` while transparently explaining the `0.1.0` macOS short bundle string and the unfrozen `0.1` protocol version.
- Any accidental drift between `Cargo.toml`, `Cargo.lock`, READMEs, `approved-version.md`, or an unauthorized escalation to Phase B, signed binaries, or `CaptureArtifact 1.0` freeze fails `scripts/check_release.py` closed with `NO-GO`.
