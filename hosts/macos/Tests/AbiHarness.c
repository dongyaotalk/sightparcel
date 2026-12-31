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
_Static_assert(sizeof(CapturePinInfo) == 88 && _Alignof(CapturePinInfo) == 8, "pin info");
_Static_assert(offsetof(CapturePinInfo, origin_x) == 24 && offsetof(CapturePinInfo, width) == 56, "pin info fields");
_Static_assert(offsetof(CapturePinInfo, zoom_bp) == 72 && offsetof(CapturePinInfo, assumed_srgb) == 84, "pin info tail");
_Static_assert(sizeof(CapturePinViewOp) == 48 && _Alignof(CapturePinViewOp) == 8, "pin view op");
_Static_assert(offsetof(CapturePinViewOp, i0) == 24 && offsetof(CapturePinViewOp, pin_id) == 40, "pin view op fields");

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
    assert(capture_api_version() == 65538);
    CaptureSession *s = NULL;
    assert(capture_session_new(1, 3, 48, &s) == SP_VERSION && !s);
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
    assert(capture_session_close(s) == SP_OK);
    assert(capture_session_free(s) == SP_OK);
    assert(capture_budget_used() == 0);
    puts("C ABI, owner, PNG and token checks passed");
}
