# 0010 · Display geometry, frame timing and exact color

Accepted for T09a. A host may supply a layout and owned frames to the Rust core. The tests supply both in memory. Device discovery, clock calibration, color conversion and interactive picking remain host responsibilities.

## Geometry

1. Normalize the desktop to signed, top-left, integral logical coordinates. Use checked half-open rectangles. Supply 1–32 displays, each with a positive rational number of captured pixels per logical unit and a clockwise quarter turn from native storage to upright. Use the returned raster size even when the physical panel has another resolution. A touched display must have integral full-frame dimensions at its stated scale. Overlapping intersections, empty selections and impossible extents fail.
2. Intersect before scaling. Anchor the canvas grid at the last densest touched display in input order. At this maximum scale all peers must have integral offsets from the anchor in pixels. Reject a phase mismatch. Compute differences and products in signed 128-bit integers. Round outer selection edges outward, interior edges to nearest with ties toward positive infinity. Subtract the rounded top-left to obtain a local canvas. Both sides of a shared edge use the same rounded coordinate.
3. On each display round the local native crop outward, then invert its rotation. The densest segments copy pixels exactly after rotation. Every lower density requires explicit nearest-neighbor sampling. At destination offset `i`, the upright source offset is `floor((2i + 1) * source_extent / (2 * dest_extent))`. Undo rotation after this step. Initialize uncovered pixels to transparent black. Do not extrapolate across gaps.
4. Require one correctly sized frame per touched display, from the same session, generation, topology epoch and CPU budget. Invalidate the session on a layout change. Charge the output while all inputs are still live. Enforce 32,768 pixels per side, 32 MiPixels per image and the shared 384 MiB CPU limit. Check cancellation during row copies. Composition consumes the snapshots even on error. The compact selection retains its capture identity for publication.

## Evidence for a join

The host supplies acquisition start and end in microseconds on one monotonic clock. An optional system timestamp distinguishes desktop presentation from pointer movement. Preserve missing values. Reject reversed intervals. One display requires no cross-display comparison.

- Default to unchanged content only. The host must verify that content stayed static across the acquisition. A pointer-only update counts as unchanged only with the cursor excluded.
- A changing desktop requires explicit device evidence for a tolerance. The presentation policy needs a desktop update and a comparable, nonzero desktop timestamp on every input, no later than its acquisition end. Bound the difference between earliest and latest. A static peer or a pointer stamp cannot supply a missing desktop timestamp.
- A separate acquisition policy bounds the entire span from earliest start to latest end. This measures acquisition duration only. It gives no assurance of simultaneous presentation. No production tolerance is set by T09a.

Fail closed if the selected policy cannot justify a join. The host can ask for a new single-display selection. Keep clock readings and timing evidence in memory only.

## Color and storage

Use straight RGBA8 sRGB. The host must verify sRGB or convert and record the result before submitting wide-gamut or HDR data. Reject unknown input. An explicitly disclosed SDR assumption propagates to the entire selection. Otherwise any converted segment marks the result converted. Exact samples require verified or verified-converted opaque pixels. Emit `#RRGGBB` and `rgb(r, g, b)` from the canonical bytes. A gap, partial alpha or `assumed_srgb` yields no exact value.

The [editable format](../protocol/capture-artifact.md#composite-sources) stores one composed source PNG with local rectangles. No device handle, absolute desktop origin or timestamp is needed to render it again. Sharing drops the map.
