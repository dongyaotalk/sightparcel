# Decision 0009b: macOS floating pins and internal ABI 1.2

**Status:** Accepted for T08b development · **Date:** 2026-12-31

## Context

[Decision 0009](0009-pin-ownership.md) introduced `sightparcel-core`'s headless `PinBoard`, shared immutable `Arc<PinSource>` ownership, signed source coordinates, and a 12-pin / 192 MiB deduplicated raw CPU sub-budget inside the 384 MiB global ledger. T08b binds that unmodified core model to macOS AppKit floating windows over a checked internal C ABI while preserving [Decision 0003m](0003m-macos-first-capture.md), [Decision 0007](0007-macos-native-ffi.md) and [Decision 0008b](0008b-macos-edit.md).

## Decision

### Internal C ABI 1.2 and worker-thread ownership

Bump `CAPTURE_MINOR` from `1` to `2` (`capture_api_version() == 65538`) without changing `crates/capture-core`. Add two fixed-layout structs and eleven C functions to `crates/capture-ffi/include/capture_ffi.h`:

- `CapturePinInfo` (88 bytes, 8-byte aligned) returns immutable source metadata (`pin_id`, `source_id`, `width`, `height`, `rgba_len`, `assumed_srgb`) and current view state (`origin_x`, `origin_y`, `pan_x`, `pan_y`, `viewport_w`, `viewport_h`, `zoom_bp`, `opacity`, `visible`).
- `CapturePinViewOp` (48 bytes, 8-byte aligned) validates `abi_major`, `abi_minor` and `struct_size` before applying `SP_PIN_MOVE`, `SP_PIN_STEP_ZOOM`, `SP_PIN_SET_ZOOM`, `SP_PIN_RESIZE_FIT`, `SP_PIN_PAN`, `SP_PIN_OPACITY`, `SP_PIN_VISIBLE`, `SP_PIN_RESET` or `SP_PIN_VIEWPORT`.
- `PinBoard` lives inside `Session` on the dedicated `CaptureWorker` OS thread. No pin handle or pixel slice crosses threads outside checked copies (`capture_pin_copy_rgba`) or one-shot PNG staging (`capture_pin_prepare_png`).
- `capture_session_close` closes all live pins and drops their `Budget` reservations immediately on shutdown. SightParcel keeps no disk recall history or background pin persistence across restarts.

### Floating window behavior and macOS Spaces limits

Each pin is an AppKit `NSPanel` (`PinPanel`) configured with `[.borderless, .nonactivatingPanel]`, `isFloatingPanel = true`, `level = .floating` (`NSFloatingWindowLevel`), `hidesOnDeactivate = false`, `colorSpace = .sRGB`, and `collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]`.

- Using `.floating` keeps pins above ordinary application windows while remaining strictly below SightParcel's own `.screenSaver` capture overlay, save/open sheets and macOS security or permission prompts.
- macOS WindowServer enforces system limits that SightParcel does not attempt to bypass: pins cannot float over exclusive non-auxiliary full-screen spaces that reject auxiliary panels, Mission Control or Stage Manager transitions follow OS window-management rules, and secure-input or OS modal sheets take precedence over `.floating`.
- Reopening a pin in `EditorWindow` (`Re-edit…`) calls `capture_pin_reedit` on the worker thread and restores original unscaled source coordinates with a fresh empty undo stack. Clicking **Update Pin** (`⌘P`) calls `capture_pin_from_editor` with `replace_pin_id`, replacing the pin's image in place at `12/12` slots while preserving its desktop view position and opacity.

### Frame release and dual-budget accounting

- Before `PinManager.createFromIngest` opens a pin from a capture selection, `AppDelegate` detaches the overlay, drops `Frozen` (and its full-display `CGImage` / `CGDataProvider`), compacts only the selected pixels, and ingests them on the worker thread.
- In Swift, `SharedPinImage` wraps one budget-leased `allocatedBytes` RGBA buffer in a `CGImage` backed by `CGDataProvider` inside a local `autoreleasepool`. `PinManager` indexes live images in a weak cache (`source_id -> WeakPinImage`), so sibling duplicate views share both one Rust `Arc<PinSource>` and one Swift `SharedPinImage` with zero extra pixel bytes.
- Six independent visible 4K pins hold `199,065,600` bytes of canonical Rust sources and the same number of Swift display bytes. The sources count against the `192 MiB` deduplicated limit. Both sets of pixels count against the shared `384 MiB` limit, for a total of `398,131,200` bytes (`379.69 MiB`).
- Before creating or replacing an editor pin, the worker checks the preview version, dimensions and bytes, then prepares the display image from the existing immutable preview buffer. A failed preparation leaves the old pin intact. For new selection and clipboard pins, a display failure closes the newly allocated pin before the worker reports the error. Show and duplicate operations prepare the image before changing the board.
- Hiding a panel (`SP_PIN_VISIBLE = 0`, `Hide Pin`, or `Hide All Pins`) orders the panel out, clears `viewContent.shared`, `viewContent.layer?.contents` and `sharedImage`, and flushes `CATransaction` inside an `autoreleasepool`, so the display buffer can be released once the last visible sibling and any editor preview let go of it. Rust retains the source for show and re-edit. Closing the last view of an independent 4K source returns `33,177,600` bytes to the source budget.

### Interaction and explicit clipboard pin

- Users can press **P** on the selection overlay, click **Pin** / **Update Pin** (**⌘P**) in the editor, or trigger **Pin from Clipboard** from the status menu.
- **Pin from Clipboard** runs only on explicit user action; SightParcel never polls `NSPasteboard`. It validates bounded 8-bit SDR profiles (`Frozen.sourceProfile`), normalizes straight sRGB under a checked `Lease`, and applies the core's `< 5%` initial-fit floor if larger than 85% of the visible screen frame.
- Each pin supports dragging, corner fit-resize, wheel zoom (`1:1` snap on wheel steps) and trackpad pinch, `Shift` + wheel pan, `Option` or `Control` + wheel opacity (`16..=255`), context menu and keyboard shortcuts (`⌘C`, `⌘S`, `⌘D`, `⌘W`, `E`, `H`, `0`, `+`/`-`, `[`/`]`, `Esc`), and menu-selectable double-click behavior (**Close Pin** default, **Re-edit…**, or **Reset 1:1**; `Shift` + double-click always resets `1:1`).
- Copying (`⌘C`) or saving (`⌘S`) a pin always exports the canonical unscaled source pixels at original resolution, unaffected by view zoom, pan or window opacity, and never overwrites an existing file.

### Read-only behavioral reference boundary

The external reference checkouts `MrTangLuyao/sniplite` (`7f5091422ee90d7b1c79917d38185f585f0d0da8`) and `hpcex/sniplite_mod` (`64bf47cfba0622dbdeba69a55104c01ac7aeb5ee`) were inspected strictly as read-only behavioral references outside the repository (confirming interaction conventions such as wheel zoom, opacity adjustment, double-click options and non-polling clipboard pin). Zero source code, shaders, scripts or assets were imported.

## Consequences

- `sightparcel-core` stays untouched and platform-neutral; all macOS windowing, Spaces behavior and `CGDataProvider` lifetime rules stay isolated in `crates/capture-ffi` and `hosts/macos`.
- Multi-display seams, display-profile color sampling and Windows Win32 floating pins remain separate tasks (`T09a/T09b` and `T08c`).
