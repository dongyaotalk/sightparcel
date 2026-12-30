# 0005 · Explicit CaptureArtifact CLI (`sightparcel-cli`)

Accepted for T04. `sightparcel-cli` is a headless default workspace member (`crates/capture-cli`) that forbids unsafe code and adds zero new external dependencies (`png = "=0.18.1"` is dev-only in integration tests, reusing the already locked archive).

## Explicit file-only operations

The CLI performs only explicit local filesystem operations and never initiates screen capture, executes manifest metadata or makes network requests. Invoking the binary with no subcommand or URI-like path arguments (`http://`, `https://`, `file://`) exits `2`.

- `validate <input.capart>`: validates a committed `.capart` directory via `validate_directory` and emits a single-line JSON summary.
- `import <input.png> <output.capart> [--crop X,Y,W,H] [--flattened-share]`: imports an external 8-bit SDR RGB or RGBA PNG without following symlinks or Windows reparse points, rejects HDR/wide-gamut or unverified color profiles (`iCCP`, `cICP`, `mDCV`, `cLLI`, non-sRGB `gAMA`, `cHRM` without `sRGB`) and unsupported formats (16-bit, interlaced, grayscale/indexed), strips all ancillary metadata chunks (`tEXt`, `iTXt`, `zTXt`, `eXIf`, `tIME`, `pHYs`, etc.), clears RGB at zero alpha, records `ConversionConfidence` (`verified` vs `assumed_srgb`) and publishes exclusively without overwriting.
- `export-png <input.capart> <output.png> [--resource <id>]`: validates `<input.capart>`, encodes the selected resource (defaulting to the rendered output) and publishes a new PNG via `save_new` hard-link commit, then verifies the written file on disk.
- `share <input.capart> <output.png | output.capart>`: refuses editable artifacts with unflattened visible annotations (`Exit 3`) rather than silently dropping visible edits or redactions; strips uncropped source pixels, hidden annotations, negative desktop coordinates and filesystem paths; writes a clean PNG or fresh-history `flattened_share` `.capart`; and independently verifies decoded pixels, zero-alpha clearing and raw output bytes for leakage.

## Exit codes

- `0`: operation and independent post-write verification succeeded.
- `1`: validation failure, corrupt/tampered input, symlink or reparse-point refusal, existing destination collision, budget exceeded or I/O failure.
- `2`: CLI argument or usage error.
- `3`: valid input requiring an unsupported feature, unsupported PNG format/color profile, unflattened visible annotations or unsupported no-follow filesystem.
