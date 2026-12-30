# T02m · Intel first-device record

**Functional pass on one Intel display.** The required menu groups and both saved samples passed on the filtered synthetic window. Candidate performance remains unmeasured at the specified resolutions. A merged main commit and its external verification receipt are required for T03.

## Environment and plan

- Intel device I1, Core i7-8700B, 8 GiB, UHD Graphics 630. macOS 15.8.5 (24H350). One 4K UHD panel (3840 × 2160), 60 Hz, no mirroring. The scaled desktop spans 2560 × 1440 points. At 2×, the backing surface and captured frames measure 5120 × 2880 pixels. No display settings changed.
- Xcode 26.3, SDK 26.2, Swift 6.2.4, Rust and Cargo 1.100.1, Python 3.12.6. Lite x86_64, Swift optimization, Rust release library, one build job. Local ad hoc signature only on the device test bundle. No signing identity, keychain modification or TCC automation.
- Use the [T01 pattern generator](../../tests/fixtures/README.md), seed 20261229. Display the 1920 × 1080 grid centered at native 1:1, without a cursor. Select its first 1920 × 64 pixels, including all eight bars, white rules and the changing marker. The capture resolution is the full backing display. The smaller stimulus does not constitute a 1080p display measurement.
- Restrict the ScreenCaptureKit display filter to the single synthetic window by window ID and process ID. Omit the menu bar. Abort if it is no longer on screen. Never run an unrestricted desktop capture on a working screen. The real-device evidence therefore applies to the filtered single-display path.
- Register each run privately before launch. Alternate 30 static and 30 dynamic warm menu copies. Hold frame 0 for static trials and toggle the two frames every 200 ms for dynamic trials. Add a separate new-file sample for each scene. Count every triggered attempt. Keep permission, cold startup, hotkey, stress and fault observations separate. A changed executable or retry requires a new run ID.
- Measure monotonic microseconds through [the T01 protocol](benchmark.md). Use a second AppKit process for ImageIO readback and an actual paste into an editable NSImageView. Verify every selected pixel, including the marker, before and after transfer. Reject a changed clipboard count. Keep failed attempts. Record min, p50, p95 and max only for successes.
- The automation dispatches a real NSMenu action and locally constructed events to the production view. The save probe supplies a private test destination to the same writer without operating the file picker. The operator tested the shortcut separately. The picker itself remains untested. No timing from menu injection is hotkey timing. No latency threshold applies to a 5120 × 2880 capture.

## Reproduction

Start with [the build instructions](../../hosts/macos/README.md). For local device testing set `SIGHTPARCEL_DEVICE_TESTS=1` on the native build command. Retain the tested binary and record its SHA-256 and source commit before collecting trials. Keep the original and the instrumented application distinct. Only sign when separately authorized.

With the operator's permission, create a new private directory for each mode and copy only the two generated `grid-1080p-*.png` inputs there. Pass the absolute directory as `RUN`. Set `APP` to the device test application and `MODE` to one of the modes below. Use a fresh process for each mode and do not launch overlapping trials.

~~~sh
open -n -W --stdout "$RUN/results" --stderr "$RUN/stderr" "$APP" --args --device-test "$MODE" "$RUN"
~~~

| Mode | Expected evidence |
| --- | --- |
| preflight / permission | Current access without capture, then an explicit operator-controlled request. Confirm denial leaves the clipboard unchanged. Reopen after consent |
| idle | A 70-second resident process with the trigger disarmed. Sample CPU time and RSS every five seconds over 60 seconds and measure physical footprint independently |
| smoke / hotkey | Single menu trial or one operator-triggered Carbon shortcut, followed by verified paste |
| memory | Check the weak full-frame references and ledger while the independent selection remains live. Sample RSS and physical footprint during the eight-second hold |
| faults | Esc during acquisition and selection, late callback disposal, immediate second trigger, existing sentinel, unavailable staging parent, cancel before copy and save, late cancellation after commit |
| normal | 60 registered warm clipboard trials and two independent saves in one resident process |

Keep logs, generated PNGs, raw memory reports and physical device details private. Use only anonymous summaries. Verify the final squash tree against the tested source, record the PR, main check runs and any necessary retests in the external receipt.

## Evidence

