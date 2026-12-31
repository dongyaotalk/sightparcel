# R03 Approved Version Report (Phase A)

**Release Phase:** Phase A (Internal Candidate & Source Revalidation Only) · **Approved Workspace Version:** `0.1.0-preview.1` · **Approved Scope:** Headless Rust/CLI & macOS Intel (`x86_64`) Source Preview · **Protocol:** `CaptureArtifact 0.1` (Experimental, Unfrozen)

This report records the `R03` (`release-authorized`, Phase A) version promotion and candidate verification governed by [Decision 0019](../decisions/0019-approved-version.md) and building on the accepted [R01 Developer Preview Report](preview-report.md) ([Decision 0011](../decisions/0011-preview-gates.md)). Phase A stops after merging the version PR and revalidating final `main` squash commit `S`; it does **not** authorize code signing, notarization, git tagging, GitHub Release publication, public binary uploads, or repository visibility changes.

## Scope and Phase A authorization

- **Owner authorization**: Repository owner (`@dongyaotalk`) explicitly authorized `R03` Phase A for workspace SemVer `0.1.0-preview.1`, retaining `CaptureArtifact 0.1` in its experimental unfrozen state (`artifact_format_frozen: false`), limiting `GO` verdicts strictly to headless Rust/CLI and macOS Intel (`x86_64`) source checkouts, and excluding all `[仅另批冻结]` protocol-freeze paths.
- **Historical R01 baseline**: Built directly on merged R01 (`PR #34` -> `4d8e89654626bec4b44eb6fcd080a54eac808f8c`, closing Issue `#33`). [preview-report.md](preview-report.md) remains preserved unmodified as the historical `0.1.0-dev` R01 snapshot; post-merge CI and P3 revalidation runs on R03's final `main` squash commit `S` are recorded in CI and the R03 delivery receipt rather than self-embedded inside this file.
- **Explicitly excluded / unbundled**: `T02w`/`T05`/`T07c`/`T08c`/`T09c` Windows host, `T10` scrolling capture, `T11` portable ZIP archive, `T12` offline OCR, `T13` screen recording, `T14` Linux portal, `T15` automation, `CaptureArtifact 1.0` freeze, Developer ID signing, notarization, and public binary distribution.

## Machine-readable release verdict

Validated automatically by [scripts/check_release.py](../../scripts/check_release.py) and `scripts/ci_plan.py candidate`.

```json
{
  "approved_scope": "macos-intel-source-preview",
  "artifact_format_frozen": false,
  "artifact_format_version": "0.1",
  "binary_distribution_verdict": "NO-GO",
  "bundled_optional_features": [],
  "full_platform_verdict": "NO-GO",
  "macos_bundle_short_version": "0.1.0",
  "macos_bundle_version": "1",
  "phase_a_artifacts": [
    {
      "bytes": 3034712,
      "name": "SightParcel.app/Contents/MacOS/SightParcel",
      "public_distribution": "NO-GO",
      "sha256": "3c1d7cd3fc1f6d62b1576b0ab91b27ca74f86a7e0b74e472b3ba296c51654918",
      "stage": "phase-a-unsigned-internal-observation",
      "target": "x86_64-apple-darwin"
    },
    {
      "bytes": 974,
      "name": "SightParcel.app/Contents/Info.plist",
      "public_distribution": "NO-GO",
      "sha256": "1f115ad8fb78225af2453b35b2848ec1de0cc7a7cb820445916da227132ef3ab",
      "stage": "phase-a-unsigned-internal-observation",
      "target": "x86_64-apple-darwin"
    },
    {
      "bytes": 20894552,
      "name": "libsightparcel_ffi.a",
      "public_distribution": "NO-GO",
      "sha256": "958e3e9a3de6f9cbb232823fe0078f6a67131b0dac3f3f4f00e1e10d92968721",
      "stage": "phase-a-unsigned-internal-observation",
      "target": "x86_64-apple-darwin"
    },
    {
      "bytes": 1057896,
      "name": "sightparcel-cli",
      "public_distribution": "NO-GO",
      "sha256": "137813a4897d0f1d96c67205fc370a802dc0c4a2e9cd2b36a795af9991b81540",
      "stage": "phase-a-unsigned-internal-observation",
      "target": "x86_64-apple-darwin"
    },
    {
      "bytes": 2734725,
      "name": "SightParcel-0.1.0-preview.1-macos-x86_64-unsigned-phase-a.zip",
      "public_distribution": "NO-GO",
      "sha256": "4dacb36b05016d72233dbbcf5ce0adc110008966e5ead479f1fdc2d4ecce88aa",
      "stage": "phase-a-unsigned-internal-observation",
      "target": "x86_64-apple-darwin"
    }
  ],
  "public_tag_and_release_status": "not-authorized",
  "release_phase": "phase-a-internal-only",
  "report_schema": "sightparcel-approved-version-v1",
  "signing_and_notarization_status": "not-authorized-unsigned",
  "targets": {
    "headless_rust_and_cli_source": "GO",
    "linux_source": "NO-GO",
    "macos_aarch64_binary": "NO-GO",
    "macos_aarch64_source_gui": "NO-GO",
    "macos_x86_64_binary": "NO-GO",
    "macos_x86_64_source": "GO",
    "windows_x86_64_binary": "NO-GO",
    "windows_x86_64_source": "NO-GO"
  },
  "workspace_version": "0.1.0-preview.1"
}
```

