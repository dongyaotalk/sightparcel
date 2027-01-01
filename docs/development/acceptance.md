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

## T07b macOS editor

Verify [the 1.1 ABI and document boundaries](../decisions/0008b-macos-edit.md) on a native worker. Test old and future versions, sizes, generation and layer checks, signed crop coordinates, cancellation during a repaint, replacement of an opened source, new revisions, nested output rejection and capacity reporting. An 8192-point zigzag over a 512-square source must fail preflight. The next arrow must succeed on the unchanged version. In Swift, cancel a shorter legal stroke during rendering from the other thread. Check a fresh session, repeated reopen and the final budget after shutdown.

Use only the [dedicated grid modes](../../hosts/macos/README.md#t07b-verification-modes) for device evidence. First exercise file-only editing, then the authorized single-window path. In the first window run the tools, undo, redo, store the layers and reopen. Leave share review, change the existing arrow, cancel an export and publish to new local paths. Check layer IDs, changed geometry, revision and resource hashes independently. Compare the PNG with CLI renders of the revision and flat share, the share resource and the receiver's clipboard bytes. Keep chooser automation, real physical keystrokes and cross-process paste as separate observations.

The Intel verification for source `26bd660e` used macOS 15.8.5 on x86_64 with 8 GiB, Xcode 26.3, SDK 26.2, Swift 6.2.4 and Rust 1.100.1. All ten FFI tests, the C harness and the Swift harness passed, including 16 editor worker wakeups and the cancellation and release cases. Both standalone artifact configurations passed. The file-only AppKit run used the full 1920 × 1080 synthetic selection. Reopening and editing produced a new revision and a clean local share with identical final bytes.

A local ad hoc test bundle from the same code then ran the menu-triggered live scenario on one physical 3840 × 2160 panel. The UI was 2560 × 1440 points at 2×. ScreenCaptureKit included only the dedicated synthetic window. It returned a 5120 × 2880 SDR frame with `assumed_srgb`. Every selected pixel matched the original static 1920 × 1080 grid before editing. Both the full frame and its provider were released. The second window reopened revision 1 and redrew its arrow. Revision 2 retained the same artifact ID, source PNG and four ordered annotation IDs. Only the arrow geometry changed. A cancelled PNG left no target. The next PNG, both CLI renderings of the updated image and the single share resource matched byte for byte (203,237 bytes). The independent AppKit receiver obtained those same clipboard bytes and pasted a 1920 × 1080 image. The fresh share had no source, layers or required features.

The driver used injected AppKit gestures and fresh test URLs. The live run did not exercise manual file panels or a physical shortcut. Earlier T06 coverage remains separate. This is one functional test on Intel. There is no T07b Apple Silicon device result, Windows UI claim or performance verdict. See [resource observations](benchmark.md#t07b-editor-observations).

## T08a pin model checks

Run `cargo test --locked -p sightparcel-core` and `bash scripts/check.sh`, plus the affected artifact and native macOS harnesses (`scripts/build_macos.sh --target x86_64-apple-darwin --run-tests` on Intel macOS). See [Decision 0009](../decisions/0009-pin-ownership.md).

| Evidence | Required observation |
| --- | --- |
| Shared views and zero clones | Multiple sibling pins share one `Arc<PinSource>` (`unique_source_count == 1`), keep independent desktop origin, zoom (`1:1` wheel snap, non-snapping continuous scale, `<5%` `initial_fit` floor), viewport/pan, opacity (`16..=255`) and hide/show state, preserve signed source coordinates via `view_to_source` and perform zero pixel copies across view changes |
| Full-frame release and 12-pin cap | 12 independent simulated 4K captures (`3840 × 2160` refcounted frame handles + `Budget` reservations) each crop a `256 × 256` selection and drop the full frame before commit; all 12 frame `Weak` handles are dead while all 12 pins remain open (`3 MiB` live, bounded peak), and a 13th pin is rejected with `Error::BudgetExceeded` without evicting existing pins |
| 6 × 4K sub-budget and recovery | Deduplicated `192 MiB` sub-budget inside `384 MiB` accepts 6 independent 4K canvases (`199,065,600` bytes), rejects the 7th independent 4K canvas while allowing a 7th shared view and a fresh 4K capture in global headroom, and recovers after closing the last view of one source (exercised both unscaled on `PinQuota` and end-to-end with real `Pixels` on a scaled simulated `Budget`) |
| Re-edit, cancellation and exit | `re_edit` restores original signed source coordinates and annotations with a fresh empty undo journal; late `Editor` edits cancel pending `prepare_replace`; valid `prepare_replace` updates in place at `12/12` slots; `close_into_editor` moves sole-owned pixels with zero copies; cancelled, revoked, topology-stale and cross-board operations release all slots and bytes; closing or dropping `PinBoard` leaves zero recall history and `budget.used() == 0` |

These headless model checks verify Rust ownership, view geometry and budget invariants only. They provide no native floating window, Spaces/fullscreen level, clipboard or physical device evidence, which belong to T08b and T08c.

## T08b macOS floating pins

Verify [internal ABI 1.2 and AppKit floating pins](../decisions/0009b-macos-pin.md) on a native worker without modifying `crates/capture-core`. Run the 12 `sightparcel-ffi` tests (including `pin_abi_layout_shared_views_export_reedit_and_replace` and `six_4k_pins_enforce_192mib_sub_budget_and_recover_after_close`), the C `AbiHarness`, and the Swift `BridgeHarness` (covering 12×4K provider release, 12-pin cap, hide lease release, zero-copy duplicate views, 6×4K dual-budget saturation/headroom/close recovery, zoomed unscaled PNG export, private-pasteboard clipboard pin, and a 100-cycle create/zoom/opacity/close loop).

For physical Mac evidence, use only the [dedicated T08b synthetic modes](../../hosts/macos/README.md#t08b-verification-modes): first `--device-test pin-fixture` (zero screen permission), then `--device-test pin` with `SCContentFilter(display:including:)` restricted solely to SightParcel's synthetic stimulus window.

The Intel verification for source `d2a3ba64d560b75ab51882e6b6325fd7685f3d51` used macOS 15.8.5 on x86_64 with 8 GiB, Xcode 26.3, SDK 26.2, Swift 6.2.4 and Rust 1.100.1 (`Device/SightParcel.app/Contents/MacOS/SightParcel` SHA-256 `7fa7ae7fd1927410d5e28a55021ebb28d24c6c6074c4f13251cf8263c50dcad6`, `BridgeHarness` SHA-256 `ba8c50704bfbcd10c8e44baa2abf353591b906e73f90d674b53c2c591aacda1f`).

- **Native harnesses**: All 12 Rust FFI tests, `AbiHarness`, and 4 consecutive runs of `BridgeHarness` passed with no outstanding buffer reservations (`capture_budget_used() == 0`) and zero banned optional frameworks linked.
- **Fixture-only AppKit trial (`pin-fixture`)**: Created a `1920 × 1080` floating `PinPanel` (`level 3`, `.canJoinAllSpaces`, `.fullScreenAuxiliary`), verified zero extra bytes on `pin_shared`, reopened in `EditorWindow`, drew an arrow, updated in place via `Update Pin` while preserving opacity `192`, exported `pin-fixture.png` (`192,437` bytes, `1920 × 1080` 8-bit RGBA, chunks `IHDR`/`sRGB`/`IDAT`/`IEND`, SHA-256 `0f83e270b6c5c4fb00b5cfc0647e892b0f65538b06d48d65391921114765ac9a`), and closed back to `budget 0` (`pin_fixture true`, `drained true`).
- **Live single-synthetic-window trial (`pin`)**: Captured only the isolated synthetic window on the 4K panel (`2560 × 1440` points at 2×, `5120 × 2880` SDR `assumed_srgb`), verified every selected `1920 × 1080` grid pixel, dropped the full `5120 × 2880` frame and provider (`released true`, `budget 8,294,400`) before creating the floating pin (`level 3`, `budget 16,588,800`), duplicated a shared view at `0` extra bytes, re-edited with an arrow and updated in place (`opacity 192`), verified byte-exact external clipboard paste (`edited_paste_ok`) in independent `BridgeHarness --receive-grid`, exercised explicit **Pin from Clipboard** (`pin_clipboard_ok`), and closed all pins leaving only the `192,437`-byte PNG handed to `NSPasteboard` (`pin_live true`, `drained true`). `pin-live.png` matched `pin-fixture.png` byte for byte (`0f83e270b6c5c4fb00b5cfc0647e892b0f65538b06d48d65391921114765ac9a`).

### Display allocation regression

On the same Intel Mac, source `f20060929365cb8c0febd6512346f4a1c05e274c` passed the 12 FFI tests, C and Swift harnesses, and the AppKit `pin-fixture` trial in an isolated build. The worker reused the verified editor preview for a 512 × 512 pin with only 2 MiB + 8 KiB left in the ledger. A rejected replacement preserved the original snapshot and pixels. A failed display allocation for a separate ingested pin left the existing pin count, source count and byte total unchanged. After close, the ledger returned to zero.

The fixture used a newly generated 1920 × 1080 grid and a private pasteboard. The duplicate shared the same display buffer and the editor updated pin 1 in place with opacity 192. The exported PNG matched the earlier live output byte for byte by SHA-256. The worker drained with zero outstanding reservations. The live capture and external paste results above apply to `d2a3ba6`. This follow-up did not request a new screen frame or use the general pasteboard.

Scope limits: injected AppKit events on one Intel 4K scaled display; no Apple Silicon device claim, no Windows UI claim, no multi-display seam test, and macOS WindowServer still governs exclusive full-screen spaces and system modal overlays. See [resource observations](benchmark.md#t08b-floating-pin-observations).

## T09a display geometry, timing and color

Run the following with the repository toolchain and the locked schema environment.

```sh
cargo test --locked -p sightparcel-core --test displays --test frame_timing
cargo test --locked -p sightparcel-artifact --test directory composite
cargo test --locked -p sightparcel-cli --test cli composite
bash scripts/check.sh
```

- Compare numbered synthetic pixels at 100%, 125%, 150% and 200% scales, including negative origins, shared edges, gaps, rotations and one-pixel crops. Verify explicit resampling, peak reservations, release on failure, cancellation and stale topology rejection.
- Inject monotonic acquisition intervals and optional system timestamps. Exercise moving numbered stripes, a static peer, pointer-only updates, missing or excessive skew and an explicit single-display fallback. Check exact sRGB strings and refusal for uncertain or transparent pixels.
- Check `composite-1` with the Rust and Python readers. Reopen the editable source across a revision. Reject contradictory geometry, an unrelated capture token and nontransparent gaps. Compare exported and shared PNG bytes and ensure the share contains no segment map.

These fixtures establish the [core contract](../decisions/0010-mixed-display-contract.md). Native multi-monitor capture, physical color accuracy, HDR conversion and device-specific timing tolerances remain unverified.

## T09b macOS display mapping and color clipboard

Verify [internal ABI 1.3, AppKit display mapping, frame timing policy and explicit color clipboard](../decisions/0010b-macos-display.md) on native Intel hardware without modifying `crates/capture-core` or `crates/capture-artifact`. Run the 14 `sightparcel-ffi` tests (including `tests/display.rs`), C `AbiHarness`, and Swift `BridgeHarness` (`CoordinateTests` + `DisplayTests`: AppKit bottom-left multi-display normalization, negative origins, rotations `0°/90°/180°/270°`, same-density seams, transparent gaps, mixed-DPI `SP_RESAMPLE` rejection vs explicit `SP_RESAMPLE_NEAREST` + `composite-1` `.capart` save/reopen, moving numbered color strip `SP_TIMING` rejection & single-display fallback, provider release, isolated text vs PNG clipboard writes, `assumed_srgb` `SP_COLOR` refusal, and topology epoch invalidation).

For physical Mac evidence, use only the [dedicated T09b synthetic modes](../../hosts/macos/README.md#t09b-verification-modes): first `--device-test display-fixture` (zero screen permission), then `--device-test display` restricted strictly via `SCContentFilter(display:including:)` to SightParcel's synthetic stimulus window.

The Intel verification for source `e4db5f29493c44a47f31f6279ff0bbad04612e4b` used macOS 15.8.5 on x86_64 with 8 GiB, Xcode 26.3, SDK 26.2, Swift 6.2.4 and Rust 1.100.1 (`Device/SightParcel.app/Contents/MacOS/SightParcel` SHA-256 `6b2283bd2c41f489d4a1811d93b433985e219611799bb40165c43736dea6d713`, `BridgeHarness` SHA-256 `acccb384a0f6ae91b6ecad6d8851493ceabdc38c7b5f4090245e515c98c2830b`).

- **Native harnesses**: All 14 Rust FFI tests, C `AbiHarness`, and Swift `BridgeHarness` (including `DisplayTests` and `CoordinateTests`) passed with `capture_budget_used() == 0` and zero banned optional frameworks linked.
- **Cross-process fixture trial (`display-fixture`)**: Tagged sRGB `#12ABEF` (`releases 1`, `budget 4`) and Display P3 `(189, 92, 77)` converted to `rgb(203, 85, 71)` (`releases 2`, `budget 4`) both pasted cleanly into independent `BridgeHarness --receive-grid` `NSTextView` (`text_paste_ok`, `.png == nil`); subsequent `1920 × 64` T01 grid PNG (`11,008` bytes) pasted cleanly into `NSImageView` (`marker 0 paste`, `.string == nil`); `assumed_srgb` refused exact HEX with `SP_COLOR` leaving pasteboard untouched (`fixture_assumed_refused true`, `epoch 1`), `display_fixture true`, `drained true`.
- **Live single-synthetic-window trial (`display`)**: On the single physical 4K display (`2560 × 1440` points at `2×`, `5120 × 2880` SDR `assumed_srgb`, `SCContentFilter(display:including:)` with `includeMenuBar = false`):
  - Trial 0 (`display-refuse-color`): recorded monotonic `SCScreenshotManager` interval `369,085 µs` (`stamp 0`); pressing `C` on `assumed_srgb` returned `error 15` (`SP_COLOR`) with `unchanged true`.
  - Trial 1 (`display-1px`): recorded monotonic interval `139,561 µs` (`stamp 0`); exact `0.5 × 0.5` pt (`1 × 1` Retina pixel) drag released the full `5120 × 2880` frame (`released true`, `budget 4` bytes), produced a `102`-byte PNG, and passed external `BridgeHarness --receive-grid` paste (`pixel1_paste_ok`, `.string == nil`).
  - Trial 2 (`display-grid`): recorded warm monotonic interval `71,300 µs` (`stamp 0`); `1920 × 64` grid selection passed `Grid.verify` and ABI 1.3 composition (`released true`), copied `11,008`-byte PNG, and passed external `NSImageView` paste in `39.5 ms` (`read ... marker 0 paste ...`, `.string == nil`, `display_live true`, `drained true`).

Scope limits: one physical unrotated 4K Intel display (`assumed_srgb` on macOS 15 `SCScreenshotManager`); physical multi-monitor seams, physical mixed-DPI panels, physical rotated displays, Apple Silicon physical devices and Windows UI integration (`T09c`) remain unverified. See [resource observations](benchmark.md#t09b-display-and-color-observations).

## macOS selection preview regression

Use the [paired protocol and build identities](benchmark.md#macos-selection-preview) with the [opt-in Device build](../../hosts/macos/README.md#paired-preview-measurements). Validate window visibility, response, independent output and frame release separately. Keep focus failures visible even when a fresh run succeeds.

- On the Intel Mac, 14 FFI tests, the C harness and the Swift harnesses passed. The preview tests render asymmetric, padded sRGB pixels at 1× and 2×, check all four corners, check identity with the original image and verify release after reset. P3 and a scale mismatch retain the drawing fallback.
- The complete paired run passed all 124 grid pastes, including four warm-ups. Two earlier control warm-ups timed out before the panel became key and left the pasteboard unchanged. The paired timings cover 30 measured copies per scene per path. A separate smoke test and the original T09b baseline are recorded in the benchmark.
- The new path completed the 100-operation retention test. All 50 external pastes and 25 independent file reads matched the grid. All 25 cancellations left the pasteboard unchanged. The snapshot was released before encoding on all 75 outputs. The ledger held at most 11,047 bytes between attempts, for the last transferred PNG.
- The seven fault cases matched their expected outcomes. Cancelling during acquisition discarded one late callback. Cancelling the overlay, a rapid retrigger, existing-file refusal, an unavailable parent and cancellation before copy or save also behaved as expected. Shutdown during acquisition cancelled cleanly. The separate display test rejected exact color on untagged SDR without writing and verified a one-pixel crop and grid paste. All processes drained.
- Testing used only a dedicated synthetic window. The visible check remains a software observation. This run makes no claim for a physical hotkey, cross-display capture, color calibration or performance targets at other frame sizes.

## R01 developer preview candidate (`macos-intel-source-preview`)

Verify [Decision 0011](../decisions/0011-preview-gates.md) and [preview-report.md](../release/preview-report.md) without modifying Rust core/artifact/FFI/Swift sources, Cargo version (`0.1.0-dev`), or the unfrozen `CaptureArtifact 0.1` schema:

- Run `bash scripts/check.sh` (including `scripts/tests/test_check_release.py` and `scripts/tests/test_read_artifact.py`), both `sightparcel-artifact` feature modes (default and `--no-default-features` plus `clippy -D warnings`), `cargo test --locked -p sightparcel-cli`, `bash scripts/build_macos.sh --target x86_64-apple-darwin --run-tests`, `cargo deny --locked --all-features check`, `python3 scripts/check_release.py`, and `CANDIDATE_SHA=<SHA> python3 scripts/ci_plan.py candidate`.
- Verify [user-flow.md](user-flow.md) (rehearsed Scenario A & B in `756.13 ms` with `0` errors and `0` file-type confusions, complementing reused live T06/T07b/T08b/T09b/#32 evidence) and [interoperability.md](interoperability.md) (4-way byte-identical PNG output, source digest invariance across revisions, dual-branch same-revision disambiguation, `composite-1` share stripping, stdlib Python reader pass, deterministic CLI exit `8` on unknown `required_features`, and `N/A` cross-OS Windows exchange).
- Verify original synthetic macOS screenshots ([screenshots/README.md](../screenshots/README.md)) contain strictly canonical `IHDR`/`sRGB`/`IDAT`/`IEND` chunks with zero unverified Windows/Linux screenshots.
- Per-target verdicts stay strictly separated: `GO` for headless Rust/CLI and macOS Intel source checkouts only; `NO-GO` for full multi-platform release, all binary distributions, physical Apple Silicon GUI, Windows, Linux, and `CaptureArtifact 1.0` freeze. Remote P3 (`release-check.yml`) on merged `S` requires the daily `03:17 UTC` scheduled Mac run on `S`, and `R03` must re-run full P3 on its final `S`.

## T10 macOS scrolling capture

[Decision 0012](../decisions/0012-bounded-stitch.md) describes the limits. Use the [native modes](../../hosts/macos/README.md#t10-verification-modes) with a separate private directory for each trial. [Measurements and raw feed times](benchmark.md#t10-bounded-scrolling) were recorded on 2027-01-01.

| Check | Observed result |
| --- | --- |
| Headless matching | Exact generated rows, sticky header and footer, scrollbar, duplicate frames, periodic ambiguity, reverse direction, missing overlap, insufficient contrast, changing content, overflow, budget, deadline and cancellation cases passed. The opt-in 32 MiPixel release test verified every pixel in two segments and zero retained ledger bytes. |
| Contract and outputs | Rust, Draft-07 plus Python semantic checks and CLI reject inconsistent scroll declarations. An editable revision preserves the source hash. Flattened sharing strips the source and critical feature. |
| Native Intel | ABI 1.4 C and Swift harnesses and 16 Rust FFI tests passed. Checks include a metered preview with release, direct editor and pin transfer, PNG publication of part one, cancellation before publication of part two, faulted finish refusal and stale token checks. |
| Local fixture | `scroll-fixture` saved and reopened a 160 × 300 editable capture from five distinct frames, exported a PNG and returned to zero ledger bytes. |
| Physical interaction | A user clicked once and scrolled inside the synthetic document underneath the border. The document received 63 nonzero wheel events, moving by 106 points. Five accepted frames grew from 960 to 1172 pixels at 2×. The visible Stop cancelled without a clipboard change. This development-build run preceded the block-storage optimization and final output checks. |
| Optimized device build | `scroll` used only the included synthetic window. WindowServer hit testing selected the underlying window and the visible control was disjoint. Six 1280 × 960 region frames produced a 1280 × 1960 source with a 56-pixel header, verified sRGB and minimum confidence 9898 basis points. The test found zero matching border-color pixels. The independent AppKit receiver pasted the expected dimensions. Cancellation and periodic-pattern refusal (19) left the clipboard unchanged. Zero sample requests followed Stop over one second. |
| Readback | The editable directory had one source and a COMMITTED marker. The CLI validated both editable and flattened output. Source PNG, CLI export and shared PNG matched byte-for-byte at 277687 bytes and SHA-256 `e2ead171798b12e6f81eb9ee32fa8197187255a92895e21eec5a07d90507948c`. Python independently validated both manifests. |

The first live trial rejected changing glyph edges on a redrawn page. The final stimulus rasterizes the same original static text once at backing resolution. Matching thresholds were retained. Device trials used a single synthetic window and direct test URLs. Third-party applications, system save-panel interaction, arbitrary web pages, multi-screen scrolling, physical Apple Silicon, Windows and Linux were not tested. Release scope remains the historical R03 Phase A snapshot.

## UX01 macOS selection controls, quick pin and scroll precheck

Verify [Decision 0013](../decisions/0013-macos-selection-controls.md) on native Intel macOS without modifying Rust core/artifact/FFI crates, `CaptureArtifact 0.1` schema, or the `0.1.0-preview.1` Phase A snapshot.

| Check | Observed result |
| --- | --- |
| Geometry (`CoordinateTests`) | Exact `1×` and `2×` `viewRect(forPixels:in:)` round-trips (`217 × 148 pt` -> `217 × 148 px` / `434 × 296 px`), odd-pixel `0.5 pt` alignment at `2×`, edge clamping, zero-drift `translatePixels`, and all 8 `resizePixels` handles including reverse-drag flipping and `1 × 1 px` minimum span passed. |
| Visual hierarchy & readbacks (`OverlayTests`) | At both `1×` and `2×`, a `217 × 148 pt` selection verified top-left read-only pill text (`217 × 148 px` and `434 × 296 px · 217 × 148 pt`), all 8 handle + interior + circular Pin + crosshair cursor roles, zero-leakage PNG file readback, private pasteboard PNG readback, and floating Pin RGBA readback matching pure source pixels byte-for-byte. Dragging the `NE` corner across and releasing over the circular Pin button resized only without pinning; press+release outside Pin ignored; single-click Pin confirmed `.pin` exactly once. |
| Interaction & edge cases (`OverlayTests`) | Both `verifiedSrgb` and `assumedSrgb` passed all four layout scenarios: `(210, 280, 320, 180)` outside toolbar; bottom-edge move to `(210, 0, 320, 180)` flipping toolbar above with zero overlap and zero dimension drift; single-click interior retain; blank interior double-click `.pin` once; `1 px` and `Shift` `10 px` arrow nudges; mid-drag `Esc` rollback without cancelling capture; `R` in-memory restore; tiny `8 × 8 pt` interior move with Pin fallback in toolbar; full-screen draggable fallback toolbar; wrapped notice `<= 620 pt` preserving `assumed_srgb`; and `reset()` releasing `Frozen` and `loupeImageLayer.contents` back to `capture_budget_used() == 0`. |
| Inline scroll precheck & copy (`OverlayTests` + `ScrollCaptureTests`) | Pressing `S` on `(40, 30, 1200, 660)` in a `1280 × 720` frame refused inline with `76 pt` guidance while keeping `Overlay` and the selection editable; first `Esc` dismissed the notice; resizing via `SW`/`NE` handles to `(120, 100, 1000, 500)` succeeded on retry `S`. `ScrollControlPanel` verified `"取消长截图"` label and unsaved-discard disclosure (`"放弃未保存"`). |
| Permission-free AppKit fixture (`ux01-fixture`) | `SightParcel-DeviceTest --device-test ux01-fixture` on Intel macOS 15.8.5 (Xcode 26.3, SDK 26.2, Swift 6.2.4, Rust 1.100.1) exercised real `Overlay`, `R` restore, `+1 px` arrow nudge, circular Pin click, Rust PNG save, private pasteboard PNG parity, and real `PinPanel` creation & close (`ux01_fixture_ok file true clip true pin true bytes 119684 budget 0`, `ux01_fixture true`, `drained true`). `ux01-fixture.png` verified `434 × 296`, `119,684` bytes, canonical chunks `IHDR`/`sRGB`/`IDAT`/`IEND`, SHA-256 `a99fdf3f4b8ab45deeb4f2b356d45d7b840e426e80f9a388ca56b741d8dcd907`. |

Scope limits: single unrotated SDR display on Intel macOS using synthetic/offscreen AppKit harnesses and permission-free `ux01-fixture` (zero live desktop pixels captured). Physical multi-display seams, rotated panels, live working-desktop interaction, Apple Silicon physical GUI, Windows and Linux remain unverified. Release scope remains the historical R03 Phase A snapshot.

## UX02 macOS status menu, adaptive toolbar, localization and accessibility

Verify [Decision 0014](../decisions/0014-macos-capture-toolbar.md) on native Intel macOS with the locked Rust toolchain. The tested host was macOS 15.8.5 on `x86_64` Macmini8,1 with 8 GiB, Xcode 26.3, SDK 26.2, Swift 6.2.4 and Rust 1.100.1. All Rust build commands used `CARGO_BUILD_JOBS=1`.

| Check | Observed result |
| --- | --- |
| Native app and ABI | `CARGO_BUILD_JOBS=1 bash scripts/build_macos.sh --target x86_64-apple-darwin --run-tests` passed. The app bundle inventory contained the icon and menu template and verified `CFBundleLocalizations` as `en` and `zh-Hans`. All 16 `sightparcel-ffi` tests and the C `AbiHarness` passed. |
| Swift regression harness | `BridgeHarness` passed coordinate and UX01 overlay tests, the UX02 menu/toolbar suite, editor tests, pin tests, display tests, scroll tests, lifetime checks and two worker shutdown runs. It returned with `capture_budget_used() == 0`. |
| Status menu | Tests covered idle Start Capture ordering without a Ready row, native shortcut-column state and recovery after conflict, capture/cancel/commit/editor states, permission recovery, four pin visibility states, disabled reasons, and metadata-only PNG/TIFF clipboard availability. The menu does not read clipboard image bytes while checking availability. |
| Toolbar layout and controls | Synthetic `217 × 148 pt` selection tests passed centered placement, horizontal clamping near both edges, above-selection placement at the bottom edge, non-overlap with badge and floating Pin, and folded placement in a `320 × 240 pt` viewport. Tests verified fixed disabled Undo position, distinct Cancel role, prominent rightmost Copy, a reachable low-frequency color menu and exact-color refusal for `assumed_srgb`. |
| Localization and accessibility | Swift tests passed in `zh-Hans` and `en`, including status/error/permission/save copy, editor tools 1–4, six color swatches, four stroke widths, disabled Undo/Redo stability, tooltip and accessibility labels/help, selected-state values, Tab/Shift-Tab order and Space/Return activation. Toolbar surface checks passed in `.aqua` and `.darkAqua`. |
| UX02 permission-free AppKit fixture | The opt-in device build passed `--device-test ux02-fixture` with `menu true toolbar true file true clip true`, `119,692` output bytes, `budget 0`, `ux02_fixture true` and `drained true`. The private-pasteboard PNG was `434 × 296` RGBA and SHA-256 `57683bc2d8fbdc50fde8e6d425e6cfc002a2a8ee5a526f0f98b9b5ad997f2383`. |
| UX01 fixture regression | The same opt-in build passed `--device-test ux01-fixture` with `file true clip true pin true`, `119,684` output bytes, `budget 0`, `ux01_fixture true` and `drained true`. The `434 × 296` PNG retained SHA-256 `a99fdf3f4b8ab45deeb4f2b356d45d7b840e426e80f9a388ca56b741d8dcd907`. |

The native and device fixtures used synthetic pixels, injected AppKit events and private pasteboards. No live working-desktop frame or general-pasteboard content was used. Manual interaction on a physical display, Apple Silicon GUI behavior, Windows and Linux remain unverified. UX03 inline annotation and continuous capture are covered below.

## UX03 macOS inline annotation and continuous capture

Verify [Decision 0015](../decisions/0015-macos-inline-annotation.md) on native Intel macOS with the locked Rust toolchain. The tested host was macOS 15.8.5 on `x86_64` Macmini8,1 with 8 GiB, Xcode 26.3, SDK 26.2, Swift 6.2.4 and Rust 1.100.1. All Rust build commands used `CARGO_BUILD_JOBS=1`.

| Check | Observed result |
| --- | --- |
| Rust checks | `CARGO_BUILD_JOBS=1 bash scripts/check.sh` passed `cargo fmt --check`, workspace `cargo clippy --locked --all-targets -- -D warnings`, workspace `cargo test --locked`, schema validation and all 61 Python tests. `cargo test --locked -p sightparcel-artifact --no-default-features` and its `--all-targets -- -D warnings` clippy passed. `cargo deny --locked --all-features check` reported advisories, bans, licenses and sources ok; `python3 scripts/check_release.py` passed for `0.1.0-preview.1`. |
| Internal ABI 1.5 | `capture_api_version()` returns `65541`; C `AbiHarness` and Swift `Bridge` verify the version and reject minor 6. `crates/capture-ffi/tests/editor.rs::inline_geometry_is_local_bounded_and_versioned` verified crop-local 1/16 px export for rectangle, line, arrow and pen, version gating, replacement, undo, capacity/overlap/null rejection and `SP_STALE` for unrendered or mismatched tickets. Existing display, pin and scroll contracts remain at their prior minor acceptance through 1.5. |
| Swift regression harness | `CARGO_BUILD_JOBS=1 bash scripts/build_macos.sh --target x86_64-apple-darwin --run-tests` passed the C ABI/owner/token checks, all Swift coordinate/overlay/editor/pin/display/scroll suites, two worker shutdown runs, and the UX03 unit tests: first-stroke pending handoff and deferred Return, frozen release, selection lock, expected 1/16 px geometry without jump, endpoint and body `Shift` constraints, rectangle square resize, delete/undo/redo buttons and keys, failed-copy retention and retry, `assumed_srgb` notice retention, 6 swatches/4 widths, 320 pt folded toolbar (`<= 304 pt`) with overflow menu and both languages. `capture_budget_used()` returned to `0`. |
| Permission-free AppKit fixture (`ux03-fixture`) | The opt-in device build passed `SightParcel-DeviceTest --device-test ux03-fixture` on the Intel host with a synthetic `2560 × 1440` `2×` sRGB frame and private pasteboard: `ux03_inline_geometry true frozen_released true budget 1998308 full 14745600`, `ux03_inline_edit endpoint true undo true redo true`, `ux03_png bytes 122792 dims true board true stroke true`, `ux03_inline_copy retained true copied true png true`, `ux03_inline_cleanup true budget 0 error -`, `ux03_continuous fresh true closed true budget 0`, `ux03_fixture true`, `drained true`. The copied PNG was `434 × 296` RGBA with visible red arrow pixels and exact private-pasteboard byte parity; the fresh pen capture after copy contained only its own document. |
| UX01/UX02 regression fixtures | The same opt-in build passed `ux01-fixture` (`file true clip true pin true bytes 119684 budget 0`) and `ux02-fixture` (`menu true toolbar true file true clip true bytes 119692 budget 0`), each with `drained true`. |
| Performance and resource observations | The Rust ledger fell from the full-frame `14,745,600` bytes captured by `Frozen` to `1,998,308` bytes once the first stroke entered the inline document (the source crop plus render/editor working storage, with the full-resolution reference unavailable to the overlay), then to `0` after closing the inline document; the fixture's second capture also returned to `0`. The encoded `434 × 296` output was `122,792` bytes. Process samples at fixture start and after the second capture were `rss 23.9 → 52.0 MiB`, `footprint 7.2 → 27.8 MiB` with `budget 0`; these include warm AppKit/window/pasteboard caches and are not an isolated UI-memory comparison. No dedicated interactive latency benchmark was run; first-stroke handoff and queued edits completed within the harness timeout. |
| Scope | Issue-first development branch, Rust ABI 1.5, Swift host and tests, docs and fixture only; no CaptureArtifact schema change, no new dependencies/assets, no UX04 tools, no signing or release action. |

The fixture used injected AppKit events, synthetic pixels and a private pasteboard. Not directly automated or tested: manual interaction on a physical display (pointer feel, multi-window focus during live capture), the `NSSavePanel` interactive path, live transfer into a visible editor window and editor-open capture-trigger guidance inside a running app (implemented in the host and covered by compilation plus shared-history/editor checks), live desktop pixels, Apple Silicon GUI, Windows and Linux. At the UX03 snapshot, UX04 tools remained unimplemented; UX04 is covered in the following section.


## UX04 macOS annotation tools

Verify [Decision 0016](../decisions/0016-macos-annotation-tools.md) on native Intel macOS with the locked Rust toolchain. The tested host was macOS 15.8.5 on `x86_64` Macmini8,1 with 8 GiB, Xcode 26.3, SDK 26.2, Swift 6.2.4 and Rust 1.100.1. All Rust build commands used `CARGO_BUILD_JOBS=1`.

| Check | Observed result |
| --- | --- |
| Rust checks | `CARGO_BUILD_JOBS=1 bash scripts/check.sh` passed `cargo fmt --all -- --check`, workspace `cargo clippy --locked --all-targets -- -D warnings`, workspace `cargo test --locked`, schema validation (`Schema OK`) and all 63 Python tests. `cargo test --locked -p sightparcel-artifact --no-default-features` and its `--all-targets -- -D warnings` clippy passed. `cargo deny --locked --all-features check` reported advisories, bans, licenses and sources ok; `python3 scripts/check_release.py` exited `0` for `0.1.0-preview.1`; working-tree scope check passed with 54 allowed paths and 46 changed paths. |
| Rust tool coverage | `sightparcel-core` annotation/coverage tests passed UX04 geometry validation, step derivation, immutable mask history, text mask rendering, ellipse, translucent highlighter, mosaic, steps including 1/999, text rendering and crop clipping. `sightparcel-artifact` tests passed `annotations-2` feature binding, mask round-trip, revision reuse, unreferenced-mask removal, flattened share stripping of source/text/masks and pixel equality. `sightparcel-cli` tests passed export-image and share pixel parity with the Rust renderer and verified share text/mask/source removal. `sightparcel-ffi` editor tests passed six new object kinds, geometry/mask copy, undo/redo, `mask_len == 0` move reuse, save/reopen pixel and mask equality, invalid-request rejection and zero budget after close. |
| Internal ABI 1.6 | `capture_api_version()` returns `65542`; C `AbiHarness` and Swift `Bridge` verify the version, reject minor 7 and check `CaptureEditV2` (104 bytes), `CaptureGeometryInfoV2` (48 bytes) and `CaptureAnnotationV2` (112 bytes) layouts. `crates/capture-ffi/tests/editor.rs::ux04_v2_annotations_text_masks_undo_save_and_reopen` passed; existing display, pin, scroll and 1.0–1.5 FFI tests remain passing. |
| Swift regression harness | `SIGHTPARCEL_DEVICE_TESTS=1 CARGO_BUILD_JOBS=1 bash scripts/build_macos.sh --target x86_64-apple-darwin --run-tests` passed the C ABI/owner/token checks, all Swift coordinate/overlay/UX01/UX02/UX03/UX04 suites, editor, pin, display, scroll, lifetime, two worker shutdown runs and `capture_budget_used() == 0`. UX04 unit checks covered system-font text masks (Chinese fallback, missing-glyph rejection without tofu, oversized rejection), ellipse/highlighter/mosaic/step/text creation, move, Shift resize, edge clamping, double-click text and step re-editing without pin, step numbering through undo/redo/move/edit/999 rejection, highlighter alpha preservation, mosaic warning, copy isolation, overflow menu and bilingual strings. |
| Permission-free AppKit fixture (`ux04-fixture`) | The final `-O` device build passed `SightParcel-DeviceTest --device-test ux04-fixture` with a synthetic `2560 × 1440` `2×` sRGB frame and private pasteboard: `ux04_inline_open frozen_released true budget 2172388 full 14745600`, `ux04_text editor_open true added true mask true undo true redo true reedit true`, `ux04_text_ok true`, `ux04_step seq [1, 2, 3] next4 true undo true undo2 true derived2 true edit true limit true nopin true`, `ux04_step_ok true`, `ux04_mosaic warn true ok true`, `ux04_copy copied true png true objects 6 bytes 146483`, `ux04_inline_cleanup true budget 0 error -`, `ux04_continuous fresh true closed true budget 0`, `ux04_editor_step1 true step2 true edit true limit true`, `ux04_editor_move moved true undo true redo true`, `ux04_editor_clean true error -`, `ux04_fixture_ok true detail`, `ux04_fixture true`, `drained true`. The copied `434 × 296` PNG was `146,483` bytes and matched the private pasteboard; the fresh second capture contained only its new text and a different mask. |
| UX01–UX03 regression fixtures | The same final device build passed `ux01-fixture` (`file true clip true pin true bytes 119684 budget 0`), `ux02-fixture` (`menu true toolbar true file true clip true bytes 119692 budget 0`), and `ux03-fixture` (`ux03_inline_geometry true frozen_released true budget 2172388 full 14745600`, `ux03_inline_edit endpoint true undo true redo true`, `ux03_png bytes 122792 dims true board true stroke true`, `ux03_inline_copy retained true copied true png true`, `ux03_inline_cleanup true budget 0 error -`, `ux03_continuous fresh true closed true budget 0`, `ux03_fixture true`), each with `drained true`. |
| Compatibility and rejection | The baseline UX03 CLI built from `9769318` rejected a valid new `annotations-2`/`mask` artifact for `validate`, `export-image` and `share` with exit `1` and `invalid manifest: unknown annotation geometry kind`, writing neither output file. The new CLI validated the same UX04 artifact (exit `0`) and a legacy unannotated plus an `annotations-1` rectangle artifact (exit `0`); the baseline CLI also validated both legacy artifacts (exit `0`), and new `export-image` of the unannotated legacy artifact matched the original PNG byte-for-byte. |
| Performance and resource observations | The Rust ledger fell from the full-frame `14,745,600` bytes captured by `Frozen` to `2,172,388` bytes once inline editing began, then to `0` after closing the inline document and to `0` after the next capture and after closing the full editor. First-stroke held storage was `174,080` bytes above the historical UX03 observation (`2,172,388` vs `1,998,308`), reflecting the extended editor fixed slots and mask-aware state. The copied `434 × 296` output with six objects and a text mask was `146,483` bytes (`23,691` above the single-arrow UX03 PNG). Fixture process samples at start and after the full editor were `rss 23.0 → 96.3 MiB`, `footprint 6.9 → 70.9 MiB` with `budget 0`; these include warm AppKit, window, font and pasteboard caches and are not an isolated UI-memory comparison. No dedicated interactive latency benchmark was run; first-stroke handoff and queued edits completed within the harness timeout. |
| Scope | Issue-first development branch, Rust core/artifact/FFI/CLI, schema, macOS host/tests, docs and fixture only; no new dependencies, fonts or assets, no format freeze, no UX05, and no signing or release action. |

The fixtures used injected AppKit events, synthetic pixels, native AppKit text fields without a live input-method process, and a private pasteboard. Not directly automated or tested: live Chinese input-method candidate-window composition on a physical desktop, manual pointer interaction on a physical display, the `NSSavePanel` interactive path, live transfer of an inline document into a visible editor window, physical Apple Silicon GUI, Windows and Linux hosts, and UX05. Development stops at UX04.