The Intel Rust unit and integration suites, C ABI harness and Swift harness exercise layout, invalid inputs, independent token ownership, wrong-thread calls, old generations, new-path saving, hit testing, padding, P3 conversion and provider release. The Swift harness wakes a dedicated thread twelve times and repeats the sequence on a new worker. These checks require no desktop access.

The initial permission probe returned false and the general pasteboard change count stayed unchanged. A subsequent launch exposed a shutdown wait in AppKit's termination loop. The worker callback now uses a selector available in modal and default run-loop modes. Subsequent launches drained the worker. Each ad hoc rebuild needed an independent preflight.

### Attempts before the normal groups

- `aa36f6487cca679bddb43867a1dbe7306c76c0e1` passed preflight after operator consent. Its first menu smoke trial stopped at the image format guard. No copy occurred.
- `9d1bbdbb5fedc2723e943e9df1fc063737e8506c` passed preflight after the operator updated the consent entry. One smoke trigger returned 5120 × 2880, 8 bits per component, 32 bits per pixel and 20,480 bytes per row. The profile check failed before display or output. The pasteboard change count stayed unchanged. Neither run began its registered 62 trials.
- `bf452b566f1f071db0b06cc7f8be0bec97e39c01` also passed preflight. A third smoke trigger established that ScreenCaptureKit returned DeviceRGB without an ICC profile even with the explicit sRGB request. The unsigned 8-bit, 32-bit-per-pixel image reported neither HDR nor extended range. The guard stopped before publication and the board count stayed unchanged. No normal group ran on this binary.
- `139767af03e7efe5843c9a6d3530636ecefdab70` accepted two restricted SDR frames with the approved disclosure. Both menu smoke attempts stopped before selection when the frozen panel was occluded. Neither changed the pasteboard. An isolated AppKit reproduction with the fixture in memory found that setting the floating flag reset the panel to level 3 below the level 25 test surface. Setting the final level after the flag restored visibility and input. The probe checks the key panel and actual visibility at or after two ticks, with a two-second deadline.
- A separate fixture-only exercise used the worker, Rust writer and AppKit publisher with both original marker states. A second process verified two actual pastes and two files. It used no screen input and contributes no capture trials.
- On `9d1bbdb`, before reauthorization, a 60.002-second idle sample showed no change at 0.01-second process CPU time resolution. RSS fell from 20,680 to 17,516 KiB. The physical footprint reported by `vmmap -summary` moved from 6,744 to 6,656 KiB with a peak of 6,752 KiB. No trigger ran. This is diagnostic evidence for that binary only.

### Tested build

