# Decision 0010b: macOS display mapping, frame timing and explicit color clipboard

**Status:** Accepted for T09b development · **Date:** 2026-12-31

## Context

[Decision 0010](0010-mixed-display-contract.md) established `sightparcel-core`'s headless display geometry, monotonic frame timing evidence, color confidence classification and canonical sRGB sampling contract, plus `composite-1` directory support in `sightparcel-artifact`. T09b integrates that unmodified core contract into `crates/capture-ffi` and the AppKit/ScreenCaptureKit macOS host while preserving [Decision 0003m](0003m-macos-first-capture.md), [Decision 0007](0007-macos-native-ffi.md), [Decision 0008b](0008b-macos-edit.md) and [Decision 0009b](0009b-macos-pin.md).

## Decision

### Internal C ABI 1.3 and zero-leak frame composition

Bump `CAPTURE_MINOR` from `2` to `3` (`capture_api_version() == 65539`) while preserving compatibility with 1.0/1.1/1.2 descriptors and without modifying `crates/capture-core` or `crates/capture-artifact`. Add three status codes (`SP_COLOR = 15`, `SP_RESAMPLE = 16`, `SP_TIMING = 17`), four fixed-layout POD structs (`CaptureDisplay` 40 bytes, `CaptureFrameMeta` 88 bytes, `CaptureComposeOp` 64 bytes, `CaptureComposeInfo` 40 bytes, all 8-byte aligned), and five owner-thread functions:

- `capture_display_stage_frame` and `capture_display_clear_frames` stage or clear bounded RGBA8 display frames tied to the active `CaptureToken`.
- `capture_display_compose` always consumes and drops all staged display frames on both success and failure, delegates geometry, rotation, nearest-neighbor opt-in (`SP_RESAMPLE`), color confidence (`SP_COLOR`) and frame timing policy (`SP_TIMING`) directly to `sightparcel_core::display::Plan::new` and `Plan::compose`, and links cross-thread `CaptureToken` cancellation to `Plan::compose`'s per-row cancellation check.
- `capture_save_composite_new` publishes 2..=32 segment selections as `composite-1` `.capart` directories via `ArtifactSpec::Composite` (reopenable through `capture_editor_load` without leaking device IDs, absolute desktop origins or timestamps).
- `capture_sample_color` delegates to `sightparcel_core::display::sample_exact`, returning canonical `#RRGGBB` (`SP_SAMPLE_HEX`) or `rgb(r, g, b)` (`SP_SAMPLE_RGB`) only for opaque (`alpha == 255`), `VerifiedSrgb` or `ConvertedToSrgb` pixels, refusing `AssumedSrgb`, `Unknown` or translucent/gap pixels with `SP_COLOR`, and optionally arming `Mode::ClipboardReady` (`arm_clipboard = 1`) for single-use text clipboard publication.

### AppKit display topology normalization and honest single-display narrowing

- `DesktopLayout.normalize` converts AppKit's bottom-left `NSScreen.frame` rectangles into signed top-left integral logical rectangles anchored to `screens[0].maxY`, validates reduced rational `DisplayScale` ratios against upright backing dimensions and quarter-turn rotations (`0°/90°/180°/270°`), and rejects non-integral screen frames or mismatched axis scales.
- `AppDelegate` captures a full `DisplayTopology` snapshot at trigger time and rechecks `DisplayTopology.current() == topology` before confirmation and publication; any hotplug, resolution, arrangement, scale or rotation change on any connected display bumps `epoch`, cancels the live ticket and drops all `Frozen` frames. `PinPanel` observes `NSWindow.didChangeBackingPropertiesNotification` to update its point frame if dragged across screens with different backing scales.
- `SCScreenshotManager.captureImage` returns a `CGImage` without a `CMSampleBuffer` presentation timestamp or multi-display static-frame guarantee. Accordingly, `ScreenCapture.freeze` records the monotonic `[startUs, endUs]` acquisition interval around each call and honestly sets `updateKind = .unknown` and `stampKind = .none` (`stampUs = 0`). Presentation timestamps are never fabricated.
- Because `SCScreenshotManager` alone cannot prove synchronized cross-display presentation, unverified multi-display joins fail closed with `SP_TIMING`, and live interactive capture narrows to the active unrotated display containing the pointer (`activeSingleDisplay(at:)`). Multi-display seam/gap/mixed-DPI composition, rotated rasters (`90°/180°/270°`), moving numbered color strips and single-display fallback are verified end-to-end through the native FFI 1.3 C/Swift bridge on synthetic frames; physical multi-monitor and rotated-panel support remains unclaimed until verified on multi-monitor hardware.

### Color confidence and isolated text vs. image clipboards

- `Frozen` classifies source profiles strictly: tagged `sRGB` / matching `sRGB-ICC` -> `DisplayColor.verifiedSrgb`; convertible SDR (`DisplayP3`, 8-bit `extendedSRGB`, convertible `SDR-ICC`) -> `DisplayColor.convertedToSrgb` via `CGContext`; macOS 15 untagged SDR `DeviceRGB` matching an explicit SDR sRGB `SCStreamConfiguration` -> `DisplayColor.assumedSrgb`; HDR (`ITU-R 2100`), unbounded float or unknown profiles are rejected (`ScreenError.color`) and never tagged `verifiedSrgb`.
- On the frozen overlay, pressing **`C`** or **`⇧C`** (or clicking **Copy HEX** / **Copy RGB** when color is verified/converted) samples the hovered or selection top-left pixel in Rust core and publishes exclusively `NSPasteboard.PasteboardType.string` via `Clipboard.publishText` under the single-winner `capture_clipboard_begin_commit` / `capture_clipboard_finish` transition.
- Image copy (`Clipboard.publish`) writes exclusively `NSPasteboard.PasteboardType.png`. Neither path pollutes the other, and SightParcel never polls `NSPasteboard` in the background. On `assumed_srgb` frames (including macOS 15 untagged `SCScreenshotManager` frames), exact HEX/RGB sampling is disclosed as unavailable in the overlay banner and refused with `SP_COLOR` without modifying the pasteboard.

## Consequences

- `sightparcel-core` and `crates/capture-artifact` remain untouched; all macOS `NSScreen`/`ScreenCaptureKit`/`NSPasteboard` boundaries stay isolated in `crates/capture-ffi` and `hosts/macos`.
- Physical multi-monitor synchronization (requiring verified per-display presentation timestamps on physical dual-display hardware), physical rotated displays, Apple Silicon physical device checks and Windows Win32 display/color integration (`T09c`) remain separate verification gates.
