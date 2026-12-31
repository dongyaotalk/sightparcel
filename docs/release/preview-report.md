# R01 Developer Preview Candidate Report

**Approved Scope:** macOS Intel (`x86_64`) Single-Platform Source Preview · **Workspace Version:** `0.1.0-dev` · **Protocol:** `CaptureArtifact 0.1` (Experimental, Unfrozen)

This report records the `R01` (`developer-preview`) candidate assessment governed by [Decision 0011](../decisions/0011-preview-gates.md). Merging this report delivers internal review evidence and the P3 candidate checker hook only; it does **not** bump Cargo versions, freeze `CaptureArtifact 1.0`, create a git tag, publish a GitHub Release, or authorize binary distribution.

## Scope and authorization

- **Authorization**: Repository owner (`@dongyaotalk`) explicitly authorized `R01` as a **macOS Intel single-platform source preview** (`macos-intel-source-preview`), reusing verified `main` device evidence while keeping Windows, Linux, Apple Silicon physical GUI, and all binary distributions strictly marked `NO-GO`.
- **Assessed `main` code baseline**: `5032ff470a658969bb15170153e63a2d0bc84993` (no Rust core, artifact, CLI, FFI, or macOS Swift host source code changed in this R01 documentation and release-checker PR; final squash commit `S` and post-merge checks are reconciled in the R01 delivery summary).
- **Excluded / unbundled capabilities**: `T02w`/`T05`/`T07c`/`T08c`/`T09c` Windows host, `T10` scrolling capture, `T11` portable ZIP archive, `T12` offline OCR, `T13` screen recording, `T14` Linux portal, `T15` automation, native HDR preservation, and public installers.

## Machine-readable candidate verdict

Validated automatically by [scripts/check_release.py](../../scripts/check_release.py) and `scripts/ci_plan.py candidate`.

```json
{
  "approved_scope": "macos-intel-source-preview",
  "artifact_format_frozen": false,
  "artifact_format_version": "0.1",
  "binary_distribution_verdict": "NO-GO",
  "bundled_optional_features": [],
  "full_platform_verdict": "NO-GO",
  "report_schema": "sightparcel-preview-report-v1",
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
  "workspace_version": "0.1.0-dev"
}
```

## Target verdicts

| Target | Kind | Verdict | Basis and boundary |
| --- | --- | --- | --- |
| Full multi-platform preview | Aggregate | **NO-GO** | Windows, Linux, and physical Apple Silicon GUI are unverified |
| Headless Rust libraries & CLI (`sightparcel-core`, `sightparcel-artifact`, `sightparcel-cli`) | Source | **GO** | Locked workspace tests, both artifact feature modes, JSON Schema, independent Python reader, and `fs_windows` CI verified |
| macOS Intel (`x86_64-apple-darwin`) | Source | **GO** | Local native build, 14 FFI + C + Swift harnesses, T06/T07b/T08b/T09b/#32 single-display synthetic device runs, and R01 user-flow/interop rehearsal passed within documented limits |
| macOS Apple Silicon (`aarch64-apple-darwin`) | Source GUI | **NO-GO** | Native CI build and headless harnesses passed (`mac_arm64 / verify` on `fc6ae9c0` Run `#52954116357`), but zero physical Apple Silicon GUI/consent device evidence |
| Windows 11 x64 | Source | **NO-GO** | `hosts/windows/` unimplemented (`T02w`–`T09c` not started); only headless `sightparcel-artifact`/`sightparcel-cli` `fs_windows` tests run |
| Linux | Source | **NO-GO** | `T14` deferred; `hosts/linux/` unimplemented |
| macOS Intel / Apple Silicon / Windows binaries | Binary | **NO-GO** | Unsigned development bundles only; no Developer ID signing, notarization, installer, or Phase B authorization |
| `CaptureArtifact 1.0` protocol freeze | Protocol | **NO-GO** | Remains experimental `0.1`; freeze and migration plan deferred to `R03` |

