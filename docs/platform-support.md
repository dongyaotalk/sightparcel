# Platform support

**Development only.** The [macOS host](../hosts/macos/README.md) implements one-display selection, [native annotation controls](decisions/0008b-macos-edit.md) and [AppKit floating pins](decisions/0009b-macos-pin.md) with the shared Rust PNG writer. See the [first-device record](development/macos-first-capture.md) for the current gate. No distribution build is available.

| Target | Intended path | Build evidence for host | Device evidence | Next gate |
| --- | --- | --- | --- | --- |
| macOS Intel | ScreenCaptureKit, AppKit and Rust FFI | Local x86_64 build and three native harnesses | [T06 Intel, scaled 4K panel](development/macos-first-capture.md#t06-intel-regression) cold and warm paste, saves and 100 operations. [T07b native editing, reopen and share](development/acceptance.md#t07b-macos-editor). [T08b floating pins, shared views and re-edit](development/acceptance.md#t08b-macos-floating-pins) | Standard resolutions, Spaces and multi-display checks |
| macOS Apple Silicon | Same interface, separate architecture | Native CI only, see daily checks | Unverified | Separate Apple Silicon device evidence |
| Windows 11 x64 | DXGI, Win32 and per-monitor DPI awareness v2 | None | Unverified | T02w |
| Linux | Desktop portal with explicit selection | None | Unverified | T14 if needed |

Ordinary PNG output has Windows and Mac library tests. `sightparcel-artifact` (default `directory` feature) and `sightparcel-cli` add CaptureArtifact 0.1 `.capart` directory publication, root-handle no-follow validation, derivation checks, JSON Schema verification and explicit file import, export and verified share output, while `--no-default-features` stays PNG-only when used in isolation. The [file renderer](decisions/0008-editable-annotations.md) supports rectangle, line, arrow and pen annotations. macOS floating pins (`NSPanel` at `NSFloatingWindowLevel` with `.canJoinAllSpaces` and `.fullScreenAuxiliary`) remain subject to macOS WindowServer limits for exclusive full-screen spaces, Mission Control and OS modal prompts. [Synthetic display tests](development/acceptance.md#t09a-display-geometry-timing-and-color) cover core mapping, timing policy and exact sampling. File tools can validate, export and share a composite. Windows editing controls, Windows pins, interactive color picking, native multi-display capture, scrolling, ZIP, OCR and recording remain unimplemented. No format reader or writer is frozen for external compatibility. Record unsupported filesystem operations and their rejection tests as capabilities are introduced.

Keep cross-builds, native harnesses, live capture and external readback in separate columns. For device claims record hardware, OS, architecture, density, permissions, lighting/color mode and topology. Distinguish static and changing content. See [acceptance](development/acceptance.md).

## Evidence by device

The [T01 baseline](development/baseline.md) verifies only tools and provenance. Each N/A below means the host or trial does not yet exist. Unverified means the required physical behavior remains unknown.

| Configuration | Known tool evidence | Cross-build | Native host and harness | Live capture | External paste and saved PNG | Next device check |
| --- | --- | --- | --- | --- | --- | --- |
| macOS 15.8.5 Intel x86_64, 8 GiB | Xcode 26.3, SDK 26.2, Swift 6.2.4, Rust 1.100.1 | N/A | Rust, C, Swift passed | 4K panel, 2560 × 1440 points at 2×, 5120 × 2880 captured pixels, one synthetic window, assumed sRGB | T06 120/120 cold and warm menu pastes, 60/60 dedicated saves. T07b edited PNG matched share and external pasteboard bytes. T08b floating pin, shared duplicate, re-edit update, external paste and clipboard pin matched `pin-fixture.png` byte for byte | Validate standard resolutions, Spaces/full-screen and manual picker |
| Windows 11 x64 | No local device evidence | N/A | N/A | Unverified | Unverified | T02w per-monitor DPI, PNG and CF_DIBV5, partial transfer |
| macOS Apple Silicon arm64 | GitHub macos-15, [earlier T02m run](https://github.com/dongyaotalk/sightparcel/actions/runs/52649644305/job/162931614009) | N/A | Native Rust, C, Swift on CI, no device claim | Unverified | Unverified | T06 separate device record before support |
| Linux portal | Deferred | N/A | N/A | Unverified | Unverified | T14 if approved |

Record independent rows for 1920 × 1080 and 3840 × 2160 capture frames, each split by scale, color mode, cold/warm and static/dynamic conditions when actual results exist. A runner generating fixtures provides no GUI evidence. A passing Intel result cannot establish ARM behavior.
