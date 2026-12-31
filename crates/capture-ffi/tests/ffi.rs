use sightparcel_ffi::*;
use std::{fs, ptr, thread};

const SIZE: u32 = size_of::<CaptureInput>() as u32;

fn owner() -> *mut CaptureSession {
    let mut s = ptr::null_mut();
    // SAFETY: one writable slot, the calling thread owns the returned handle.
    assert_eq!(unsafe { capture_session_new(1, 0, SIZE, &mut s) }, OK);
    s
}

fn start(s: *mut CaptureSession, n: u64) -> *const CaptureToken {
    let mut t = ptr::null();
    // SAFETY: tests call on the owner with live session and independent slot.
    assert_eq!(unsafe { capture_cancel_token_new(s, n, 2, &mut t) }, OK);
    t
}

fn descriptor(generation: u64) -> CaptureInput {
    CaptureInput {
        abi_major: 1,
        abi_minor: 0,
        struct_size: SIZE,
        width: 1,
        height: 2,
        reserved: 0,
        generation,
        stride: 5,
        len: 9,
    }
}

#[test]
fn layout_bad_version_null_and_wrong_thread() {
    assert_eq!(
        (SIZE, align_of::<CaptureInput>(), capture_api_version()),
        (48, 8, 65539)
    );
    let mut out = ptr::dangling_mut();
    // SAFETY: bad values are scalars or null. Handles stay live until thread join.
    unsafe {
        assert_eq!(capture_session_new(2, 0, SIZE, &mut out), VERSION);
        assert!(out.is_null());
        assert_eq!(capture_session_new(1, 0, SIZE - 1, &mut out), VERSION);
        assert_eq!(capture_session_new(1, 0, SIZE, ptr::null_mut()), INVALID);
        let s = owner();
        let address = s as usize;
        assert_eq!(
            thread::spawn(move || capture_session_close(address as *mut CaptureSession))
                .join()
                .unwrap(),
            THREAD
        );
        assert_eq!(capture_session_free(s), BUSY);
        assert_eq!(capture_session_close(s), OK);
        assert_eq!(capture_session_close(s), CLOSED);
        assert_eq!(capture_session_free(s), OK);
        assert_eq!(capture_cancel_token_retain(ptr::null()), INVALID);
        let mut lease = ptr::null_mut();
        assert_eq!(capture_reserve(u64::MAX, &mut lease), LIMIT);
        assert!(lease.is_null());
    }
}

#[test]
fn checked_copy_clipboard_and_new_generation() {
    let s = owner();
    let t = start(s, 1);
    let mut d = descriptor(1);
    let mut bytes = [1, 2, 3, 0, 55, 4, 5, 6, 255];
    let mut n = 99;
    // SAFETY: all buffers are disjoint, capacities are real. Invalid descriptors
    // have short lengths or a rejected stride. Each handle is released once.
    unsafe {
        assert_eq!(capture_result_size(s, t, 1, &mut n), STALE);
        assert_eq!(n, 0);
        d.len = 7;
        assert_eq!(
            capture_session_ingest_rgba(s, t, &d, bytes.as_ptr()),
            INVALID
        );
        d.len = 9;
        d.stride = u64::MAX;
        assert_eq!(capture_session_ingest_rgba(s, t, &d, bytes.as_ptr()), LIMIT);
        d.stride = 5;
        assert_eq!(capture_session_ingest_rgba(s, t, &d, bytes.as_ptr()), OK);
        bytes.fill(0);
        let mut rgba = [0; 8];
        assert_eq!(
            capture_result_copy_rgba(s, t, 1, rgba.as_mut_ptr(), 8, &mut n),
            OK
        );
        assert_eq!(rgba, [0, 0, 0, 0, 4, 5, 6, 255]);
        assert_eq!(capture_prepare_png(s, t, 2), STALE);
        assert_eq!(capture_prepare_png(s, t, 1), OK);
        assert_eq!(capture_result_size(s, t, 1, &mut n), OK);
        let mut png = vec![0; n as usize];
        let len = n;
        assert_eq!(
            capture_result_copy_png(s, t, 1, png.as_mut_ptr(), len - 1, &mut n),
            CAPACITY
        );
        assert_eq!(n, len);
        assert_eq!(capture_clipboard_begin_commit(t, 1), STALE);
        assert_eq!(
            capture_result_copy_png(s, t, 1, png.as_mut_ptr(), len, &mut n),
            OK
        );
        assert_eq!(&png[..8], b"\x89PNG\r\n\x1a\n");
        assert_eq!(capture_clipboard_begin_commit(t, 2), STALE);
        assert_eq!(capture_clipboard_begin_commit(t, 1), OK);
        assert_eq!(capture_session_close(s), BUSY);
        assert_eq!(capture_cancel_token_request(t), STALE);
        assert_eq!(capture_clipboard_finish(t, 1, 0), CLEARED);
        assert_eq!(capture_clipboard_finish(t, 1, 1), STALE);
        assert_eq!(capture_session_end(s, t, 1), OK);
        let mut bad = ptr::null();
        assert_eq!(capture_cancel_token_new(s, 1, 2, &mut bad), STALE);
        assert_eq!(capture_cancel_token_new(s, 2, 1, &mut bad), STALE);
        let other = start(s, 2);
        assert_eq!(capture_prepare_png(s, t, 2), STALE);
        assert_eq!(capture_cancel_token_release(t), OK);
        assert_eq!(capture_session_close(s), OK);
        assert_eq!(capture_session_free(s), OK);
        assert_eq!(capture_cancel_token_request(other), STALE);
        assert_eq!(capture_cancel_token_release(other), OK);
    }
}