The tested [implementation](https://github.com/dongyaotalk/sightparcel/commit/06de3efab0c0098dd58ba11ec73b19cc66eaab01) is `06de3efab0c0098dd58ba11ec73b19cc66eaab01`. The signed device executable SHA-256 is `2c3d90572eed48cf06d3dc2b1f7461d7d6ae74e4f4aacd3c82bbdb273e43816e`. The independent receiver SHA-256 is `b0dc15c27d577674ec8304c2b9c30518743367eda9b82b8272b6fb2fad24b822`. Only the instrumented build has live capture evidence. The ordinary single-architecture app totaled 2,011,408 bytes uncompressed and 761,391 bytes in a local DEFLATE level 9 ZIP. It had no distribution signature.

After the operator enabled the current package, both the preflight and the menu smoke test passed. The internal input was untagged DeviceRGB, 8 bits per component, 32 bits per pixel and 20,480 bytes per row. The operator accepted the restricted [assumed sRGB policy](../decisions/0003m-macos-first-capture.md#frame-lifetime). The overlay discloses the assumption. No precise color matching, HDR or device colorimetry claim follows from a pixel match on these patterns.

The operator then switched off Screen Recording access. A new preflight with the same signed binary returned false. A separate smoke launch exited at the permission guard, with no stimulus, capture, new output file or pasteboard change. The operator controlled all grants and revocations.

### Cancellation, errors and lifetime

All seven real fault scenarios matched the expected outcome (7/7). Esc during acquisition discarded one late callback. Esc during selection also left the board unchanged. A rapid second menu action produced one acquisition and one verified paste. An existing destination returned code 9 and preserved the sentinel. An absent staging parent returned code 10. Cancellation before copying and before saving left the board unchanged and no new file. Post-commit cancellation lost. The worker drained at shutdown.

A separate eight-second hold kept the 1920 × 64 selection live. Weak references to the full image and its frame owner cleared before PNG preparation. The tracked reservation fell from 70,778,880 bytes (including stride allowance) to 491,520 bytes. While held, `vmmap -summary` reported 66.4 MiB physical footprint and 177.3 MiB peak. Sampled RSS peaked at 332,020 KiB and reached 219,008 KiB near the end of the hold. RSS includes mappings and the test window. The ledger counts explicit buffers. OS and GPU allocation details remain unmeasured.

The ABI failure exercise used a real, private named pasteboard seeded with the fixture PNG. After clearing it, the test injected the failed write result. The board contained no PNG, the ABI returned `SP_CLEARED` and neither a late cancellation nor a second finish changed the outcome. No actual OS write malfunction was induced.

### Shortcut and idle behavior

The first 30-second shortcut window elapsed without a Carbon event. It produced no trigger or frame. On the next launch the operator pressed Control–Option–S once. The callback initiated one successful capture, exact external readback and paste. From this callback, the frame arrived at 261.15 ms, the panel was visible at 508.77 ms and input was ready at 509.42 ms. After selection confirmation the PNG was ready at 30.99 ms, committed at 32.00 ms, read at 44.30 ms and pasted at 50.59 ms. This is one observation with no percentile claim.

One authorized idle run measured 60.004 seconds inside a 70-second process lifetime. No capture occurred and the final tracked budget was zero. Process CPU time remained at 0.19 seconds with 0.01-second resolution. RSS went from 20,560 to 20,500 KiB. Physical footprint went from 6,632 to 6,568 KiB, peaking at 6,640 KiB.

### Warm menu trials

A later read-only check confirmed the panel’s 3840 × 2160 preferred EDID timing. Core Graphics marked the 3840 × 2160 pixel modes as native and the active 5120 × 2880 pixel mode as scaled. The recorded 20,480-byte BGRA row agrees with the captured width. This clarification preserves all measured values.

The 5120 × 2880 run completed 30/30 static and 30/30 dynamic clipboard attempts. All 60 had exact external readback and a successful paste. Both independent new files passed ImageIO verification and matched the corresponding fixture-only Rust output byte for byte. There were zero failures in the four registered groups. Dynamic trials include two marker flips before the trigger and at least one afterwards. All 31 dynamic outputs carried the last marker drawn before the trigger (1), and all 31 static outputs carried 0. This tests changing content at a fixed phase.

Clipboard times in milliseconds use nearest ranks. Rank 29 is p95 for 30 successful trials. File samples show elapsed times only.

| Stage | Static min / p50 / p95 / max | Dynamic min / p50 / p95 / max | Static save (1/1) | Dynamic save (1/1) |
| --- | ---: | ---: | ---: | ---: |
| Trigger to frozen frame | 83.25 / 87.99 / 137.01 / 268.82 | 83.85 / 88.77 / 123.59 / 158.60 | 85.58 | 87.42 |
| Trigger to visible panel | 267.50 / 291.05 / 369.47 / 504.06 | 268.83 / 295.10 / 420.87 / 431.20 | 279.29 | 290.68 |
| Trigger to interactive panel | 267.65 / 291.14 / 369.59 / 504.14 | 268.97 / 295.14 / 421.04 / 431.38 | 279.38 | 290.88 |
| Confirmation to PNG ready | 24.38 / 29.94 / 41.74 / 44.01 | 26.87 / 33.10 / 56.01 / 71.62 | 24.18 | 37.59 |
| Confirmation to commit | 25.29 / 30.38 / 42.73 / 44.60 | 27.62 / 33.80 / 57.65 / 73.06 | 50.72 | 60.41 |
| Confirmation to verified read | 29.28 / 34.64 / 49.42 / 52.91 | 32.75 / 38.15 / 64.05 / 117.34 | 54.45 | 64.20 |
| Confirmation to paste | 31.21 / 36.92 / 53.30 / 64.96 | 35.20 / 40.10 / 67.53 / 119.41 | N/A | N/A |

Every selection released both full-image references. On subsequent actions the only prior reservation was the preceding pasteboard PNG (11,008 or 11,047 bytes), checked against the exact encoded length. With the selection live, the ledger matched 491,520 bytes plus that prior PNG. All late cancellation requests after commit were rejected. No unexpected callback was recorded.

RSS sampled roughly every 250 ms reached 1,044,172 KiB, with 990,016 KiB in the final sample. Two additional vmmap probes overlapped trials 19–20 and 53–54 and may affect timing. Their physical footprints were 146.9 and 147.6 MiB with peaks of 259.3 and 315.8 MiB. RSS grew substantially and includes shared mappings. These measurements cannot establish the 100-cycle memory target. Investigate the high RSS in the longer retention run.

### Interpretation

The owner accepted the functional scope and the observed latency and memory limitations for this first-device step only. The overlay p95 includes one-shot acquisition, scheduling, drawing the full 5120 × 2880 overlay and waiting for the visibility checks. The difference between the trigger-to-panel and trigger-to-frame medians is about 200 ms for both groups. A single hotkey sample cannot isolate its cause. Treat presentation latency and high RSS as open performance work.

Neither 1920 × 1080 nor 3840 × 2160 frames were timed. Cold launch, 10-minute idle, 100-cycle retention, sustained interaction frame rates, the standard desktop filter, actual save-panel operation, revocation during publication, other color modes, other displays and Apple Silicon GUI behavior remain unverified. B0 is N/A because the system screen tool would not enforce the same window-only boundary. S0 is N/A because no reference binary was run. Neither reference project supplies device measurements for this host.

## T06 Intel regression

The device source was [242df6f](https://github.com/dongyaotalk/sightparcel/commit/242df6f923181ab05896f93df9f92a2bf1e8ace9). The instrumented executable SHA-256 was `2057180c4027333cff35d40210f53e711ffe9ec7f457a28c25ec7c9b763e4ca8`. The independent receiver SHA-256 was `e10fc94a0923aab45d578dacc71a5927856200fa3e787c5c9534ee7d5900ad46`. Only the local device test application used an ad hoc signature. The ordinary Intel Lite bundle totaled 2,017,816 bytes and 764,758 bytes in a private level 9 DEFLATE ZIP. No build was distributed.

### Conditions and correctness

Device I1, OS, toolchain, one unrotated 4K panel in the same scaled mode, stimulus and crop match the T02m configuration above. The native build used Xcode 26.3, SDK 26.2, Swift 6.2.4, Rust 1.100.1 and one build job. The process requested SDR BGRA sRGB. The returned 8-bit DeviceRGB frames used a 20,480-byte stride and premultiplied first alpha. The explicit assumed sRGB limitation applies throughout. The tagged Display P3 native fixture converted an opaque midtone from (189, 92, 77) to (203, 85, 71) in sRGB. This fixture exercises conversion on the Intel machine. It does not establish accuracy on a tagged P3 monitor.

The test build includes only its own synthetic window in the display filter. A separate AppKit process decodes and pastes a 1920 × 64 selection or decodes the saved file with ImageIO. File bytes must also equal the corresponding direct Rust fixture output. The changing marker flips at 200 ms intervals. A frame can arrive after the stimulus changes. The test checks valid grid pixels and transfer integrity, with no claim of freezing at the instant of the key event.

The seven planned fault cases matched their expected outcomes. One late acquisition callback was discarded. One additional shutdown during acquisition drained without publication or a clipboard change. The private named pasteboard injection returned SP_CLEARED after an actual clear, with a simulated failed write and no second finish. Two native worker sessions each woke 12 times on their own OS threads. A separate worker drained while blocked with a live ticket. A padded provider released exactly once with its independent selection still usable.

### Resource curve

The [100-cycle protocol](benchmark.md#intel-hardening-protocol) completed 50 copies with external paste, 25 selection cancellations and 25 new saves. There were no crashes, deadlocks, incorrect pixels or unexpected publications. The app released both full-frame references before preparing each independent output. No additional full-sized application buffer was created for the selection. Core Graphics and compositor internals are unmeasured.

| Completed operations | Resident MiB | Physical footprint MiB | Charged bytes |
| ---: | ---: | ---: | ---: |
| 0 | 93.92 | 63.39 | 0 |
| 20 | 77.41 | 26.64 | 11,047 |
| 40 | 96.60 | 27.05 | 11,047 |
| 60 | 91.54 | 27.35 | 11,047 |
| 80 | 91.68 | 27.44 | 11,047 |
| 96 | 91.81 | 27.54 | 11,047 |
| 100 | 91.83 | 19.14 | 11,047 |

The final sample followed three seconds of settling. From cycle 20 to 100 the physical footprint fell 7.50 MiB. RSS grew 14.42 MiB, above 10 MiB on that measure. At equivalent four-operation boundaries from 44 to 100, RSS stayed between 91.32 and 91.83 MiB. This shows a plateau during the test. It does not identify every mapped page or prove a bound for longer sessions. The final 11,047 charged bytes matched the last clipboard PNG. Report that limitation separately from physical memory and provider lifetime.

Among boundary samples the peak physical footprint was 136.70 MiB. External RSS sampling at a median interval of 313 ms also covered active captures and peaked at 274.64 MiB. It can miss shorter peaks. A separate eight-second selection hold retained 491,520 charged bytes and both full-frame references cleared. Its vmmap observation showed 66.6 MiB physical footprint and a 128.1 MiB peak. Three vmmap probes during the separate save series may have affected those times. The repeated warm clipboard series had no such probes.

### Timing and reliability

Each of the six groups below succeeded 30/30, with zero failed triggers. The cold groups used a new process per trial, with the menu action dispatched after the synthetic stimulus was ready. All times are milliseconds, in minimum / p50 / p95 / maximum order. The first table uses launch to menu readiness for startup and trigger as the origin elsewhere. The second starts at selection confirmation. The two additional warm saves in the original repeat also passed, with verified reads at 45.27 ms static and 37.38 ms changing. They are excluded from the dedicated file groups.

#### Acquisition and display

| Group | Startup | Trigger to frame | Trigger to visible | Trigger to interactive |
| --- | ---: | ---: | ---: | ---: |
| Warm static copy | — | 84.31 / 87.73 / 133.79 / 353.72 | 178.74 / 189.78 / 223.66 / 499.69 | 178.82 / 189.88 / 223.75 / 499.83 |
| Warm dynamic copy | — | 84.31 / 87.42 / 106.88 / 115.70 | 181.85 / 189.81 / 240.68 / 274.50 | 181.92 / 189.91 / 240.82 / 274.60 |
| Warm static save | — | 75.81 / 87.01 / 131.26 / 472.02 | 177.04 / 189.71 / 262.05 / 612.56 | 177.12 / 189.79 / 262.21 / 612.66 |
| Warm dynamic save | — | 83.57 / 87.62 / 104.60 / 145.67 | 184.63 / 189.78 / 232.61 / 290.73 | 184.79 / 189.87 / 232.71 / 290.82 |
| Cold static copy | 315.64 / 374.48 / 489.10 / 573.89 | 253.50 / 291.74 / 391.94 / 413.20 | 380.81 / 416.91 / 572.65 / 611.70 | 380.97 / 417.01 / 572.74 / 611.89 |
| Cold dynamic copy | 306.09 / 372.61 / 485.40 / 526.04 | 281.60 / 342.49 / 496.46 / 589.69 | 398.27 / 464.74 / 680.50 / 831.11 | 398.47 / 464.86 / 680.61 / 831.38 |

#### Selection and delivery

| Group | PNG ready | Commit | External read | Paste |
| --- | ---: | ---: | ---: | ---: |
| Warm static copy | 26.90 / 30.55 / 40.85 / 45.45 | 27.40 / 31.02 / 41.80 / 46.13 | 30.51 / 34.48 / 50.59 / 53.94 | 32.74 / 36.39 / 53.73 / 65.97 |
| Warm dynamic copy | 28.29 / 30.15 / 38.69 / 51.63 | 28.84 / 30.72 / 39.30 / 52.27 | 32.29 / 33.84 / 42.81 / 56.96 | 34.20 / 35.75 / 44.94 / 60.81 |
| Warm static save | 27.48 / 29.73 / 43.62 / 132.30 | 31.90 / 34.15 / 48.73 / 136.56 | 34.36 / 36.55 / 53.30 / 141.73 | — |
| Warm dynamic save | 27.05 / 30.21 / 40.47 / 50.24 | 31.59 / 34.56 / 45.43 / 60.81 | 34.23 / 37.03 / 48.11 / 66.53 | — |
| Cold static copy | 30.62 / 38.84 / 68.35 / 119.22 | 31.30 / 39.70 / 71.16 / 120.53 | 37.30 / 49.36 / 90.91 / 133.03 | 44.61 / 60.36 / 108.50 / 148.80 |
| Cold dynamic copy | 33.77 / 38.74 / 117.30 / 125.64 | 34.52 / 39.40 / 119.40 / 127.09 | 41.19 / 47.97 / 135.50 / 137.40 | 48.73 / 58.94 / 152.06 / 155.62 |

Each of the 182 trials had one recorded draw of the frozen image. The two scene types in the warm copy series had visible-panel p95 values of 223.66 and 240.68 ms, down from the first run's 369.47 and 420.87 ms. Across that 62-trigger process the median from frame to visible was 103.09 ms, of which 96.08 ms elapsed after ordering the window. The display-link proxy includes presentation and scheduling. The test cannot isolate a single cause for the gain.

All static outputs carried marker 0. In the changing scenes 30 warm copies carried marker 1, the 30 dedicated saves carried marker 1 on 29 trials and 0 on one, and 28 cold copies carried marker 0 and two carried 1. Each marker matched a state between the trigger and frame receipt, including the state already on screen at the trigger. The first capture in a new process often spanned several changes. Do not interpret a successful paste as a guarantee of frame timing.

### Permission and build evidence

The previously revoked T02m binary and two rebuilt ad hoc test packages started with preflight false. The two T06 code signatures had distinct designated requirements. Before consent, the final build reported a second negative permission check and unchanged pasteboard count. The operator replaced the entry and enabled Screen Recording. The same build then preflighted true on a fresh launch. These measurements establish the observed states. They cannot establish that a rebuild always loses a grant.

The local build produced the static library and rlib, checked the generated bundle identity and versions, linked the declared native libraries and checked the thin Intel binaries. All eight Rust FFI tests and the C and Swift harnesses passed. Fourteen negative command lines were rejected, including missing and duplicate targets, unknown or unimplemented features and attempts to run foreign tests. ARM is restricted to native CI. No ARM GUI or consent claim follows from its build jobs.

The operator retained the T02m revocation evidence above and asked to skip repeating that step. The T06 app was granted access at its last preflight. These results do not establish a fresh revoke-and-relaunch cycle for this binary.

### Additional observations and verdict

- One operator shortcut produced a single Carbon event. The frame arrived at 191.94 ms, the overlay was visible at 338.96 ms and input was ready at 339.07 ms. From confirmation, verified readback took 51.09 ms and paste took 57.73 ms. No shortcut percentile follows from one sample.
- The idle process performed no capture. At 60 seconds the physical footprint was 6.45 MiB and charged buffers were zero. CPU time advanced by 0.01 seconds at 0.01-second resolution, about 0.017% of one core. The app drained normally after about 165 seconds of external samples. The observation ended early, so the ten-minute target remains unverified.
- A separate, local, in-memory diagnostic repeatedly allocated a white 5120 × 2880 BGRA provider, extracted the same size selection, prepared PNG, cancelled before publication and ended the session. All 300 providers released exactly once and the ledger returned to zero after each iteration. RSS grew from 87.97 MiB at 20 to 103.84 at 40, then 104.12 at 300. The large allocation region count grew from 20 to 32 and remained 32 at 100, 200 and 300. Physical footprint was 6.07 MiB at 300. This reproduces an early rise without AppKit presentation, ScreenCaptureKit acquisition or pasteboard writes. It cannot attribute every resident byte in the live run.
- **Functional pass for the synthetic window on the scaled 4K panel.** Cold menu readiness, the 60-second idle sample and the compressed Lite size met their candidate targets. The owner accepted the observed RSS limitation for this step. Leave memory optimization open. The timing thresholds for 1920 × 1080 and 3840 × 2160 capture frames, sustained drag frame rate, general desktop filter, manual file picker, other displays, other color modes and Apple Silicon interaction are unverified. The same S0 and B0 exclusions apply as for T02m.
