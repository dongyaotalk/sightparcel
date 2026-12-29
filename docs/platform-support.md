# Platform support

**Development only.** The [macOS host](../hosts/macos/README.md) implements one-display selection with a shared Rust PNG writer. See the [first-device record](development/macos-first-capture.md) for the current gate. No distribution build is available.

| Target | Intended path | Build evidence for host | Device evidence | Next gate |
| --- | --- | --- | --- | --- |
| macOS Intel | ScreenCaptureKit, AppKit and Rust FFI | Local x86_64 build and three native harnesses | Permission checks only | T02m device gate |
| macOS Apple Silicon | Same interface, separate architecture | CI only, see PR jobs | Unverified | T06 device evidence |
| Windows 11 x64 | DXGI, Win32 and per-monitor DPI awareness v2 | None | Unverified | T02w |
| Linux | Desktop portal with explicit selection | None | Unverified | T14 if needed |

Ordinary PNG output has Windows and Mac library tests. Editable directories, CLI, annotations, pins, color sampling, multi-display capture, scrolling, ZIP, OCR and recording are all unimplemented. No format reader or writer is certified. Record unsupported filesystem operations and their rejection tests as capabilities are introduced.

Keep cross-builds, native harnesses, live capture and external readback in separate columns. For device claims record hardware, OS, architecture, density, permissions, lighting/color mode and topology. Distinguish static and changing content. See [acceptance](development/acceptance.md).

## Evidence by device

The [T01 baseline](development/baseline.md) verifies only tools and provenance. Each N/A below means the host or trial does not yet exist. Unverified means the required physical behavior remains unknown.

| Configuration | Known tool evidence | Cross-build | Native host and harness | Live capture | External paste and saved PNG | Next device check |
| --- | --- | --- | --- | --- | --- | --- |
| macOS 15.8.5 Intel x86_64, 8 GiB | Xcode 26.3, SDK 26.2, Swift 6.2.4, Rust 1.100.1 | N/A | Rust, C, Swift passed | Unverified | Unverified | T02m single-screen run |
| Windows 11 x64 | No local device evidence | N/A | N/A | Unverified | Unverified | T02w per-monitor DPI, PNG and CF_DIBV5, partial transfer |
| macOS Apple Silicon arm64 | No native evidence | N/A | N/A | Unverified | Unverified | T06 separate build, native harness and device record before support |
| Linux portal | Deferred | N/A | N/A | Unverified | Unverified | T14 if approved |

Record independent 1080p and 4K rows, each split by scale, color mode, cold/warm and static/dynamic conditions when actual results exist. A runner generating fixtures provides no GUI evidence. A passing Intel result cannot establish ARM behavior.
