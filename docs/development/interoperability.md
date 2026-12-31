# R01 Interoperability and Independent Consumer Record

This record verifies `CaptureArtifact 0.1` directory interoperability within the approved `R01` (`macos-intel-source-preview`) scope at baseline `5032ff470a658969bb15170153e63a2d0bc84993`.

## Single-platform interoperability matrix

| Producer → Consumer | Scope tested | Outcome |
| --- | --- | --- |
| macOS AppKit (`sightparcel-ffi`) → `sightparcel-cli` (`validate`, `export-image`, `share`) | `rev1-editable.capart`, `rev2-reopened.capart`, `rev2-share.capart`, `mixed-composite.capart` | **Pass** — all 4 directories validated cleanly; 4-way byte-identical PNG output (`36,529` B, SHA-256 `dd000a631d1a8038ce4dde5f054ae7c1930f3efeb1f564434d89f49c2c2bb829`) |
| `sightparcel-cli` → Independent stdlib Python reader ([read_artifact.py](../protocol/examples/read_artifact.py)) | `scripts/tests/test_read_artifact.py` (Rust-written directory + minimal independent example, zero Rust/UI/SDK dependencies) | **Pass** — exact cropped RGBA rows, layer paint order, and refusal of missing `COMMITTED`, symlinks, bad hashes, and invalid geometry |
| `sightparcel-artifact` → JSON Schema Draft-07 ([capture-artifact-0.1.json](../protocol/schema/capture-artifact-0.1.json)) | `scripts/check_schema.py` and `scripts/tests/test_schema.py` inside locked `.venv-schema` (`fastjsonschema 2.22.3`) | **Pass** — all valid editable, share, and `composite-1` manifests pass; malformed/unknown-property manifests rejected |
| macOS ↔ Windows cross-OS directory exchange | Write on macOS, edit on Windows, read back on macOS (and reverse) | **N/A (NO-GO)** — Windows host (`T02w`–`T09c`) is not implemented; no dual-platform compatibility is claimed |
| Portable ZIP archive (`T11`) | Constrained ZIP read/write | **N/A** — deferred to `T11` after `R01` |

## Revision, branching, composite and unknown-feature checks (`5032ff47`)

1. **Revision history preservation**:
   - `rev1-editable.capart` (`revision: 1`, `artifact_id: a1573681-a6ee-41d7-9d1e-d7cf7c8dafcd`, `revision_id: 8a05dbd0-dead-4474-bb27-b3237df96593`) reopened and updated into `rev2-reopened.capart` (`revision: 2`, same `artifact_id`, new `revision_id: df3ac953-618a-47df-a589-f6ba8be60541`).
   - Primary source PNG remained byte-identical across revisions (`sha256: 698943e5bade9b0030ac3900cb1d804ae281be72f64c2c378d0dea73c4e4010f`).
2. **Divergent branches sharing a revision counter**:
   - Two independent edits saved from `rev1-editable.capart` (`branch-a.capart` and `branch-b.capart`) both carry `artifact_id: a1573681-a6ee-41d7-9d1e-d7cf7c8dafcd` and `revision: 2`, cleanly distinguished by distinct `revision_id`s (`4542241e-4bdb-4df2-8182-d52345526c74` vs. `6c0b4953-47f2-4ef2-b544-0a6930055888`) and content hashes without overwriting.
3. **Flattened share & `composite-1` leakage prevention**:
   - `rev2-share.capart` has `kind: "flattened_share"`, `source: null`, `annotations: []`, `required_features: []`, and its sole rendered PNG resource (`36,529` B) matches `rev2-updated.png`, `sightparcel-cli export-image`, and `sightparcel-cli share` byte for byte.
   - `mixed-composite.capart` (2-segment `1×`/`2×` display layout with transparent gap, `required_features: ["composite-1"]`) flattened via `sightparcel-cli share` into `cli-share-composite.capart` with `source: null` and `required_features: []` (segment map stripped).
4. **Deterministic unknown `required_features` rejection**:
   - Copying `rev2-reopened.capart` and adding `"future-feature-99"` to `required_features` produced `sightparcel-cli validate` exit code **`8`** (`error: unsupported required feature: future-feature-99`) **after** structural, hash, and PNG checks passed.

## Protocol status

`CaptureArtifact 0.1` remains an **experimental development format** (`artifact_format_frozen: false`). External long-term compatibility and any `0.1 → 1.0` schema freeze require separate `R03` authorization.
