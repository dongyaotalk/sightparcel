# 0003m · One display through AppKit and the Rust ABI

The first macOS host targets macOS 14 APIs. The [support matrix](../platform-support.md) distinguishes compilation from device evidence. This decision covers a single unrotated display and ordinary PNG. There is no stream, capture timer, editable directory, global key monitor or network client.

## Ownership

AppKit owns consent, the menu, Carbon shortcut, overlay, file picker and pasteboard. Control–Option–S is registered with the system. If registration fails the menu remains usable. Only an explicit action checks screen capture consent. On denial, explain how to restore access and allow retry or quit. Never alter TCC. A single ScreenCaptureKit snapshot precedes the overlay. A topology notification advances the epoch and cancels the active ticket. Late completions must still match the current ticket and generation.

One dedicated Foundation `Thread` owns the Rust session from allocation through close and free. A bounded FIFO and condition variable let that same thread sleep between jobs. A Swift actor or serial dispatch queue alone can change OS threads. Calls check the Rust thread ID. There is one active output at a time. Quit closes admission, lets queued work drain and waits asynchronously for owner-thread cleanup.

The only ABI declaration is [capture_ffi.h](../../crates/capture-ffi/include/capture_ffi.h). Version 1.0 uses a 48-byte descriptor with 8-byte alignment. Reject unknown layouts, invalid sizes, null pointers and stale identities. Initialize all outputs before work. The caller must supply valid, nonoverlapping allocations and keep each reference alive until its calls finish. No borrowed pixel, path or result address survives a call. Panics during a session mutation poison its mutex. Discard that session. Unwind containment cannot recover from invalid addresses, aborts or process-wide allocation failure.

## Frame lifetime

Use backing dimensions, request the best available resolution, SDR BGRA and sRGB, then check the returned dimensions, stride, depth and profile. Accept named sRGB and Display P3. Some images carry an ICC profile without a standard name. Require a three-component SDR RGB space, a nonempty ICC profile and a Core Graphics conversion to sRGB in that case. Reject HDR transfer functions and unidentified inputs. Extended sRGB preserves the sRGB transfer function on [0, 1]. Accept it only for unsigned 8-bit SDR components with no custom decode array. Reject other extended ranges. Check identical sRGB profiles directly because an identity transform may have no conversion object. Test a linear RGB midtone as well as the P3 and sRGB fixtures.

The Intel device returned untagged DeviceRGB. The owner approved one explicit `assumed_srgb` case. On macOS 15 or later, recheck the screenshot configuration for SDR, BGRA, sRGB and matching dimensions. Require an unsigned, bounded 8-bit DeviceRGB image without an ICC profile. Assign sRGB for preview and crop together. Warn about possible color differences throughout selection, before the user confirms a copy or save. This makes no claim of accurate source colors. A missing configuration, conflicting request, tagged P3 image or unknown color space cannot enter this path.

For a bottom-left AppKit drag, clip to view bounds and invert Y. Floor near edges and ceil far edges in native pixels. Core Graphics draws the source at unit scale into an independently allocated crop in sRGB, respecting source padding and converting tagged color. Unpremultiply each color as `min(255, (c × 255 + a / 2) / a)` using integer division. Clear transparent color. No cropped CGImage or view into the frame survives selection.

The process-wide Rust ledger covers the frozen frame including a bounded padding allowance, Swift crop and transfer buffers, Rust input copy, encoded capacity and scratch. The T02 borrowed input charge conservatively overlaps the native lease during ingestion. Maximum dimensions do not guarantee enough remaining capacity for every operation. Drop the overlay and selection provider before PNG preparation. OS, GPU and compositor memory need independent measurement.

## Output

Each host generation has one opaque token and a fresh T02 operation. The token owns a separate counted reference. The UI can cancel without the session queue. A short mutex on the token serializes the clipboard decision against cancellation and retirement. Copying PNG bytes arms only the pasteboard path. Begin immediately before clearing and finish with the actual write result. Report a cleared failure. A late cancellation cannot rewrite success. The worker cannot retire a publishing token.

Saving never arms the clipboard. A checked UTF-8 path comes from the user's save panel, limited to 32,768 bytes, an absolute PNG name and a stable local parent. The host uses [T02 publication](0003a-png-output.md) directly. Its own atomic operation decides cancellation versus the no-replace link. No token mutex is held over I/O.

The optional device test build drives the same menu, event handlers, snapshot, overlay, conversion and publication code. The instrumentation restricts the display filter to the on-screen grid window owned by the current process. It refuses to capture when that identity is missing. It never falls back to the ordinary desktop filter. A separate AppKit process checks the result. Its timing and instrumentation costs must be identified separately from production behavior.
