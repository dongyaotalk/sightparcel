# T02m · Intel first-device record

**Functional pass on one Intel display.** The required menu groups and both saved samples passed on the filtered synthetic window. Candidate performance remains unmeasured at the specified resolutions. A merged main commit and its external verification receipt are required for T03.

## Environment and plan

- Intel device I1, Core i7-8700B, 8 GiB, UHD Graphics 630. macOS 15.8.5 (24H350). One display, 5120 × 2880 backing pixels at 60 Hz, 2560 × 1440 points, 2×, no mirroring. No change to display settings.
- Xcode 26.3, SDK 26.2, Swift 6.2.4, Rust and Cargo 1.100.1, Python 3.12.6. Lite x86_64, Swift optimization, Rust release library, one build job. Local ad hoc signature only on the device test bundle. No signing identity, keychain modification or TCC automation.
- Use the [T01 pattern generator](../../tests/fixtures/README.md), seed 20261229. Display the 1920 × 1080 grid centered at native 1:1, without a cursor. Select its first 1920 × 64 pixels, including all eight bars, white rules and the changing marker. The capture resolution is the full backing display. The smaller stimulus does not constitute a 1080p display measurement.
- Restrict the ScreenCaptureKit display filter to the single synthetic window by window ID and process ID. Omit the menu bar. Abort if it is no longer on screen. Never run an unrestricted desktop capture on a working screen. The real-device evidence therefore applies to the filtered single-display path.
- Register each run privately before launch. Alternate 30 static and 30 dynamic warm menu copies. Hold frame 0 for static trials and toggle the two frames every 200 ms for dynamic trials. Add a separate new-file sample for each scene. Count every triggered attempt. Keep permission, cold startup, hotkey, stress and fault observations separate. A changed executable or retry requires a new run ID.
- Measure monotonic microseconds through [the T01 protocol](benchmark.md). Use a second AppKit process for ImageIO readback and an actual paste into an editable NSImageView. Verify every selected pixel, including the marker, before and after transfer. Reject a changed clipboard count. Keep failed attempts. Record min, p50, p95 and max only for successes.
- The automation dispatches a real NSMenu action and locally constructed events to the production view. The save probe supplies a private test destination to the same writer without operating the file picker. The operator tested the shortcut separately. The picker itself remains untested. No timing from menu injection is hotkey timing. No inferred 5K threshold.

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

The owner accepted the functional scope and the observed latency and memory limitations for this first-device step only. The overlay p95 includes one-shot acquisition, scheduling, drawing a full 5K panel and waiting for the visibility checks. The difference between the trigger-to-panel and trigger-to-frame medians is about 200 ms for both groups. A single hotkey sample cannot isolate its cause. Treat presentation latency and high RSS as open performance work.

The 1080p and 4K candidate timings remain unmeasured. No 5K timing threshold exists. Cold launch, 10-minute idle, 100-cycle retention, sustained interaction frame rates, the standard desktop filter, actual save-panel operation, revocation during publication, other color modes, other displays and Apple Silicon GUI behavior remain unverified. B0 is N/A because the system screen tool would not enforce the same window-only boundary. S0 is N/A because no reference binary was run. Neither reference project supplies device measurements for this host.
