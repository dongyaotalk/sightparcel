# SightParcel

**Capture what you see. Keep it reusable.** · [简体中文](docs/README.zh-CN.md)

SightParcel is a lightweight, local-first desktop capture tool in development, combining a safe Rust pixel/artifact core with native desktop hosts. Everyday capture copies or saves exact PNG pixels locally with no account, cloud sync, or background screen polling.

**Phase A Source Candidate · 0.1.0-preview.1 · [R03 Approved Version Report](docs/release/approved-version.md)**

> **Release scope (Phase A — source only):** `0.1.0-preview.1` ([R03 Phase A report](docs/release/approved-version.md), [Decision 0019](docs/decisions/0019-approved-version.md)) builds on the [R01 developer preview](docs/release/preview-report.md) ([Decision 0011](docs/decisions/0011-preview-gates.md)) as an approved **macOS Intel (`x86_64`) single-platform and headless Rust/CLI source version only** (`GO` for headless Rust/CLI and macOS Intel source checkouts; `NO-GO` for full multi-platform release, signed/packaged binaries, physical Apple Silicon GUI, Windows, and Linux). No git tag, signed download, installer, or public GitHub Release is published in Phase A. See the [platform matrix](docs/platform-support.md).

## Scrolling capture and selection controls on the development branch

On the post-Phase-A development branch, the macOS selection overlay also adds [adjustable 8-handle resizing, zero-drift interior drag, circular top-right and double-click quick Pin, a `15 × 15` local pixel magnifier, a read-only `px`/`pt` dimension pill, `1 px` / `Shift` `10 px` arrow nudges, `R` last-selection restore, outside-first/draggable toolbar placement, and inline scroll precheck](docs/decisions/0013-macos-selection-controls.md).

After selecting a region, press **S** or choose **Scroll**. If there is not enough free space for the scroll controls, the frozen overlay stays open so you can shrink the box and press **S** again without re-capturing. Click the document and scroll down slowly. The external control bar shows a bounded vertical thumbnail strip with the current viewport band, cumulative height, segment count and adjacent-overlap hint, and switches to a compact layout when only narrower outside space fits. Choose **Complete…** to stop sampling, validate the last frame and inspect a bounded review preview before explicitly choosing **Copy**, **Save PNG…**, **Save .capart…**, **Edit**, **Pin** or **Cancel Scroll**; nothing is written or copied while review is open. The direct **Copy**, **Save PNG…**, **Save .capart…**, **Edit** and **Pin** buttons remain fast exits. **取消长截图** cancels and discards unsaved stitched content. When a capture splits, save the numbered parts separately, with adjacent-overlap hints and saved/unsaved ranges on partial success; each part starts with a full viewport and may overlap the previous part.

