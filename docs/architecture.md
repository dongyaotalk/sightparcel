# Architecture

The three default headless members implement the [pixel and session contract](decisions/0003-core-pixel-contract.md), [ordinary PNG output](decisions/0003a-png-output.md), [CaptureArtifact 0.1 directory publication and validation](decisions/0004-capture-artifact-directory.md), the [explicit file CLI](decisions/0005-artifact-cli.md) and [shared pin ownership and view quotas](decisions/0009-pin-ownership.md). The macOS host uses the non-default [FFI member](../crates/capture-ffi/Cargo.toml) for [AppKit editing](decisions/0008b-macos-edit.md), [AppKit floating pins](decisions/0009b-macos-pin.md) and [macOS display mapping, frame timing and explicit color clipboard](decisions/0010b-macos-display.md). It enables `directory` explicitly for local revisions. File commands and the native host share [one renderer and bounded history](decisions/0008-editable-annotations.md). Windows editing, floating pins and display integration remain planned for T07c, T08c and T09c.

External reference checkouts (`MrTangLuyao/sniplite`, `hpcex/sniplite_mod`, `MMFoundation/OhMyShot`, and `sw33tLie/macshot`) are kept outside this repository strictly as read-only behavioral and measurement references with zero code or asset transplantation, and live device verification harnesses restrict capture to dedicated synthetic stimulus windows. See [Decision 0011](decisions/0011-preview-gates.md) and the [R01 developer preview report](release/preview-report.md) for current single-platform source-preview boundaries.

| Owner | Responsibilities |
| --- | --- |
| Core · Rust | Safe geometry, checked buffers, pixel operations, commands, budgets, session state and cancellation. No I/O, native handles or UI. |
| Artifact · Rust | Bounded PNG output, optional directory validation and explicit import/export. Use reviewed codecs and hash implementations. |
| Native hosts | Windows Win32/DXGI and macOS AppKit/ScreenCaptureKit own frames, consent, overlay, clipboard and pins. UI work stays on the UI thread. |
| CLI | Only explicit file operations. No implicit capture, execution of metadata or network fetch. |

Windows and future Linux expose their module tree in `src/lib.rs` with a thin `main.rs` calling `run()`. macOS uses a dedicated OS thread for Rust handles, a narrow versioned C ABI, one authoritative header and paired allocation/release. Keep panics inside the boundary. Test both C and Swift consumers. Generate bundle versions at build time from the workspace version and an explicit numeric build number. Preserve pre-release labels separately.

## macOS first capture

The [AppKit application](../hosts/macos/README.md) registers Control–Option–S with Carbon and offers a menu command independently. An explicit trigger checks permission and requests one ScreenCaptureKit image. The overlay uses backing pixel dimensions with [adjustable selection controls, quick pin and inline scroll precheck](decisions/0013-macos-selection-controls.md), while [UX02](decisions/0014-macos-capture-toolbar.md) groups menu and toolbar actions with localized, accessible AppKit controls. The [ownership decision](decisions/0003m-macos-first-capture.md) specifies frame release, independent cancellation, thread affinity and the two final output boundaries. The worker alone touches the Rust session. AppKit publishes prepared bytes on the main thread. The [T06 decision](decisions/0007-macos-native-ffi.md) records single-use transfer, epoch checks, shutdown and separate selection layers. Separate [device evidence](development/macos-first-capture.md) determines what is verified.

## Capture lifetime

Only one acquisition may be active. Bind each operation to a generation, operation ID, display topology epoch and immutable edit snapshot. Normalize the selection into its own compact storage. Drop full frames and any views retaining them before editing, pinning or output. A topology change invalidates the old frame.

Prepare the output under a budget. Decide cancellation versus commit in one serialized transition. Cancellation before commit has no visible output. Once commit wins, report the actual outcome. Never overwrite an existing file. Clipboard formats may partially succeed, so list successful formats and report a cleared clipboard accurately. File, pin and clipboard commits are independent. Live pins share immutable selections across independent views under a 12-pin and 192 MiB deduplicated raw CPU sub-budget inside the 384 MiB global ledger, preserving headroom for new captures and keeping no background recall history on exit.

Use checked half-open pixel rectangles with a top-left origin. Distinguish logical screen coordinates, physical panel pixels, captured frame pixels and view zoom. Map the selection from view points into the returned frame. On a scaled macOS desktop its dimensions may exceed the panel resolution. Start with one display. Require separate evidence for scaling, seams, rotation, frame timing and color conversion. Reject unsupported HDR or wide-gamut input unless conversion is verified.

The [display contract](decisions/0010-mixed-display-contract.md) gives the host a separate headless path. Plan intersections and frame sizes before acquisition. Compose on one grid at the highest touched density, require an explicit filter for lower densities and preserve transparent gaps. Check update type and monotonic evidence independently of geometry. A topology epoch alone cannot establish synchronization. Exact sampling requires an opaque, verified sRGB result. Keep only local segment geometry and aggregate color confidence alongside the editable canvas. A flattened share discards the segment map. On macOS, [Decision 0010b](decisions/0010b-macos-display.md) binds this contract over internal ABI 1.3, separates `NSPasteboard.PasteboardType.string` color sampling from PNG publication, records monotonic `SCScreenshotManager` intervals without fabricating presentation timestamps and narrows live capture to the active unrotated display until physical multi-monitor timing is verified.

## CaptureArtifact 0.1

This is a development format implemented by T03 without a frozen external compatibility promise. PNG remains the everyday output.

- Reserve a fresh `.capart` directory exclusively. Write `resources/<lowercase-sha256>.png`, then `manifest.json` and finally an exclusive empty `COMMITTED` marker. Reject incomplete directories. Open components relative to a selected root handle without following links or reparse points. Hash and decode the same bounded bytes.
- The UTF-8 manifest names `capture-artifact` and `format_version` of `0.1`. Reject duplicate keys and trailing content. Validate structure, resource lengths and hashes, dimensions, references, derivation graph and geometry before checking supported features. Distinguish invalid data from valid unsupported features.
- Give each history an `artifact_id` and each revision its own `revision_id`, both UUIDv4. Increment the positive revision counter on edits. Preserve identity on byte-for-byte copies. A new branch starts a new history. Reject conflicts, cycles and stale derivations.
- Keep one immutable selected source in straight RGBA8 sRGB, clear RGB at zero alpha and record conversion confidence. Store a pixel crop and ordered annotations in source coordinates at 1/16 pixel precision. Derived resources identify the input, recipe and current revision. Reject unknown required features.
- A local editable copy may retain the source, hidden layers and future OCR. A flattened share carries only the rendered result and minimal necessary metadata. Inspect decoded pixels and file contents for leakage. Do not persist user paths, device IDs, window titles or unused screen regions.

Initial limits to validate include 32 MiPixels per canvas, 32,768 pixels per side, 384 MiB of live CPU buffers, 2 MiB of manifest at depth 32, 128 resources and 512 MiB total encoded data with 160 MiB per item. Check peak input, output and scratch allocations together. Bound work and deadlines independently. Measure native and GPU memory separately.

## User-driven scrolling capture

[Decision 0012](decisions/0012-bounded-stitch.md) separates the AppKit selection and region stream from the safe Rust stitcher. The macOS shell owns the stream, pass-through guide, visible Stop, timers and clipboard. The worker owns internal ABI 1.4 tickets. Each accepted downward offset grows only the active segment's tail. A preview samples that canvas without a full copy. The artifact layer writes one stitched source per editable segment and validates the critical `scroll-1` declaration. No platform window identifiers cross the file boundary.
