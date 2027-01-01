#ifndef SIGHTPARCEL_CAPTURE_FFI_H
#define SIGHTPARCEL_CAPTURE_FFI_H
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

#define CAPTURE_MAJOR 1u
#define CAPTURE_MINOR 6u
typedef int32_t FfiStatus;
enum {
    SP_OK = 0, SP_INVALID = 1, SP_VERSION = 2, SP_THREAD = 3, SP_CLOSED = 4,
    SP_STALE = 5, SP_CANCELLED = 6, SP_LIMIT = 7, SP_CAPACITY = 8,
    SP_EXISTS = 9, SP_IO = 10, SP_CODEC = 11, SP_PANIC = 12, SP_BUSY = 13,
    SP_CLEARED = 14, SP_COLOR = 15, SP_RESAMPLE = 16, SP_TIMING = 17,
    SP_STITCH_NO_OVERLAP = 18, SP_STITCH_AMBIGUOUS = 19,
    SP_STITCH_REVERSE = 20, SP_STITCH_LOW_CONFIDENCE = 21,
    SP_STITCH_FLAT = 22
};
typedef struct CaptureSession CaptureSession;
typedef struct CaptureToken CaptureToken;
typedef struct CaptureLease CaptureLease;
typedef struct {
    uint32_t abi_major, abi_minor, struct_size, width, height, reserved;
    uint64_t generation, stride, len;
} CaptureInput;

/* All calls are synchronous. Provide correctly aligned, live, disjoint storage
   for the complete indicated size. No input or output buffer is retained.
   Each valid out is initialized, even on failure. SP_CAPACITY returns the required
   length. Ignore destination bytes unless SP_OK. Never alias a handle, input, destination or length. On SP_PANIC
   retire the session. Unwind containment cannot catch aborts or invalid memory. */
uint32_t capture_api_version(void);
FfiStatus capture_session_new(uint32_t major, uint32_t minor, uint32_t input_size,
                              CaptureSession **out);
/* All session calls, including close and free, use the creating OS thread.
   Generations increase strictly, epochs never decrease. End the current action
   before starting another. Close drains or cancels, free consumes once. */
FfiStatus capture_cancel_token_new(CaptureSession *, uint64_t generation,
                                   uint64_t epoch, CaptureToken **out);
FfiStatus capture_session_ingest_rgba(CaptureSession *, const CaptureToken *,
                                      const CaptureInput *, const uint8_t *rgba);
FfiStatus capture_prepare_png(CaptureSession *, const CaptureToken *, uint64_t generation);
FfiStatus capture_result_size(CaptureSession *, const CaptureToken *, uint64_t generation,
                              uint64_t *out);
FfiStatus capture_result_copy_png(CaptureSession *, const CaptureToken *, uint64_t generation,
                                  uint8_t *dst, uint64_t capacity, uint64_t *out);
FfiStatus capture_result_copy_rgba(CaptureSession *, const CaptureToken *, uint64_t generation,
                                   uint8_t *dst, uint64_t capacity, uint64_t *out);
/* Pass only an explicit absolute UTF-8 PNG path in a controlled local parent.
   No NUL or traversal. No replacement or output inside .capart folders. One successful PNG copy arms the
   clipboard exactly once. A capacity probe does not arm the token. */
FfiStatus capture_save_png_new(CaptureSession *, const CaptureToken *, uint64_t generation,
                               const uint8_t *path, uint64_t len);
/* 1.1 editing. 1.0 CaptureInput is unchanged. Start consumes the ingested
   selection. Load accepts only an editable .capart directory. A document
   survives end, but only one ticket can use it. Close between tickets.
   Paths have the same rules as PNG. Keep every ancestor stable. */
