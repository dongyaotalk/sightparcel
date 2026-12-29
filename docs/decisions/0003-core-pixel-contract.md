# 0003 · Canonical selections and output ownership

Accepted for T02. The core has no dependencies, native handles, platform calls or I/O. It forbids unsafe code.

## Pixel contract

Use signed 64-bit top-left pixel coordinates and positive 32-bit extents. Rectangles include the top and left and exclude the bottom and right. Construction checks both endpoints. A storage request also checks the 32,768 limit on each side and the 32 MiPixel area limit. Test containment before subtracting origins, especially across negative displays.

`Pixels::from_rgba` expects straight RGBA8 in sRGB. Hosts own color conversion and unpremultiplication. The input span must reach `(height - 1) × stride + 4 × width`, with stride at least the row width in bytes. Ignore padding and zero all channels at zero alpha. A crop copies whole selected row segments into independent compact storage, retaining the signed origin. Samples use the same coordinates.

Blend scalar source over destination in the sRGB numeric domain. For alpha bytes a and b, use weights `a × 255` and `b × (255 - a)`. Divide the sum of weights by 255 for output alpha. Divide each weighted sum of channels by the sum of weights for straight color. Round each division to nearest with halves up. Return transparent black for zero weight. The maximum unrounded numerator is 255³.

## Lifetime and memory

Share one `Budget` across the application. Clones share the same atomic count. The default ceiling is 384 MiB of explicit live CPU buffers. Smaller limits are permitted. Reserve each allocation before use, including the borrowed input span (the full supplied slice during import), compact frame, selection, codec scratch and encoded capacity. Reservations release on drop. The host accounts for any native buffers outside the import call and drops the provider, views and frame before editing or exporting. No pixel data appears in `Debug` output.

A 32 MiPixel frame needs 128 MiB. Holding a second full copy plus worst-case PNG capacity would already exceed the ceiling. Refuse the operation even when individual dimensions are legal. Use fallible allocation for owned pixel and output vectors. The ledger cannot guarantee available physical memory or recover from process-wide OOM inside a library.

## One owner and one competition per output

1. A serialized `Session` admits a capture from idle or a finished state. Wait for consent and a frame in `Acquiring`. Only a matching callback can enter `Selecting`. Editing is optional. Neither phase needs an output receiver.
2. Freeze a compact selection and any edits. `prepare` retires the capture token and gives the host a fresh operation token. Route Esc and permission loss directly to the current token, including while the owner is busy. Serialize token handoff, permission updates and topology notifications at the host. `revoke` removes retries. A topology change revokes work before advancing the epoch.
3. Check generation, operation ID, topology epoch and token identity, even across sessions with equal numbers. Counters use checked increments. Row and chunk polling shorten cancellation latency. A single atomic transition from pending to cancelled or sealed decides the outcome. Only the owner can seal. A preparation error also competes with cancellation.
4. `commit` seals the ticket and enters `Committing` immediately before a synchronous action. Never enqueue a later unconditional write. Return the real delivery result. A later cancel cannot undo the action. Report the surviving clipboard format on partial success and whether the clipboard was cleared on failure. A failed or partial attempt needs a fresh operation ID to retry. A successful or cancelled capture ends.

Clipboard access and all requested formats must be ready before crossing the clear boundary. A file uses its own ticket and [publication boundary](0003a-png-output.md). The tests model the receiver in memory. Native consent, clipboard ownership, display changes and actual frame release need host evidence.
