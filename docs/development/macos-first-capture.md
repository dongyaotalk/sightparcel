# T02m · Intel first-device record

**Device gate open.** This record separates ABI verification from macOS authorization, live capture and transfer. Do not use an incomplete run as a T03 prerequisite.

## Environment and plan

- Intel device I1, Core i7-8700B, 8 GiB, UHD Graphics 630. macOS 15.8.5 (24H350). One display, 5120 × 2880 backing pixels at 60 Hz, 2560 × 1440 points, 2×, no mirroring. No change to display settings.
- Xcode 26.3, SDK 26.2, Swift 6.2.4, Rust and Cargo 1.100.1, Python 3.12.6. Lite x86_64, Swift optimization, Rust release library, one build job. Local ad hoc signature only on the device test bundle. No signing identity, keychain modification or TCC automation.
- Use the [T01 pattern generator](../../tests/fixtures/README.md), seed 20261229. Display the 1920 × 1080 grid centered at native 1:1, without a cursor. Select its first 1920 × 64 pixels, including all eight bars, white rules and the changing marker. The capture resolution is the full backing display. The smaller stimulus does not constitute a 1080p display measurement.
- Restrict the ScreenCaptureKit display filter to the single synthetic window by window ID and process ID. Omit the menu bar. Abort if it is no longer on screen. Never run an unrestricted desktop capture on a working screen. The real-device evidence therefore applies to the filtered single-display path.
- Register each run privately before launch. Alternate 30 static and 30 dynamic warm menu copies. Hold frame 0 for static trials and toggle the two frames every 200 ms for dynamic trials. Add a separate new-file sample for each scene. Count every triggered attempt. Keep permission, cold startup, hotkey, stress and fault observations separate. A changed executable or retry requires a new run ID.
- Measure monotonic microseconds through [the T01 protocol](benchmark.md). Use a second AppKit process for ImageIO readback and an actual paste into an editable NSImageView. Verify every selected pixel, including the marker, before and after transfer. Reject a changed clipboard count. Keep failed attempts. Record min, p50, p95 and max only for successes.
- The automation dispatches a real NSMenu action and locally constructed events to the production view. The save probe supplies a private test destination to the same writer without operating the file picker. Check the user-facing shortcut and picker separately. No timing from menu injection is hotkey timing. No inferred 5K threshold.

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

| Registered group | Successful / triggered | p50 / p95 | Status |
| --- | --- | --- | --- |
| Warm static menu copies | 0 / 0 | N/A | Awaiting live authorization |
| Warm dynamic menu copies | 0 / 0 | N/A | Awaiting live authorization |
| New-file samples | 0 / 0 | N/A | Awaiting live authorization |

No successful live capture, paste or file timing is claimed here. System capture control B0 and reference S0 are unmeasured. Functional acceptance is pending. Performance is unmeasured.
