# SightParcel

**Capture what you see. Keep it reusable.** · [简体中文](docs/README.zh-CN.md)

SightParcel is a lightweight, local-first desktop capture tool in development. The first goal is to select a region on one display and paste the exact pixels into another application. Saving a PNG should be just as direct. An editable copy, annotations and floating pins come later.

**Development · 0.1.0-dev**

This repository implements the headless Rust libraries (`sightparcel-core`, `sightparcel-artifact`), the explicit file CLI (`sightparcel-cli`), the `CaptureArtifact 0.1` schema checks and the single-display macOS host (`sightparcel-ffi` + AppKit). There is no packaged installer, signed release or public download yet. See the [platform matrix](docs/platform-support.md) for what has been verified.

## The intended workflow

1. Trigger capture explicitly, then select a region or cancel.
2. Copy the selection or save a new PNG. Everyday capture works locally, without an account.
3. Choose an editable copy only when you want to preserve the selection and edit history. Review flattened pixels before sharing.

Windows and macOS will own permissions, windows and the clipboard. The [Rust core](crates/capture-core/src/lib.rs) will handle bounded pixel operations and edit state. The design separates these from the optional [CaptureArtifact format](docs/architecture.md#captureartifact-01).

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
