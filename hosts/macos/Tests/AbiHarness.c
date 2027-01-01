#include "capture_ffi.h"
#include <assert.h>
#include <pthread.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

_Static_assert(sizeof(CaptureInput) == 48 && _Alignof(CaptureInput) == 8, "ABI layout");
_Static_assert(offsetof(CaptureInput, generation) == 24, "generation");
_Static_assert(offsetof(CaptureInput, len) == 40, "length");

struct Work { CaptureSession *session; const CaptureToken *token; };

static void *cancel(void *arg) {
    struct Work *work = arg;
    assert(capture_session_close(work->session) == SP_THREAD);
    assert(capture_cancel_token_request(work->token) == SP_OK);
    assert(capture_cancel_token_release(work->token) == SP_OK);
    return NULL;
}

_Static_assert(sizeof(CapturePoint) == 16 && sizeof(CaptureEdit) == 56, "edit");
_Static_assert(offsetof(CaptureEdit, generation) == 32 && offsetof(CaptureEdit, count) == 48, "edit fields");
_Static_assert(sizeof(CaptureEditorInfo) == 32 && offsetof(CaptureEditorInfo, layers) == 24, "preview");
_Static_assert(sizeof(CaptureEditV2) == 104 && _Alignof(CaptureEditV2) == 8, "edit v2");
_Static_assert(offsetof(CaptureEditV2, generation) == 48 && offsetof(CaptureEditV2, mask_len) == 80 && offsetof(CaptureEditV2, mask_width) == 88, "edit v2 fields");
_Static_assert(sizeof(CaptureGeometryInfoV2) == 48 && offsetof(CaptureGeometryInfoV2, text_bytes) == 24 && offsetof(CaptureGeometryInfoV2, width) == 32, "geometry v2");
_Static_assert(sizeof(CaptureAnnotationV2) == 112 && offsetof(CaptureAnnotationV2, x0_16) == 32 && offsetof(CaptureAnnotationV2, point_offset) == 64 && offsetof(CaptureAnnotationV2, mask_width) == 96, "annotation v2");
_Static_assert(SP_ELLIPSE == 8 && SP_HIGHLIGHT == 9 && SP_MOSAIC == 10 && SP_STEP == 11 && SP_TEXT == 12, "v2 commands");
_Static_assert(sizeof(CapturePinInfo) == 88 && _Alignof(CapturePinInfo) == 8, "pin info");
_Static_assert(offsetof(CapturePinInfo, origin_x) == 24 && offsetof(CapturePinInfo, width) == 56, "pin info fields");
_Static_assert(offsetof(CapturePinInfo, zoom_bp) == 72 && offsetof(CapturePinInfo, assumed_srgb) == 84, "pin info tail");
_Static_assert(sizeof(CapturePinViewOp) == 48 && _Alignof(CapturePinViewOp) == 8, "pin view op");
_Static_assert(offsetof(CapturePinViewOp, i0) == 24 && offsetof(CapturePinViewOp, pin_id) == 40, "pin view op fields");
_Static_assert(sizeof(CaptureDisplay) == 40 && _Alignof(CaptureDisplay) == 8, "display");
_Static_assert(offsetof(CaptureDisplay, logical_w) == 16 && offsetof(CaptureDisplay, rotation) == 32, "display fields");
_Static_assert(sizeof(CaptureFrameMeta) == 88 && _Alignof(CaptureFrameMeta) == 8, "frame meta");
_Static_assert(offsetof(CaptureFrameMeta, generation) == 40 && offsetof(CaptureFrameMeta, stamp_us) == 80, "frame meta fields");
_Static_assert(sizeof(CaptureComposeOp) == 64 && _Alignof(CaptureComposeOp) == 8, "compose op");
_Static_assert(offsetof(CaptureComposeOp, select_x) == 24 && offsetof(CaptureComposeOp, tolerance_us) == 56, "compose op fields");
_Static_assert(sizeof(CaptureComposeInfo) == 40 && _Alignof(CaptureComposeInfo) == 8, "compose info");
_Static_assert(offsetof(CaptureComposeInfo, width) == 16 && offsetof(CaptureComposeInfo, evidence) == 36, "compose info fields");
_Static_assert(sizeof(CaptureScrollConfig) == 56 && _Alignof(CaptureScrollConfig) == 8, "scroll config");
_Static_assert(offsetof(CaptureScrollConfig, generation) == 40 && offsetof(CaptureScrollConfig, frame_work_limit) == 48, "scroll config fields");
_Static_assert(sizeof(CaptureScrollFrame) == 48 && _Alignof(CaptureScrollFrame) == 8, "scroll frame");
_Static_assert(offsetof(CaptureScrollFrame, generation) == 24 && offsetof(CaptureScrollFrame, len) == 40, "scroll frame fields");
_Static_assert(sizeof(CaptureScrollInfo) == 48 && _Alignof(CaptureScrollInfo) == 8, "scroll info");
_Static_assert(offsetof(CaptureScrollInfo, step_kind) == 8 && offsetof(CaptureScrollInfo, min_confidence_bp) == 44, "scroll info fields");

