# Changelog

## Unreleased · 0.1.0-dev

- Established the safe Rust workspace (`sightparcel-core`, `sightparcel-artifact`, `sightparcel-cli`, and internal macOS `sightparcel-ffi`) with task scope checks, platform CI planning, dependency audit (`cargo-deny`), daily scheduled macOS verification, and a single merge gate.
- Implemented bounded pixel/session contracts, streaming checked PNG output with hard-link no-clobber file commits, `CaptureArtifact 0.1` directory validation and JSON Schema checks, explicit CLI `validate`/`import`/`export-png`/`export-image`/`share`, bounded 1/16-px editable annotations, an independent stdlib Python directory reader, deduplicated pin ownership (`12` pins / `192 MiB`), and mixed-display geometry, timing, and sRGB color contracts.
- Implemented the Intel-verified macOS AppKit/ScreenCaptureKit host (`hosts/macos`) with single-display capture, direct native-scale sRGB preview, native annotation editor with reopen/revisions/`Review Share…`, floating pins (`level 3`, shared views, clipboard pin), original vector/viewfinder app icons, and ABI 1.3 display mapping with isolated canonical `C`/`⇧C` HEX/RGB text clipboard.
- Completed `R01` (`developer-preview`) internal candidate verification for the owner-approved macOS Intel single-platform source preview: added [scripts/check_release.py](scripts/check_release.py), [scripts/tests/test_check_release.py](scripts/tests/test_check_release.py), [docs/release/preview-report.md](docs/release/preview-report.md), [docs/decisions/0011-preview-gates.md](docs/decisions/0011-preview-gates.md), synthetic macOS preview screenshots, and updated bilingual documentation.

No packaged installer, signed binary, or public release is published yet.
