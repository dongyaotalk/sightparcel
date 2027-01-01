# SightParcel for macOS

This is a development build for one unrotated SDR display. See [device evidence](../../docs/development/macos-first-capture.md) and the [R01 single-platform source preview report](../../docs/release/preview-report.md) before assuming support. No login item, background capture, system key monitor or network service is installed.

## Build and test

Use the pinned Rust toolchain, the requested Rust standard library and an Xcode installation with a macOS SDK that provides ScreenCaptureKit. Run from the repository root. Choose the target matching the Mac for native tests.

```sh
bash scripts/build_macos.sh --target x86_64-apple-darwin --run-tests
bash scripts/build_macos.sh --target aarch64-apple-darwin --run-tests
```

For a cross-build omit `--run-tests`. Running an incompatible slice, unimplemented OCR or recording features, duplicate targets and unknown options is rejected. The script uses one job, macOS 14 deployment, the workspace version, the explicit Rust static library and its reported native link flags. The default numeric build number is 1. Set `SIGHTPARCEL_BUILD_NUMBER` to an integer from 1 through 9999 to override it.

Products are under `target/macos/<rust-target>/`. Native tests link the C and Swift harnesses separately. The default test command never requests screen access. The build script performs no explicit signing, authorization or TCC changes. A new ad hoc signature can require renewed user consent. No package is signed for distribution or notarized.

## Use

1. Open `SightParcel.app` from the target directory. Select **Capture Selection** from the viewfinder menu or press **Control–Option–S**. If the shortcut is unavailable, use the menu.
2. On the first request, review the explanation and the macOS prompt. Screen Recording access can be granted or removed in System Settings under Privacy & Security. Reopen the app if macOS requests it. Accessibility and Input Monitoring are unnecessary.
3. Drag over the frozen image to create a selection. Before confirming, a local `15 × 15` pixel magnifier shows integer `(x, y)` coordinates (and `#RRGGBB` only when the frame is verified or converted sRGB, never on `assumed_srgb`). Drag any of the 4 L-shaped corners or 4 mid-edge handles to resize (including reverse-drag flipping), drag inside the selection to reposition without dimension drift, single-click inside to keep the selection, or nudge with **Arrow** (`1 px`) and **Shift–Arrow** (`10 px`). Press **R** to restore the previous confirmed selection on the same display topology. The top-left read-only pill shows exact backing pixels (and logical points on scaled displays, e.g. `434 × 296 px · 217 × 148 pt`). The crop preserves exact backing pixels without resizing. Click the circular top-right **Pin** button, double-click blank space inside the selection, or press **P** to pin immediately; press **Return** or click **Copy** to send PNG to the system clipboard (isolated from text formats); press **C** (**Copy HEX**) or **⇧C** (**Copy RGB**) on verified or converted SDR frames to copy canonical `#RRGGBB` or `rgb(r, g, b)` text without polluting image formats; or press **Command–S** / **Save PNG…** to save to a new local filename (existing files are preserved). The action toolbar prefers outside placement (below, above, right/left, compact) and falls back to a draggable bar on full-screen selections.
4. Press **Esc** during an active drag to roll back only that drag, press **Esc** when a scroll precheck hint is visible to dismiss it, or press **Esc** / **Cancel** to discard pending work cleanly. Once a commit starts its result stands. A failed clipboard write after clearing is reported explicitly. Quit from the menu.

