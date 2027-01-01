# Decision 0013 · Adjustable macOS selection controls, quick pin and scroll precheck

## Scope

UX01 extends the post-Phase-A macOS host on the development branch after [Decision 0012](0012-bounded-stitch.md). It touches only the AppKit selection overlay, coordinate helpers, scroll precheck/control copy and host tests. It changes neither the Rust crates, internal ABI 1.4, `CaptureArtifact 0.1` schema, nor the approved `0.1.0-preview.1` Phase A snapshot.

## Pixel-authoritative geometry

`SelectionView` stores the active selection canonically as an integer-aligned backing-pixel rectangle (`selectedPixels`) in top-left image coordinates and projects it back to AppKit view points via `PixelSize.viewRect(forPixels:in:)` (`Coordinates.swift`).

- **8-handle resize**: Corners (`nw`, `ne`, `se`, `sw`) and edges (`n`, `s`, `e`, `w`) anchor the opposite corner or edge in backing pixels via `PixelSize.resizePixels(_:handle:dx:dy:)`. Reverse dragging across the anchor flips cleanly while maintaining at least a `1 × 1` backing-pixel span.
- **Zero-drift translation**: Dragging inside the selection or nudging with arrow keys (`1 px` per press, `Shift` + arrow `10 px` per press) calls `PixelSize.translatePixels(_:dx:dy:)`, clamping cleanly to display edges without changing width or height.
- **In-memory restore**: Pressing `R` on a fresh frozen frame restores the last confirmed selection rectangle on the same display specification and topology epoch, clamped to the frame bounds. Any display topology change clears the stored selection immediately. No selection history is persisted to disk.

## Visual hierarchy and outside-first controls

The overlay layout follows an outside-first hierarchy so UI controls stay off the captured pixels whenever screen space allows, while keeping all AppKit/CoreAnimation rendering original SightParcel code:

- **Selection frame**: A crisp blue outline (`#1A75F5`) with four bold L-shaped corner brackets, subtle mid-edge ticks, hover handle highlight, and directional cursors (`↖↘`, `↗↙`, `↔`, `↕`, open/closed hand, pointing hand, and crosshair).
- **Top-left dimension pill**: A read-only dark blue badge (`rgba(26, 48, 86, 0.90)`) outside the top-left corner displaying exact backing pixels first and logical points second when scaled (for example, `217 × 148 px` at `1×` and `434 × 296 px · 217 × 148 pt` at `2×`), with no lock icon or hidden interactive controls.
- **Top-right circular quick Pin**: A circular floating Pin button outside the top-right corner when the selection is at least `48 × 36 pt` and non-overlapping screen room exists. When space is tight (tiny or near-edge boxes), the Pin action moves cleanly into the action toolbar so it never obscures the selection interior.
- **Outside-first action toolbar**: Placed centered below the selection by default, flipping centered above near the bottom edge with zero selection overlap, then right/left outside, then compact outside, and finally a compact draggable-grip fallback inside the viewport for full-screen selections.
- **Wrapped notice banner**: Hints and transient warnings wrap cleanly within `<= 620 pt` inside the viewport without overflowing `1280 pt` displays. Untrusted DeviceRGB frames always preserve the `Assuming sRGB, exact HEX/RGB unavailable` disclosure.

## Non-modal hit testing and interaction priority

All selection gestures execute in `SelectionView`'s non-blocking state machine with explicit hit priority:

1. **Toolbar drag grip / background** (when dragging a fallback toolbar out of the way).
2. **Floating circular Pin button**: Requires both `mouseDown` and `mouseUp` inside `pinButtonFrame` to commit `.pin` once. Dragging the adjacent `NE` corner handle across or releasing over the Pin button resizes the selection only and never triggers `.pin`.
3. **Resize handles** (`Option` temporarily prioritizes moving tiny boxes).
4. **Selection interior**: Single-click retains the box and toolbar without resetting; dragging moves the box with zero dimension drift; double-clicking blank interior commits `.pin` once; extra clicks after confirmation are ignored (`hasConfirmed`).
5. **Outside selection**: Dragging creates a new selection (with previous selection stored for `Esc` rollback).
6. **Layered `Esc`**: During an active drag, `Esc` rolls back only that gesture without cancelling capture; when a transient scroll precheck banner is shown, `Esc` dismisses the banner; otherwise `Esc` cancels the capture cleanly.

## Local pixel magnifier

While hovering before selection, creating a selection, or dragging a resize handle, a `15 × 15` pixel magnifier renders strictly from a `15 × 15` crop of `frozen.image` (never copying the full frame) using nearest-neighbor sampling, quadrant avoidance against selection/toolbar/badge bounds, and integer `(x, y)` coordinates. Canonical `#RRGGBB` text appears in the magnifier footer only when `!frozen.assumedSRGB`. Hiding the magnifier or calling `SelectionView.reset()` clears `loupeImageLayer.contents = nil` so no image reference leaks.

## Inline scroll precheck and cancellation copy

Pressing **S** or clicking **Scroll** validates the current selection inline via `ScrollCapturePrecheck.validate(selectionPixels:display:usableFrame:)` before detaching `Overlay` or retiring the frozen frame. If the selection is rotated, below `64 × 64` whole-point-aligned backing pixels, or leaves insufficient free strip for `ScrollControlPanel` (at least `76 pt` above or below, or room to the side), `Overlay` stays open with the selection editable and shows a concise corrective banner so the user can shrink the box and press **S** again without re-triggering capture.

During active scrolling, `ScrollControlPanel` labels the destructive action **取消长截图** with explicit tooltip, accessibility description, and status disclosure noting that cancelling discards unsaved stitched content, while **Copy**, **Save PNG…**, **Save .capart…**, **Edit**, and **Pin** publish directly.

See [acceptance](../development/acceptance.md#ux01-macos-selection-controls-quick-pin-and-scroll-precheck).
