# R01 User-Flow Acceptance Record

This document records the product user-flow acceptance scenarios for the `R01` (`macos-intel-source-preview`) candidate on Intel macOS (`x86_64-apple-darwin`, macOS 15.8.5, baseline `5032ff470a658969bb15170153e63a2d0bc84993`).

## Product scenarios evaluated

1. **Scenario A · Everyday PNG & floating pin comparison**: Start from a synthetic study diagram (`960 × 600` original vector right-triangle geometry card, plus prior live single-window T07b/T08b/T09b runs on the `1920 × 1080` T01 grid), select a `640 × 360` region, annotate with a rectangle and arrow, open a floating pin and duplicate a shared view (`0` extra pixel bytes), and export an everyday PNG.
2. **Scenario B · Editable `.capart` retention, reopen, revision & verified share**: Save an editable copy (`rev1-editable.capart`) retaining the immutable source and ordered layers, close the document, reopen `rev1-editable.capart`, modify the existing arrow, export an updated everyday PNG (`rev2-updated.png`), save revision 2 (`rev2-reopened.capart`), and publish a verified flattened share (`rev2-share.capart`) with source and layers stripped.

## Measured R01 rehearsal results (`5032ff47`)

Executed locally on Intel macOS 15.8.5 using SightParcel's real Swift `Bridge` / `SelectionView` / `EditorCanvas` / `PinBridge` layer and `sightparcel-cli` over the synthetic `960 × 600` geometry study card (zero desktop capture, zero external assets):

| Step | Action | Elapsed (ms) | Errors | Output classification |
| --- | --- | ---: | ---: | --- |
| 1 | Crop `640 × 360` via ABI 1.3 (`verifiedSrgb`), open editor, add rectangle & arrow, save `rev1-editable.capart`, export `rev1-annotated.png` (`36,295` B), create floating pin + shared duplicate (`2 pins / 1 source`, `1,843,448` pinned bytes), close editor & pins | `137.64` | `0` | Editable `.capart` (`rev 1`, 2 layers) distinct from everyday `.png` |
| 2 | Reopen `rev1-editable.capart`, verify `[rect, arrow]` layers, replace arrow geometry, save `rev2-reopened.capart`, export `rev2-updated.png` (`36,529` B), publish flattened `rev2-share.capart`, create 2 divergent branches (`branch-a.capart`, `branch-b.capart`) and 1 `composite-1` `.capart` | `413.08` | `0` | Revision 2 `.capart` (`editable`) distinct from `rev2-updated.png` and `rev2-share.capart` (`flattened_share`, 0 layers, `source: null`) |
| Total | Complete scripted Scenario A + B + screenshot rendering rehearsal | `756.13` | `0` | `0` misclassified file types; `rev2-updated.png` == `rev2-share.capart` resource == CLI `export-image` == CLI `share` (`dd000a63...`) |

## Reused live AppKit device evidence

The headless/offscreen R01 rehearsal above complements the already-merged live single-synthetic-window Intel device trials on `main` (zero working desktop captured):

- **Capture & cancellation (`T06`, `#32`)**: `180/180` cold & warm trials (`T06`), `124/124` complete paired run (`124/126` across 3 launches including 2 early control warm-up focus timeouts) + `100/100` retention + `7/7` faults (`Esc` during frame/selection, rapid retrigger, existing sentinel refusal, unavailable parent, cancel before copy/save, late cancel after commit) + `quit-frame` (`#32`).
- **Live editor & reopen (`T07b`)**: Live `1920 × 1080` capture → 4 tools + undo/redo → save `original.capart` → reopen → `Review Share…` → redraw arrow → cancel PNG export → save `revision.capart` + `edited.png` + `shared.capart` + external paste (`203,237` B byte match across AppKit, CLI, share resource, and external `NSImageView` receiver).
- **Live floating pins (`T08b`)**: Live `1920 × 1080` capture → full `5120 × 2880` frame released before `PinPanel` (`level 3`) → zoom/opacity/shared duplicate (`0` extra bytes) → re-edit arrow & in-place `Update Pin` preserving opacity `192` → unscaled PNG export & external paste (`192,437` B) → explicit **Pin from Clipboard**.
- **Live color & clipboard isolation (`T09b`)**: Cross-process `NSTextView` paste of `#12ABEF` and P3 `rgb(203, 85, 71)` (`.png == nil`), isolated `1×1` & `1920×64` PNG paste (`.string == nil`), and live `assumed_srgb` `SP_COLOR` refusal with unchanged pasteboard.

## Honest usability limits

- All timed steps above used scripted AppKit/Bridge rehearsal drivers and direct test URLs rather than unscripted third-party human testers operating `NSOpenPanel` / `NSSavePanel` or physical keyboard shortcuts.
- Manual file-picker UX, multi-monitor pointer crossing, Apple Silicon physical devices, and Windows user flows remain untested.
