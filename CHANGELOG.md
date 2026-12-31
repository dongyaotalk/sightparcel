# Changelog

## 0.1.0-preview.1 — Phase A Approved Source Candidate (Unpublished)

- Promoted `[workspace.package] version` in `Cargo.toml` and all four inherited workspace members (`sightparcel-core`, `sightparcel-artifact`, `sightparcel-cli`, `sightparcel-ffi`) in `Cargo.lock` from `0.1.0-dev` to `0.1.0-preview.1` with zero third-party dependency changes; macOS bundle metadata maps to `CFBundleShortVersionString = 0.1.0`, `CFBundleVersion = 1`, and `SightParcelVersion = 0.1.0-preview.1`.
- Kept `CaptureArtifact 0.1` experimental and unfrozen (`artifact_format_frozen: false`) independent of software SemVer.
- Added [Decision 0019](docs/decisions/0019-approved-version.md) and the R03 Phase A release report [docs/release/approved-version.md](docs/release/approved-version.md) with internal unsigned build observation digests (`phase-a-unsigned-internal-observation`, `public_distribution: NO-GO`).
- Upgraded [scripts/check_release.py](scripts/check_release.py) and [scripts/tests/test_check_release.py](scripts/tests/test_check_release.py) to validate `0.1.0-preview.1` workspace/lockfile alignment, bundle short-version derivation, Phase A artifact stage boundaries, missing-evidence checks, and `CANDIDATE_SHA` fail-closed enforcement while preserving the historical R01 report.

No git tag, signed binary, packaged installer, or public GitHub Release is published in Phase A.

## Development Foundation · 0.1.0-dev

- Established the safe Rust workspace (`sightparcel-core`, `sightparcel-artifact`, `sightparcel-cli`, and internal macOS `sightparcel-ffi`) with task scope checks, platform CI planning, dependency audit (`cargo-deny`), daily scheduled macOS verification, and a single merge gate.
- Implemented bounded pixel/session contracts, streaming checked PNG output with hard-link no-clobber file commits, `CaptureArtifact 0.1` directory validation and JSON Schema checks, explicit CLI `validate`/`import`/`export-png`/`export-image`/`share`, bounded 1/16-px editable annotations, an independent stdlib Python directory reader, deduplicated pin ownership (`12` pins / `192 MiB`), and mixed-display geometry, timing, and sRGB color contracts.
- Implemented the Intel-verified macOS AppKit/ScreenCaptureKit host (`hosts/macos`) with single-display capture, direct native-scale sRGB preview, native annotation editor with reopen/revisions/`Review Share…`, floating pins (`level 3`, shared views, clipboard pin), original vector/viewfinder app icons, and ABI 1.3 display mapping with isolated canonical `C`/`⇧C` HEX/RGB text clipboard.
- Completed `R01` (`developer-preview`) internal candidate verification for the owner-approved macOS Intel single-platform source preview: added [scripts/check_release.py](scripts/check_release.py), [scripts/tests/test_check_release.py](scripts/tests/test_check_release.py), [docs/release/preview-report.md](docs/release/preview-report.md), [docs/decisions/0011-preview-gates.md](docs/decisions/0011-preview-gates.md), synthetic macOS preview screenshots, and updated bilingual documentation.