static void scroll_stitch(CaptureSession *s) {
    enum { W = 64, VH = 48, DH = 80 };
    uint8_t doc[W * DH * 4];
    for (int y = 0; y < DH; ++y) {
        for (int x = 0; x < W; ++x) {
            size_t i = ((size_t)y * W + (size_t)x) * 4;
            doc[i + 0] = (uint8_t)((y * 17 + x * 3) & 0xFF);
            doc[i + 1] = (uint8_t)(((y * 9) ^ (x * 13)) & 0xFF);
            doc[i + 2] = (uint8_t)(((y / 12) * 31) & 0xFF);
            doc[i + 3] = 255;
        }
    }
    CaptureToken *t = NULL;
    assert(capture_cancel_token_new(s, 11, 5, &t) == SP_OK);
    CaptureScrollConfig cfg = {1, 4, sizeof cfg, W, VH, SP_COLOR_VERIFIED_SRGB, 16, 0, 9800, 0, 11, 0};
    assert(capture_scroll_start(s, t, &cfg) == SP_OK);
    CaptureScrollFrame f = {1, 4, sizeof f, W, VH, 0, 11, W * 4, W * VH * 4};
    CaptureScrollInfo info = {0};
    assert(capture_scroll_feed(s, t, &f, doc, sizeof info, &info) == SP_OK);
    assert(info.step_kind == SP_SCROLL_STARTED && info.active_height == VH);
    assert(capture_scroll_feed(s, t, &f, doc + (32 * W * 4), sizeof info, &info) == SP_OK);
    assert(info.step_kind == SP_SCROLL_APPENDED && info.delta_rows == 32 && info.active_height == DH);
    uint8_t preview[64 * 48 * 4];
    assert(capture_scroll_thumbnail(s, t, 11, preview, sizeof preview) == SP_OK);
    assert(preview[0] == 0 && preview[3] == 0 && preview[(24*64 + 32)*4 + 3] == 255);
    assert(capture_scroll_finish(s, t, 11, sizeof info, &info) == SP_OK);
    assert(info.completed_segments == 1 && info.active_height == DH);
    assert(capture_session_end(s, t, 11) == SP_OK);
    assert(capture_cancel_token_release(t) == SP_OK);

    assert(capture_cancel_token_new(s, 12, 5, &t) == SP_OK);
    assert(capture_scroll_pop_segment(s, t, 12, sizeof info, &info) == SP_OK);
    assert(info.active_width == W && info.active_height == DH && info.completed_segments == 0);
    uint8_t out[W * DH * 4];
    uint64_t n = 0;
    assert(capture_result_copy_rgba(s, t, 12, out, sizeof out, &n) == SP_OK && n == sizeof out);
    assert(!memcmp(out, doc, sizeof out));
    assert(capture_session_end(s, t, 12) == SP_OK);
    assert(capture_cancel_token_release(t) == SP_OK);
    assert(capture_scroll_close(s) == SP_OK);
}

