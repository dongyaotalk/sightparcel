# SightParcel for macOS

This is a development build for one unrotated SDR display. See [device evidence](../../docs/development/macos-first-capture.md) before assuming support. No login item, background capture, system key monitor or network service is installed.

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
3. Drag over the frozen image. The badge shows the PNG dimensions in captured pixels. On a 4K display set to look like 2560 × 1440 at 2×, a full selection can contain 5120 × 2880 pixels. The crop preserves those pixels without resizing. Drag again to replace it. Press **Return** or click **Copy** to send PNG to the system clipboard. **Command–S** or **Save PNG…** opens the save panel. Use a new filename in a stable local folder that supports hard links. Existing files are preserved.
4. Press **Esc** or choose **Cancel Capture** to discard pending work. Once a commit starts its result stands. A failed clipboard write after clearing is reported explicitly. Quit from the menu.

If the overlay says **Assuming sRGB**, macOS returned untagged DeviceRGB for an explicit SDR sRGB request. Colors may differ. Confirm only if this is acceptable, or press **Esc**. Avoid using this mode for precise color matching. See the [color and ownership decision](../../docs/decisions/0003m-macos-first-capture.md#frame-lifetime).

The OS and pasteboard owner determine the lifetime of copied data after transfer. A permission denial, stale capture or display change requires a fresh attempt.

## Annotate

After dragging a selection, click **Edit** or press **E**. Only the selected pixels enter the editor. To work from a file, use **Open Editable Copy…** in the status menu and select an editable `.capart` folder. Opening a file needs no screen access. Only one document can be open.

- Press **1–4** for rectangle, line, arrow or pen. Pick a stroke color and width, then drag. The dashed guide disappears when Rust returns the finished image. Choose a layer in the pop-up to redraw it with the selected style or delete it. A new drag defaults to a new layer after a change.
- **⌘Z** undoes and **⇧⌘Z** redoes up to 256 in-memory changes. Reopening starts with the saved layers and an empty undo history. **Esc** cancels the current drag, operation or share review. If the repaint was cancelled after an edit, use **Refresh**. Close the window to release its selection.
- **⌘S** saves an editable copy. This can retain the selected source before cropping, hidden annotations and any supported local recognition data. OCR is unavailable in this version. Use a new local `.capart` path each time. A reopened document produces a new revision of the file you opened. Reopen a saved revision to continue from it.
- **⌘C** copies the image. **⇧⌘S** exports PNG. For a flattened directory, use **Review Share…**, inspect all visible pixels and choose **Save Share…**. Return with **Back** to change the image and review again. This only writes a local copy. Visible sensitive information stays visible.

## Device verification

For an explicitly authorized local run only, prefix a native build with `SIGHTPARCEL_DEVICE_TESTS=1`. This additionally produces `Device/SightParcel.app` with the test driver linked. Keep the adjacent `BridgeHarness` available in the target directory. The ordinary application contains no trial entry point. Use only the [synthetic inputs and test protocol](../../docs/development/macos-first-capture.md). These opt-in runs take over the screen and replace the general pasteboard. Never run them on personal content or a shared session.

### T06 verification modes

Build with the native test flag and the device opt-in described above. Read the [run sheet](../../docs/development/macos-first-capture.md#reproduction) before launch. Keep the test application under Device alongside the matching receiver. Only the operator may enable or revoke Screen Recording. Recheck the exact test bundle after a rebuild. The production application has no test entry point.

- Use `preflight` for access only and `denial` for a second permission check with a pasteboard change-count comparison. Neither acquires an image.
- Use `cold-static` and `cold-dynamic` with a fresh process per trial. Use `normal` for warm copies and two saves, and `files` for the separate 30 static and 30 changing saves.
- Use `quit-frame` to request shutdown with a frame pending. Use `retention` for 25 repetitions of copy, cancel, changing copy and save. The process samples its own resident bytes, physical footprint and charged buffers at the boundaries.
- Use `idle-long` for a 605-second observation with triggering disabled. Sample CPU time externally over the inner ten minutes.

Run one mode at a time with fresh private destinations. Active capture modes take over the display and may replace the general pasteboard. They only admit the instrumented process's on-screen stimulus window. Missing identity or a pixel mismatch stops the trial.

### T07b verification modes

With the same test-only build, pass `--device-test editor-fixture <folder>` to open the synthetic 1920 × 1080 `grid.capart` prepared by the CLI from T01 grid frame 0. This mode uses no capture or clipboard. For an authorized live run use `--device-test editor <folder>` with both T01 1080p grid frames in a fresh private folder. This shows the isolated stimulus, captures the included window, checks every selected pixel and exercises the visible editor. It replaces the clipboard once and checks the PNG in the separate receiver. Both modes supply fresh destinations directly instead of driving system file panels. See [acceptance](../../docs/development/acceptance.md#t07b-macos-editor).
