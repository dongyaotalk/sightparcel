# CaptureArtifact 0.1 protocol (development)

`CaptureArtifact 0.1` is SightParcel's development directory format for local editable captures and verified flattened shares. It is **not frozen** for external long-term compatibility (`R01` leaves `artifact_format_frozen: false`; any `0.1 → 1.0` schema freeze and migration plan requires separate `R03` authorization; see [Decision 0011](../decisions/0011-preview-gates.md) and [interoperability](../development/interoperability.md)).

## Directory layout

A valid directory ends with `.capart` and contains exactly three root entries:

- `COMMITTED`: empty regular file (`0` bytes), created exclusively as the final publication step.
- `manifest.json`: UTF-8 JSON manifest (`<= 2 MiB`, depth `<= 32`, no BOM, no duplicate keys, no trailing bytes).
- `resources/`: regular directory containing only `<lowercase-sha256>.png` files matching the exact set of `sha256` entries declared in `manifest.json`.

Symlinks, Windows reparse points, extra root entries, orphan resources, non-empty or missing `COMMITTED` markers and non-regular files are rejected.

## Manifest contract

The formal Draft-07 schema is [capture-artifact-0.1.json](schema/capture-artifact-0.1.json). All objects are closed (`additionalProperties: false`) so user paths, device IDs and window titles cannot be smuggled into manifests.

- `format`: `"capture-artifact"`, `format_version`: `"0.1"`.
- `artifact_id` and `revision_id`: distinct lowercase canonical UUIDv4 strings; `revision`: integer `>= 1`.
- `kind`: `"editable"` or `"flattened_share"`.
- `required_features`: unique lowercase feature slugs (`<= 32`). Use `annotations-1` exactly when the annotation array is nonempty. Use `composite-1` exactly when `source.composite` exists. Use `scroll-1` exactly when `source.scroll` exists (`source.composite` and `source.scroll` are mutually exclusive). Unknown required features return `UnsupportedFeature` **only after** all structural, cryptographic, PNG, derivation and geometry checks succeed.
- `source`: required object in `editable` mode (`resource_id`, `bounds`, `color_space: "srgb_straight_rgba8"`, `conversion_confidence: "verified" | "assumed_srgb" | "converted"`); MUST be `null` in `flattened_share` mode.
- `crop`: pixel rectangle (`x`, `y`, `width`, `height`) contained in `source.bounds` for `editable`, or `(0, 0, width, height)` matching the sole rendered resource for `flattened_share`.
- `annotations`: ordered array (`order == 0..N-1`) with unique IDs, visibility flag, straight RGBA8 `color` (RGB cleared at zero alpha), `stroke_width_p16` and 1/16-pixel geometry inside `source.bounds`. A flattened share has an empty list.
- `resources`: `1..=128` entries (`image/png`, `path == "resources/<sha256>.png"`, `1..=160 MiB` per item, `<= 512 MiB` total encoded bytes, `<= 32,768` per side, `<= 32 MiPixels`). Each PNG must carry only `IHDR` (8-bit non-interlaced RGBA), perceptual `sRGB`, `IDAT` (`<= 64 KiB` each) and `IEND`, with zero RGB at zero alpha.
- `derivation`: `null` for `source` and `flattened_share` rendered resources; required `{ inputs, recipe, revision }` object for `derived` and `editable` rendered resources, with `revision == manifest.revision`, existing unique `inputs` and an acyclic derivation graph.

## Composite sources

An editable source spanning 2–32 displays adds a closed `composite` object. Single-display sources omit it. The source PNG already contains the selected canvas with local origin (0, 0). Render it directly. A revision or fork keeps the original map and PNG. A flattened share removes both the map and its feature flag.