enum {
    SP_RECT = 1, SP_LINE = 2, SP_ARROW = 3, SP_PEN = 4,
    SP_UNDO = 5, SP_REDO = 6, SP_REMOVE = 7,
    SP_ELLIPSE = 8, SP_HIGHLIGHT = 9, SP_MOSAIC = 10, SP_STEP = 11, SP_TEXT = 12,
    SP_EDITABLE = 0, SP_SHARE = 1
};
#define SP_APPEND UINT32_MAX
typedef struct { int64_t x16, y16; } CapturePoint;
typedef struct {
    uint32_t abi_major, abi_minor, struct_size, command;
    uint32_t index, rgba, width16, reserved;
    uint64_t generation, version, count;
} CaptureEdit;
typedef struct {
    uint64_t version, rgba_len;
    uint32_t width, height, layers, assumed_srgb;
} CaptureEditorInfo;
/* 1.5 read-only annotation geometry for inline hit-testing. Coordinates are
   crop-local top-left units of 1/16 source px. Hidden or unsupported items
   keep kind = 0 and their original index. Pen points are packed in order. */
typedef struct {
    uint64_t version, items, points;
    uint32_t width, height, assumed_srgb, reserved;
} CaptureGeometryInfo;
typedef struct {
    uint32_t kind, stroke_width16, rgba, index, reserved;
    int64_t x0_16, y0_16, x1_16, y1_16;
    uint64_t point_offset, point_count;
} CaptureAnnotation;
FfiStatus capture_editor_geometry_info(CaptureSession *, const CaptureToken *,
                                       uint64_t generation, uint32_t info_size,
                                       CaptureGeometryInfo *out);
FfiStatus capture_editor_geometry_copy(CaptureSession *, const CaptureToken *,
                                       uint64_t generation, CaptureAnnotation *items,
                                       uint64_t item_capacity, CapturePoint *points,
                                       uint64_t point_capacity, uint64_t *out_items,
                                       uint64_t *out_points);
/* 1.6 extended annotation tools. CaptureEditV2 is 104 bytes. flags bit 0
   carries fill_rgba. aux is step number (1..999), mosaic block size (2..128 px)
   or text font_size_p16. Text edits pass UTF-8 bytes and (for new/changed text)
   straight RGBA coverage mask bytes; mask_len == 0 reuses the existing text mask
   when text, font size and box size are unchanged (move). Mask pixels are owned
   by the Rust document ledger and persisted as mask resources. */
typedef struct {
    uint32_t abi_major, abi_minor, struct_size, command;
    uint32_t index, rgba, fill_rgba, width16;
    uint32_t flags, aux, reserved, reserved2;
    uint64_t generation, version, count, text_len, mask_len;
    uint32_t mask_width, mask_height, reserved3, reserved4;
} CaptureEditV2;
typedef struct {
    uint64_t version, items, points, text_bytes;
    uint32_t width, height, assumed_srgb, reserved;
} CaptureGeometryInfoV2;
typedef struct {
    uint32_t kind, stroke_width16, rgba, fill_rgba, index, flags, aux, reserved;
    int64_t x0_16, y0_16, x1_16, y1_16;
    uint64_t point_offset, point_count, text_offset, text_count;
    uint32_t mask_width, mask_height, reserved2, reserved3;
} CaptureAnnotationV2;
FfiStatus capture_editor_apply_v2(CaptureSession *, const CaptureToken *,
                                  const CaptureEditV2 *, const CapturePoint *points,
                                  const uint8_t *text, const uint8_t *mask);
FfiStatus capture_editor_geometry_info_v2(CaptureSession *, const CaptureToken *,
                                          uint64_t generation, uint32_t info_size,
                                          CaptureGeometryInfoV2 *out);
FfiStatus capture_editor_geometry_copy_v2(CaptureSession *, const CaptureToken *,
                                          uint64_t generation, CaptureAnnotationV2 *items,
                                          uint64_t item_capacity, CapturePoint *points,
                                          uint64_t point_capacity, uint8_t *text,
                                          uint64_t text_capacity, uint64_t *out_items,
                                          uint64_t *out_points, uint64_t *out_text);
FfiStatus capture_editor_mask_copy(CaptureSession *, const CaptureToken *, uint64_t generation,
                                   uint32_t index, uint8_t *dst, uint64_t capacity,
                                   uint64_t *out);
FfiStatus capture_editor_start(CaptureSession *, const CaptureToken *, uint64_t generation,
                               uint32_t assumed_srgb);
FfiStatus capture_editor_load(CaptureSession *, const CaptureToken *, uint64_t generation,
                              const uint8_t *path, uint64_t len);