## Version inheritance and bundle mapping

Every version difference across manifests, bundles, and protocols is intentional and verified against `cargo metadata --locked --format-version 1 --no-deps` and `plutil -lint`:

| Surface | Value | Explanation |
| --- | --- | --- |
| Root `Cargo.toml` `[workspace.package] version` | `0.1.0-preview.1` | Owner-approved R03 Phase A SemVer (`publish = false`) |
| Workspace crates (`sightparcel-core`, `sightparcel-artifact`, `sightparcel-cli`, `sightparcel-ffi`) & `Cargo.lock` | `0.1.0-preview.1` | Inherited via `version.workspace = true`; `Cargo.lock` diff contains only these four workspace entries |
| macOS `Info.plist` `CFBundleShortVersionString` | `0.1.0` | Apple numeric 3-segment marketing string derived by `scripts/build_macos.sh` from `0.1.0-preview.1` |
| macOS `Info.plist` `CFBundleVersion` | `1` | Explicit numeric build number (`SIGHTPARCEL_BUILD_NUMBER`, default `1`) |
| macOS `Info.plist` `SightParcelVersion` | `0.1.0-preview.1` | Preserves the exact workspace SemVer pre-release label inside the bundle |
| `CaptureArtifact` schema `format_version` | `0.1` | Experimental unfrozen wire format, intentionally independent of product SemVer |
| Historical [preview-report.md](preview-report.md) | `0.1.0-dev` | Preserved immutable R01 snapshot at `4d8e8965` |

## Target and artifact stage verdicts

Source checkouts and binary distributions are evaluated separately:

| Target | Kind | Verdict | Basis and boundary |
| --- | --- | --- | --- |
| Full multi-platform release | Aggregate | **NO-GO** | Windows, Linux, and physical Apple Silicon GUI remain unverified |
| Headless Rust libraries & CLI (`sightparcel-core`, `sightparcel-artifact`, `sightparcel-cli`) | Source | **GO** | Locked workspace tests, both artifact feature modes, JSON Schema, independent Python reader, and `fs_windows` CI verified at `0.1.0-preview.1` |
| macOS Intel (`x86_64-apple-darwin`) | Source | **GO** | Native `x86_64` release build, `Info.plist` version verification, 14 Rust FFI + C `AbiHarness` + Swift `BridgeHarness` passes at `0.1.0-preview.1`, plus inherited T06/T07b/T08b/T09b/#32/R01 Intel single-display device evidence |
| macOS Apple Silicon (`aarch64-apple-darwin`) | Source GUI | **NO-GO** | Native `mac_arm64` CI build/headless harnesses only; zero physical Apple Silicon GUI evidence |
| Windows 11 x64 | Source | **NO-GO** | `hosts/windows/` unimplemented (`T02w`–`T09c` not started); `fs_windows` verifies headless artifact/CLI only |
| Linux | Source | **NO-GO** | `T14` deferred; `hosts/linux/` unimplemented |
| macOS Intel / Apple Silicon / Windows binaries | Binary | **NO-GO** | Phase A produces unsigned local observation builds only; no Developer ID signing, notarization, installer, or Phase B approval |
| `CaptureArtifact 1.0` freeze | Protocol | **NO-GO** | Unapproved; remains experimental `0.1` without cross-platform/ZIP/OCR migration evidence |

## Phase A internal candidate digest inventory

Measured locally on Intel macOS 15.8.5 (`24H350`, Intel Core i7-8700B, 8 GiB RAM, Xcode 26.3, SDK 26.2, Swift 6.2.4, Rust 1.100.1, `CARGO_BUILD_JOBS=1`) immediately after promoting the workspace to `0.1.0-preview.1`. These digests identify **unsigned Phase A internal observation files only** and **cannot** be substituted for signed, notarized, or repackaged Phase B upload artifacts:

