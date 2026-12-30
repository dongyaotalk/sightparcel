# 0004 · CaptureArtifact 0.1 directory publication and validation

Accepted for T03. `sightparcel-artifact` keeps `#![forbid(unsafe_code)]` and gates directory support behind its default `directory` feature so `--no-default-features` (used by `sightparcel-ffi`) retains the minimal T02 PNG-only dependency graph.

## Directory publication and root containment

- Reserve a fresh `<name>.capart` directory exclusively inside an existing, non-link parent directory. Never overwrite an existing directory, file or link.
- Write `resources/<lowercase-sha256>.png` files first, then `manifest.json`, and finally create an exclusive empty `COMMITTED` marker inside `Session::commit`. Cancellation or preparation failure before `COMMITTED` removes only files and directories whose `same_file::Handle` still matches the created handles, leaving zero visible output.
- On validation, require `COMMITTED` to be a regular non-link zero-byte file and reject any unexpected entries in the root or `resources/` directory. Open components relative to the selected root handle without following symlinks or reparse points (`O_NOFOLLOW` on Apple and Linux, `FILE_FLAG_OPEN_REPARSE_POINT` plus attribute inspection on Windows; unsupported targets explicitly refuse with `Error::UnsupportedFilesystem`).
- Read each resource once into a single `Budget`-bounded buffer, compute SHA-256 over those bytes, and verify strict PNG chunks (`IHDR`, perceptual `sRGB`, `IDAT`, `IEND`), dimensions and zero-alpha RGB clearing on the exact same buffer before dropping it.

## Manifest, derivation and validation order

- Parse `manifest.json` with a strict UTF-8 RFC 8259 parser enforcing `<= 2 MiB`, nesting depth `<= 32`, integer-only numeric tokens, no BOM, no duplicate keys at any depth, no trailing content and closed object schemas (`additionalProperties: false`).
- Identify each history with UUIDv4 `artifact_id`, each revision with a distinct UUIDv4 `revision_id` and a positive `revision` counter. Edits increment `revision`; byte-for-byte copies preserve identity; new branches start a fresh `artifact_id` and `revision = 1`.
- Store pixel `crop` and ordered annotations in source coordinates using exact `1/16`-pixel integers to avoid floating-point drift across platforms. `editable` artifacts retain the source, crop, annotations (including hidden layers) and derived resources; `flattened_share` artifacts carry only one rendered PNG at origin `(0, 0)` with `source: null`, `annotations: []` and no derivation metadata.
- Validate structure, limits (`32,768` side, `32 MiPixels`, `384 MiB` live CPU budget, `128` resources, `160 MiB` per item, `512 MiB` total encoded data), resource lengths/hashes/dimensions, references, derivation acyclicity and current-revision freshness, geometry and privacy constraints **before** checking `required_features`, distinguishing `InvalidManifest` / `ResourceMismatch` from valid `UnsupportedFeature`.

## Reviewed dependencies

- Rust: optional `sha2 = "=0.10.9"` (`default-features = false`, enabled by `directory`), pulling only MIT / `MIT OR Apache-2.0` RustCrypto crates recorded in [THIRD_PARTY](../../THIRD_PARTY.md).
- Python schema verification: hash-pinned universal pure-Python wheel `fastjsonschema==2.22.3` (`BSD-3-Clause`, zero runtime dependencies) in `scripts/requirements-schema.txt`, validated by `scripts/check_schema.py` and `scripts/tests/test_schema.py` against [capture-artifact-0.1.json](../protocol/schema/capture-artifact-0.1.json).
