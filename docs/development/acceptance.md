# Acceptance and evidence

## Bootstrap

The [bootstrap readback](baseline.md#bootstrap-readback) records the root SHA, push checks, claimed label and protection settings verified before T01. B00 is the sole initial commit without a PR.

Use the [paired measurement protocol](benchmark.md) and [original patterns](../../tests/fixtures/README.md). Retain the registration sheet, failed attempts, commands, raw results and clock uncertainty privately. Publish only approved anonymous summaries. Separate build results, native harnesses and observed interactions in the [platform matrix](../platform-support.md).

## T02 library checks

Run `cargo test --locked -p sightparcel-core -p sightparcel-artifact` and the [standard checks](../../scripts/README.md). On each of Windows and macOS also run both commands below against the same revision.

```sh
cargo test --locked -p sightparcel-artifact
cargo test --locked -p sightparcel-artifact --no-default-features
```

| Evidence | Required observation |
| --- | --- |
| Core | Signed edges and padded input, normalization and blend rounding, compact crop lifetime, bounded allocation, checked counters and rejected stale callbacks |
| Simulated clipboard | A winning cancellation leaves the old contents intact. A winning clear reports the exact surviving formats or a cleared failure, even after late cancellation |
| PNG | Checked lengths, order, CRC and EOF, row-by-row equality, independent full-frame test decode with the same library, maximum side lengths, insufficient peak budget and mid-stream cancellation |
| Native file tests | New file matches prepared bytes, one concurrent winner, existing destinations and replacements survive, interrupted writes and cancelled saves leave no published image. Check actual directory contents. Unix also tests symlink refusal |

Record PR and main push Actions evidence separately, including both native file jobs. Simulated permission, unsupported-link and clipboard results cover program behavior only. Desktop acquisition, real clipboard transfers, external decoders, crash recovery and hardware timings remain unverified.

## T03 directory checks

Run `bash scripts/check.sh --bootstrap-schema` (after reviewing wheel hashes in `scripts/requirements-schema.txt`) plus both default and `--no-default-features` `sightparcel-artifact` tests and `cargo check --locked -p sightparcel-ffi --all-targets`.

| Evidence | Required observation |
| --- | --- |
| Publication and commit | Exclusive `.capart` creation refuses existing paths, writes `resources/<sha256>.png` then `manifest.json` then empty `COMMITTED` under `Session::commit`, and leaves zero output when cancelled before commit |
| Containment and links | Root, `resources/`, `manifest.json`, `COMMITTED` and resource PNG symlinks/reparse points, path traversal components, missing/non-empty `COMMITTED`, extra root files and orphan resources are rejected |
| Integrity and leakage | Single-buffer SHA-256 and PNG decode under shared `Budget`, zero-alpha RGB leakage rejected, `flattened_share` rejects retained source/annotations/non-zero origin, strict JSON rejects duplicate keys, BOM, floats, depth > 32 and > 2 MiB |
| Semantics and schema | UUIDv4, positive revision, branch/advance helpers, `1/16`-pixel geometry containment, derivation cycles/conflicts/stale revisions and structural errors are reported before `UnsupportedFeature`; `scripts/check_schema.py` and `test_schema.py` pass |

Unix symlink tests run on macOS/Linux; Windows reparse-point enforcement uses `FILE_FLAG_OPEN_REPARSE_POINT` and is verified on `fs_windows` CI. Unsupported platforms return `Error::UnsupportedFilesystem`.

## T04 CLI checks

Run `cargo test --locked -p sightparcel-cli` and `bash scripts/check.sh` (plus `fs_windows / verify` on CI).

| Evidence | Required observation |
| --- | --- |
| Explicit surface | `--help` exits `0`; empty invocation, unknown subcommands/flags and URI paths (`http://`, `https://`, `file://`) exit `2` with no capture or file mutation |
| External import | 8-bit sRGB RGBA and untagged RGB PNGs import cleanly with metadata chunks stripped and zero-alpha RGB cleared; `iCCP`, `cICP` (HDR), non-sRGB `gAMA` and 16-bit PNGs exit `3` with no output left behind |
| Export and no-clobber | `export-png` writes rendered or `--resource` PNG via hard-link commit, verifies readback and exits `1` without touching an existing destination |
| Verified share | `share` to `.png` or `.capart` strips source regions, hidden annotations, negative desktop offsets and paths, re-reads and verifies output pixels and bytes, and renders supported visible layers from source |

## T07a renderer and consumer

- Compare all 16 p16 phases with an independent distance oracle. Keep tile seams, clipped output, self-crossings, arrow junctions and two separately blended layers under exact pixel assertions.
- Verify fill before outline, hidden layer omission, reversible layer edits, stale versions, cancellation before commit and release of the shared reservation. Reject excessive work before expansion. Repeat the [work benchmark](benchmark.md#t07a-headless-work).
- Compare committed source digests and bytes across revisions. Check two independent descendants of one revision and a new history. Read Rust output and two valid layer orders using the [Python example](../protocol/consumer-guide.md).
- Render editable shares from validated source, ignoring obsolete preview recipes. Check crop, pixel bytes, PNG chunks and directory contents. Reject unsupported annotations and unknown features with exit `8` and work exhaustion with `4`. Reject APNG import with `3`. Keep real GUI results separate.

## T02m evidence boundary

Follow the [Intel run sheet](macos-first-capture.md). Verify local native Rust, C and Swift calls and both Mac CI job architectures independently. Run the permission-free harnesses only on matching hardware. Build-only slices, registration success, injected input and live Carbon events are distinct observations. Check that one external process reads the published bytes and executes a paste, and that an independent file read matches the expected selected region.

Bind the device run to the source commit and signed test executable digest. Reconcile changed files through the final PR and main commit in the external receipt. If any behavior changed, repeat the affected device trials before counting T02m as a prerequisite.

## First device

Use a synthetic diagram with a one-pixel grid, alpha transitions, known colors and a changing frame number. Record the exact tested commit and build, OS, CPU, RAM, display setup, permission state, clock and toolchain. Start with a single physical display on Intel macOS or Windows 11 x64. Test static and moving content in separate groups of at least 30 normal warm triggers per resolution.

1. Trigger, acquire, select and paste into another application. Decode and compare dimensions and pixels externally. Save a new PNG and repeat the comparison.
2. Verify denied and revoked permission, Esc during acquisition, rapid retrigger, late callbacks, existing destinations, staging failures, clipboard failures and both orders of cancellation versus commit. Confirm the actual external state after each case. Record intentional fault cases separately.
3. Confirm that no unselected frame remains reachable. Measure steady and peak resources, including native allocations. At hardening, repeat capture, cancel, copy and close 100 times.
4. Record successes divided by all normal triggers. Timeouts, partial copies, wrong pixels and external readback failures remain in the denominator. Use nearest-rank p50 and p95 on successes only. With no successes record N/A.

Each required group needs all normal attempts to succeed. Unexplained failures, wrong pixels, retained full screens, unauthorized side effects and actions after a winning cancellation block acceptance. Fix and retest the full group. Record any post-merge behavior change against the final squash commit.

## Device receipt

For each condition report the tested commit, build digest, normal successes/attempts, failure counts by reason, planned matches/attempts, successful min/p50/p95/max and a readback verdict. Include scope limitations and separate functional pass/fail from timing met/missed/unmeasured. Timeouts, unexpected cancellation or denial, partial output and failed paste all count against completion. With no complete successes use N/A for latency. Do not average percentiles across groups.

T02m and T02w each record their own first-device result. Before using it for T03, link the merged commit and recheck the tested behavior against that tree. T06 and T05 repeat the original protocol on their respective hosts. Expand samples near a boundary. Keep the original target when investigating any miss. A timing exception needs documented analysis and explicit acceptance of the limitation.

## Candidate targets

The [first Intel run](macos-first-capture.md) used a 4K panel with 5120 × 2880 capture frames. It supplies no timing evidence for either standard frame size. For 1920 × 1080 and 3840 × 2160 captured pixels respectively, aim for p95 at most 120/180 ms from hotkey to frozen overlay and 150/300 ms from selection to external clipboard readback. Measure file output separately. Cold startup targets p95 at most one second. Track idle polling, memory, copy count and frame intervals. Document and obtain acceptance of any timing shortfall independently of functional results.

For a preview, test reopening, changing an arrow, exporting flattened pixels and reading the directory independently. Exchange in both directions before claiming two-platform compatibility. Keep untested configurations out of the supported set.

| Other candidate targets | Measurement |
| --- | --- |
| 60 Hz interaction | Drag/zoom frame interval p95 at most 16.7 ms |
| Idle | No capture polling over 60 s and 10 min, mean CPU below 1% of one core and private memory or physical footprint at most 64 MiB |
| Peak and lifetime | Aim for at most two full copies. Track native and GPU allocations separately. At 100 cycles require no crash or deadlock and at most 10 MiB growth from steady state or explain a bounded cache |
| Lite size | Windows standalone release executable at most 8 MiB and single-architecture compressed Mac app at most 12 MiB. Record raw size, signing and system dependencies separately |

Keep the measured resolution, input method and sampling interval with each result. Investigate repeated regressions over 20% or budget overruns before expanding features.

## T06 checks

Use the [native ABI decision](../decisions/0007-macos-native-ffi.md) and [Intel regression record](macos-first-capture.md#t06-intel-regression). Require the checked C layout, byte bounds, one-shot transfer and token ownership tests in both native jobs. Verify a live owner blocked in a job can receive cancellation during shutdown and that a later worker gets a fresh session. Keep the consent, in-flight quit, pixel-exact receiver, no-overwrite, failure injection and retention traces tied to the signed local device test build. Do not attribute its measured footprint to the ordinary app or the entire graphics subsystem.