| File | Target | Stage | Public verdict | Size (bytes) | SHA-256 |
| --- | --- | --- | --- | ---: | --- |
| `SightParcel.app/Contents/MacOS/SightParcel` | `x86_64-apple-darwin` | `phase-a-unsigned-internal-observation` | **NO-GO** | `3,034,712` | `3c1d7cd3fc1f6d62b1576b0ab91b27ca74f86a7e0b74e472b3ba296c51654918` |
| `SightParcel.app/Contents/Info.plist` | `x86_64-apple-darwin` | `phase-a-unsigned-internal-observation` | **NO-GO** | `974` | `1f115ad8fb78225af2453b35b2848ec1de0cc7a7cb820445916da227132ef3ab` |
| `libsightparcel_ffi.a` | `x86_64-apple-darwin` | `phase-a-unsigned-internal-observation` | **NO-GO** | `20,894,552` | `958e3e9a3de6f9cbb232823fe0078f6a67131b0dac3f3f4f00e1e10d92968721` |
| `sightparcel-cli` | `x86_64-apple-darwin` | `phase-a-unsigned-internal-observation` | **NO-GO** | `1,057,896` | `137813a4897d0f1d96c67205fc370a802dc0c4a2e9cd2b36a795af9991b81540` |
| `SightParcel-0.1.0-preview.1-macos-x86_64-unsigned-phase-a.zip` (local DEFLATE-9 `.app` archive) | `x86_64-apple-darwin` | `phase-a-unsigned-internal-observation` | **NO-GO** | `2,734,725` | `4dacb36b05016d72233dbbcf5ce0adc110008966e5ead479f1fdc2d4ecce88aa` |

## Prerequisite, test and P3 revalidation matrix

- **Merged prerequisites**: All B00, T01, T02, T02m, T03, T04, T06, T07a, T07b, T08a, T08b, icon, T09a, T09b, selection-preview optimization (`#32`), and R01 (`#34` -> `4d8e89654626bec4b44eb6fcd080a54eac808f8c`) commits are merged in `main` ancestry; zero Rust/Swift functional logic changed in this version PR.
- **Local checks on `0.1.0-preview.1` (`CARGO_BUILD_JOBS=1`)**:
  - `cargo fmt --all -- --check`, `cargo clippy --locked --all-targets -- -D warnings`, `cargo test --locked`, and `bash scripts/check.sh`.
  - `sightparcel-artifact` default (`directory`) and `--no-default-features` (PNG-only) tests plus `--no-default-features` clippy, and `sightparcel-cli` tests.
  - Native Intel macOS `bash scripts/build_macos.sh --target x86_64-apple-darwin --run-tests` (verified `Info.plist` `0.1.0` / `0.1.0-preview.1` / `1`, icons, 14 Rust FFI tests, C `AbiHarness`, Swift `BridgeHarness`, zero banned optional frameworks) and `cargo build --locked --release -p sightparcel-cli`.
  - `cargo deny --locked --all-features check` (`advisories ok, bans ok, licenses ok, sources ok`).
  - `python3 -m unittest scripts/tests/test_check_release.py -v`, `python3 scripts/check_release.py`, and `CANDIDATE_SHA=<SHA> python3 scripts/ci_plan.py candidate`.
- **CI and post-merge `S` revalidation**:
  - PR CI runs `plan`, `contract`, `core`, `fs_windows / verify`, and `merge-check` (`win` and `linux` N/A).
  - Post-merge `main` push CI re-runs `plan`, `core`, `fs_windows / verify`, and `merge-check` on final squash commit `S`, paired with local `CANDIDATE_SHA=<S> python3 scripts/ci_plan.py candidate`.
  - Remote GitHub Actions P3 (`gh workflow run release-check.yml -f candidate=<S>`) requires the daily `03:17 UTC` scheduled `.github/workflows/macos-compat.yml` (`fs_macos`, `mac_x64`, `mac_arm64`) to complete on exact `S` first.

## Licenses, notices and third-party ledger

- SightParcel remains MIT-licensed ([LICENSE](../../LICENSE)) with notices in [NOTICE.md](../../NOTICE.md) and complete dependency/reference ledger in [THIRD_PARTY.md](../../THIRD_PARTY.md).
- Promoting `[workspace.package] version` to `0.1.0-preview.1` changed only the four local workspace entries in `Cargo.lock` with zero third-party crate, version, feature, Swift, Python, or asset additions.
- External reference repositories (`MrTangLuyao/sniplite`, `hpcex/sniplite_mod` MIT; `MMFoundation/OhMyShot`, `sw33tLie/macshot` GPL-3.0) remain strictly **Reference only** outside this repository with zero copied or transplanted code or assets.

## Phase B separation and stop boundary

- Phase A terminates immediately after final `S` revalidation and task branch cleanup.
- Any future Developer ID signing, notarization, ticket stapling, or repackaging requires separate artifact-preparation authorization and a fresh verification of actual final bytes, install/launch behavior, signatures, architectures, licenses, version strings, and support claims.
- Any future public Git tag (`v0.1.0-preview.1` or later), GitHub Release, or binary asset publication requires separate Phase B authorization pinned to the exact commit `S` and verified final asset digests, with zero rebuilding or re-signing under an earlier approval.