## Prerequisite and test matrix

All prerequisite commits are merged in `main` ancestry (`5032ff470a658969bb15170153e63a2d0bc84993`):

| Milestone | Merged PR / Commit | Verified scope reused in R01 |
| --- | --- | --- |
| B00 / T01 | Bootstrap & PR #2 | Workspace layout, branch protection, synthetic T01 fixtures (`seed 20261229`), `bench_capture.py` |
| T02 / T03 / T04 | PR #4, #12 (`4563733`), #14 (`d941400`) | Bounded pixel budgets, streaming PNG with readback, `.capart` no-follow directory commit, JSON Schema, explicit CLI |
| T02m / T06 | PR #6, #8 (`e351b73`), #16 (`2edcea3`) | Intel single-display SCK capture, Carbon `⌃⌥S` single-shot, permission denial/revocation, 180/180 cold & warm trials, 7/7 faults, 60s idle, 100-cycle retention |
| T07a / T07b | PR #18 (`1c36a7d`), #20 (`be68839`) | 16-phase subpixel renderer, `uhd_stack` (`1.134 ms`), stdlib Python reader, AppKit editor, reopen/revision/share review (`203,237` B byte match) |
| T08a / T08b / Icon | PR #22 (`54b40e6`), #24 (`ed0ceaf`), #26 (`7755615`) | 12-pin / `192 MiB` deduplicated sub-budget, 6×4K pressure recovery, AppKit `PinPanel` (`level 3`), zero-copy shared views, re-edit in-place update, clipboard pin, original icons |
| T09a / T09b | PR #28 (`15bf108`), #30 (`fc6ae9c`) | Mixed-DPI/rotation/gap geometry, `SP_TIMING` policy, `composite-1` directories, ABI 1.3, cross-process `NSTextView` sRGB HEX & P3→sRGB RGB paste, PNG/text clipboard isolation, `assumed_srgb` `SP_COLOR` refusal |
| Selection Preview | PR #32 (`5032ff4`) | Direct sRGB backing-layer preview (`1×`/`2×` corner & release tests), paired A/B benchmark (`124/126` across 3 launches, `124/124` in complete run, `30/30` per timed arm), 100-cycle retention (`+3.09 MiB` RSS), 7/7 faults, `quit-frame`, `display` regression |

Local verification executed on macOS 15.8.5 (`24H350`, Intel Core i7-8700B, 8 GiB RAM, Xcode 26.3, SDK 26.2, Swift 6.2.4, Rust 1.100.1, `CARGO_BUILD_JOBS=1`):

- `bash scripts/check.sh`: passed (`rustfmt`, `clippy --locked --all-targets -- -D warnings`, all workspace default-member tests, JSON Schema validator, Python policy/contract/fixture/benchmark/consumer/release-checker unittests).
- `cargo test --locked -p sightparcel-artifact`, `cargo test --locked -p sightparcel-artifact --no-default-features`, and `--no-default-features` `clippy -D warnings`: passed.
- `cargo test --locked -p sightparcel-cli`: passed.
- `bash scripts/build_macos.sh --target x86_64-apple-darwin --run-tests`: passed (14 Rust FFI tests, C `AbiHarness`, Swift `BridgeHarness` covering `CoordinateTests`, `OverlayTests`, `EditorTests`, `PinTests`, `DisplayTests`, `LifetimeTests`, and 100-cycle pin loop; icon validation; zero banned optional frameworks).
- `cargo deny --locked --all-features check`: passed (`advisories ok, bans ok, licenses ok, sources ok`).
- `python3 scripts/check_release.py` and `CANDIDATE_SHA=<SHA> python3 scripts/ci_plan.py candidate`: passed (`status: "GO"` for approved `macos-intel-source-preview`, `full_platform_status: "NO-GO"`, `binary_release_status: "NO-GO"`).

## Binary size and resource envelope