/* Borrow count points in top-left crop coordinates, units of 1/16 source px.
   Two endpoints (opposite corners for rect), or 2..8192 pen points.
   RGBA is 0xRRGGBBAA. SP_APPEND adds, otherwise redraw the visible layer
   at the zero-based index with the same kind. No points for history/remove.
   Use a fresh ticket after render. Render freezes that version, read its
   straight sRGB via copy_rgba. Layers returns one byte per layer, hidden = 0. */
FfiStatus capture_editor_apply(CaptureSession *, const CaptureToken *,
                               const CaptureEdit *, const CapturePoint *points);
FfiStatus capture_editor_render(CaptureSession *, const CaptureToken *, uint64_t generation,
                                uint32_t info_size, CaptureEditorInfo *out);
FfiStatus capture_editor_layers(CaptureSession *, const CaptureToken *, uint64_t generation,
                                uint8_t *dst, uint64_t capacity, uint64_t *out);
/* Use the reviewed render and version on this ticket. Editable writes a
   new revision or a first artifact. Share writes a fresh flat local copy.
   For PNG and clipboard use capture_prepare_png instead. */
FfiStatus capture_editor_save(CaptureSession *, const CaptureToken *, uint64_t generation,
                              uint64_t version, uint32_t kind, const uint8_t *path, uint64_t len);
FfiStatus capture_editor_close(CaptureSession *);

/* 1.2 floating pins. Up to 12 live pins and 192 MiB deduplicated raw sources
   share the 384 MiB session ledger on the owner thread. View changes never
   clone pixels or alter source coordinates. Closing releases all references. */
enum {
    SP_PIN_VISIBLE = 1, SP_PIN_OPACITY = 2, SP_PIN_STEP_ZOOM = 3,
    SP_PIN_SET_ZOOM = 4, SP_PIN_MOVE = 5, SP_PIN_PAN = 6,
    SP_PIN_VIEWPORT = 7, SP_PIN_RESIZE_FIT = 8, SP_PIN_RESET = 9
};
typedef struct {
    uint64_t pin_id, source_id, rgba_len;
    int64_t origin_x, origin_y, pan_x, pan_y;
    uint32_t width, height, viewport_w, viewport_h;
    uint32_t zoom_bp, opacity, visible, assumed_srgb;
} CapturePinInfo;
typedef struct {
    uint32_t abi_major, abi_minor, struct_size, command;
    uint32_t u0, u1;
    int64_t i0, i1;
    uint64_t pin_id;
} CapturePinViewOp;
/* Consume ingested selection into a new floating pin. initial_fit_bp == 0 uses 1:1. */
FfiStatus capture_pin_from_ingest(CaptureSession *, const CaptureToken *, uint64_t generation,
                                  int64_t origin_x, int64_t origin_y, uint32_t initial_fit_bp,
                                  uint32_t assumed_srgb, uint32_t info_size, CapturePinInfo *out);
/* Pin the reviewed editor version. replace_pin_id == 0 creates a new pin;
   non-zero atomically replaces that open pin in place using zero extra slots. */
FfiStatus capture_pin_from_editor(CaptureSession *, const CaptureToken *, uint64_t generation,
                                  uint64_t version, uint64_t replace_pin_id,
                                  int64_t origin_x, int64_t origin_y, uint32_t initial_fit_bp,
                                  uint32_t info_size, CapturePinInfo *out);
/* Create a sibling pin sharing the same immutable source with zero pixel copies. */
FfiStatus capture_pin_duplicate(CaptureSession *, uint64_t pin_id, int64_t origin_x,
                                int64_t origin_y, uint32_t info_size, CapturePinInfo *out);
FfiStatus capture_pin_info(CaptureSession *, uint64_t pin_id, uint32_t info_size,
                           CapturePinInfo *out);
FfiStatus capture_pin_counts(CaptureSession *, uint32_t *out_pins, uint32_t *out_sources,
                             uint64_t *out_pinned_bytes);
FfiStatus capture_pin_copy_rgba(CaptureSession *, uint64_t pin_id, uint8_t *dst,
                                uint64_t capacity, uint64_t *out);