static void displays(CaptureSession *s) {
    CaptureToken *t = NULL;
    assert(capture_cancel_token_new(s, 8, 5, &t) == SP_OK);
    CaptureDisplay ds[2] = {
        {-2, 0, 2, 1, 1, 1, SP_ROTATE_0, 0},
        {0, 0, 1, 1, 2, 1, SP_ROTATE_0, 0}
    };
    uint8_t left[2 * 4] = {18, 171, 239, 255, 0, 255, 127, 255};
    uint8_t right[4 * 4] = {
        203, 85, 71, 255, 10, 20, 30, 255,
        40, 50, 60, 255, 70, 80, 90, 255
    };
    CaptureFrameMeta m0 = {1, 3, sizeof m0, 0, 2, 1, SP_COLOR_VERIFIED_SRGB, SP_UPDATE_STATIC, SP_STAMP_NONE, 0, 8, 8, sizeof left, 10, 20, 0};
    CaptureFrameMeta m1 = {1, 3, sizeof m1, 1, 2, 2, SP_COLOR_CONVERTED_SRGB, SP_UPDATE_STATIC, SP_STAMP_NONE, 0, 8, 8, sizeof right, 12, 24, 0};
    assert(capture_display_stage_frame(s, t, &m0, left) == SP_OK);
    assert(capture_display_stage_frame(s, t, &m1, right) == SP_OK);
    CaptureComposeOp op = {1, 3, sizeof op, 2, SP_RESAMPLE_NONE, SP_TIMING_STATIC_ONLY, -2, 0, 3, 1, 8, 0};
    CaptureComposeInfo info = {0};
    assert(capture_display_compose(s, t, &op, ds, sizeof info, &info) == SP_RESAMPLE);
    assert(capture_budget_used() == 0);
    assert(capture_session_end(s, t, 8) == SP_OK);
    assert(capture_cancel_token_release(t) == SP_OK);

    assert(capture_cancel_token_new(s, 9, 5, &t) == SP_OK);
    m0.generation = 9; m1.generation = 9; op.generation = 9; op.filter = SP_RESAMPLE_NEAREST;
    assert(capture_display_stage_frame(s, t, &m0, left) == SP_OK);
    assert(capture_display_stage_frame(s, t, &m1, right) == SP_OK);
    assert(capture_display_compose(s, t, &op, ds, sizeof info, &info) == SP_OK);
    assert(info.width == 6 && info.height == 2 && info.segment_count == 2 && info.resampled == 1);
    assert(info.color == SP_COLOR_CONVERTED_SRGB && info.evidence == SP_EVIDENCE_UNCHANGED);
    uint8_t text[32] = {0};
    uint64_t n = 0;
    assert(capture_sample_color(s, t, 9, 0, 0, SP_SAMPLE_HEX, 0, text, 4, &n) == SP_CAPACITY && n == 7);
    assert(capture_sample_color(s, t, 9, 0, 0, SP_SAMPLE_HEX, 0, text, sizeof text, &n) == SP_OK && n == 7);
    assert(!memcmp(text, "#12ABEF", 7));
    assert(capture_sample_color(s, t, 9, 4, 0, SP_SAMPLE_RGB, 1, text, sizeof text, &n) == SP_OK && n == 16);
    assert(!memcmp(text, "rgb(203, 85, 71)", 16));
    assert(capture_clipboard_begin_commit(t, 9) == SP_OK);
    assert(capture_clipboard_finish(t, 9, 1) == SP_OK);
    assert(capture_session_end(s, t, 9) == SP_OK);
    assert(capture_cancel_token_release(t) == SP_OK);

    assert(capture_cancel_token_new(s, 10, 5, &t) == SP_OK);
    m0.generation = 10; m0.color = SP_COLOR_ASSUMED_SRGB;
    assert(capture_display_stage_frame(s, t, &m0, left) == SP_OK);
    CaptureComposeOp op_one = {1, 3, sizeof op_one, 1, SP_RESAMPLE_NONE, SP_TIMING_STATIC_ONLY, -2, 0, 2, 1, 10, 0};
    assert(capture_display_compose(s, t, &op_one, ds, sizeof info, &info) == SP_OK);
    assert(info.color == SP_COLOR_ASSUMED_SRGB && info.evidence == SP_EVIDENCE_SINGLE);
    assert(capture_sample_color(s, t, 10, 0, 0, SP_SAMPLE_HEX, 1, text, sizeof text, &n) == SP_COLOR && n == 0);
    assert(capture_session_end(s, t, 10) == SP_OK);
    assert(capture_cancel_token_release(t) == SP_OK);
}