| Measurement (Intel `x86_64-apple-darwin` at `5032ff47`) | Measured value | Candidate target / status |
| --- | ---: | --- |
| Ordinary single-slice release executable (`SightParcel.app/Contents/MacOS/SightParcel`) | `3,034,744` B (`2.89 MiB`) | Unsigned dev binary (`NO-GO` for distribution) |
| Local DEFLATE level-9 archive of `SightParcel.app` (with icons) | `2,734,746` B (`2.61 MiB`) | Met (`<= 12 MiB` candidate Lite target) |
| 60 s idle process (`T06`, no polling, `budget == 0`) | `0.01 s` CPU (`~0.017%` of 1 core), `6.45 MiB` physical footprint | Met for 60 s (`10 min` `idle-long` unverified) |
| Direct preview mouse-down memory (`#32`, `5120 × 2880` frame) | Static `68.89 MiB` RSS / `138.59 MiB` footprint; Changing `70.32 MiB` RSS / `148.70 MiB` footprint | Improved vs. `182.63` / `189.51 MiB` (static) and `180.93` / `204.96 MiB` (changing); GPU/WindowServer unmeasured |
| 100-operation live retention (`#32`, 50 pastes + 25 cancels + 25 saves) | `+3.09 MiB` RSS (cycle 20 `88.43` → cycle 100 `91.52 MiB`); settled physical footprint `73.37 MiB`; `11,047` B ledger (last pasteboard PNG) | Met (`<= 10 MiB` growth from steady state, zero crashes/leaks) |
| 100-cycle pin open/zoom/opacity/close (`BridgeHarness` at `5032ff47`) | `rss 319.84 → 321.36 MB`, `fp 145.00 → 146.21 MB` (`+1.15 MiB`), `budget == 0` | Bounded; zero leaked reservations |

## User flow and independent consumer

- **User flow** ([user-flow.md](../development/user-flow.md)): Rehearsed the full synthetic geometry study-sheet lifecycle on `5032ff47` (capture selection → editor rectangle & arrow annotations → floating pin + zero-copy duplicate view `2 pins / 1 source` → editable `.capart` save + PNG export → close & reopen `.capart` → redraw arrow → revision 2 save + flattened `Review Share…` export) in `756.13 ms` automated wall time with `0` errors and `0` file-type confusions, complementing prior live single-window T07b/T08b/T09b runs. Unscripted multi-user usability sessions remain open.
- **Interoperability & independent consumer** ([interoperability.md](../development/interoperability.md)): Verified 4-way byte-identical PNG output across AppKit export, AppKit `Review Share…` resource, CLI `export-image`, and CLI `share` (`36,529` B, SHA-256 `dd000a631d1a8038ce4dde5f054ae7c1930f3efeb1f564434d89f49c2c2bb829`), source digest invariance across revisions, dual-branch same-revision disambiguation via `revision_id`, `composite-1` share stripping, stdlib Python consumer readback (`test_read_artifact.py`), and deterministic CLI exit `8` (`UnsupportedFeature`) for unknown `required_features`. Cross-OS Mac ↔ Windows exchange is **N/A** (Windows host unimplemented).
- **Synthetic screenshots** ([screenshots/README.md](../screenshots/README.md)): `macos-capture.png` (`960 × 600`, `85,916` B) and `macos-pin.png` (`960 × 600`, `156,329` B) rendered strictly from SightParcel's real AppKit views and Rust PNG writer on an original synthetic geometry card (canonical `IHDR`/`sRGB`/`IDAT`/`IEND` chunks only, zero desktop pixels, zero metadata). No Windows or Linux screenshots exist.

## Timing status and accepted limitations

Per [Decision 0002](../decisions/0002-reference-and-performance.md), original candidate timing thresholds remain unchanged and unmeasured conditions are never marked met:

