# Reading a small CaptureArtifact example

The [Python example](examples/read_artifact.py) uses only the standard library. It reads tiny editable directories from a private fixture folder. Keep the folder stable and under your control. Use the Rust reader for real files.

Run the demonstration from the repository root after building the CLI and fetching the locked dependencies.

```sh
cargo build --locked -p sightparcel-cli
python3 -m unittest discover -s scripts/tests -p test_read_artifact.py
```

The test builds both an independent example and a real Rust-written directory in temporary storage. The [sample manifest](examples/minimal.json) describes a 6 × 6 unfiltered RGBA8 gradient from the fixture generator with seed 7. The test recomputes its compressed byte count and digest for the local zlib build. Only the manifest is tracked.

`read_fixture(parent, name)` accepts a simple directory name below the private parent. It checks the empty commit marker, path set, unique keys, version, identities, resource sizes and SHA-256, PNG chunk CRCs and dimensions, a zero-origin source, half-open crop and rectangle ordering. It decodes only non-interlaced 8-bit sRGB RGBA with unfiltered rows up to 64 × 64. It validates the `annotations-1`/`annotations-2` feature binding, the new geometry kinds, `mask` roles/dimensions, shared mask references (multiple size-matching text layers may use one mask), and the canonical mask pixel rule (RGB 255 at nonzero alpha, RGB zero at alpha zero); it rejects missing, wrong-role, wrong-size and unreferenced masks, and returns cropped source bytes and layer IDs in paint order. It deliberately omits general file handling, annotation rendering, full graph validation and concurrent path protection.

In the example the visible source region is [1, 5) × [2, 5). Its top-left RGBA is (1, 2, 10, 1). The last pixel is (4, 4, 15, 4). Painting red then blue makes the result blue. Reversing the list and updating the ordinal fields makes it red. Both orders are valid. The test verifies each rendered PNG with the independent decoder.

## Using the shared implementation

- `read_canvas` validates one directory snapshot and returns its primary pixels and manifest. `read_canvas_with_masks` additionally decodes and hash-checks `mask` resources for `annotations-2` text; every directory validation or read path rejects a mask whose decoded PNG has a nonzero-alpha pixel with RGB other than 255 (or nonzero RGB at alpha zero), even if its length and SHA-256 were recomputed. Multiple text annotations with matching box dimensions may share one mask resource; a mask resource must be referenced at least once. Use `Editor::open` with that source, masks and current annotations for an editable document.
- `prepare_revision_with_masks` compares the expected manifest with a new validated read and receives candidate masks; only masks referenced by the new annotations are retained. Supply fresh UUIDv4 values for the revision and, when branching, the new history. The writer preserves the original PNG bytes, drops derived previews and publishes through `commit_directory` at a new path. A stale manifest or occupied destination fails.
- `render_directory` paints in source space including text masks and the premultiplied, layer-alpha-scaled mosaic contract, returns only the crop at origin zero and ignores untrusted preview recipes. Use `export-image` for the visible PNG and `share` for verified PNG or single-resource directory delivery; shares remove text, masks and the original source. `export-png --resource ID` deliberately exports a stored resource, which can contain uncropped pixels. Review the visible output before sharing. Drawing on an editable source does not erase it.
- The live `Editor` keeps masks referenced by current layers plus all annotation snapshots in its bounded undo/redo journal, prunes masks dropped by branch truncation or history eviction, and releases all reservations on close. Editable serialization writes only masks referenced by current annotations; a failed or cancelled edit must not leave an orphan mask on the ledger.
- Older readers must reject `annotations-2`/`mask` manifests explicitly rather than ignoring unknown layers or writing output (`UnsupportedFeature` when the structure is otherwise understood, or a manifest error for unknown geometry/resource roles); files using only the original four annotation kinds remain readable by both.