FfiStatus capture_pin_view(CaptureSession *, const CapturePinViewOp *, uint32_t info_size,
                           CapturePinInfo *out);
/* Encode pin display pixels onto this ticket for copy_png/clipboard or save_png_new. */
FfiStatus capture_pin_prepare_png(CaptureSession *, const CaptureToken *, uint64_t generation,
                                  uint64_t pin_id);
/* Reopen a pin into the session editor with a fresh empty undo history.
   close_pin == 1 closes the pin (zero-copy when sole owner); 0 keeps it open. */
FfiStatus capture_pin_reedit(CaptureSession *, const CaptureToken *, uint64_t generation,
                             uint64_t pin_id, uint32_t close_pin);
FfiStatus capture_pin_close(CaptureSession *, uint64_t pin_id);
FfiStatus capture_pin_close_all(CaptureSession *);

/* 1.3 display mapping, frame timing policy and canonical sRGB color sampling.
   Every staged display frame is consumed and released by compose, clear, end
   or close. Exact HEX/RGB sampling requires opaque, verified or converted sRGB. */
enum {
    SP_COLOR_VERIFIED_SRGB = 0, SP_COLOR_CONVERTED_SRGB = 1,
    SP_COLOR_ASSUMED_SRGB = 2, SP_COLOR_UNKNOWN = 3,
    SP_ROTATE_0 = 0, SP_ROTATE_90 = 90, SP_ROTATE_180 = 180, SP_ROTATE_270 = 270,
    SP_RESAMPLE_NONE = 0, SP_RESAMPLE_NEAREST = 1,
    SP_UPDATE_STATIC = 0, SP_UPDATE_POINTER_EXCLUDED = 1,
    SP_UPDATE_POINTER_INCLUDED = 2, SP_UPDATE_DESKTOP = 3, SP_UPDATE_UNKNOWN = 4,
    SP_STAMP_NONE = 0, SP_STAMP_DESKTOP_PRESENT = 1, SP_STAMP_POINTER_MOVE = 2,
    SP_TIMING_STATIC_ONLY = 0, SP_TIMING_PRESENT_SKEW = 1, SP_TIMING_ACQUISITION_SPAN = 2,
    SP_SAMPLE_HEX = 0, SP_SAMPLE_RGB = 1,
    SP_EVIDENCE_SINGLE = 0, SP_EVIDENCE_UNCHANGED = 1,
    SP_EVIDENCE_PRESENT_SKEW = 2, SP_EVIDENCE_ACQUISITION_SPAN = 3
};
typedef struct {
    int64_t logical_x, logical_y;
    uint32_t logical_w, logical_h;
    uint32_t scale_num, scale_den;
    uint32_t rotation, reserved;
} CaptureDisplay;
typedef struct {
    uint32_t abi_major, abi_minor, struct_size;
    uint32_t display_index, width, height;
    uint32_t color, update, stamp_kind, reserved;
    uint64_t generation, stride, len;
    uint64_t start_us, end_us, stamp_us;
} CaptureFrameMeta;
typedef struct {
    uint32_t abi_major, abi_minor, struct_size;
    uint32_t display_count, filter, timing_policy;
    int64_t select_x, select_y;
    uint32_t select_w, select_h;
    uint64_t generation, tolerance_us;
} CaptureComposeOp;
typedef struct {
    uint64_t rgba_len, timing_value_us;
    uint32_t width, height, segment_count, resampled;
    uint32_t color, evidence;
} CaptureComposeInfo;
FfiStatus capture_display_stage_frame(CaptureSession *, const CaptureToken *,
                                      const CaptureFrameMeta *, const uint8_t *rgba);
FfiStatus capture_display_clear_frames(CaptureSession *, const CaptureToken *,
                                       uint64_t generation);
FfiStatus capture_display_compose(CaptureSession *, const CaptureToken *,
                                  const CaptureComposeOp *, const CaptureDisplay *displays,
                                  uint32_t info_size, CaptureComposeInfo *out);
FfiStatus capture_save_composite_new(CaptureSession *, const CaptureToken *,
                                     uint64_t generation, const uint8_t *path, uint64_t len);