- **Standard `1920 × 1080` and `3840 × 2160` capture-frame latency thresholds (`120/180 ms` hotkey-to-overlay, `150/300 ms` confirm-to-readback)**: **Unmeasured**. Physical device I1 runs a 4K panel scaled to `2560 × 1440` points at `2×`, producing `5120 × 2880` captured pixels.
- **Measured `5120 × 2880` warm menu paired timing (`#32`, direct preview B, 30/30 per timed arm; 124/126 triggers across 3 launches including 2 early control warm-up focus timeouts)**:
  - Trigger to interactive: Static `157.27 / 236.15 ms` (p50/p95), Changing `174.03 / 207.11 ms` (p50/p95).
  - Confirm to external paste: Static `37.84 / 41.77 ms` (p50/p95), Changing `38.51 / 63.79 ms` (p50/p95).
- **Cold launch (`T06`, 30/30 per group)**: `374.48 / 489.10 ms` static and `372.61 / 485.40 ms` dynamic (met `<= 1,000 ms` p95 target; excludes first-time OS consent/Gatekeeper).
- **Open limitations explicitly accepted for source preview only**:
  - Single unrotated scaled 4K Intel display (`assumed_srgb` on macOS 15 `SCScreenshotManager`, which refuses exact `C`/`⇧C` HEX/RGB copying by design); physical multi-monitor seams, mixed-DPI panels, rotated displays, and live Display P3 captures are unverified.
  - Continuous 60 Hz drag/zoom frame-time percentiles, 10-minute `idle-long`, manual `NSOpenPanel`/`NSSavePanel` interaction, physical hotkey percentile series, GPU/WindowServer memory attribution, and Apple Silicon physical hardware remain unverified.

## Licenses, notices and third-party ledger

- Project license: MIT ([LICENSE](../../LICENSE)) with notices in [NOTICE.md](../../NOTICE.md) and complete dependency & reference ledger in [THIRD_PARTY.md](../../THIRD_PARTY.md).
- Locked Cargo graph unchanged since T03/T07b: zero third-party crates in `sightparcel-core`; reviewed MIT/Apache-2.0/Zlib/Unlicense-MIT crates (`png`, `flate2`, `miniz_oxide`, `fdeflate`, `crc32fast`, `same-file`, `sha2`, and transitive deps) in `sightparcel-artifact`; dev-only `fastjsonschema 2.22.3` (`BSD-3-Clause`) wheel in `.venv-schema`. `cargo deny --locked --all-features check` passed with zero errors (existing warnings: unused license allowances in `deny.toml` and duplicate `miniz_oxide 0.8.9`/`0.9.1`).
- External reference repositories (`MrTangLuyao/sniplite`, `hpcex/sniplite_mod` MIT; `MMFoundation/OhMyShot`, `sw33tLie/macshot` GPL-3.0) remain strictly **Reference only** outside this repository with zero copied, translated, or vendored code, scripts, tests, or assets.

## P3 and R03 gate requirements

- **PR & `main` push CI**: `plan`, `contract` (PR), `core` (including `test_check_release.py`), `fs_windows`, and `merge-check`.
- **Daily macOS CI & remote P3 (`release-check.yml`)**: Under [WORKFLOW.md](../../WORKFLOW.md), `.github/workflows/macos-compat.yml` runs on the `03:17 UTC` schedule for the latest `main` commit (`S`). Remote `workflow_dispatch` of `.github/workflows/release-check.yml` (`P3`) requires completed scheduled `fs_macos`, `mac_x64`, and `mac_arm64` passes on exact `CANDIDATE_SHA=S` before running `ci_plan.py candidate`. Local `CANDIDATE_SHA=<SHA> python3 scripts/ci_plan.py candidate` passes on `H` and `S`; remote P3 dispatch (`gh workflow run release-check.yml -f candidate=<S>`) is gated on the next `03:17 UTC` scheduled macOS run completing on `S`.
- **R03 handoff**: Any future version bump (`0.1.0`), `CaptureArtifact 1.0` freeze, signed/notarized binary preparation (Phase A), or public release/tag (Phase B) requires separate authorization and a fresh full P3 pass on R03's final `main` squash commit.