static void pins(CaptureSession *s) {
    CaptureToken *t = NULL;
    assert(capture_cancel_token_new(s, 5, 5, &t) == SP_OK);
    uint8_t raw[8 * 6 * 4];
    for (size_t i = 0; i < sizeof raw; i += 4) {
        raw[i] = 20; raw[i + 1] = 140; raw[i + 2] = 220; raw[i + 3] = 255;
    }
    CaptureInput d = {1, 2, sizeof d, 8, 6, 0, 5, 32, sizeof raw};
    assert(capture_session_ingest_rgba(s, t, &d, raw) == SP_OK);
    CapturePinInfo info = {0}, dup = {0};
    assert(capture_pin_from_ingest(s, t, 5, 120, 80, 0, 1, sizeof info - 1, &info) == SP_VERSION);
    assert(capture_pin_from_ingest(s, t, 5, 120, 80, 0, 1, sizeof info, &info) == SP_OK);
    assert(info.pin_id > 0 && info.source_id > 0 && info.width == 8 && info.height == 6);
    assert(info.origin_x == 120 && info.origin_y == 80 && info.zoom_bp == 10000 && info.opacity == 255);
    assert(capture_session_end(s, t, 5) == SP_OK);
    assert(capture_cancel_token_release(t) == SP_OK);

    assert(capture_pin_duplicate(s, info.pin_id, 144, 56, sizeof dup, &dup) == SP_OK);
    assert(dup.pin_id != info.pin_id && dup.source_id == info.source_id);
    uint32_t pc = 0, sc = 0;
    uint64_t bytes = 0;
    assert(capture_pin_counts(s, &pc, &sc, &bytes) == SP_OK);
    assert(pc == 2 && sc == 1 && bytes == sizeof raw);

    CapturePinViewOp vop = {1, 2, sizeof vop, SP_PIN_SET_ZOOM, 20000, 0, 0, 0, info.pin_id};
    assert(capture_pin_view(s, &vop, sizeof info, &info) == SP_OK);
    assert(info.zoom_bp == 20000 && info.viewport_w == 16 && info.viewport_h == 12);
    vop.command = SP_PIN_OPACITY; vop.u0 = 192;
    assert(capture_pin_view(s, &vop, sizeof info, &info) == SP_OK && info.opacity == 192);
    vop.command = SP_PIN_RESET; vop.u0 = 0;
    assert(capture_pin_view(s, &vop, sizeof info, &info) == SP_OK && info.zoom_bp == 10000 && info.opacity == 255);

    uint8_t copy[sizeof raw] = {0};
    uint64_t n = 0;
    assert(capture_pin_copy_rgba(s, info.pin_id, copy, sizeof copy - 1, &n) == SP_CAPACITY && n == sizeof raw);
    assert(capture_pin_copy_rgba(s, info.pin_id, copy, sizeof copy, &n) == SP_OK && n == sizeof raw);
    assert(!memcmp(copy, raw, sizeof raw));

    assert(capture_cancel_token_new(s, 6, 5, &t) == SP_OK);
    assert(capture_pin_prepare_png(s, t, 6, info.pin_id) == SP_OK);
    uint64_t png_len = 0;
    assert(capture_result_size(s, t, 6, &png_len) == SP_OK && png_len > 32);
    assert(capture_session_end(s, t, 6) == SP_OK);
    assert(capture_cancel_token_release(t) == SP_OK);

    assert(capture_pin_close(s, dup.pin_id) == SP_OK);
    assert(capture_cancel_token_new(s, 7, 5, &t) == SP_OK);
    assert(capture_pin_reedit(s, t, 7, info.pin_id, 1) == SP_OK);
    assert(capture_session_end(s, t, 7) == SP_OK);
    assert(capture_cancel_token_release(t) == SP_OK);
    assert(capture_editor_close(s) == SP_OK);
    assert(capture_pin_counts(s, &pc, &sc, &bytes) == SP_OK && pc == 0 && sc == 0 && bytes == 0);
}

