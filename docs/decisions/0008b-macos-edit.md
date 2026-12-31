# 0008b · AppKit editing and local copies

T07b connects the [native capture lifetime](0007-macos-native-ffi.md) to the [shared editor](0008-editable-annotations.md). The [C header](../../crates/capture-ffi/include/capture_ffi.h) is the only ABI definition. It advances to 1.1. Existing 1.0 input descriptors keep their size and interpretation. The new edit descriptor requires exactly 1.1 and its full size. The preview output has an explicit size check. Point arrays and paths are borrowed for the synchronous call only. The caller owns all copy destinations and must discard their contents on failure.

## Document and operation lifetime

After the overlay releases the provider, move only the ingested selection into the Rust editor. For a file, read and validate a single explicitly chosen editable directory on the same dedicated worker. Keep the immutable source, original manifest and path for revision checks, the signed crop and color confidence. Preserve hidden layers. A flattened share cannot be reopened as an editable document. The editor never calls the capture API to open a file.

The worker owns one session and one document at a time. Opening, each gesture or history command, repaint retry and each output use separate operation tickets. Each ticket is delivered to the main thread before blocking work. Cancel goes directly to the retained token. Queue retirement before admitting another operation. Closing drops the preview and then the document on the owner. Shutdown drains the queue and releases the session once. Neither a new generation nor a matching version can revive an old ticket.

Translate the top-left fitted image coordinates into sixteenths of source pixels. Rust adds the signed crop origin using wider arithmetic. A layer redraw retains its identity and order. A deleted layer can be restored within the bounded undo history. Reopening restores layers with a fresh history. The canvas only paints the returned image and transient drag guides. Changes are checked against the shared work limits before journaling. Rejection leaves the old preview usable. Cancelling after a command commits can interrupt its repaint. In that case hide stale pixels, disable output and let the user refresh.

## Output boundaries

Render and copy the reviewed pixels from Rust. For each new output ticket render again, compare version, dimensions and all RGBA bytes on the worker, then use that ticket's immutable buffer for PNG, clipboard or flattened share. Share review disables drawing and requires a separate save action. Going back discards the review. The app sends nothing. Visible pixels still need inspection.

The save panel discloses the scope of an editable copy. It can retain the original selected image before cropping and hidden layers. The notice also covers future local recognition data. Current readers reject unsupported extensions. Saving a selection creates a new history. Saving a reopened file creates a sibling revision of the opened document. The writer rereads the original, checks the manifest and preserves its source resource bytes. Reopen the new directory to advance from that revision. Flat shares use fresh UUIDs, revision 1 and one rendered resource. They carry no source, annotations, derived previews or revision lineage.

Use only explicit absolute UTF-8 paths in a controlled local folder with stable ancestors. Reject traversal, NUL, invalid encoding, overlong paths and placement inside another `.capart` directory, including resolved parents. A new file or directory is published through the existing exclusive writer. No overwrite or in-place repair is offered. A format or filesystem failure requires a fresh attempt. These checks assume stable ancestors throughout the operation.

The optional artifact directory feature is enabled explicitly for this host. There is no new dependency or external ABI stability promise. See [native use](../../hosts/macos/README.md#annotate) and [verification](../development/acceptance.md#t07b-macos-editor).