- `scale_num` and `scale_den` are relatively prime positive unsigned 32-bit integers. The canvas scale equals the largest segment scale.
- `segments` lists the intersections. Each entry contains only `index` (zero-based array position), `source_rect_px` (local to its own native frame), `dest_rect_px` (local to the stored canvas), `scale_num`, `scale_den`, `rotation` (clockwise 0, 90, 180 or 270 degrees) and `resampling`. No display ID, desktop origin, absolute time or capture interval is stored.
- `mapping` is `same_density_composite` when all segments have canvas density. It is `resampled_composite` when any segment has lower density. Canvas-density segments require `none` and equal oriented dimensions. Lower densities require `nearest`. See the [rounding and pixel-center rules](../decisions/0010-mixed-display-contract.md#geometry).
- The rectangles use half-open, nonnegative pixel coordinates. Native rectangles must fit within image limits even when measured from the native origin. Destination rectangles must fit the source canvas and never overlap. For each upright axis there must be a common positive integral logical length within the rounding bounds of both extents. For pixel length P and scale N/D, the allowed product of logical length and N lies between `P*D - 2*(D-1)` and `P*D` inclusive. The destination upper bound also allows `D-1` for rounding shared edges.
- The directory reader checks every uncovered source pixel for transparent black while verifying PNG rows. The manifest checker alone cannot inspect pixel coverage. The weakest conversion confidence applies to the whole source. Any `assumed_srgb` input excludes exact sampling.

## Bounded scroll sources (`scroll-1`)

An editable source produced by bounded unidirectional downward vertical scrolling adds a closed `scroll` object under `source` and declares `"scroll-1"` in `required_features`. Only the single stitched canonical RGBA8 sRGB PNG is stored as the `source` resource; intermediate input frames, window titles, desktop coordinates and timestamps are never stored.

- `method` is `"scroll"`, `mapping` is `"stitched"`, and `direction` is `"down"`.
- `source.bounds` uses local origin `(0, 0)` with `viewport_width == source.bounds.width()` (`32..=32,768`) and `32 <= viewport_height <= source.bounds.height()` (`<= 32,768`, total pixels `<= 32 MiPixels`).
- `frames_merged` (`1..=4,096`) equals `1` only when `source.bounds.height() == viewport_height`, and `>= 2` only when `source.bounds.height() > viewport_height`. Each shift adds at least one row and leaves at least eight rows of overlap.
- `segment_index` (`0..=4,095`) identifies the segment order when a long scroll splits at the bounded canvas limit. Each new segment starts with a complete viewport and can overlap the previous segment.
- `sticky_top_px` and `sticky_bottom_px` are each `<= viewport_height / 3` with `sticky_top_px + sticky_bottom_px < viewport_height`; `min_confidence_bp` (`1..=10,000`) records the minimum verified overlap confidence across merged frames.
- Revisions and branches preserve `source.scroll` and `"scroll-1"`. A `flattened_share` strips `source` (including `source.scroll`) and removes `"scroll-1"`.

## Editable layers

The development wire form now requires explicit style fields and the feature declaration. Existing unannotated files remain readable. Earlier experimental annotations using `stroke_width_16` require conversion. Retain the original files.

- The canvas origin is the signed source origin. Geometry is expressed in sixteenths relative to the same coordinate system. After subtracting the source origin in sixteenths, endpoints may range from zero through 16 times the width or height. Cropping leaves the marks fixed. Rectangle dimensions must be positive.
- Each entry has `color`, `stroke_width_p16`, `cap` (round or butt), `join` (round or bevel) and `fill` (RGBA8 for a filled rectangle and null otherwise). Widths 1–15 are structurally valid but unsupported for painting or publishing. Widths 16–4096 are supported. Zero and larger values are invalid.
- `rect` stores `x_16`, `y_16`, `width_16`, `height_16`. A `line` or `arrow` stores distinct `start_x_16`, `start_y_16`, `end_x_16`, `end_y_16`. A `pen` stores 2–8192 integer pairs in `points_p16` with no consecutive duplicates. Limit the list to 4096 annotations and 65536 points, counting four per rectangle and two per line or arrow. Reserved highlight and redact geometry remains unsupported.
- Paint visible layers in list order, filling before stroking, then crop. The [pixel contract](../decisions/0008-editable-annotations.md) defines coverage, arrow size and work limits. The [independent example](consumer-guide.md) distinguishes stored source pixels from rendered output.

A revision retains the original source bytes and history ID, increments the counter and assigns a fresh UUIDv4 revision ID. A branch starts at one with two new UUIDv4 values. Two descendants may share a counter. Compare their revision IDs and contents. Always write to a fresh directory. Shares drop the edit history, source reference, annotations and derived metadata. A share may legitimately have the same PNG digest as its input when the visible pixels and encoding match.
