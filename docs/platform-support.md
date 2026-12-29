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