The scrolling capture extension follows the Phase A snapshot and supports one static document on one display. Repeated patterns, animated overlaps, upward movement or a large jump can stop the capture without output. [Intel verification](docs/development/acceptance.md#t10-macos-scrolling-capture) covers a synthetic window. The post-Phase-A [UX01 selection controls](docs/development/acceptance.md#ux01-macos-selection-controls-quick-pin-and-scroll-precheck), [UX02 menu, adaptive toolbar and accessibility](docs/development/acceptance.md#ux02-macos-status-menu-adaptive-toolbar-localization-and-accessibility) and [UX03 inline annotation and continuous capture](docs/development/acceptance.md#ux03-macos-inline-annotation-and-continuous-capture) and [UX04 annotation tools](docs/development/acceptance.md#ux04-macos-annotation-tools) have separate synthetic fixture readbacks.

UX02 organizes the existing status menu and selection actions with native AppKit controls, adapts the toolbar to available space, and localizes the interface to Simplified Chinese or English. It keeps the existing capture and output contracts and leaves inline annotation for a later task. See [Decision 0014](docs/decisions/0014-macos-capture-toolbar.md).

UX03 adds rectangle, line, arrow and pen annotation directly inside the selection with object selection, move, endpoint and corner adjustment, Delete, Undo/Redo and continuous capture. The first stroke releases the full-screen frame while keeping the crop fixed; copy and save reuse the Rust renderer, and failures retain objects for retry. See [Decision 0015](docs/decisions/0015-macos-inline-annotation.md).

UX04 adds text, ellipse, step numbers, mosaic and highlighter in both the inline overlay and full editor. Text supports Chinese input, double-click re-editing and system-font fallback that refuses missing glyphs; stored coverage masks (`annotations-2` `mask` resources, internal ABI 1.6) keep reopen, CLI and shared pixels identical while staying budgeted and integrity-checked. Step numbers are limited to `1..=999` and reject overflow without wrapping. Mosaic is a visual obfuscation tool, not reliable redaction. See [Decision 0016](docs/decisions/0016-macos-annotation-tools.md). The [UX04.1 interaction fixes](docs/development/acceptance.md#ux041-macos-annotation-interaction-fixes) revoke queued output on failed or cancelled edits, initialize text and step fields by object type, share one ANSI `1`–`9` key table across both canvases, keep the step tool hit-before-place with a visible next-number preview, unify editor selection and separate commit success from repaint failure. The [UX04.2 rendering and mask fixes](docs/development/acceptance.md#ux042-macos-annotation-render-mask-consistency) make mosaic premultiplied layer-alpha averaging crop-consistent, validate canonical white/alpha mask pixels on decoded readback and CLI paths, allow size-matching text layers to share a mask, reclaim unreachable masks across history eviction/branching/failure/reopen, and verify five-tool pixel parity and flattened-share privacy.

UX06 adds the scroll-review completion flow: a bounded vertical thumbnail strip with current-viewport band, cumulative height, part count and adjacent-overlap hints; a compact control layout when regular width does not fit outside the selection; and an explicit **Complete…** review state that stops sampling, validates the final frame, retains only a bounded preview without writing files or the clipboard, and waits for an explicit output or cancel while preserving fast direct exits and numbered multi-part output. See [Decision 0018](docs/decisions/0018-macos-scroll-review.md) and [UX06 verification](docs/development/acceptance.md#ux06-macos-scroll-review-and-completion).

UX05 adds one native preferences window (language, appearance, opt-in launch at login, completion feedback, configurable capture/clipboard-pin/toggle-pin shortcuts, magnifier/selection/tool memory and per-tool defaults, preferred save directory and filename rule, explicit clipboard text/image pins with a bounded session candidate list, and window candidate framing with manual fallback). It keeps CaptureArtifact 0.1, ABI 1.6, dependencies, fonts and permissions unchanged; tests use isolated in-memory preferences and login-item doubles and never modify personal preferences, login items or system permissions. See [Decision 0017](docs/decisions/0017-macos-preferences-pins-window.md) and [UX05 verification](docs/development/acceptance.md#ux05-macos-preferences-pins-and-window-candidates).

## Synthetic macOS preview

Rendered strictly from SightParcel's real macOS AppKit views and Rust PNG encoder over an original synthetic geometry sheet (zero live desktop pixels; see [screenshot provenance](docs/screenshots/README.md)):

![SightParcel macOS region selection overlay on a synthetic geometry study sheet](docs/screenshots/macos-capture.png)

![SightParcel macOS annotation editor and floating pin board on a synthetic geometry study sheet](docs/screenshots/macos-pin.png)

## Phase A capability status

| Area | Status in `0.1.0-preview.1` | Details |
| --- | --- | --- |
| Headless Rust core, PNG writer, `CaptureArtifact 0.1` & CLI | Verified (source) | Safe Rust (`#![forbid(unsafe_code)]`), bounded memory ledger, JSON Schema, [stdlib Python reader](docs/protocol/consumer-guide.md) |
| macOS Intel (`x86_64`) host | Verified single-display synthetic preview (source) | Active-display capture, direct native-scale sRGB preview, copy/save PNG, **E** native editor (`1–4`, undo/redo, reopen, `Review Share…`), **P** / **⌘P** floating pins (12-pin / 192 MiB sub-budget, shared views, clipboard pin), explicit **C** / **⇧C** canonical HEX/RGB text clipboard (refused on `assumed_srgb`) |
| macOS Apple Silicon (`arm64`) | Build & headless harnesses on CI only (`NO-GO` GUI) | Native `mac_arm64` CI build/tests; physical GUI unverified |
| Windows 11 x64 / Linux | Unimplemented (`NO-GO`) | `T02w`–`T09c` (Windows) and `T14` (Linux) remain planned; `fs_windows` tests headless artifact/CLI only |
| Optional extensions & binaries | Excluded (`NO-GO`) | No scrolling capture, ZIP container, offline OCR, recording, HDR preservation, or signed installers |

## Build, permissions and privacy

- **Build & test from source**: Install Git, Python 3.11+ and rustup with the [pinned toolchain](rust-toolchain.toml). Run `bash scripts/check.sh` (or `pwsh -File scripts/check.ps1` on Windows) from the repository root, and `bash scripts/build_macos.sh --target x86_64-apple-darwin --run-tests` on Intel macOS (see [macOS host guide](hosts/macos/README.md) and [check commands](scripts/README.md)).
- **Permissions**: On macOS, SightParcel checks Screen Recording access only after an explicit user trigger (`⌃⌥S` or status menu) and never requests Accessibility, Input Monitoring or network access. A login item is registered only when the user explicitly enables **Launch SightParcel at login** in Preferences; it is off by default. Idle CPU, background polling and clipboard polling stay at zero.
- **Limitations**: Live macOS capture currently narrows to the active unrotated display under the pointer; macOS 15 untagged `assumed_srgb` captures disclose the assumption and refuse exact **C** / **⇧C** color claims (`SP_COLOR`). See [benchmark observations](docs/development/benchmark.md) and [user-flow record](docs/development/user-flow.md).

## PNG vs. CaptureArtifact 0.1

1. Trigger capture explicitly, drag a region, then press **Return** to copy PNG or **⌘S** to save a new PNG without overwriting existing files. Press **Esc** before commit to cancel cleanly.
2. Press **E** to annotate (rectangle, line, arrow, pen, ellipse, mosaic, text, step, highlighter), or **P** to pin the selection above normal windows (full-frame memory is released before editing or pinning).
3. Save an editable `.capart` copy (**⌘S** in the editor) only when you want to retain the immutable source selection and editable layers for later reopening; use **Review Share…** or `sightparcel-cli share` to verify flattened pixels before sharing. `CaptureArtifact 0.1` is an unfrozen development format ([protocol](docs/protocol/capture-artifact.md), [interoperability](docs/development/interoperability.md)).

```sh
cargo run --locked -p sightparcel-cli -- export-image input.capart visible.png
cargo run --locked -p sightparcel-cli -- share input.capart visible.capart
```

## Reference acknowledgment and license

SightParcel is an original [MIT-licensed](LICENSE) project ([notices](NOTICE.md)). External reference repositories (`MrTangLuyao/sniplite`, `hpcex/sniplite_mod`, `MMFoundation/OhMyShot`, `sw33tLie/macshot`) are kept strictly outside this repository as read-only behavioral and measurement references with zero copied or transplanted source code or assets; see [THIRD_PARTY.md](THIRD_PARTY.md) for the complete reference and Cargo dependency ledger.

## Project guide

- [R03 Approved Version (Phase A)](docs/release/approved-version.md) · [Decision 0019](docs/decisions/0019-approved-version.md) · [R01 Preview Report](docs/release/preview-report.md) · [Decision 0011](docs/decisions/0011-preview-gates.md) · [Platform Matrix](docs/platform-support.md)
- [Product](docs/product.md) · [Architecture](docs/architecture.md) · [Roadmap](docs/roadmap.md)
- [Device Acceptance](docs/development/acceptance.md) · [Benchmarks](docs/development/benchmark.md) · [User Flow](docs/development/user-flow.md) · [Interoperability](docs/development/interoperability.md) · [CI Policy](docs/development/ci-policy.md)
- [macOS Host Guide](hosts/macos/README.md) · [Contributing](CONTRIBUTING.md) · [Workflow](WORKFLOW.md) · [Security](SECURITY.md)
- [Changelog](CHANGELOG.md) · [MIT License](LICENSE) · [Notices](NOTICE.md) · [Reference Sources](THIRD_PARTY.md)
