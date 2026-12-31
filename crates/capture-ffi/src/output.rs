use crate::*;
use sightparcel_artifact::{encode_png, save_new, Error as ArtifactError};
use sightparcel_core::{Pixels, Rect};
use std::path::Path;

pub(crate) fn artifact_error(error: ArtifactError) -> FfiStatus {
    match error {
        ArtifactError::Core(e) => core_error(e),
        ArtifactError::Io(e) if e.kind() == std::io::ErrorKind::AlreadyExists => EXISTS,
        ArtifactError::Io(_) | ArtifactError::StageChanged => IO,
        ArtifactError::InvalidDestination => INVALID,
        _ => CODEC,
    }
}

// Compare addresses only. This can reject an overlap or wrap, but cannot
// establish that a caller actually owns the declared number of bytes.
pub(crate) fn disjoint<T>(bytes: *const u8, count: usize, slot: *const T) -> Call {
    let end = bytes.addr().checked_add(count).ok_or(LIMIT)?;
    let slot_end = slot.addr().checked_add(size_of::<T>()).ok_or(LIMIT)?;
    if count != 0 && bytes.addr() < slot_end && slot.addr() < end {
        return Err(INVALID);
    }
    Ok(())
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
        disjoint(src, len, desc)?;
        let row = bounds.width() as usize * 4;
        let span = (bounds.height() as usize - 1)
            .checked_mul(stride)
            .and_then(|n| n.checked_add(row))
            .ok_or(LIMIT)?;
        if len > sightparcel_core::CPU_LIMIT || len < tight || stride < row || span > len {
            return Err(INVALID);
        }
        s.action(t, d.generation, |a| {
            if a.has_selection() || !a.staged_frames.is_empty() {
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
            let pixels = a
                .pixels
                .as_ref()
                .or_else(|| a.composed.as_ref().map(|s| s.pixels()))
                .ok_or(STALE)?;
            a.png = Some(encode_png(&mut a.core, &t.op, pixels).map_err(artifact_error)?);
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

pub(crate) unsafe fn copy(bytes: &[u8], dst: *mut u8, capacity: u64, out: &mut u64) -> Call {
    let capacity = length(capacity)?;
    if capacity < bytes.len() {
        *out = bytes.len() as u64;
        return Err(CAPACITY);
    }
    if dst.is_null() {
        return Err(INVALID);
    }
    disjoint(dst, capacity, out)?;
    *out = bytes.len() as u64;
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
            // A second copy must never re-arm a token while the UI is
            // publishing. Only this owner can leave Preparing for Ready.
            let bytes = a.png.as_ref().ok_or(STALE)?.bytes();
            match *t.mode.lock().map_err(|_| PANIC)? {
                Mode::Preparing => {}
                Mode::Cancelled => return Err(CANCELLED),
                _ => return Err(STALE),
            }
            // SAFETY: caller provides the disjoint destination described above.
            unsafe { copy(bytes, dst, capacity, out) }?;
            let mut mode = t.mode.lock().map_err(|_| PANIC)?;
            if *mode != Mode::Preparing {
                *out = 0;
                return Err(if *mode == Mode::Cancelled {
                    CANCELLED
                } else {
                    STALE
                });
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
            let bytes = a.current_pixels().ok_or(STALE)?.bytes();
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
        // SAFETY: caller supplies live handles and len readable path bytes.
        let (s, t, dest) = unsafe {
            (
                input(session)?,
                input(token)?,
                selected_path(path, len, "png")?,
            )
        };
        s.action(t, generation, |a| {
            let png = a.png.as_ref().ok_or(STALE)?;
            check_output_parent(dest)?;
            t.file(|| save_new(&mut a.core, png, dest).map_err(artifact_error))
        })
    })
}

// A new filename inside a committed directory would invalidate the
// existing artifact just as surely as replacing one of its resources.
// Check the resolved ancestry too, including aliases above a local parent.
// As with the writer, callers must keep the chosen ancestors stable.
pub(crate) fn check_output_parent(dest: &Path) -> Call {
    let parent = dest.parent().ok_or(INVALID)?;
    let resolved = parent.canonicalize().map_err(|_| IO)?;
    if parent.ancestors().chain(resolved.ancestors()).any(|dir| {
        dir.extension()
            .is_some_and(|e| e.eq_ignore_ascii_case("capart"))
    }) {
        return Err(INVALID);
    }
    Ok(())
}

impl CaptureToken {
    pub(crate) fn file(&self, publish: impl FnOnce() -> Call) -> Call {
        {
            let mut mode = self.mode.lock().map_err(|_| PANIC)?;
            if *mode == Mode::Cancelled {
                return Err(CANCELLED);
            }
            if *mode != Mode::Preparing {
                return Err(STALE);
            }
            *mode = Mode::File;
        }
        // No token mutex across I/O. The T02 CAS decides publication.
        let result = publish();
        let mut mode = self.mode.lock().map_err(|_| PANIC)?;
        if *mode == Mode::Cancelled {
            // Cancellation won the core CAS before file publication.
            return Err(CANCELLED);
        }
        *mode = Mode::Done;
        result
    }
}

// SAFETY: caller keeps len bytes readable for the duration of the borrow.
pub(crate) unsafe fn selected_path<'a>(
    path: *const u8,
    len: u64,
    extension: &str,
) -> Call<&'a Path> {
    if path.is_null() || !(1..=32768).contains(&len) {
        return Err(INVALID);
    }
    // SAFETY: non-null and bounded, allocation guaranteed by caller.
    let bytes = unsafe { std::slice::from_raw_parts(path, len as usize) };
    let text = std::str::from_utf8(bytes).map_err(|_| INVALID)?;
    let dest = Path::new(text);
    if !dest.is_absolute()
        || text.contains('\0')
        || text.ends_with('/')
        || text.split('/').any(|c| matches!(c, ".." | "."))
        || !dest
            .extension()
            .is_some_and(|e| e.eq_ignore_ascii_case(extension))
    {
        return Err(INVALID);
    }
    Ok(dest)
}

#[cfg(test)]
#[test]
fn range_checks_need_no_aliased_ffi_call() {
    let slots = [0_u64; 3];
    let bytes = slots.as_ptr().cast::<u8>();
    assert_eq!(disjoint(bytes, 8, &slots[1]), Ok(()));
    assert_eq!(disjoint(bytes, 9, &slots[1]), Err(INVALID));
    assert_eq!(disjoint(bytes, 24, &slots[2]), Err(INVALID));
    assert_eq!(disjoint(bytes, 0, &slots[0]), Ok(()));
}
