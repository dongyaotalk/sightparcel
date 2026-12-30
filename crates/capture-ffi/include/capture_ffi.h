#ifndef SIGHTPARCEL_CAPTURE_FFI_H
#define SIGHTPARCEL_CAPTURE_FFI_H
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

#define CAPTURE_MAJOR 1u
#define CAPTURE_MINOR 0u
typedef int32_t FfiStatus;
enum {
    SP_OK = 0, SP_INVALID = 1, SP_VERSION = 2, SP_THREAD = 3, SP_CLOSED = 4,
    SP_STALE = 5, SP_CANCELLED = 6, SP_LIMIT = 7, SP_CAPACITY = 8,
    SP_EXISTS = 9, SP_IO = 10, SP_CODEC = 11, SP_PANIC = 12, SP_BUSY = 13,
    SP_CLEARED = 14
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
   No NUL or traversal. No replacement. One successful PNG copy arms the
   clipboard exactly once. A capacity probe does not arm the token. */
FfiStatus capture_save_png_new(CaptureSession *, const CaptureToken *, uint64_t generation,
                               const uint8_t *path, uint64_t len);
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
