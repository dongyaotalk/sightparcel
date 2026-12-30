# 0007 · Single-use output and macOS capture lifetime

T06 keeps the [first host](0003m-macos-first-capture.md), one version 1.0 [C header](../../crates/capture-ffi/include/capture_ffi.h), and the shared [PNG publisher](0003a-png-output.md). No directory features, new frameworks or dependencies are needed. The ABI is internal. The layout and status values are unchanged.

## From consent to selection

AppKit checks consent only after an explicit action. A nested permission dialog or a pending worker reply can outlive cancellation. Hold admission closed during each of those intervals. Abort only the app's own prompt on cancellation and recheck the pending generation before making a system request. The system owns its own consent dialog. After denial or revocation, restore access in System Settings and reopen the app if needed. The app cannot restore access on its own.

A ticket identifies a single operation. The host checks its object identity, generation, display epoch, current topology and permission. The Rust owner checks the active token identity and generation. The token permanently binds the inner operation and its cancellation cell. There is exactly one output per ticket. A fresh ticket requires a strictly newer generation and a nondecreasing epoch. Only a first, still-awaited frame can present a panel.

The dedicated worker owns creation, use, close and free of the session on one OS thread. Swift ARC keeps the independent token alive for each call. A C user handing it to a different thread retains a reference first. The UI requests cancellation directly. Shutdown stops admission and drains outstanding work before freeing the session. A panic during mutation poisons the session. Discard it and reopen the app. No unwinding contract can repair invalid foreign memory.

## A frame has one owner chain

Keep the frozen frame only until the independent crop is ready. Draw it into the view backing once per invalidation. Changes to the drag only update the dimming path, outline and text layers with implicit animations disabled. The layers store no CGImage. Remove them and detach the view before handing off the source. Do not pool a panel carrying old pixels across captures.

Bound the incoming stride and require an 8-bit SDR layout with premultiplied or skipped alpha. The narrow disclosed untagged exception remains unchanged. For tagged P3, Core Graphics draws into a compact premultiplied sRGB context at native scale. Unpremultiply per row and clear color at zero alpha. Drain the crop's temporary objects before ingest. The Rust core copies only the active bytes of each row. Charge native storage, borrowed input, independent selection and PNG scratch for overlapping lifetimes. The ledger is independent of RSS, physical footprint and compositor allocations.

## Commit arbitration

Validate the descriptor, integer conversions, row span, nulls and byte ranges before consuming a buffer. The caller must still supply real, disjoint allocations. A range check cannot prove pointer provenance. The length output starts at zero. Insufficient capacity reports the required length and leaves the operation unarmed.

A successful PNG transfer arms the pasteboard once. A second copy cannot reset a token that is publishing or finished. The owner checks the state on each side of the copy without locking out cancellation for the duration of the copy. Discard the destination on any error. AppKit begins the commit immediately before clearing the pasteboard and finishes with the write result. A cleared board with a failed write returns SP_CLEARED. Retirement during publication returns SP_BUSY.

File output uses the core's atomic decision immediately before exclusive publication. Cancellation that wins during staging retains its outcome. An existing destination or a failed link cannot be reported as a successful save. Once publication wins, a late cancellation cannot change the result. A new attempt needs a new ticket.

See the [checks and limitations](../development/macos-first-capture.md#t06-intel-regression) for the exact scope of the instrumented tests.
