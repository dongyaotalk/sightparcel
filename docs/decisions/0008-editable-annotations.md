# 0008 · Editable annotations in the shared renderer

T07a adds a headless editor and file rendering. Both native editing interfaces are future work. The contract lives in [CaptureArtifact 0.1](../protocol/capture-artifact.md).

## Ownership and edits

Start with an owned, compact selection. `Editor::from_selection` consumes the full frame, copies the selected rows under the same budget and releases the frame. `Editor::open` starts a new history from an existing source and the saved annotations. The source never changes.

The current ordered list and a journal of up to 256 reversible changes share one source. An insertion, removal or replacement exchanges a single item and its reservation with a journal slot. Moving a layer exchanges indices. Successful changes advance the edit version and discard the redo tail. Undo and redo advance the version too. A failed change preserves the cursor. Save only the current list. Each host must serialize editing and commit, bind output with `prepare_output`, check the edit version and use the same operation token through preparation and publication. A later edit cancels a pending output. A completed commit remains final.

## Sampling

Use signed source coordinates, normalize to crop-local 1/32 pixel units in wide integers and retain the exact half-width of odd strokes. Sample offsets are 2, 6, 10 and 14 sixteenths along both axes. Fill the half-open interior first. Strips include the endpoints of the perpendicular projection and both distance boundaries. Round caps and round joins add closed disks. Butt caps end at the endpoint plane. Bevels add the outside triangle. Reject zero-length segments. For an arrow, draw the shaft and an open head. Head length is three stroke widths capped at half the shaft, rounded down to p32. Each wing extends half that length to the side. Below two p32 units only the shaft remains. Use an integer square root with 16 fractional bits when normalizing directions, truncating vector components toward zero.

Each fragment contributes a 16-bit sample mask. OR all masks for one stroke at a pixel before compositing. With `n` set bits, coverage is `(255*n + 8)/16` and effective alpha is `(a*coverage + 127)/255`, using integer division. The existing [straight sRGB blend](0003-core-pixel-contract.md) then runs once. Blend each visible layer in order. A red channel of 200 at alpha 128 stays at 200 and alpha 128 even at a fully covered self-crossing. A separate blue layer of 200 at alpha 128 produces RGBA (66, 0, 134, 192).

## Work and memory

Clip fragment bounds against the visible crop before expansion. Sum each fragment's candidate pixels, intersecting tile count and 16 checks per candidate. Reject above 2²⁸ pixels, 2²⁰ pairs or 2³² sample checks. Repeat accounting on actual tile intersections. Check cancellation and any supplied deadline throughout. The default tile side is 64 pixels. Sorting pairs groups one layer by tile. Only touched mask entries require blending and clearing. The source, output, mask, indices, fragment storage and editor history share the 384 MiB CPU ledger. The ledger describes explicit storage and does not estimate process RSS.

## Behavior references

Only behavior was studied. All implementation and test code here is original. The snapshots carry MIT notices for LouieTang and sniplite contributors as recorded in the [source ledger](../../THIRD_PARTY.md).

- [Zig history](https://github.com/MrTangLuyao/sniplite/blob/7f5091422ee90d7b1c79917d38185f585f0d0da8/src/editor/history.zig) and [selection regressions](https://github.com/MrTangLuyao/sniplite/blob/7f5091422ee90d7b1c79917d38185f585f0d0da8/src/annotation_test.zig) motivate checking that moving the crop preserves marks in source coordinates and new edits invalidate redo.
- [C++ history](https://github.com/hpcex/sniplite_mod/blob/64bf47cfba0622dbdeba69a55104c01ac7aeb5ee/src/cpp/editor/history.cpp) motivates reversible layer order, replacement and deletion checks. [C++ drawing](https://github.com/hpcex/sniplite_mod/blob/64bf47cfba0622dbdeba69a55104c01ac7aeb5ee/src/cpp/graphics/draw.cpp) uses different coverage calculations. Our tests compare fixed mask samples against an independent scalar distance calculation.
