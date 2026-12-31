# SightParcel

**Capture what you see. Keep it reusable.** · [简体中文](docs/README.zh-CN.md)

SightParcel is a lightweight, local-first desktop capture tool in development, combining a safe Rust pixel/artifact core with native desktop hosts. Everyday capture copies or saves exact PNG pixels locally with no account, cloud sync, or background screen polling.

**Development · 0.1.0-dev · [R01 Source Preview Report](docs/release/preview-report.md)**

> **Preview scope:** The [R01 developer preview](docs/release/preview-report.md) is approved as a **macOS Intel (`x86_64`) single-platform source preview only** (`GO` for headless Rust/CLI and macOS Intel source checkouts; `NO-GO` for full multi-platform release, signed/packaged binaries, physical Apple Silicon GUI, Windows, and Linux). There is no installer, signed download, or public release yet. See the [platform matrix](docs/platform-support.md) and [Decision 0011](docs/decisions/0011-preview-gates.md).

## Synthetic macOS preview

Rendered strictly from SightParcel's real macOS AppKit views and Rust PNG encoder over an original synthetic geometry sheet (zero live desktop pixels; see [screenshot provenance](docs/screenshots/README.md)):

![SightParcel macOS region selection overlay on a synthetic geometry study sheet](docs/screenshots/macos-capture.png)

![SightParcel macOS annotation editor and floating pin board on a synthetic geometry study sheet](docs/screenshots/macos-pin.png)

## Capability status

| Area | Status in `0.1.0-dev` | Details |
| --- | --- | --- |
| Headless Rust core, PNG writer, `CaptureArtifact 0.1` & CLI | Verified (source) | Safe Rust (`#![forbid(unsafe_code)]`), bounded memory ledger, JSON Schema, [stdlib Python reader](docs/protocol/consumer-guide.md) |
| macOS Intel (`x86_64`) host | Verified single-display synthetic preview (source) | Active-display capture, direct native-scale sRGB preview, copy/save PNG, **E** native editor (`1–4`, undo/redo, reopen, `Review Share…`), **P** / **⌘P** floating pins (12-pin / 192 MiB sub-budget, shared views, clipboard pin), explicit **C** / **⇧C** canonical HEX/RGB text clipboard (refused on `assumed_srgb`) |
| macOS Apple Silicon (`arm64`) | Build & headless harnesses on CI only (`NO-GO` GUI) | Native `mac_arm64` CI build/tests; physical GUI unverified |
| Windows 11 x64 / Linux | Unimplemented (`NO-GO`) | `T02w`–`T09c` (Windows) and `T14` (Linux) remain planned; `fs_windows` tests headless artifact/CLI only |
| Optional extensions & binaries | Excluded (`NO-GO`) | No scrolling capture, ZIP container, offline OCR, recording, HDR preservation, or signed installers |

## Build, permissions and privacy

- **Build & test from source**: Install Git, Python 3.11+ and rustup with the [pinned toolchain](rust-toolchain.toml). Run `bash scripts/check.sh` (or `pwsh -File scripts/check.ps1` on Windows) from the repository root, and `bash scripts/build_macos.sh --target x86_64-apple-darwin --run-tests` on Intel macOS (see [macOS host guide](hosts/macos/README.md) and [check commands](scripts/README.md)).
- **Permissions**: On macOS, SightParcel checks Screen Recording access only after an explicit user trigger (`⌃⌥S` or status menu) and never requests Accessibility, Input Monitoring, login items, or network access. Idle CPU and background polling stay at zero.
- **Limitations**: Live macOS capture currently narrows to the active unrotated display under the pointer; macOS 15 untagged `assumed_srgb` captures disclose the assumption and refuse exact **C** / **⇧C** color claims (`SP_COLOR`). See [benchmark observations](docs/development/benchmark.md) and [user-flow record](docs/development/user-flow.md).

## PNG vs. CaptureArtifact 0.1

1. Trigger capture explicitly, drag a region, then press **Return** to copy PNG or **⌘S** to save a new PNG without overwriting existing files. Press **Esc** before commit to cancel cleanly.
2. Press **E** to annotate (rectangle, line, arrow, pen), or **P** to pin the selection above normal windows (full-frame memory is released before editing or pinning).
3. Save an editable `.capart` copy (**⌘S** in the editor) only when you want to retain the immutable source selection and editable layers for later reopening; use **Review Share…** or `sightparcel-cli share` to verify flattened pixels before sharing. `CaptureArtifact 0.1` is an unfrozen development format ([protocol](docs/protocol/capture-artifact.md), [interoperability](docs/development/interoperability.md)).

```sh
cargo run --locked -p sightparcel-cli -- export-image input.capart visible.png
cargo run --locked -p sightparcel-cli -- share input.capart visible.capart
```

## Reference acknowledgment and license

SightParcel is an original [MIT-licensed](LICENSE) project ([notices](NOTICE.md)). External reference repositories (`MrTangLuyao/sniplite`, `hpcex/sniplite_mod`, `MMFoundation/OhMyShot`, `sw33tLie/macshot`) are kept strictly outside this repository as read-only behavioral and measurement references with zero copied or transplanted source code or assets; see [THIRD_PARTY.md](THIRD_PARTY.md) for the complete reference and Cargo dependency ledger.

## Project guide

- [R01 Preview Report](docs/release/preview-report.md) · [Platform Matrix](docs/platform-support.md) · [Decision 0011](docs/decisions/0011-preview-gates.md)
- [Product](docs/product.md) · [Architecture](docs/architecture.md) · [Roadmap](docs/roadmap.md)
- [Device Acceptance](docs/development/acceptance.md) · [Benchmarks](docs/development/benchmark.md) · [User Flow](docs/development/user-flow.md) · [Interoperability](docs/development/interoperability.md) · [CI Policy](docs/development/ci-policy.md)
- [macOS Host Guide](hosts/macos/README.md) · [Contributing](CONTRIBUTING.md) · [Workflow](WORKFLOW.md) · [Security](SECURITY.md)
- [Changelog](CHANGELOG.md) · [MIT License](LICENSE) · [Notices](NOTICE.md) · [Reference Sources](THIRD_PARTY.md)