FfiStatus capture_sample_color(CaptureSession *, const CaptureToken *, uint64_t generation,
                               int64_t x, int64_t y, uint32_t format, uint32_t arm_clipboard,
                               uint8_t *dst, uint64_t capacity, uint64_t *out);

/* 1.4 bounded unidirectional downward vertical scroll stitching.
   Feed only the selected region's compact RGBA8 frames; no raw frame history is
   retained. Each finalized segment is popped onto its own fresh output ticket so
   PNG, clipboard, .capart (scroll-1), editor and pin commits remain independent. */
enum {
    SP_SCROLL_STARTED = 1, SP_SCROLL_UNCHANGED = 2,
    SP_SCROLL_APPENDED = 3, SP_SCROLL_SEGMENT_SPLIT = 4
};
typedef struct {
    uint32_t abi_major, abi_minor, struct_size;
    uint32_t width, height, color;
    uint32_t min_overlap_rows, max_segment_rows;
    uint32_t min_confidence_bp, reserved;
    uint64_t generation, frame_work_limit;
} CaptureScrollConfig;
typedef struct {
    uint32_t abi_major, abi_minor, struct_size;
    uint32_t width, height, reserved;
    uint64_t generation, stride, len;
} CaptureScrollFrame;
typedef struct {
    uint64_t active_rgba_len;
    uint32_t step_kind, active_width, active_height, delta_rows;
    uint32_t frames_merged, completed_segments;
    uint32_t sticky_top_px, sticky_bottom_px;
    uint32_t confidence_bp, min_confidence_bp;
} CaptureScrollInfo;
FfiStatus capture_scroll_start(CaptureSession *, const CaptureToken *,
                               const CaptureScrollConfig *);
FfiStatus capture_scroll_feed(CaptureSession *, const CaptureToken *,
                              const CaptureScrollFrame *, const uint8_t *rgba,
                              uint32_t info_size, CaptureScrollInfo *out);
/* Preview only: exactly 64 x 48 straight-sRGB RGBA8, transparent padding. */
FfiStatus capture_scroll_thumbnail(CaptureSession *, const CaptureToken *, uint64_t generation,
                                   uint8_t *dst, uint64_t len);
FfiStatus capture_scroll_finish(CaptureSession *, const CaptureToken *, uint64_t generation,
                                uint32_t info_size, CaptureScrollInfo *out);
FfiStatus capture_scroll_pop_segment(CaptureSession *, const CaptureToken *, uint64_t generation,
                                     uint32_t info_size, CaptureScrollInfo *out);
FfiStatus capture_save_scroll_new(CaptureSession *, const CaptureToken *, uint64_t generation,
                                  const uint8_t *path, uint64_t len);
FfiStatus capture_scroll_close(CaptureSession *);

FfiStatus capture_session_end(CaptureSession *, const CaptureToken *, uint64_t generation);
FfiStatus capture_session_close(CaptureSession *);
FfiStatus capture_session_free(CaptureSession *);

/* These token calls need no session and may cross threads. Creation returns one
   owned reference. Retain while still valid, release once per reference after
   its calls drain. Never resurrect or call through the last released reference.
   A request that loses to commit returns SP_STALE. The UI calls begin just
   before clearing, then finish exactly once with written = 1 or 0. A failed
   write after clear returns SP_CLEARED. No session free during publication. */
FfiStatus capture_cancel_token_retain(const CaptureToken *);
FfiStatus capture_cancel_token_request(const CaptureToken *);
FfiStatus capture_cancel_token_release(const CaptureToken *);
FfiStatus capture_clipboard_begin_commit(const CaptureToken *, uint64_t generation);
FfiStatus capture_clipboard_finish(const CaptureToken *, uint64_t generation, uint32_t written);

/* Reserve native buffers before allocation, keep the lease through last use.
   These functions share one ledger with core and artifact on all threads. */
FfiStatus capture_reserve(uint64_t bytes, CaptureLease **out);
FfiStatus capture_release(CaptureLease *);
uint64_t capture_budget_used(void);
#ifdef __cplusplus
}
#endif
#endif