static void editor(CaptureSession *s) {
    CaptureToken *t = NULL;
    assert(capture_cancel_token_new(s, 4, 5, &t) == SP_OK);
    uint8_t raw[8*8*4] = {0};
    CaptureInput d = {1, 1, sizeof d, 8, 8, 0, 4, 32, sizeof raw};
    assert(capture_editor_load(s, t, 4, (const uint8_t *)"relative", 8) == SP_INVALID);
    assert(capture_session_ingest_rgba(s, t, &d, raw) == SP_OK);
    assert(capture_editor_start(s, t, 4, 0) == SP_OK);
    CapturePoint points[] = {{16,16}, {112,112}};
    CaptureEdit edit = {1, 1, sizeof edit, SP_ARROW, SP_APPEND, 0xff1122ff, 16, 0, 3, 0, 2};
    assert(capture_editor_apply(s, t, &edit, points) == SP_STALE);
    edit.generation = 4;
    assert(capture_editor_apply(s, t, &edit, points) == SP_OK);
    edit.count = 0;
    edit.command = SP_UNDO;
    edit.version = 1;
    assert(capture_editor_apply(s, t, &edit, NULL) == SP_OK);
    edit.version++;
    edit.command = SP_REDO;
    assert(capture_editor_apply(s, t, &edit, NULL) == SP_OK);
    CaptureEditorInfo info;
    assert(capture_editor_render(s, t, 4, sizeof info, &info) == SP_OK);
    assert(info.version == 3 && info.layers == 1 && info.rgba_len == sizeof raw);
    uint64_t n = 0;
    assert(capture_editor_layers(s, t, 4, NULL, 0, &n) == SP_CAPACITY && n == 1);
    assert(capture_editor_layers(s, t, 4, raw, 1, &n) == SP_OK && raw[0] == SP_ARROW);
    assert(capture_result_copy_rgba(s, t, 4, raw, sizeof raw, &n) == SP_OK);
    assert(n == sizeof raw && raw[(3*8+3)*4] == 255);
    assert(capture_editor_save(s, t, 4, 3, SP_SHARE, NULL, 0) == SP_INVALID);
    assert(capture_cancel_token_request(t) == SP_OK);
    assert(capture_editor_layers(s, t, 4, raw, 1, &n) == SP_CANCELLED && n == 0);
    assert(capture_session_end(s, t, 4) == SP_OK);
    assert(capture_cancel_token_release(t) == SP_OK);
    assert(capture_editor_close(s) == SP_OK);
}

