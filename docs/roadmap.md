# Development roadmap

The table describes dependencies and exit criteria. Later tasks need separate authorization and evidence. The [T01 baseline](development/baseline.md) records the B00 initial push and active protections directly. There is no B00 pull request.

Use the [fixture recipe](../tests/fixtures/README.md) and [measurement protocol](development/benchmark.md) for both first-device tasks and their later hardening. [Decision 0002](decisions/0002-reference-and-performance.md) keeps reference observations and measured results separate. See the [Intel first-device record](development/macos-first-capture.md) for the T02m verdict. The [T06 regression](development/macos-first-capture.md#t06-intel-regression) keeps capture behavior and timing coverage separate. A build result alone cannot satisfy a device gate.

T02 implements [bounded pixels and cancellation](decisions/0003-core-pixel-contract.md) and [static PNG output](decisions/0003a-png-output.md). Its [file and receiver checks](development/acceptance.md#t02-library-checks) cover the headless libraries. T03 implements [CaptureArtifact 0.1 directory publication and validation](decisions/0004-capture-artifact-directory.md) and the [protocol schema](protocol/capture-artifact.md) after merged T02m device success. T04 adds the [explicit artifact CLI](decisions/0005-artifact-cli.md) for file import, export and verified share output. Each host can be hardened independently. Publishable builds, signing, format freeze and distribution require distinct decisions.

| ID | Task | Prerequisite | Exit criterion |
| --- | --- | --- | --- |
| B00 | bootstrap | Approved identity, root, license and remote scope | Workspace, governance, CI and remote readback |
| T01 | evidence-baseline | B00 remote initialization and active protection | Verify initial push, reference snapshots, synthetic inputs and timing rules |
| T02 | bounded-pixel-core | T01 | Pixel budgets, cancellation, commit state and ordinary PNG output |
| T02m | macos-first-capture | T02 and Intel Mac | Single-display selection, dedicated capture thread and external paste |
| T02w | windows-first-capture | T02 and Windows 11 x64 | Single-display capture, DPI, two clipboard formats and partial failure |
| T03 | artifact-directory-v1 | Either T02m or T02w merged with device success | Development format 0.1 directory and semantic validation |
| T04 | artifact-cli | T03 | File import, export and verified share output |
| T05 | windows-capture | T02w | Recovery, latency and 100-cycle resource checks |
| T06 | macos-capture-ffi | T02m | ABI, Intel regression, ARM build, consent and release evidence |
| T07a | core-edit-artifact | T04 | [Bounded editing and undo](decisions/0008-editable-annotations.md), [independent directory reader](protocol/consumer-guide.md) |
| T07b | macos-edit | T07a and T06, Intel Mac | [AppKit editing, reopening and local share](decisions/0008b-macos-edit.md) |
| T07c | windows-edit | T07a and T05, Windows device | Edit, reopen and share via the common core |
| T08a | core-pin-model | T07a | [Shared selections, view state and quota tests](decisions/0009-pin-ownership.md) |
| T08b | macos-pin | T08a and T07b, Mac device | [AppKit floating pins, Spaces limits and frame release](decisions/0009b-macos-pin.md) |
| T08c | windows-pin | T08a and T07c, Windows device | Pin window order and frame release |
| T09a | core-display-color | T08a | [Headless display geometry, timing and sRGB sampling](decisions/0010-mixed-display-contract.md) with editable composite sources |
| T09b | macos-display-color | T09a and T08b, Mac displays | [macOS display mapping, color clipboard and single-display fallback](decisions/0010b-macos-display.md) |
| T09c | windows-display-color | T09a and T08c, Windows displays | Verify seams, sampling and limitations |
| R01 | developer-preview | T09b and T09c by default | [macOS Intel single-platform source preview report](release/preview-report.md), [Decision 0011](decisions/0011-preview-gates.md), [user flow](development/user-flow.md), [interoperability](development/interoperability.md) and P3 checker (`full-platform` and binaries remain `NO-GO`) |
| T10 | bounded-scroll-stitch | R01 and T09b or T09c for the chosen host | [macOS manual downward capture](decisions/0012-bounded-stitch.md) with [Intel device evidence](development/acceptance.md#t10-macos-scrolling-capture). Windows remains unimplemented |
| UX01 | macos-selection-controls | T10 | [Adjustable macOS selection controls, quick pin and scroll precheck](decisions/0013-macos-selection-controls.md) with [Intel verification](development/acceptance.md#ux01-macos-selection-controls-quick-pin-and-scroll-precheck) |
| UX02 | macos-capture-toolbar | UX01 | [Status menu, adaptive capture toolbar, Simplified Chinese and English, keyboard and accessibility](decisions/0014-macos-capture-toolbar.md) with [Intel verification](development/acceptance.md#ux02-macos-status-menu-adaptive-toolbar-localization-and-accessibility) |
| UX03 | macos-inline-annotation | UX02 | [In-place rectangle, line, arrow and pen annotation, crop lock, retry and continuous capture](decisions/0015-macos-inline-annotation.md) with [Intel verification](development/acceptance.md#ux03-macos-inline-annotation-and-continuous-capture) |
| UX04 | macos-annotation-tools | UX03 | [Text, ellipse, step numbers, mosaic, highlighter, ABI 1.6 and `annotations-2` text masks](decisions/0016-macos-annotation-tools.md) with [Intel verification](development/acceptance.md#ux04-macos-annotation-tools) |
| UX05 | macos-preferences-and-pins | UX04.2 | [Single preferences window, configurable shortcuts, save/tool defaults, explicit clipboard text/image pins with bounded candidates, window candidates and manual fallback](decisions/0017-macos-preferences-pins-window.md) with [Intel verification](development/acceptance.md#ux05-macos-preferences-pins-and-window-candidates) |
| UX06 | macos-scroll-review | UX01, UX02, T10, UX05 | [Bounded vertical scroll preview strip, compact controls, explicit completion review and multi-part/refusal feedback](decisions/0018-macos-scroll-review.md) with [Intel verification](development/acceptance.md#ux06-macos-scroll-review-and-completion) |
| T11 | portable-exchange | R01, T03, T04 and demonstrated need | Constrained ZIP and independent reader extension |
| T12 | offline-ocr | T11 and T07b or T07c for the chosen host, deployable provider | Offline recognition, input snapshot and revision checks on one platform |
| T13 | optional-recording | R01 and T09b or T09c for the chosen host, explicit approval | Visible silent clip and cancellable save on one platform |
| T14 | linux-portal | R01 and a real Linux use case and device | Verify user-selected portal capture and bounded import |
| T15 | optional-automation | T11 and a need beyond the CLI | Evaluate file-only automation, including a decision to defer |
| R02 | release-candidate | R01 merged and chosen extensions merged or explicitly deferred | Revalidate feature combinations, resources, compatibility and limits |
| R03 | release-authorized | Accepted R01 or R02 and approved version and Phase A scope | [Phase A `0.1.0-preview.1` approved version report](release/approved-version.md), [Decision 0019](decisions/0019-approved-version.md), final `S` recheck and internal unsigned evidence (signing and Phase B public release remain unapproved) |

Candidate reports may record a no-go. Phase A stops before external distribution. If approved separately, prepare the exact artifacts and verify hashes, signatures and installation. Phase B requires authorization for those final bytes. Never rebuild under an earlier approval.
