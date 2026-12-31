# Decision 0011: R01 developer preview gates and single-platform source preview scope

**Status:** Accepted for R01 (`macos-intel-source-preview`) · **Date:** 2027-01-01

## Context

The roadmap defines `R01` (`developer-preview`) as an internal candidate verification gate covering usability, independent `CaptureArtifact 0.1` readback, truthful bilingual documentation, per-target `GO`/`NO-GO` verdicts, and the executable P3 candidate hook ([scripts/check_release.py](../../scripts/check_release.py)). By default `R01` expects both the macOS (`T09b`) and Windows (`T09c`) tracks, while permitting a single-platform **source preview** only with explicit owner authorization.

At `main` baseline `5032ff470a658969bb15170153e63a2d0bc84993`, the headless Rust libraries (`sightparcel-core`, `sightparcel-artifact`, `sightparcel-cli`) and the macOS Intel host (`T02m`, `T06`, `T07b`, `T08b`, `T09b`, and direct-layer selection preview optimization `#32`) have merged unit, ABI, harness, and synthetic single-window device evidence. The Windows host chain (`T02w`, `T05`, `T07c`, `T08c`, `T09c`), Linux portal (`T14`), and physical Apple Silicon GUI verification do not yet exist. The repository owner explicitly authorized `R01` as a **macOS Intel single-platform source preview** without relaxing any cross-platform, binary-signing, or protocol-freeze gates.

## Decision

### 1. Strict per-target GO / NO-GO separation

- **Approved R01 scope**: `macos-intel-source-preview` only.
- **`GO` (source checkout only)**:
  - `headless_rust_and_cli_source`: `sightparcel-core`, `sightparcel-artifact` (both default `directory` and `--no-default-features` PNG-only modes), and `sightparcel-cli`.
  - `macos_x86_64_source`: local source build and single-display synthetic workflow on Intel macOS (`x86_64-apple-darwin`) under the documented screen-recording, `assumed_srgb`, and single-display limitations.
- **`NO-GO` (explicitly withheld in R01)**:
  - `full_platform_verdict`: `NO-GO` (Windows, Linux, and physical Apple Silicon GUI are unverified).
  - `binary_distribution_verdict` and all `*_binary` targets (`macos_x86_64_binary`, `macos_aarch64_binary`, `windows_x86_64_binary`): `NO-GO` (no Developer ID signing, notarization, installer packaging, or Phase B authorization).
  - `macos_aarch64_source_gui`: `NO-GO` (CI build and headless native harnesses only; zero physical Apple Silicon GUI evidence).
  - `windows_x86_64_source` and `linux_source`: `NO-GO` (hosts unimplemented).
  - Optional extensions (`T10` scrolling, `T11` ZIP archive, `T12` offline OCR, `T13` recording, `T15` automation): excluded and unbundled.

### 2. Version, protocol freeze and non-publication boundaries

- Keep workspace `Cargo.toml` at `0.1.0-dev` and `CaptureArtifact` schema at experimental `0.1` (`artifact_format_frozen: false`). Promoting to `0.1.0` or freezing `CaptureArtifact 1.0` with a migration plan requires separate `R03` authorization.
- `R01` merges only the internal candidate report ([preview-report.md](../release/preview-report.md)), reproducible synthetic macOS screenshots ([screenshots/README.md](../screenshots/README.md)), rehearsal records ([user-flow.md](../development/user-flow.md), [interoperability.md](../development/interoperability.md)), truthful bilingual documentation, and the P3 checker hook. No git tag, GitHub Release, or public binary artifact is produced.

### 3. Executable P3 candidate checker contract

- Provide pure Python 3.11+ standard-library [scripts/check_release.py](../../scripts/check_release.py) and regression suite [scripts/tests/test_check_release.py](../../scripts/tests/test_check_release.py) (auto-discovered by `bash scripts/check.sh` and CI `core`).
- With zero arguments, `check_release.py` resolves `HEAD^{commit}`, checks `CANDIDATE_SHA` when supplied by `.github/workflows/release-check.yml`, validates workspace version/members/features, unfrozen `0.1` schema, bilingual README cross-links, metadata-free PNG screenshot integrity (forbidding unverified Windows/Linux screenshots), and strict consistency between `docs/release/preview-report.md`'s machine-readable verdict block and `docs/platform-support.md`.
- Any missing file, revision mismatch, unapproved feature, metadata-contaminated screenshot, or false `GO` escalation exits non-zero while still emitting a structured `NO-GO` JSON report.
- Remote GitHub Actions P3 (`release-check.yml`) also invokes `ci_plan.py mac-evidence`, which requires the daily `03:17 UTC` `macos-compat.yml` schedule to complete `fs_macos`, `mac_x64`, and `mac_arm64` on the exact merged `main` commit `S`. `R03` Phase A must re-run full P3 on its own final squash commit `S`.

## Consequences

- Contributors and reviewers have an auditable, machine-checked boundary between what is verified from source on Intel macOS today and what remains `NO-GO` or unimplemented.
- Expanding the approved scope to dual-platform preview, Apple Silicon GUI, or signed binary distribution requires fresh physical evidence, an updated decision record, and explicit authorization.
