# Decision 0012 · Bounded downward capture on macOS

## Scope

T10 extends the development tree after the R03 Phase A snapshot at `cb96fc6`. It changes neither the approved preview nor the experimental status of CaptureArtifact 0.1. The supported input is an explicitly selected, static vertical document on one unrotated display. The user scrolls the application. SightParcel does not inject events, request Accessibility or Input Monitoring, or capture audio.

## Acquisition and feedback

After region selection the host retires the selection ticket and releases its frozen full-screen image. It rounds the crop inward to whole points and rejects dimensions below 64 backing pixels. The border ignores pointer events. A separate visible control panel must fit outside the region on the usable screen. A space or topology change, lost permission or a missing panel ends acquisition.

The host configures one ScreenCaptureKit display stream with the selected point rectangle, native backing dimensions, 8-bit BGRA, SDR and sRGB output. Exclude the guide and controls. Device trials additionally restrict the filter to a single window owned by the test process. Missing or invalid test windows fail closed. Reject an unexpected surface size or a change in color classification. Apply the existing annotated SDR conversion policy and retain the confidence on output.

The stream has three surfaces and a maximum of 12 frames per second. Its serial output keeps only the latest complete surface. A one-shot timer requests another sample 85 ms after the previous operation finishes, backing off to 280 ms after six unchanged or empty requests. Bound initial inactivity to eight seconds, later inactivity to 60 seconds and each session to 600 requests. Stop, failure and timeout do not publish. A 64 × 48 preview of the active segment is for feedback only.

## Matching and cost

Safe Rust keeps two adjacent viewports. Summaries of eight vertical strips rank possible upward and downward displacements by row signatures and approximate channel means. The host requires at least a quarter viewport or 24 rows of overlap, whichever is larger. Validate up to 16 candidates against actual pixels. Require at least four row transitions, contrast, at least 98% matching pixels per tested row and overall, with a per-channel tolerance of six. Reject ambiguous offsets, reverse motion, excessive jumps and unstable overlaps. Each feed has a two-second deadline and a work counter capped at 64 × 1024 × 1024 units.

Stationary headers and footers are limited to a third of the viewport each. Verification can discount one outer eighth for an overlay scrollbar and up to six boundary rows for edge shadows. This tolerance is not a guarantee against changes confined to those margins. Keep animated content, cursors and scrollbars outside the selected area when possible. Reflow and glyph rasterization changes can cause a conservative refusal.

Append newly revealed rows to 128-row blocks, replacing the previous sticky footer. Flatten only at segment completion. The shared 384 MiB ledger covers input, working pixels, accumulated segments and transfer buffers. Framework, driver and process memory are measured separately. A 32 MiPixel or 32,768-pixel side ceiling is an upper bound. Concurrent pins, large viewports and output encoding can exhaust the ledger sooner.

## Publication

At a segment boundary the last accepted viewport seeds the next segment. Segments may overlap and are independently usable. Save them in order as fresh numbered files or directories. Disable single-image copy, edit and pin when the result spans several segments. Each publication gets its own fresh generation, session operation and commit decision. A committed file survives later cancellation or failure. Report the completed prefix and the remaining range.

Internal ABI 1.4 transfers one segment at a time. Editable output retains [scroll-1](../protocol/capture-artifact.md#bounded-scroll-sources-scroll-1) and one canonical stitched source. Flattened shares drop source metadata. No new runtime dependency or public ABI is introduced.

See [acceptance](../development/acceptance.md#t10-macos-scrolling-capture) and [measurements](../development/benchmark.md#t10-bounded-scrolling).
