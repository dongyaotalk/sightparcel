//! Internal ABI. Safety contracts are shared with include/capture_ffi.h.
#![deny(unsafe_op_in_unsafe_fn)]

mod display;
mod editor;
pub use display::*;
pub use editor::*;
mod output;
mod pin;
mod scroll;
mod session;
pub use output::*;
pub use pin::*;
pub use scroll::*;
pub use session::*;
use sightparcel_core::{Budget, Error, Reservation};
use std::{
    panic::{catch_unwind, AssertUnwindSafe},
    sync::LazyLock,
};

pub type FfiStatus = i32;
pub const OK: FfiStatus = 0;
pub const INVALID: FfiStatus = 1;
pub const VERSION: FfiStatus = 2;
pub const THREAD: FfiStatus = 3;
pub const CLOSED: FfiStatus = 4;
pub const STALE: FfiStatus = 5;
pub const CANCELLED: FfiStatus = 6;
pub const LIMIT: FfiStatus = 7;
pub const CAPACITY: FfiStatus = 8;
pub const EXISTS: FfiStatus = 9;
pub const IO: FfiStatus = 10;
pub const CODEC: FfiStatus = 11;
pub const PANIC: FfiStatus = 12;
pub const BUSY: FfiStatus = 13;
pub const CLEARED: FfiStatus = 14;
pub const COLOR: FfiStatus = 15;
pub const RESAMPLE: FfiStatus = 16;
pub const TIMING: FfiStatus = 17;
pub const STITCH_NO_OVERLAP: FfiStatus = 18;
pub const STITCH_AMBIGUOUS: FfiStatus = 19;
pub const STITCH_REVERSE: FfiStatus = 20;
pub const STITCH_LOW_CONFIDENCE: FfiStatus = 21;
pub const STITCH_FLAT: FfiStatus = 22;

type Call<T = ()> = Result<T, FfiStatus>;
static BUDGET: LazyLock<Budget> = LazyLock::new(Budget::default);

#[repr(C)]
#[derive(Clone, Copy)]
pub struct CaptureInput {
    pub abi_major: u32,
    pub abi_minor: u32,
    pub struct_size: u32,
    pub width: u32,
    pub height: u32,
    pub reserved: u32,
    pub generation: u64,
    pub stride: u64,
    pub len: u64,
}

#[no_mangle]
pub extern "C" fn capture_api_version() -> u32 {
    (1 << 16) | 6
}

fn version(major: u32, minor: u32, size: u32) -> Call {
    if major != 1 || minor > 6 || size as usize != size_of::<CaptureInput>() {
        // ABI 1.6 extends inline editing; earlier minors remain accepted.
        Err(VERSION)
    } else {
        Ok(())
    }
}

fn guard(f: impl FnOnce() -> Call) -> FfiStatus {
    match catch_unwind(AssertUnwindSafe(f)) {
        Ok(Ok(())) => OK,
        Ok(Err(code)) => code,
        Err(_) => PANIC,
    }
}

fn core_error(e: Error) -> FfiStatus {
    match e {
        Error::Cancelled => CANCELLED,
        Error::InvalidPhase | Error::Stale => STALE,
        Error::Overflow | Error::CanvasLimit | Error::BudgetExceeded | Error::AllocationFailed => {
            LIMIT
        }
        _ => INVALID,
    }
}

fn length(n: u64) -> Call<usize> {
    usize::try_from(n)
        .ok()
        .filter(|&v| v <= isize::MAX as usize)
        .ok_or(LIMIT)
}

// SAFETY contract for the two helpers below: the caller guarantees the actual
// allocation, its alignment, exclusivity for writes and the borrow duration.
unsafe fn input<'a, T>(ptr: *const T) -> Call<&'a T> {
    if ptr.is_null() || !ptr.is_aligned() {
        return Err(INVALID);
    }
    // SAFETY: checked non-null and alignment, remaining conditions above.
    Ok(unsafe { &*ptr })
}
unsafe fn initialize<'a, T: Default>(ptr: *mut T) -> Call<&'a mut T> {
    if ptr.is_null() || !ptr.is_aligned() {
        return Err(INVALID);
    }
    // SAFETY: one writable POD slot. Initialize before making a reference.
    unsafe {
        ptr.write(T::default());
        Ok(&mut *ptr)
    }
}

/// # Safety
/// Provide one exclusive output slot. Release the returned lease once.
#[no_mangle]
pub unsafe extern "C" fn capture_reserve(bytes: u64, out: *mut *mut Reservation) -> FfiStatus {
    guard(|| {
        // SAFETY: caller provides the output slot for this call.
        let out = unsafe { initialize(out) }?;
        *out = Box::into_raw(Box::new(
            BUDGET.reserve(length(bytes)?).map_err(core_error)?,
        ));
        Ok(())
    })
}

/// # Safety
/// Consume exactly one live lease after the native storage is gone.
#[no_mangle]
pub unsafe extern "C" fn capture_release(lease: *mut Reservation) -> FfiStatus {
    guard(|| {
        if lease.is_null() || !lease.is_aligned() {
            return Err(INVALID);
        }
        // SAFETY: ownership of the allocation from capture_reserve returns here.
        drop(unsafe { Box::from_raw(lease) });
        Ok(())
    })
}

#[no_mangle]
pub extern "C" fn capture_budget_used() -> u64 {
    catch_unwind(|| BUDGET.used() as u64).unwrap_or(u64::MAX)
}
