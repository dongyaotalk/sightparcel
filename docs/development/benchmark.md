# Capture measurement protocol

T01 defines a protocol and verifies the arithmetic with synthetic input. The [Intel trial record](macos-first-capture.md) separates device measurements from fixture tests. The [summary script](../../scripts/bench_capture.py) reads existing records. It has no desktop control or capture functions.

## T02 library baseline

Account for borrowed bytes, owned frame, compact selection, worker scratch and full encoded capacity at their actual overlapping lifetimes. The [pixel contract](../decisions/0003-core-pixel-contract.md) defines the shared ledger. The [PNG contract](../decisions/0003a-png-output.md) includes a streaming readback in preparation. Include it in future PNG-ready latency. Report file synchronization and publication separately.

The synthetic tests verify reservation release while a small selection or encoded output survives. They exercise independent maximum width and height under 3 MiB. They do not measure process memory or full-canvas throughput. The [dependency ledger](../../THIRD_PARTY.md#t02-cargo-dependencies) records an isolated build and size estimate. T02 included no capture or paste trials.

## Intel probe

Record the physical panel dimensions in pixels (owner confirmation or preferred display timing), the logical desktop in points, the backing scale, the acquired frame dimensions and the output crop separately. Use the acquired width and height for the `resolution` group. A 4K panel showing 2560 × 1440 points at 2× yields a `5120x2880` group when the capture returns those dimensions. Only an actual 3840 × 2160 frame qualifies for the 4K timing group. Leave unknown panel details unverified.

Use the [T02m run sheet](macos-first-capture.md). The opt-in device bundle emits only stage times, outcomes, anonymous trial numbers, marker state and resource counters. The controller and external reader use the same system uptime in integer microseconds. Record the cost of launching a process separately. A menu action dispatched by the probe is a menu trial. Only a Carbon callback counts as a hotkey.

After the frozen image has been drawn, flush the layer transaction and wait for at least two display-link ticks. Require a key panel at the capture level, a visible window, visible occlusion state and the correct first responder before dispatching the drag. Abort if presentation takes more than two seconds. This is a conservative software proxy for visibility with frame-interval uncertainty and scheduling jitter. It cannot establish physical photon timing. Include conversion, worker scheduling, the synthetic guard, encode, clipboard write or link and the independent reader in their respective intervals. Record file checks separately. The external AppKit receiver decodes using ImageIO and performs a paste action into an editable image view. Any mismatch stops the group.

## Plan a paired run

1. Register the trial IDs, expected outcomes, device configuration, stimulus, crop and trigger order before collecting data. Keep a private run sheet. Assign new IDs for retries and reconcile every ID with the exported rows before reporting. The script cannot detect a row that was never exported.
2. On a single display, pair the same [test patterns](../../tests/fixtures/README.md), pixel crop, permission state and target application across three builds. **S0** identifies one approved reference by source SHA or exact package hash and edition. Keep the upstream Zig and Windows C++ lines distinct. **B0** identifies the same device's OS capture tool or another approved control. The **candidate** identifies the new implementation by build and commit. Record unavailable comparisons as N/A. Avoid running unreviewed software.
3. Plan separate 1920×1080 and 3840×2160 groups. Verify a 1:1 mapping from grid pixels to captured pixels. Alternate the order of the available builds within each pair to limit warm-up bias. Record pair indices in the private run sheet. Split warm/cold, static/dynamic, menu/hotkey and clipboard/save. Never combine different hardware, builds, permissions, resolutions or format sets. Give a changed configuration a new device or build code.
4. Register at least 30 normal triggers **per claimed condition**. First-device acceptance requires at least one actual resolution with 30 warm static and 30 warm dynamic triggers, external paste plus saved PNG verification. Record other conditions as untested. At hardening and preview include all claimed conditions, cold starts, and a separate 100-cycle retention check. See [acceptance](acceptance.md).

### Run sheet

| Record | Required detail |
| --- | --- |
| Configuration | Anonymous device code, OS/build, native architecture, CPU, RAM, GPU, display size and pixel mode, scale/DPI, rotation, color profile, HDR and refresh rate |
| Build | Source SHA, artifact hash, edition/features, target, native or translated, toolchain, command and flags, strip/LTO, compressed and installed bytes, signing and packaging state |
| Input | Pattern, seed, decoded hash, changing-frame sequence and cadence, crop, cursor policy, permission state and hotkey or menu |
| Timing | One monotonic clock domain, source and units, synchronization method, probe overhead, polling interval, estimated error, deadline and paste destination code |
| Resources | Per-stage acquisition, encoding, copy and commit spans, full-frame copy count, explicit buffer reservations and peaks, CPU/GPU use, idle and end-of-loop measurements |
| Memory | macOS physical footprint and RSS separately, Windows working set and committed bytes separately. Record units, sampling method, baseline, peak and final values |
| Outcome | Expected and actual status, each prepared and transferred format, independently decoded pixel check, paste outcome, save outcome, failure code and retry ID |

Keep raw timings and resource traces private. Use anonymous short codes in the input. Never collect window titles, paths, user identifiers or real screen content. Separate codec or allocation microbenchmarks from end-to-end interaction. A format-ready delta can include scheduling and conversion. Use separate spans to isolate encoding or copying. If a control hides internal stages, retain its observable metrics and missing values in the run sheet. Do not invent timestamps to feed the parser.

## Trial file

Use one UTF-8 JSON array of objects or a CSV file with one header. Both require exactly the columns below. Unreached or inapplicable values are empty CSV cells or JSON null. Times are nonnegative integer **microseconds** on the same monotonic clock, at most 2^63−1. The following tiny values are arithmetic examples only.

```csv
trial_id,device,platform,build,resolution,temperature,scene,trigger,action,formats,expected,status,reason,readback,t_launch,t_ready,t_trigger,t_frame,t_visible,t_interactive,t_confirm,t_png,t_dibv5,t_commit,t_read,t_paste
t5,mac01,macos-x64,synthetic,1920x1080,warm,static,hotkey,copy,png,success,success,,ok,,,100,101,105,140,200,201,,201,205,250
t6,mac01,macos-x64,synthetic,1920x1080,warm,static,hotkey,copy,png,success,timeout,no_frame,not_run,,,100,,,,,,,,,
t7,mac01,macos-x64,synthetic,1920x1080,warm,static,hotkey,copy,png,cancelled,cancelled,escape,not_run,,,100,,,,,,,,,
```

```sh
python3 scripts/bench_capture.py trials.csv
python3 scripts/bench_capture.py trials.json
python3 -m unittest discover -s scripts/tests -p test_bench_capture.py
```

- `trial_id` is globally unique within the input. Use 1–96 characters for this ID and for `device`, `platform` and `build`. Start with an ASCII letter or digit. Subsequent characters may also include dots, hyphens and underscores. The three codes reference the run sheet.
- Group by those three codes, `resolution` in WIDTHxHEIGHT pixels, `temperature` (cold/warm), `scene` (static/dynamic), `trigger` (hotkey/menu), `action` (copy/save), `formats` (png/png+dibv5) and `expected`. Use PNG for saves. The dual clipboard path requires both formats.
- Set `expected` to `success` for every normal trigger. Planned cases use `cancelled`, `denied` or `fault:STATUS:REASON` with a precise predeclared error, partial, timeout, read_failed or paste_failed outcome. For example, `fault:error:disk_full` matches only that failure. Record unexpected results without reclassifying the plan.
- `status` is success, cancelled, denied, partial, timeout, read_failed, paste_failed, error or crash. Supply a lowercase reason code on every failure and leave it empty on success. Use `readback` of `ok` only for complete independent readback, `failed` for a read_failed trial, or `not_run` when a complete check could not be attempted. On a partial clipboard transfer also record exactly which formats survived and their separate readback in the run sheet.

### Stage order and deltas

| Fields | Meaning | Reported origin |
| --- | --- | --- |
| `t_launch`, `t_ready` | Cold process start and ready for a hotkey. Leave both empty for warm trials | Startup from launch |
| `t_trigger`, `t_frame` | Trigger and first valid frame | Frame from trigger |
| `t_visible`, `t_interactive` | Complete frozen content visible, then drag selection accepted. An empty overlay does not count | Overlay and interactive from trigger |
| `t_confirm`, `t_png`, `t_dibv5` | Selection confirmation and each requested format ready. Formats may finish in either order | Each format from confirmation |
| `t_commit`, `t_read` | Commit finished and all required formats read and verified independently. For save use the published file and an independent decoder | Commit and external read from confirmation |
| `t_paste` | Actual successful paste into the other application, checked separately from clipboard ownership | Paste from confirmation, copy only |

Every row requires a trigger. Record the reached prefix on failures and leave later milestones empty. Record a failed launch separately if no trigger was possible. All applicable milestones are mandatory on success. A partial commit still needs the format preparation times and commit end. One malformed trial invalidates the input. A parser exit of zero indicates a valid report even if every measurement failed.

## Interpret the JSON

For `normal` groups divide full successes by all normal triggers, including unexpected denial, cancellation, timeout, crashes, partial output and read/paste failure. Report counts, reasons and completion rate. Compute latency only from fully successful trials. Sort each metric and take rank ceil(p × n / 100) starting at 1, with minimum and maximum. With no successes `latency_us` is null (N/A). The synthetic 27/30 CLI check gives 0.9 completion, three timeouts and p95 at item 26 of 27. For 30/30 p95 is item 29. The three-row example above gives one success in two normal attempts and one matched planned cancellation.

For `planned` groups report matched and mismatched outcomes and the expected-result rate separately. Always check external side effects, privacy and resource release independently. A matching status alone cannot prove that a cancellation was safe. Compare results with the predeclared [device criteria](acceptance.md) before making any claim.

## Intel hardening protocol

Repeat the same 5120 × 2880 window inclusion, grid, scale, trigger and external paste procedure as the first host. Split process-cold from resident trials. For cold starts take a monotonic timestamp immediately before the launch request and the matching uptime timestamp when the menu and shortcut have been installed. This includes Launch Services overhead and does not flush OS caches. Record the first capture in each fresh process. Measure the two scene types separately. Report independent file trials separately from clipboard publication.

Record panel initialization, frozen background draw and window ordering. Require a completed draw and the normal display-link and responder checks before calling the panel interactive. A count of draws in this short synthetic drag does not measure continuous pointer frame rate.

Run a separate 100-cycle retention series in one process. Repeat a static copy, a selection cancellation, a changing copy and a static save 25 times. Sample resident bytes, physical footprint and the core ledger before the series and at each boundary. Compare the same phase after 20 and 100 operations. Allow three seconds to settle at the end. Sample external RSS throughout, including active work. Keep the provider release test and the separate small-selection hold. Report process footprint independently from mapped pages and the explicit application ledger.

## T07a headless work

Run `cargo test --locked --release -p sightparcel-core --test work uhd_stack -- --nocapture`. The test constructs 4096 overlapping filled rectangles on a synthetic 3840 × 2160 canvas. The timer covers validation and rejection before mask or output allocation. It excludes fixture construction. The same layers on an interior 3 × 4 crop cost 49,152 candidate visits, 4096 fragment/tile pairs and 786,432 samples.

On the Intel development machine, one optimized run with Rust 1.100.1 rejected the full stack in 1.134 ms. This is a single preflight observation. It provides no frame-rate or display latency evidence. The CLI regression separately checks exit 4 and absence of any output file.

## T07b editor observations

Record the worker's charged buffers separately from the process resident size and physical footprint. Compare at equivalent stages after closing each document. AppKit, the window server and allocator caches have distinct lifetimes. A zero ledger after close verifies release of charged buffers only. These short runs do not establish a steady-state performance result.

On the Intel machine the ordinary single-slice release executable at `26bd660e` was 2,625,304 bytes. A local DEFLATE size check of the development app bundle was 994,345 bytes. The file-only synthetic run returned to zero charged bytes after each of two editor windows. The second close sampled 88,887,296 resident bytes and 20,750,336 physical footprint bytes. The test bundle includes extra instrumentation. No signing for distribution or packaging is implied.

The separate single-window capture trial released its 5120 × 2880 frame before editing. The worker retained 8,294,400 charged bytes at selection handoff, exactly one 1920 × 1080 RGBA selection. The first document close returned the ledger to zero. After reopening, exporting and copying, the last sample retained 203,237 charged bytes, matching the PNG handed to the pasteboard. The worker drained on exit. The last sample preceded process exit and does not establish when the pasteboard releases its data.

| Instrumented boundary | RSS (MiB) | Physical footprint (MiB) |
| --- | ---: | ---: |
| Selection handoff | 189.54 | 74.85 |
| First editor close | 215.82 | 78.59 |
| External paste verified | 234.01 | 77.70 |

These are three samples from one process, including the dedicated stimulus window. Peak and steady-state use require separate measurements. The elevated RSS remains a follow-up. The 1080p dimensions describe the selected region of the larger capture frame.

## T08b floating pin observations

At source `d2a3ba64d560b75ab51882e6b6325fd7685f3d51` on Intel macOS 15.8.5 (x86_64, 8 GiB, Xcode 26.3, SDK 26.2, Swift 6.2.4, Rust 1.100.1), the ordinary single-slice release executable `SightParcel.app/Contents/MacOS/SightParcel` measured `2,883,448` bytes (`2.75 MiB`), and a local DEFLATE level-9 archive of `SightParcel.app` measured `1,083,367` bytes (`1.03 MiB`).

In `BridgeHarness`, the 100-cycle `64 × 48` pin open/zoom/opacity/close loop ran after the 12×4K and 6×4K pressure suites and ended at `capture_budget_used() == 0` with `rss0 = 388,489,216` → `rss100 = 324,132,864` bytes and `fp0 = 243,380,224` → `fp100 = 244,776,960` bytes (`+1.33 MiB` physical footprint delta across 100 AppKit panel lifecycles).

| Trial and boundary | RSS (MiB) | Physical footprint (MiB) | Charged ledger (bytes) |
| --- | ---: | ---: | ---: |
| `pin-fixture` launch baseline | 20.22 | 6.87 | 0 |
| `pin-fixture` primary `1920 × 1080` pin (`level 3`) | 53.83 | 23.56 | 16,588,800 |
| `pin-fixture` after re-edit update & export | 108.91 | 50.96 | 24,883,324 |
| `pin-fixture` after `closeAll` | 85.12 | 24.95 | 0 |
| `pin` live primary `1920 × 1080` pin (full `5120 × 2880` released) | 186.54 | 73.87 | 16,588,800 |
| `pin` live with updated pin + explicit clipboard pin open | 200.03 | 123.09 | 41,664,561 |
| `pin` live after `closeAll` (before process exit) | 187.22 | 84.62 | 192,437 |

In the live trial, the remaining `192,437` charged bytes before process exit match the exact `pin-live.png` payload handed to `NSPasteboard` (identical in behavior to T07b's `203,237`-byte pasteboard retention); all Rust `PinBoard` sources and Swift `SharedPinImage` display leases dropped to zero on `closeAll`, and the worker drained cleanly on exit. These single-process observations include the instrumented stimulus window and do not establish continuous 60 Hz drag/zoom frame-time percentiles.

### Display allocation follow-up

The ordinary x86_64 executable at `f20060929365cb8c0febd6512346f4a1c05e274c` measured 2,883,160 bytes. In the standard Swift harness, RSS changed from 395.22 to 333.44 MiB across the 100-cycle loop and physical footprint went from 169.15 to 170.25 MiB. The buffer ledger ended at zero. The separate fixture-only AppKit process also returned to zero after closing the updated pin.

A supplemental local run added process samples to the same pin tests. It used `getrusage` user plus system CPU time, a monotonic clock and Mach task counters. It excluded WindowServer. At six visible independent 4K pins, the ledger charged 379.69 MiB for source and display pixels. The test process had 640.51 MiB RSS and 615.37 MiB physical footprint at that point, with a high-water RSS of 689.36 MiB through that point. The 384 MiB limit covers managed buffers only. The test also holds input data and incurs native rendering and allocator overhead.

| Sample interval | Elapsed | Process CPU time | RSS (MiB) | Buffer ledger at end |
| --- | ---: | ---: | ---: | ---: |
| 100 open / zoom / opacity / close cycles, 64 × 48 | 4.620 s | 1,710 ms | 426.26 → 332.94 | 0 |
| One visible idle 128 × 96 pin after settling | 10.002 s | 2.235 ms | 333.14 → 332.94 | 98,304 bytes |

RSS at cycles 40, 60, 80 and 100 stayed within 332.45–332.94 MiB. Physical footprint increased by 1.20 MiB over all 100 cycles. The raw `TASK_POWER_INFO_V2` GPU counter stayed at zero, so GPU cost remains unmeasured. These short samples do not establish long-term idle behavior or frame-time percentiles.

## T09b display and color observations

At source `e4db5f29493c44a47f31f6279ff0bbad04612e4b` on Intel macOS 15.8.5 (x86_64, 8 GiB, Xcode 26.3, SDK 26.2, Swift 6.2.4, Rust 1.100.1), the ordinary single-slice release executable `SightParcel.app/Contents/MacOS/SightParcel` measured `3,034,376` bytes (`2.89 MiB`), and a local DEFLATE level-9 archive of `SightParcel.app` (including app and menu bar icon assets) measured `2,735,622` bytes (`2.61 MiB`).

In `BridgeHarness`, the 100-cycle `64 × 48` pin loop ran alongside `CoordinateTests` and `DisplayTests` and ended at `capture_budget_used() == 0` (`rss0 = 448,811,008` → `rss100 = 350,867,456` bytes; `fp0 = 210,427,904` → `fp100 = 211,693,568` bytes, `+1.21 MiB` footprint delta).

| Trial and boundary | Monotonic SCK interval (µs) | RSS (MiB) | Physical footprint (MiB) | Charged ledger (bytes) |
| --- | ---: | ---: | ---: | ---: |
| `display-fixture` launch baseline | N/A | 22.99 | 7.03 | 0 |
| `display-fixture` after HEX, P3 RGB, PNG paste & `assumed_srgb` refusal | N/A | 34.02 | 9.59 | 11,008 |
| `display` live Trial 0 (`assumed_srgb` `C` refused, `SP_COLOR`, clipboard unchanged) | 369,085 | 152.86 | 121.85 | 4 |
| `display` live Trial 1 (`1 × 1` Retina pixel crop, full `5120 × 2880` released, `pixel1_paste_ok`) | 139,561 | 164.93 | 135.96 | 102 |
| `display` live Trial 2 (`1920 × 64` grid via ABI 1.3, external paste `39.5 ms`) | 71,300 | 168.82 | 130.71 | 11,008 |

In each live trial, the monotonic `SCScreenshotManager` interval reports acquisition span only (`stamp = 0`, no presentation timestamp); the full `70,778,880`-byte `5120 × 2880` capture reservation dropped before clipboard publication (`budget = 4` bytes for `1 × 1`, `491,622` bytes for `1920 × 64` plus the prior `102`-byte pasteboard PNG), leaving only the active pasteboard PNG (`11,008` bytes) before process exit and draining cleanly (`drained true`). These single-process observations cover one physical scaled 4K display and do not establish multi-monitor timing tolerances or 60 Hz interaction percentiles.

## macOS selection preview

Compare the timing of two ways to display the same kind of frozen input. Use [paired mode](../../hosts/macos/README.md#paired-preview-measurements) from source `b5a7108da1ed1c7b555ca44a540cd3afde82304d`. The private Intel Device executable SHA-256 was `54ea565d515892b07d2d61fc6aab6fc373a61767e2d40d08791871acb191c302` and the independent receiver SHA-256 was `0d94493a1e03f670f5063d74042d47de5be83deeb10fca7a2f5ad9065c368741`. Build with the device opt-in, Swift 6.2.4 optimization, SDK 26.2 and Rust 1.100.1 release on Intel macOS 15.8.5 with 8 GiB. Sign only the authorized test bundle ad hoc.

The physical 4K panel used 2560 × 1440 points at 2×. Every image request targeted the same 5120 × 2880 backing size. Include only the dedicated stimulus window and use the T01 1:1 grid, 1920 × 64 crop, hidden cursor and 200 ms changing marker. Use the warm menu path. The previous draw (A) and the direct backing image (B) share the same permission, process, region and receiver. Each attempt gets a new snapshot. No reference project or OS comparison was run.

Keep the panel setup, frame, ordered, visible, interactive and receipt timestamps on the same monotonic clock. Require a completed draw or the exact frozen image installed on the backing layer. Flush the layer transaction and wait for at least two display-link callbacks, a visible key panel at the expected level and the correct first responder. Then measure completion of the first injected mouse-down. The flush span covers the return from window ordering through the probe's transaction flush. It includes any outstanding layer work. The display-link check is a software proxy with refresh and scheduling uncertainty. External paste includes the synthetic drag, selection verification and receiver.

A separate run on the original T09b build at `fc6ae9c` completed 60 menu copies plus two saved-file checks. Static and dynamic trigger-to-interactive p50/p95 were 223.58/1113.09 ms and 240.12/1632.34 ms respectively. Both groups had large outliers. Retain those results separately and use within-process pairs to evaluate the change.

A new process ran one A/B warm-up for each scene, followed by 30 pairs per scene alternating BA and AB. The full run completed 124/124 independent grid pastes. For the 120 measured attempts, every image passed pre-publication and external pixel checks. Both arms released the full snapshot before encoding. Two earlier launches stopped during the very first static A warm-up because the visible panel was not key within two seconds. Both cancelled with an unchanged pasteboard. Across the three paired-mode launches, 124/126 triggers completed. Keep those two failures outside the successful timing distribution. A separate single-shot B smoke test passed.

### Paired results

Values are min / p50 / p95 / max in milliseconds, nearest rank, 30 successes out of 30 measured menu triggers per column. The first four successful warm-ups are excluded. Each interval is computed per trial before ranking.

| Interval | Static A | Static B | Changing A | Changing B |
| --- | --- | --- | --- | --- |
| Available content lookup | 16.19 / 17.20 / 19.38 / 20.17 | 16.10 / 17.07 / 19.43 / 19.49 | 16.36 / 17.16 / 21.67 / 23.70 | 15.92 / 17.12 / 18.14 / 18.52 |
| ScreenCaptureKit acquisition | 61.45 / 69.47 / 92.31 / 108.05 | 61.85 / 69.84 / 109.31 / 144.84 | 68.87 / 72.20 / 130.65 / 134.82 | 67.80 / 71.45 / 78.12 / 86.06 |
| Trigger to validated frame | 80.04 / 88.47 / 111.74 / 127.69 | 80.99 / 89.01 / 127.87 / 163.62 | 87.46 / 90.93 / 150.66 / 159.94 | 86.68 / 90.63 / 97.97 / 105.61 |
| Frame to panel ready | 2.61 / 3.99 / 7.82 / 49.72 | 2.49 / 3.86 / 6.90 / 7.43 | 2.47 / 4.55 / 7.14 / 7.33 | 2.17 / 4.59 / 9.45 / 12.60 |
| Ordered to flush return | 59.18 / 65.31 / 77.53 / 78.88 | 1.06 / 1.39 / 2.28 / 3.20 | 63.93 / 68.13 / 101.22 / 110.57 | 1.14 / 1.35 / 1.64 / 3.41 |
| Flush return to visible | 21.00 / 29.30 / 38.42 / 58.02 | 44.06 / 60.28 / 90.79 / 110.16 | 20.99 / 28.54 / 41.20 / 73.79 | 65.55 / 77.13 / 100.17 / 111.06 |
| Frame to visible | 88.45 / 102.18 / 140.54 / 149.04 | 53.27 / 68.20 / 96.66 / 121.07 | 96.71 / 102.45 / 151.23 / 162.23 | 72.34 / 84.94 / 118.08 / 118.52 |
| Trigger to visible | 171.81 / 190.69 / 240.11 / 240.78 | 139.72 / 157.20 / 236.06 / 247.24 | 189.70 / 190.87 / 275.79 / 311.18 | 164.72 / 173.96 / 207.01 / 224.13 |
| Trigger to interactive | 171.89 / 190.77 / 240.18 / 240.87 | 139.82 / 157.27 / 236.15 / 247.59 | 189.77 / 190.98 / 275.90 / 311.34 | 164.81 / 174.03 / 207.11 / 224.31 |
| Trigger to mouse-down handled | 173.90 / 192.62 / 241.55 / 242.85 | 141.35 / 159.17 / 237.65 / 251.41 | 191.24 / 193.18 / 277.89 / 314.29 | 166.61 / 176.20 / 209.39 / 228.37 |
| Confirm to compact selection | 27.31 / 29.85 / 36.74 / 43.66 | 28.53 / 30.72 / 34.44 / 37.29 | 28.97 / 30.76 / 44.77 / 49.60 | 29.38 / 31.29 / 43.64 / 54.15 |
| Confirm to PNG | 28.22 / 30.79 / 37.99 / 45.02 | 29.43 / 31.72 / 35.53 / 38.43 | 29.92 / 31.76 / 46.10 / 50.98 | 30.30 / 32.25 / 46.49 / 55.34 |
| Confirm to external paste | 34.27 / 36.70 / 44.83 / 52.84 | 35.45 / 37.84 / 41.77 / 51.84 | 35.61 / 38.60 / 58.47 / 69.15 | 35.80 / 38.51 / 63.79 / 174.07 |
| Trigger to external paste | 214.18 / 234.35 / 283.66 / 284.57 | 181.42 / 201.38 / 281.65 / 298.05 | 231.82 / 236.87 / 333.08 / 359.53 | 215.65 / 220.48 / 301.68 / 344.86 |

B reached the interactive check earlier in 26/30 static and 29/30 changing pairs. Median within-pair savings were 33.49 ms and 17.81 ms. These paired deltas can differ from subtracting column medians. The biggest change was in the time spent flushing the window transaction. More time then elapsed between flush return and the visible check. The end-to-end measurement captures both effects. Acquisition depends on the OS and varied even within a pair. Static interactive p95 improved only slightly. The PNG and clipboard paths are unchanged, and changing-scene confirm-to-paste p95 increased from 58.47 to 63.79 ms in this sample.

After the injected mouse-down, static median process RSS fell from 182.63 to 68.89 MiB and physical footprint from 189.51 to 138.59 MiB. Changing medians went from 180.93 to 70.32 MiB and 204.96 to 148.70 MiB respectively. The charged image and pasteboard buffers together remained about 67.51 MiB at that point. Each B trial received two layer updates referencing the same image. No second full-frame buffer was allocated by the application for this preview. These samples cannot establish compositor or GPU memory cost.

This comparison covers menu injection on one scaled Intel Mac with the disclosed untagged SDR assumption. Cold launch, physical hotkeys, continuous pointer rate, other panels, other frame sizes and Apple Silicon remain unmeasured here. No timing target is defined for the 5120 × 2880 group.

### Retention on the direct path

The [100-operation regression](acceptance.md#macos-selection-preview-regression) sampled the same process at each operation boundary. RSS was 88.43 MiB at cycle 20 and 91.52 MiB at cycle 100, an increase of 3.09 MiB. Every fourth sample from 40 through 100 was within 90.38–96.74 MiB. Physical footprint was 139.89 MiB at cycle 20, 140.84 MiB at 80 and 73.37 MiB at 100 after the planned three-second settling period. The final drop therefore includes delayed reclamation. The highest external RSS sample was 135.68 MiB. Periodic sampling can miss brief peaks.

## R01 candidate build size and rehearsal summary (`5032ff47`)

At baseline `5032ff470a658969bb15170153e63a2d0bc84993` on Intel macOS 15.8.5 (`24H350`, `x86_64`, 8 GiB, Xcode 26.3, SDK 26.2, Swift 6.2.4, Rust 1.100.1, `CARGO_BUILD_JOBS=1`):

- Ordinary single-slice release executable `SightParcel.app/Contents/MacOS/SightParcel`: `3,034,744` bytes (`2.89 MiB`).
- Local DEFLATE level-9 archive of `SightParcel.app` (including app and menu bar icons, unsigned development bundle): `2,734,746` bytes (`2.61 MiB`, within the `12 MiB` candidate Lite target).
- `BridgeHarness` 100-cycle `64 × 48` pin open/zoom/opacity/close loop: `rss 319,836,160 → 321,359,872` bytes, `phys_footprint 145,002,496 → 146,210,816` bytes (`+1.15 MiB`), ending at `capture_budget_used() == 0`.
- R01 offscreen/CLI synthetic rehearsal ([user-flow.md](user-flow.md)): Scenario A (`rev 1` crop, ABI 1.3 compose, 2 annotations, editable `.capart`, everyday PNG, floating pin + zero-copy shared duplicate) completed in `137.64 ms`; Scenario B (`reopen`, redraw arrow, `rev 2` `.capart`, PNG, flattened share, 2 divergent branches, and `composite-1` `.capart`) completed in `413.08 ms`; total `756.13 ms` with `0` errors. See [preview-report.md](../release/preview-report.md) for the consolidated R01 timing and resource envelope.

## T10 bounded scrolling

Intel Mac, macOS 15.8.5, 8 GiB, Swift 6.2.4 and Rust 1.100.1. All input came from original synthetic pages. The physical panel is 3840 × 2160 with 2560 × 1440 points rendered at 2×. No personal desktop content was sampled.

### Full-canvas stress test

Run `cargo test --release --locked -p sightparcel-core --test stitch full_canvas_rollover -- --ignored --nocapture` separately. Each of 22 feeds uses a 2048 × 1024 generated viewport with a 768-row advance. The first segment reaches exactly 2048 × 16384. The next viewport becomes a second, overlapping 2048 × 1024 segment. Every pixel in both segments was compared to the generated row colors.

| Local implementation | Whole test, s | Feed p50 / p95, ms | Peak ledger, bytes | Final ledger, bytes |
| --- | ---: | ---: | ---: | ---: |
| Initial T10 draft, full reallocation on append | 5.63 | 264.680 / 386.486 | 293814272 | 0 |
| 128-row blocks | 1.90 | 68.240 / 72.342 | 293836224 | 0 |
| Blocks with final per-feed deadline | 2.55 | 86.281 / 155.896 | 293836224 | 0 |

Raw feed times in microseconds, in input order, including the split on feed 22. Percentiles use nearest rank. These are individual observations during development under varying system load. The last feed includes the cost of flattening the first segment. Neither capture nor file I/O is timed here.

```text
initial  [26473, 97078, 115197, 129010, 159361, 191281, 180082, 285789, 196935, 221365, 220014, 264680, 328188, 270345, 302268, 315557, 390909, 367102, 302503, 325493, 347379, 386486]
blocks   [28695, 71610, 70618, 70894, 72001, 64314, 63970, 55393, 68160, 68240, 66700, 69935, 68691, 65132, 64841, 67294, 69508, 70372, 69908, 61311, 72342, 325770]
deadline [43783, 115283, 117462, 90619, 95705, 86281, 99528, 82491, 77792, 81500, 75724, 82937, 117435, 106649, 134286, 89100, 155896, 79860, 78082, 79116, 76652, 361736]
```

### Synthetic window on the device

Use the [macOS device procedure](../../hosts/macos/README.md#t10-verification-modes). The optimized device build requests 1280 × 960 directly from the region stream. A 28-point fixed header and five 100-point downward steps give a 1280 × 1960 image. The test waits 180 ms after each scripted movement of its own view. The time series starts with the request for a queued surface and ends at the worker callback. It includes conversion, stitching and preview preparation. It excludes the time the surface was waiting, the user's gesture and final publication.

```text
sample_us [63582, 26789, 20046, 28933, 22949, 19526]
process_seconds 5.64 real         0.85 user         0.40 sys
peak_rss_bytes 155824128
peak_physical_footprint_bytes 53661696
rss_footprint_ledger_bytes (launch, before finish, idle) [('23158784', '6602752', '0'), ('110137344', '43491328', '38259144'), ('34086912', '24018944', '277687')]
device-wide gpu% before 85 elapsed_s,percent [(0.0, 43), (0.47, 75), (0.94, 46), (1.35, 11), (1.77, 16), (2.24, 5), (2.65, 2), (3.07, 1), (3.49, 6), (3.9, 12), (4.36, 16), (4.78, 9), (5.25, 32)] after 61
```

The GPU readings are machine-wide IOAccelerator observations. They cannot isolate SightParcel or WindowServer. A pasteboard may retain the last PNG (277687 bytes). No sample was requested during the one-second post-stop observation. This is a functional trial, with no throughput or system idle guarantee.

## UX06 scroll review and completion

Single-run Intel Mac observation (`x86_64` Macmini8,1, macOS 15.8.5, 8 GiB, Swift 6.2.4, Rust 1.100.1, `CARGO_BUILD_JOBS=1`, `RUST_TEST_THREADS=1`) from the permission-free `ux06-fixture` on the final `-O` device build. The host was shared with other load during the run, so these are individual observations rather than a target or a paired before/after comparison.

| Observation | Value |
| --- | ---: |
| Synthetic feed round trip (`feeds 7`, request to worker callback, includes conversion/stitch/preview preparation) | p50 `21,281` µs / p95 `46,235` µs |
| Ledger while review holds one `1280 × 1960` segment (excluding detached UI copy) | `10,035,200` bytes |
| Bounded review preview (`235 × 360` RGBA, UI copy kept outside capture ledger) | `338,400` bytes |
| Ledger after review copy, review cancel, direct copy, partial multi-part, failures and final shutdown | `0` bytes (`budget_zero true used 0`) |
| Process sample at fixture start (`ux06-fixture`) | `rss 29,310,976` / `phys_footprint 10,477,568` bytes, `budget 0` |
| Process sample after all 16 checks (`ux06-fixture`) | `rss 95,510,528` / `phys_footprint 67,960,832` bytes, `budget 0` |
| T10 result verified (synthetic six-frame document, review path) | `1280 × 1960` RGBA, fixed 56 px header, exact pixel parity through copy/save/ImageIO/CLI |

The worker's `scrollPreview` holds a temporary full-size copy for the duration of the request and releases it before returning; the thumbnail strip and review panel copy their bounded RGBA images out of ledger-owned buffers, and clipboard publication copies the encoded PNG out of ledger-owned data before calling `NSPasteboard.setData`. End-of-fixture RSS/footprint includes warm AppKit/ImageIO/window caches, the test harness and pasteboard objects; it is not an isolated UI-memory comparison and the capture ledger is `0` at every failed/cancelled/successful session boundary and at close.

`ux06_perf` raw observation:

```text
feeds 7 p50_us 21281 p95_us 46235 review_ledger 10035200 preview_bytes 338400
```

No same-machine before/after latency comparison, long-duration memory profile, live ScreenCaptureKit scroll timeline or multiple-display GPU measurement was performed for UX06. The existing T10 stress measurements above remain the reference for the Rust stitcher; UX06 changes presentation and completion state only.