#[test]
fn token_is_independent_and_revokes_only_its_operation() {
    let s = owner();
    let t = start(s, 1);
    // SAFETY: an extra reference lives on the cancellation thread until released.
    unsafe {
        assert_eq!(capture_cancel_token_retain(t), OK);
        let address = t as usize;
        thread::spawn(move || {
            let token = address as *const CaptureToken;
            assert_eq!(capture_cancel_token_request(token), OK);
            assert_eq!(capture_cancel_token_release(token), OK);
        })
        .join()
        .unwrap();
        assert_eq!(capture_prepare_png(s, t, 1), CANCELLED);
        assert_eq!(capture_clipboard_begin_commit(t, 1), CANCELLED);
        assert_eq!(capture_session_end(s, t, 1), OK);
        assert_eq!(capture_session_close(s), OK);
        assert_eq!(capture_session_free(s), OK);
        assert_eq!(capture_cancel_token_release(t), OK);
    }
}

#[test]
fn explicit_path_is_checked_and_never_replaced() {
    let s = owner();
    let path = std::env::temp_dir().join(format!("sp-ffi-{}.png", std::process::id()));
    let name = path.to_str().unwrap().as_bytes();
    let bytes = [255; 9];
    // SAFETY: all inputs live through synchronous calls. The target is created
    // exclusively and removed only after a successful first publication.
    unsafe {
        for generation in 1..=2 {
            let t = start(s, generation);
            assert_eq!(
                capture_session_ingest_rgba(s, t, &descriptor(generation), bytes.as_ptr()),
                OK
            );
            assert_eq!(capture_prepare_png(s, t, generation), OK);
            for invalid in [
                b"test.png".as_slice(),
                b"/tmp/../x.png",
                b"/x\0.png",
                b"/\xff.png",
            ] {
                assert_eq!(
                    capture_save_png_new(s, t, generation, invalid.as_ptr(), invalid.len() as u64),
                    INVALID
                );
            }
            assert_eq!(
                capture_save_png_new(s, t, generation, name.as_ptr(), name.len() as u64),
                if generation == 1 { OK } else { EXISTS }
            );
            assert_eq!(capture_clipboard_begin_commit(t, generation), STALE);
            assert_eq!(capture_session_end(s, t, generation), OK);
            assert_eq!(capture_cancel_token_release(t), OK);
            if generation == 1 {
                fs::write(&path, b"sentinel").unwrap();
            }
        }
        assert_eq!(fs::read(&path).unwrap(), b"sentinel");
        fs::remove_file(path).unwrap();
        assert_eq!(capture_session_close(s), OK);
        assert_eq!(capture_session_free(s), OK);
    }
}

