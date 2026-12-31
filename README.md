# SightParcel

**Capture what you see. Keep it reusable.** · [简体中文](docs/README.zh-CN.md)

SightParcel is a lightweight, local-first desktop capture tool in development. The first goal is to select a region on one display and paste the exact pixels into another application. Saving a PNG should be just as direct. On macOS, press **E** after selecting a region to draw rectangles, lines, arrows and pen strokes in the [native editor](hosts/macos/README.md#annotate), or press **P** (and **⌘P** in the editor, or **Pin from Clipboard** from the menu) to open [AppKit floating pins](hosts/macos/README.md#floating-pins) backed by the shared Rust renderer and pin board. Windows floating pins remain planned.

**Development · 0.1.0-dev**

This repository implements the headless Rust libraries (`sightparcel-core`, `sightparcel-artifact`), the explicit file CLI (`sightparcel-cli`), the `CaptureArtifact 0.1` schema checks and the single-display macOS host (`sightparcel-ffi` + AppKit). There is no packaged installer, signed release or public download yet. See the [platform matrix](docs/platform-support.md) for what has been verified.

The [display core](docs/decisions/0010-mixed-display-contract.md) combines synthetic frames at different scales and samples verified sRGB pixels, and the file tools understand composite sources. On macOS, [Decision 0010b](docs/decisions/0010b-macos-display.md) connects ABI 1.3 display mapping and explicit canonical **C** / **⇧C** (`#RRGGBB` / `rgb(r, g, b)`) text clipboard copying on verified or converted SDR frames while refusing exact color claims on untagged `assumed_srgb` captures and narrowing live capture to the active unrotated display until physical multi-monitor timing is verified. Windows interactive color picking and multi-display capture remain planned.

On macOS, the selection window can display the original sRGB frame directly at native scale. The [Intel comparison](docs/development/benchmark.md#macos-selection-preview) measures selection readiness and paste separately. Saved and copied images keep their original pixel dimensions.

## The intended workflow

1. Trigger capture explicitly, then select a region or cancel.
2. Copy the selection or save a new PNG. Everyday capture works locally, without an account.
3. Choose an editable copy only when you want to preserve the selection and annotation layers. Review flattened pixels before sharing.

Native hosts own permissions, windows and the clipboard. The [Rust core](crates/capture-core/src/lib.rs) handles pixel operations and bounded edit history. The design separates these from the optional [CaptureArtifact format](docs/architecture.md#captureartifact-01).

## Render a local file

Use `cargo run --locked -p sightparcel-cli -- export-image input.capart visible.png` to paint rectangles, lines, arrows and pen strokes into a fresh cropped PNG. Use `share input.capart visible.capart` to publish a verified flattened copy. An editable directory can retain hidden layers and uncropped pixels. See the [reader example](docs/protocol/consumer-guide.md).

## Check a checkout

Install Git, Python 3.11+ and rustup with the [pinned toolchain](rust-toolchain.toml). From the repository root, run either command for your system.

```sh
bash scripts/check.sh
```

```powershell
pwsh -File scripts/check.ps1
```

The Rust workspace tests cover the core pixel/session contract, ordinary PNG output, `CaptureArtifact 0.1` directories and `sightparcel-cli`. The Python suite exercises the merge policy, task contract, fixture generator and JSON Schema validator. [Check commands](scripts/README.md) include the separate dependency audit and `--bootstrap-schema`.

## Project guide

- [Product](docs/product.md) · [Architecture](docs/architecture.md) · [Decision record](docs/decisions/0001-project-boundaries.md)
- [Roadmap](docs/roadmap.md) · [Device acceptance](docs/development/acceptance.md) · [CI policy](docs/development/ci-policy.md)
- [Contributing](CONTRIBUTING.md) · [Issue and PR workflow](WORKFLOW.md) · [Security](SECURITY.md)
- [Changelog](CHANGELOG.md) · [MIT license](LICENSE) · [Notices](NOTICE.md) · [Reference sources](THIRD_PARTY.md)
