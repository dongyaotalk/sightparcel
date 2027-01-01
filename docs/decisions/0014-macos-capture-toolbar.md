# Decision 0014 · Native macOS capture menus and toolbar

## Scope

UX02 follows merged UX01 and organizes the existing macOS capture, annotation, pin and scrolling actions with native AppKit controls. The Rust core, internal ABI 1.4, PNG and pin output bytes, CaptureArtifact 0.1 schema, and Phase A version snapshot keep their existing contracts. The full annotation editor remains the annotation entry point until UX03.

## Status menu

`StatusMenuController` owns one native `NSMenu` and reflects the current capture, commit, editor, permission, shortcut and pin state. Start Capture stays first while idle. AppKit owns the shortcut column. The menu presents contextual cancellation, finishing, editor return and issue rows only while applicable.

Pin management uses a submenu for show all, hide all and close all, with availability derived from the open and hidden counts. The existing double-click Pin choice remains available until UX05 moves it into preferences. Pin from Clipboard checks pasteboard type metadata when the menu opens and reads image bytes only after the user invokes the command.

## Selection and editor controls

The selection toolbar separates editor entry and undo, cancel, scroll and pin, color sampling, and output actions. Save stays available and Copy is the emphasized rightmost action. HEX and RGB actions move into a low-frequency menu when space is tight. A compact draggable toolbar follows when a folded outside placement does not fit. The assumed-sRGB notice remains visible and exact color sampling is disabled for uncertain frames.

Editor tools use one to four, accessible color swatches and stroke-width samples. Undo and Redo keep their positions when unavailable. Buttons expose labels, help, selected state and disabled reasons, support Tab traversal and activate with Space or Return. AppKit and system symbols provide the controls and icons.

## Language and appearance

The host selects one language from Simplified Chinese (`zh-Hans`) or English (`en`) at launch and applies it consistently to menu items, tooltips, status, permission and error copy, scroll controls, editor controls and save panels. Controls inherit the effective `.aqua` or `.darkAqua` appearance so a system appearance change updates the existing views.

## Verification

Native Intel checks cover menu state, pasteboard metadata-only availability, 217 × 148 pt center and edge placement, bottom flipping, narrow folded placement, color refusal on `assumed_srgb`, tool selection, editor styles, keyboard focus and accessibility properties. Permission-free AppKit fixtures exercise the real status menu, overlay and output path with synthetic pixels and a private pasteboard. See [acceptance](../development/acceptance.md#ux02-macos-status-menu-adaptive-toolbar-localization-and-accessibility).
