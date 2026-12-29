# Product scope

The first useful result is a correct paste. A teacher might select one diagram, compare it with a second page and send an annotated PNG to a student. A developer might select an error message and keep it visible while testing a fix. Both should control exactly when the application reads the screen and what leaves it.

## First interaction

Use a configurable hotkey, obtain permission, freeze one display and then show the selection overlay. Show the region size in native pixels. Keep cancel, copy and save accessible from the keyboard. Offer another hotkey when a shortcut conflicts. Never poll the screen while idle or silently enable launch at login.

Copy and Save PNG deliver flattened pixels. A separate editable save preserves the original selection, including pixels outside a later crop and any hidden annotations. Explain this before saving. A share preview must show the actual export. Blur and pixelation alone cannot establish that private information is gone.

## What follows

Add undoable rectangles, lines, arrows and pen strokes. Pins can move, zoom, hide and reopen for editing without changing source pixels. Test with original synthetic material, then reopen and edit a saved copy and compare its PNG with an independent reader.

Scrolling, portable archives, offline OCR, visible silent recording and Linux support each have a later decision point. Any automation works on explicitly selected files. Account services, uploads, covert monitoring, cloud sync, document layout, tutoring and general desktop control are outside scope.

[Device evidence](development/acceptance.md) · [Track dependencies](roadmap.md)