If the overlay says **Assuming sRGB, exact HEX/RGB unavailable**, macOS returned untagged DeviceRGB for an explicit SDR sRGB request. Colors may differ, and exact **C** / **⇧C** HEX/RGB sampling is refused (`SP_COLOR`) without touching the clipboard. Avoid using this mode for precise color matching. On multi-monitor setups, live capture currently narrows to the active unrotated display under the pointer because `SCScreenshotManager` provides monotonic acquisition intervals without cross-display presentation timestamps; any display hotplug, scale, arrangement or rotation change invalidates the active capture immediately. See [Decision 0003m](../../docs/decisions/0003m-macos-first-capture.md#frame-lifetime) and [Decision 0010b](../../docs/decisions/0010b-macos-display.md).

The OS and pasteboard owner determine the lifetime of copied data after transfer. A permission denial, stale capture or display change requires a fresh attempt.

## Inline annotation

With a selection active, choose **Rectangle**, **Line**, **Arrow**, **Pen**, **Ellipse**, **Mosaic**, **Text**, **Step** or **Highlighter** from the toolbar (or press **1–9**). The toolbar changes to inline annotation controls: six color swatches and four stroke-width samples are available before the first stroke while the selection can still be resized or moved. Dragging begins the first stroke; the selected pixels enter the shared Rust document, the full-screen frozen image is released, and the crop locks with the selection position and toolbar unchanged. Drag on blank canvas with a tool active to add an object, or click an existing object to select it (handles appear at line/arrow endpoints and rectangle corners). Drag the body to move, drag a handle to adjust endpoints/size, hold **Shift** for 45° lines/arrows, square rectangles or one-axis moves, press **Delete** to remove the selected object, and use **⌘Z** / **⇧⌘Z** or the toolbar buttons for shared Rust undo/redo. **Text** uses a native text field with Chinese input support; double-click existing text or a step badge to edit it. Text uses macOS system fonts with fallback, refuses missing glyphs or oversized masks instead of drawing replacement characters, and stores its coverage mask in the editable document so reopen/CLI/share pixels stay identical. **Step** numbers start at 1, derive the next value from the largest existing number, and reject values above 999 without wrapping. **Mosaic** only obscures pixels visually and is not reliable redaction; the warning stays visible while drawing. **Highlighter** composites a translucent fill with an optional stroke. Narrow layouts move extra tools, colors, widths, Delete and editor entry into the **More** menu. **Return** or **Copy** renders the annotated crop; on failure the objects stay for retry. **Edit** transfers the document to the full editor with its layers and unsaved-change protection. Copying or saving closes the inline document, so the next capture starts clean. See [Decision 0015](../../docs/decisions/0015-macos-inline-annotation.md) and [Decision 0016](../../docs/decisions/0016-macos-annotation-tools.md).

## Annotate

After dragging a selection, click **Edit** or press **E**. Only the selected pixels enter the editor. To work from a file, use **Open Editable Copy…** in the status menu and select an editable `.capart` folder. Opening a file needs no screen access. Only one document can be open.

- Press **1–9** for rectangle, line, arrow, pen, ellipse, mosaic, text, step or highlighter. Pick a stroke color and width, then drag (text and step use click placement and native editing; double-click existing text or step objects to edit). The dashed guide disappears when Rust returns the finished image. Choose a layer in the pop-up to redraw it with the selected style or delete it. A new drag defaults to a new layer after a change. Mosaic is visual obfuscation only, not reliable redaction; stored text masks are included in editable saves and stripped from flattened shares.
- **⌘Z** undoes and **⇧⌘Z** redoes up to 256 in-memory changes. Reopening starts with the saved layers and an empty undo history. **Esc** cancels the current drag, operation or share review. If the repaint was cancelled after an edit, use **Refresh**. Close the window to release its selection.
- **⌘S** saves an editable copy. This can retain the selected source before cropping, hidden annotations and any supported local recognition data. OCR is unavailable in this version. Use a new local `.capart` path each time. A reopened document produces a new revision of the file you opened. Reopen a saved revision to continue from it.
- **⌘C** copies the image. **⇧⌘S** exports PNG. **⌘P** or **Pin** (or **Update Pin** when reopened from an existing pin) turns the reviewed pixels into a floating pin. For a flattened directory, use **Review Share…**, inspect all visible pixels and choose **Save Share…**. Return with **Back** to change the image and review again. This only writes a local copy. Visible sensitive information stays visible.

## Floating pins

Press **P** or click **Pin** after dragging a selection, press **⌘P** in the editor, or choose **Pin from Clipboard** in the status menu (explicit user action only; SightParcel never polls the clipboard). Only the compacted selection enters the pin board; the full capture frame is released before the pin appears. Up to 12 live pins and 192 MiB of deduplicated canonical raw pixels are allowed inside the 384 MiB global ledger.

- **Move & resize**: Drag anywhere inside a pin to reposition it, or drag any corner to fit-resize the viewport.
- **Zoom, pan & opacity**: Scroll to zoom (snaps cleanly to `1:1`), pinch on a trackpad for continuous zoom, hold **Shift** + scroll to pan inside a zoomed pin, and hold **Option** or **Control** + scroll (or press **[** / **]**) to adjust opacity (`16..=255`). Press **0** or **Shift–double-click** to reset `1:1`.
- **Actions**: Right-click a pin or use keyboard shortcuts: **⌘C** copies PNG at original unscaled source resolution, **⌘S** saves a new PNG without overwriting existing files, **E** opens **Re-edit…** (where **⌘P** / **Update Pin** updates the pin in place while preserving opacity and position), **⌘D** duplicates a shared view with zero extra pixel bytes, **H** hides the pin (releasing its native display buffer while keeping the canonical source ready), and **⌘W** or **Esc** closes it.
- **Status menu**: View open/hidden pin counts, run **Show Hidden Pins**, **Hide All Pins**, **Close All Pins**, or choose **Double-Click Pin** (**Close Pin** default, **Re-edit…**, or **Reset 1:1**). Quitting SightParcel disposes of all pins with no background recall history.
- **Spaces & full-screen limits**: Pins use `NSPanel` at `NSFloatingWindowLevel` with `.canJoinAllSpaces` and `.fullScreenAuxiliary` so they float above normal apps without blocking capture overlays or system security dialogs. macOS WindowServer still governs exclusive non-auxiliary full-screen spaces, Mission Control and OS modal sheets.

## Bounded downward capture

Choose **Scroll** or press **S** on a selection of at least 64 × 64 backing pixels after inward alignment to whole display points. SightParcel runs an inline precheck before closing the frozen overlay: if there is not enough free strip outside the selection for the control bar, the overlay stays open with an inline guidance banner so you can shrink the box and press **S** again without re-capturing. Keep the document stationary until the preview appears, then scroll down slowly. Content beneath the border receives clicks and wheel events. Progress and preview appear outside the selected area. No global input access is required.

After a verified movement, choose **Copy**, **Save PNG…**, **Save .capart…**, **Edit** or **Pin**. **取消长截图** cancels and explicitly warns that unsaved stitched content is discarded. For multiple parts the two save actions write new numbered destinations. Adjacent parts can overlap. [Limits and refusal behavior](../../docs/decisions/0012-bounded-stitch.md) apply.

## Device verification

For an explicitly authorized local run only, prefix a native build with `SIGHTPARCEL_DEVICE_TESTS=1`. This additionally produces `Device/SightParcel-DeviceTest.app` with the test driver linked. Keep the adjacent `BridgeHarness` available in the target directory. The ordinary application contains no trial entry point. Use only the [synthetic inputs and test protocol](../../docs/development/macos-first-capture.md). These opt-in runs take over the screen and replace the general pasteboard. Never run them on personal content or a shared session.

### T06 verification modes

Build with the native test flag and the device opt-in described above. Read the [run sheet](../../docs/development/macos-first-capture.md#reproduction) before launch. Keep the test application under Device alongside the matching receiver. Only the operator may enable or revoke Screen Recording. Recheck the exact test bundle after a rebuild. The production application has no test entry point.

- Use `preflight` for access only and `denial` for a second permission check with a pasteboard change-count comparison. Neither acquires an image.
- Use `cold-static` and `cold-dynamic` with a fresh process per trial. Use `normal` for warm copies and two saves, and `files` for the separate 30 static and 30 changing saves.
- Use `quit-frame` to request shutdown with a frame pending. Use `retention` for 25 repetitions of copy, cancel, changing copy and save. The process samples its own resident bytes, physical footprint and charged buffers at the boundaries.
- Use `idle-long` for a 605-second observation with triggering disabled. Sample CPU time externally over the inner ten minutes.

Run one mode at a time with fresh private destinations. Active capture modes take over the display and may replace the general pasteboard. They only admit the instrumented process's on-screen stimulus window. Missing identity or a pixel mismatch stops the trial.

### T07b verification modes

With the same test-only build, pass `--device-test editor-fixture <folder>` to open the synthetic 1920 × 1080 `grid.capart` prepared by the CLI from T01 grid frame 0. This mode uses no capture or clipboard. For an authorized live run use `--device-test editor <folder>` with both T01 1080p grid frames in a fresh private folder. This shows the isolated stimulus, captures the included window, checks every selected pixel and exercises the visible editor. It replaces the clipboard once and checks the PNG in the separate receiver. Both modes supply fresh destinations directly instead of driving system file panels. See [acceptance](../../docs/development/acceptance.md#t07b-macos-editor).

### T08b verification modes

With the same opt-in `SIGHTPARCEL_DEVICE_TESTS=1` test build:

- Pass `--device-test pin-fixture <folder>` (with `grid-1080p-0.png` in `<folder>`) to exercise real AppKit floating `PinPanel` creation (`level 3`), zoom/opacity updates, zero-copy shared duplicate views, re-editing with an arrow and in-place `Update Pin`, unscaled `1920 × 1080` PNG export (`pin-fixture.png`) and full ledger release without requesting Screen Recording permission.
- For an authorized live run, pass `--device-test pin <folder>` (with `grid-1080p-0.png` and `grid-1080p-1.png`). It captures only SightParcel's own synthetic stimulus window via `SCContentFilter(display:including:)`, verifies full-frame release before pinning, exercises floating pin views, re-edit update, external receiver paste verification (`BridgeHarness --receive-grid`), explicit **Pin from Clipboard** on that synthetic PNG, and clean shutdown. See [acceptance](../../docs/development/acceptance.md#t08b-macos-floating-pins).

### T09b verification modes

With the same opt-in `SIGHTPARCEL_DEVICE_TESTS=1` test build:

- Pass `--device-test display-fixture <folder>` (with `grid-1080p-0.png` in `<folder>`, zero Screen Recording permission required) to verify tagged-sRGB `#RRGGBB` and Display P3 -> sRGB `rgb(r, g, b)` text paste into an independent `BridgeHarness --receive-grid` `NSTextView` (confirming `.png == nil`), isolated `1920 × 64` PNG paste into `NSImageView` (confirming `.string == nil`), `assumed_srgb` `SP_COLOR` refusal with unchanged pasteboard, full-frame provider release, and topology epoch increment.
- For an authorized live run, pass `--device-test display <folder>` (with `grid-1080p-0.png` and `grid-1080p-1.png`). It restricts capture strictly to SightParcel's own synthetic stimulus window via `SCContentFilter(display:including:)` (`includeMenuBar = false`), records monotonic `SCScreenshotManager` `[start_us, end_us]` intervals with `stamp = none`, verifies live `assumed_srgb` `SP_COLOR` refusal leaving the clipboard untouched, verifies a live `1 × 1` Retina pixel crop with full `5120 × 2880` frame release and external `1 × 1` PNG paste (`pixel1_paste_ok`), and verifies live `1920 × 64` synthetic grid paste through ABI 1.3. See [acceptance](../../docs/development/acceptance.md#t09b-macos-display-mapping-and-color-clipboard).

### Paired preview measurements

The opt-in Device build also accepts `--device-test paired <folder>` with both T01 1080p grid PNGs. This mode shows a dedicated full-screen stimulus, includes only that window, replaces the general pasteboard with synthetic PNGs and starts the matching external paste receiver. Get consent first. The normal app has no benchmark switch.

The previous Core Graphics draw is A. The production path is B. Pair 0 warms both paths on static and changing content. Pairs 1–30 alternate BA and AB for each condition. Verify all 124 handoffs and keep the four warm-up trials separate. Look for `drawn` or `attached` on each trial. On a profile or scale requiring conversion both arms can draw, so verify the events before reporting a direct-image comparison. Keep the 100-operation `retention` mode and `faults` checks separate.

Use the [measurement protocol](../../docs/development/benchmark.md#macos-selection-preview). The first simulated mouse-down completes after the responder check. These measurements use menu actions and injected input. Keep physical hotkey and hardware display timing claims separate.

### T10 verification modes

The test-only executable is `Device/SightParcel-DeviceTest.app/Contents/MacOS/SightParcel-DeviceTest` under the native build directory. Pass `--device-test MODE FOLDER` with a fresh private folder for each run. The test bundle uses a separate identifier. Use `preflight` to check its own permission.

- `scroll-fixture` exercises AppKit panels, stitching, editable save, reopening and PNG export without screen access.
- `scroll` includes only the test application's synthetic page, scrolls that view locally in five steps, saves and reopens a stitched document, copies one synthetic PNG to the system clipboard and verifies external paste. It checks cancellation, repeated stripes and post-stop inactivity.
- `scroll-manual` displays the same private page. Click once inside the colored document, scroll slowly downward and use **取消长截图** after the success prompt. Only events received by the test document are counted. No clipboard write is expected.

### UX01 verification mode

With the same opt-in `SIGHTPARCEL_DEVICE_TESTS=1` build, pass `--device-test ux01-fixture <folder>` (zero Screen Recording permission required, private pasteboard only) to exercise a real AppKit `Overlay` on a synthetic `2560 × 1440` `2×` frame (`R` restore, `+1 px` arrow nudge, `434 × 296 px · 217 × 148 pt` pill, circular top-right Pin click, Rust PNG save `ux01-fixture.png`, private pasteboard PNG parity, floating `PinPanel` creation, and teardown back to `budget 0`). See [acceptance](../../docs/development/acceptance.md#ux01-macos-selection-controls-quick-pin-and-scroll-precheck).

### UX02 verification mode

With the same opt-in test build, pass `--device-test ux02-fixture <folder>` to exercise the native status menu and adaptive selection toolbar using a synthetic `2560 × 1440` sRGB frame. The fixture checks Simplified Chinese and English menu state, light and dark toolbar surfaces, disabled Undo, Cancel and Copy roles, PNG save and private-pasteboard parity. It needs no Screen Recording permission and returns the Rust buffer ledger to zero. See [acceptance](../../docs/development/acceptance.md#ux02-macos-status-menu-adaptive-toolbar-localization-and-accessibility).

### UX03 verification mode

With the same opt-in `SIGHTPARCEL_DEVICE_TESTS=1` test build, pass `--device-test ux03-fixture <folder>` to exercise the real `Overlay`, `SelectionView`, `CaptureWorker` and Rust ABI 1.5 inline document on a synthetic `2560 × 1440` `2×` sRGB frame (zero Screen Recording permission, private pasteboard only). It restores a `434 × 296` selection, draws an arrow as the first stroke and checks crop-local 1/16 px geometry without movement, verifies the frozen full-frame reference is released and the ledger drops from `14,745,600` bytes, drags the endpoint, verifies Undo/Redo, simulates a failed copy and retries with **Return** to verify the `434 × 296` PNG (visible red arrow) matches the private pasteboard, closes the document back to `budget 0`, and immediately performs a second capture with a pen so stale objects cannot leak. It prints `ux03_fixture_ok`, `ux03_fixture true` and `drained true` on success. See [acceptance](../../docs/development/acceptance.md#ux03-macos-inline-annotation-and-continuous-capture).

### UX04 verification mode

With the same opt-in test build, pass `--device-test ux04-fixture <folder>` to exercise the real `Overlay`, `SelectionView`, `CaptureWorker`, `EditorWindow` and Rust ABI 1.6 on a synthetic `2560 × 1440` `2×` sRGB frame using a private pasteboard (zero Screen Recording permission). Phase A draws ellipse and translucent highlighter, creates and double-click re-edits Chinese text with a stored mask and Undo/Redo, creates steps 1–3, undoes/redoes and derives step 2, edits a step to 999 and verifies a new step is rejected without wrapping, checks the mosaic non-redaction warning, and copies. Phase B performs a fresh second capture with a different text mask and verifies no old objects leak. Phase C opens the full editor on a synthetic temporary document, creates ellipse, highlighter, step, text and re-edits text by double-click, moves an ellipse and verifies window Undo/Redo and the unsaved marker, then closes cleanly to `budget 0`. It prints `ux04_fixture_ok`, `ux04_fixture true` and `drained true` on success. See [acceptance](../../docs/development/acceptance.md#ux04-macos-annotation-tools).
