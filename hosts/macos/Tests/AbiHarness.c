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

int main(void) {
    assert(capture_api_version() == 65536);
    CaptureSession *s = NULL;
    assert(capture_session_new(1, 1, 48, &s) == SP_VERSION && !s);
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
    assert(capture_session_close(s) == SP_OK);
    assert(capture_session_free(s) == SP_OK);
    assert(capture_budget_used() == 0);
    puts("C ABI, owner, PNG and token checks passed");
}