int main(void) {
    assert(capture_api_version() == 65542);
    CaptureSession *s = NULL;
    assert(capture_session_new(1, 7, 48, &s) == SP_VERSION && !s);
    assert(capture_session_new(1, 0, 47, &s) == SP_VERSION && !s);
    assert(capture_session_new(1, 0, 48, &s) == SP_OK && s);
    CaptureToken *t = NULL;
    assert(capture_cancel_token_new(s, 1, 0, &t) == SP_OK);
    CaptureInput d = {1, 0, sizeof(d), 1, 1, 0, 1, 4, 4};
    uint8_t rgba[] = {90, 100, 0, 128}, copy[4];
    uint64_t size = 88;
    d.reserved = 1;
    assert(capture_session_ingest_rgba(s, t, &d, rgba) == SP_INVALID);
    d.reserved = 0;
    d.len = 3;
    assert(capture_session_ingest_rgba(s, t, &d, rgba) == SP_INVALID);
    d.len = 4;
    assert(capture_session_ingest_rgba(s, t, &d, NULL) == SP_INVALID);
    assert(capture_session_ingest_rgba(s, t, &d, rgba) == SP_OK);
    assert(capture_result_copy_rgba(s, t, 1, NULL, 4, &size) == SP_INVALID && !size);
    assert(capture_result_copy_rgba(s, t, 1, copy, 3, &size) == SP_CAPACITY && size == 4);
    assert(capture_result_copy_rgba(s, t, 1, copy, 4, &size) == SP_OK);
    assert(size == 4 && !memcmp(copy, rgba, 4));
    assert(capture_prepare_png(s, t, 1) == SP_OK);
    assert(capture_result_size(s, t, 2, &size) == SP_STALE && !size);
    assert(capture_result_size(s, t, 1, &size) == SP_OK && size > 32);
    CaptureLease *lease = NULL;
    assert(capture_reserve(size, &lease) == SP_OK);
    uint8_t *bytes = malloc(size);
    assert(bytes);
    assert(capture_result_copy_png(s, t, 1, bytes, size - 1, &size) == SP_CAPACITY);
    assert(capture_result_copy_png(s, t, 1, bytes, size, &size) == SP_OK);
    assert(!memcmp(bytes + 1, "PNG", 3));
    assert(capture_result_copy_png(s, t, 1, bytes, size, &size) == SP_STALE && !size);
    free(bytes);
    assert(capture_release(lease) == SP_OK);
    struct Work work = {s, t};
    pthread_t other;
    assert(capture_cancel_token_retain(t) == SP_OK);
    assert(pthread_create(&other, NULL, cancel, &work) == 0);
    assert(pthread_join(other, NULL) == 0);
    assert(capture_clipboard_begin_commit(t, 1) == SP_CANCELLED);
    assert(capture_session_end(s, t, 1) == SP_OK);
    assert(capture_cancel_token_release(t) == SP_OK);
    assert(capture_cancel_token_new(s, 1, 0, &t) == SP_STALE && !t);
    assert(capture_cancel_token_new(s, 2, 5, &t) == SP_OK);
    d.generation = 2;
    assert(capture_session_ingest_rgba(s, t, &d, rgba) == SP_OK);
    assert(capture_prepare_png(s, t, 2) == SP_OK);
    uint8_t target[512];
    assert(capture_result_copy_png(s, t, 2, target, sizeof target, &size) == SP_OK);
    assert(capture_clipboard_begin_commit(t, 2) == SP_OK);
    assert(capture_session_close(s) == SP_BUSY);
    assert(capture_cancel_token_request(t) == SP_STALE);
    assert(capture_clipboard_finish(t, 2, 0) == SP_CLEARED);
    assert(capture_clipboard_finish(t, 2, 1) == SP_STALE);
    assert(capture_session_end(s, t, 2) == SP_OK);
    assert(capture_cancel_token_release(t) == SP_OK);
    assert(capture_cancel_token_new(s, 3, 4, &t) == SP_STALE && !t);
    editor(s);
    pins(s);
    displays(s);
    scroll_stitch(s);
    assert(capture_session_close(s) == SP_OK);
    assert(capture_session_free(s) == SP_OK);
    assert(capture_budget_used() == 0);
    puts("C ABI, owner, PNG and token checks passed");
}
