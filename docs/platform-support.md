# Platform support

**Development only.** No desktop host is available. The initial library can be compiled and checked. It has no capture implementation.

| Target | Intended path | Build evidence for host | Device evidence | Next gate |
| --- | --- | --- | --- | --- |
| macOS Intel | ScreenCaptureKit, AppKit and Rust FFI | None | Unverified | T02m |
| macOS Apple Silicon | Same interface, separate architecture | None | Unverified | T06 build, native test separately |
| Windows 11 x64 | DXGI, Win32 and per-monitor DPI awareness v2 | None | Unverified | T02w |
| Linux | Desktop portal with explicit selection | None | Unverified | T14 if needed |

PNG output, editable directories, CLI, annotations, pins, color sampling, multi-display capture, scrolling, ZIP, OCR and recording are all unimplemented. No format reader or writer is certified. Record unsupported filesystem operations and their rejection tests as capabilities are introduced.

Keep cross-builds, native harnesses, live capture and external readback in separate columns. For device claims record hardware, OS, architecture, density, permissions, lighting/color mode and topology. Distinguish static and changing content. See [acceptance](development/acceptance.md).

## Evidence by device

The [T01 baseline](development/baseline.md) verifies only tools and provenance. Each N/A below means the host or trial does not yet exist. Unverified means the required physical behavior remains unknown.

| Configuration | Known tool evidence | Cross-build | Native host and harness | Live capture | External paste and saved PNG | Next device check |
| --- | --- | --- | --- | --- | --- | --- |
| macOS 15.8.5 Intel x86_64, 8 GiB | Local headless skeleton and synthetic tools | N/A | N/A | Unverified | Unverified | T02m single display, permission, cancellation and frame release |
| Windows 11 x64 | No local device evidence | N/A | N/A | Unverified | Unverified | T02w per-monitor DPI, PNG and CF_DIBV5, partial transfer |
| macOS Apple Silicon arm64 | No native evidence | N/A | N/A | Unverified | Unverified | T06 separate build, native harness and device record before support |
| Linux portal | Deferred | N/A | N/A | Unverified | Unverified | T14 if approved |

Record independent 1080p and 4K rows, each split by scale, color mode, cold/warm and static/dynamic conditions when actual results exist. A runner generating fixtures provides no GUI evidence. A passing Intel result cannot establish ARM behavior.