#[test]
fn descriptor_bounds_and_transfer_are_checked_before_copy() {
    let s = owner();
    let t = start(s, 1);
    let d = descriptor(1);
    let rgba = [255; 9];
    let mut n = 71;
    // SAFETY: all non-null pointers are backed by live, separate allocations.
    // Malformed scalar lengths are rejected before any slice is formed.
    unsafe {
        for (bad, code) in [
            (CaptureInput { abi_minor: 4, ..d }, VERSION),
            (
                CaptureInput {
                    struct_size: 0,
                    ..d
                },
                VERSION,
            ),
            (CaptureInput { reserved: 1, ..d }, INVALID),
            (CaptureInput { stride: 3, ..d }, INVALID),
            (CaptureInput { stride: 6, ..d }, INVALID),
            (CaptureInput { len: u64::MAX, ..d }, LIMIT),
        ] {
            assert_eq!(capture_session_ingest_rgba(s, t, &bad, rgba.as_ptr()), code);
        }
        assert_eq!(capture_session_ingest_rgba(s, t, &d, rgba.as_ptr()), OK);
        assert_eq!(
            capture_result_copy_rgba(s, t, 1, ptr::null_mut(), 8, &mut n),
            INVALID
        );
        assert_eq!(n, 0);
        let mut dst = [77; 8];
        assert_eq!(
            capture_result_copy_rgba(s, t, 1, dst.as_mut_ptr(), 7, &mut n),
            CAPACITY
        );
        assert_eq!((n, dst), (8, [77; 8]));
        assert_eq!(
            capture_result_copy_rgba(s, t, 1, dst.as_mut_ptr(), u64::MAX, &mut n),
            LIMIT
        );
        assert_eq!((n, dst), (0, [77; 8]));
        assert_eq!(capture_session_close(s), OK);
        assert_eq!(capture_session_free(s), OK);
        assert_eq!(capture_cancel_token_release(t), OK);
    }
}

#[test]
fn cancel_and_publish_have_only_one_winner() {
    use std::sync::{Arc, Barrier};
    let s = owner();
    // SAFETY: every spawned thread gets its own retained reference and is
    // joined before the owner ends the operation. All buffers are local.
    unsafe {
        for id in 1..=32 {
            let t = start(s, id);
            assert_eq!(
                capture_session_ingest_rgba(s, t, &descriptor(id), [255; 9].as_ptr()),
                OK
            );
            assert_eq!(capture_prepare_png(s, t, id), OK);
            let mut n = 0;
            let mut png = [0; 512];
            assert_eq!(
                capture_result_copy_png(s, t, id, png.as_mut_ptr(), 512, &mut n),
                OK
            );
            assert_eq!(
                capture_result_copy_png(s, t, id, png.as_mut_ptr(), 512, &mut n),
                STALE
            );
            assert_eq!(n, 0);
            let gate = Arc::new(Barrier::new(2));
            let other = Arc::clone(&gate);
            assert_eq!(capture_cancel_token_retain(t), OK);
            let address = t as usize;
            let cancel = thread::spawn(move || {
                let token = address as *const CaptureToken;
                other.wait();
                let result = capture_cancel_token_request(token);
                assert_eq!(capture_cancel_token_release(token), OK);
                result
            });
            gate.wait();
            let begin = capture_clipboard_begin_commit(t, id);
            match (begin, cancel.join().unwrap()) {
                (OK, STALE) => {
                    assert_eq!(capture_session_end(s, t, id), BUSY);
                    assert_eq!(capture_clipboard_finish(t, id, 2), INVALID);
                    assert_eq!(capture_clipboard_finish(t, id, 1), OK);
                    assert_eq!(capture_clipboard_begin_commit(t, id), STALE);
                }
                (CANCELLED, OK) => assert_eq!(capture_clipboard_finish(t, id, 1), STALE),
                pair => panic!("invalid arbitration {pair:?}"),
            }
            assert_eq!(capture_session_end(s, t, id), OK);
            assert_eq!(capture_cancel_token_release(t), OK);
        }
        assert_eq!(capture_session_close(s), OK);
        assert_eq!(capture_session_free(s), OK);
    }
}
