use crate::*;
use sightparcel_artifact::{encode_png, save_new, Error as ArtifactError};
use sightparcel_core::{Pixels, Rect};
use std::path::Path;

fn artifact_error(error: ArtifactError) -> FfiStatus {
    match error {
        ArtifactError::Core(e) => core_error(e),
        ArtifactError::Io(e) if e.kind() == std::io::ErrorKind::AlreadyExists => EXISTS,
        ArtifactError::Io(_) | ArtifactError::StageChanged => IO,
        ArtifactError::InvalidDestination => INVALID,
        _ => CODEC,
    }
}

/// # Safety
/// Handles, POD and at least len initialized bytes must be live and disjoint.
/// The input is borrowed only until this synchronous copy returns.
#[no_mangle]
pub unsafe extern "C" fn capture_session_ingest_rgba(
    session: *mut CaptureSession,
    token: *const CaptureToken,
    desc: *const CaptureInput,
    src: *const u8,
) -> FfiStatus {
    guard(|| {
        // SAFETY: caller provides live handles and the full descriptor.
        let (s, t, d) = unsafe { (input(session)?, input(token)?, input(desc)?) };
        version(d.abi_major, d.abi_minor, d.struct_size)?;
        if d.reserved != 0 || src.is_null() {
            return Err(INVALID);
        }
        let bounds = Rect::new(0, 0, d.width, d.height).map_err(core_error)?;
        let tight = bounds.rgba_len().map_err(core_error)?;
        let (stride, len) = (length(d.stride)?, length(d.len)?);
        if len > sightparcel_core::CPU_LIMIT || len < tight {
            return Err(INVALID);
        }
        s.action(t, d.generation, |a| {
            if a.pixels.is_some() {
                return Err(STALE);
            }
            // SAFETY: checked byte range and pointer. Caller owns the readable allocation.
            let src = unsafe { std::slice::from_raw_parts(src, len) };
            a.pixels = Some(
                Pixels::from_rgba(&BUDGET, bounds, stride, src, t.op.cancellation())
                    .map_err(core_error)?,
            );
            Ok(())
        })
    })
}

/// # Safety
/// Hold the session and its active token throughout the call.
#[no_mangle]
pub unsafe extern "C" fn capture_prepare_png(
    session: *mut CaptureSession,
    token: *const CaptureToken,
    generation: u64,
) -> FfiStatus {
    guard(|| {
        // SAFETY: both handles are live and independently owned.
        let (s, t) = unsafe { (input(session)?, input(token)?) };
        s.action(t, generation, |a| {
            if a.png.is_some() {
                return Err(STALE);
            }
            a.png = Some(
                encode_png(&mut a.core, &t.op, a.pixels.as_ref().ok_or(STALE)?)
                    .map_err(artifact_error)?,
            );
            Ok(())
        })
    })
}

/// # Safety
/// Supply live handles and one independent writable length slot.
#[no_mangle]
pub unsafe extern "C" fn capture_result_size(
    session: *mut CaptureSession,
    token: *const CaptureToken,
    generation: u64,
    out: *mut u64,
) -> FfiStatus {
    guard(|| {
        // SAFETY: caller keeps both handles and the disjoint output valid.
        let (out, s, t) = unsafe { (initialize(out)?, input(session)?, input(token)?) };
        s.action(t, generation, |a| {
            *out = a.png.as_ref().ok_or(STALE)?.bytes().len() as u64;
            Ok(())
        })
    })
}

unsafe fn copy(bytes: &[u8], dst: *mut u8, capacity: u64, out: &mut u64) -> Call {
    let capacity = length(capacity)?;
    *out = bytes.len() as u64;
    if capacity < bytes.len() {
        return Err(CAPACITY);
    }
    if dst.is_null() {
        return Err(INVALID);
    }
    // SAFETY: caller provides capacity writable non-overlapping bytes. Source
    // lives in the session through this synchronous call.
    unsafe { std::ptr::copy_nonoverlapping(bytes.as_ptr(), dst, bytes.len()) };
    Ok(())
}

/// # Safety
/// Keep handles live, reserve destination storage and provide disjoint writable
/// capacity bytes and a length slot. No references escape the call.
#[no_mangle]
pub unsafe extern "C" fn capture_result_copy_png(
    session: *mut CaptureSession,
    token: *const CaptureToken,
    generation: u64,
    dst: *mut u8,
    capacity: u64,
    out: *mut u64,
) -> FfiStatus {
    guard(|| {
        // SAFETY: caller provides live handles and the out slot.
        let (out, s, t) = unsafe { (initialize(out)?, input(session)?, input(token)?) };
        s.action(t, generation, |a| {
            let bytes = a.png.as_ref().ok_or(STALE)?.bytes();
            // SAFETY: caller provides the disjoint destination described above.
            unsafe { copy(bytes, dst, capacity, out) }?;
            let mut mode = t.mode.lock().map_err(|_| PANIC)?;
            if *mode == Mode::Cancelled {
                return Err(CANCELLED);
            }
            *mode = Mode::ClipboardReady;
            Ok(())
        })
    })
}

/// # Safety
/// Keep handles live. Provide capacity writable bytes and an independent
/// length slot, disjoint from the source and from each other.
#[no_mangle]
pub unsafe extern "C" fn capture_result_copy_rgba(
    session: *mut CaptureSession,
    token: *const CaptureToken,
    generation: u64,
    dst: *mut u8,
    capacity: u64,
    out: *mut u64,
) -> FfiStatus {
    guard(|| {
        // SAFETY: caller provides live handles and the out slot.
        let (out, s, t) = unsafe { (initialize(out)?, input(session)?, input(token)?) };
        s.action(t, generation, |a| {
            let bytes = a.pixels.as_ref().ok_or(STALE)?.bytes();
            // SAFETY: caller provides the disjoint destination described above.
            unsafe { copy(bytes, dst, capacity, out) }
        })
    })
}

/// # Safety
/// Keep handles and the entire UTF-8 path alive until return. Pass only the
/// selected new path inside a controlled local parent with stable ancestors.
#[no_mangle]
pub unsafe extern "C" fn capture_save_png_new(
    session: *mut CaptureSession,
    token: *const CaptureToken,
    generation: u64,
    path: *const u8,
    len: u64,
) -> FfiStatus {
    guard(|| {
        if path.is_null() || !(1..=32768).contains(&len) {
            return Err(INVALID);
        }
        // SAFETY: caller supplies both handles and exactly len readable bytes.
        let (s, t, bytes) = unsafe {
            (
                input(session)?,
                input(token)?,
                std::slice::from_raw_parts(path, len as usize),
            )
        };
        let text = std::str::from_utf8(bytes).map_err(|_| INVALID)?;
        let dest = Path::new(text);
        if !dest.is_absolute()
            || text.contains('\0')
            || text.ends_with('/')
            || text.split('/').any(|c| c == ".." || c == ".")
            || !dest
                .extension()
                .is_some_and(|e| e.eq_ignore_ascii_case("png"))
        {
            return Err(INVALID);
        }
        s.action(t, generation, |a| {
            let png = a.png.as_ref().ok_or(STALE)?;
            {
                let mut mode = t.mode.lock().map_err(|_| PANIC)?;
                if *mode == Mode::Cancelled {
                    return Err(CANCELLED);
                }
                if *mode != Mode::Preparing {
                    return Err(STALE);
                }
                *mode = Mode::File;
            }
            // No token mutex across I/O. The T02 CAS decides publication.
            let result = save_new(&mut a.core, png, dest).map_err(artifact_error);
            *t.mode.lock().map_err(|_| PANIC)? = Mode::Done;
            result
        })
    })
}
