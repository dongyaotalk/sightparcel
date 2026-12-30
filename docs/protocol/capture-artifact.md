# CaptureArtifact 0.1 protocol (development)

`CaptureArtifact 0.1` is SightParcel's development directory format for local editable captures and verified flattened shares. It is not frozen for external long-term compatibility.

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
- `required_features`: unique lowercase feature slugs (`<= 32`). Baseline 0.1 supports none; unknown required features return `UnsupportedFeature` **only after** all structural, cryptographic, PNG, derivation and geometry checks succeed.
- `source`: required object in `editable` mode (`resource_id`, `bounds`, `color_space: "srgb_straight_rgba8"`, `conversion_confidence: "verified" | "assumed_srgb" | "converted"`); MUST be `null` in `flattened_share` mode.
- `crop`: pixel rectangle (`x`, `y`, `width`, `height`) contained in `source.bounds` for `editable`, or `(0, 0, width, height)` matching the sole rendered resource for `flattened_share`.
- `annotations`: ordered array (`order == 0..N-1`) with unique IDs, visibility flag, straight RGBA8 `color` (RGB cleared at zero alpha), `stroke_width_16` and `1/16`-pixel geometry (`rect`, `highlight`, `redact` or `arrow`) contained in `source.bounds`; MUST be empty in `flattened_share`.
- `resources`: `1..=128` entries (`image/png`, `path == "resources/<sha256>.png"`, `1..=160 MiB` per item, `<= 512 MiB` total encoded bytes, `<= 32,768` per side, `<= 32 MiPixels`). Each PNG must carry only `IHDR` (8-bit non-interlaced RGBA), perceptual `sRGB`, `IDAT` (`<= 64 KiB` each) and `IEND`, with zero RGB at zero alpha.
- `derivation`: `null` for `source` and `flattened_share` rendered resources; required `{ inputs, recipe, revision }` object for `derived` and `editable` rendered resources, with `revision == manifest.revision`, existing unique `inputs` and an acyclic derivation graph.
