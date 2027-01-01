use crate::*;
use sightparcel_artifact::{ConversionConfidence, EncodedPng};
use sightparcel_core::{
    display::{Color, Frame, Selection},
    Cancellation, Capture, Operation, PinBoard, PinSourceId, Pixels, Session,
};
use std::collections::BTreeMap;
use std::sync::{Arc, Mutex, TryLockError};
use std::thread::{self, ThreadId};

pub struct CaptureSession {
    owner: ThreadId,
    state: Mutex<State>,
}

pub(crate) struct State {
    pub(crate) generation: u64,
    pub(crate) epoch: u64,
    pub(crate) active: Option<Action>,
    pub(crate) document: Option<editor::Document>,
    pub(crate) scroll: Option<scroll::ScrollState>,
    pub(crate) pins: PinBoard,
    pub(crate) pin_confidence: BTreeMap<PinSourceId, ConversionConfidence>,
    pub(crate) closed: bool,
}

impl Default for State {
    fn default() -> Self {
        Self {
            generation: 0,
            epoch: 0,
            active: None,
            document: None,
            scroll: None,
            pins: PinBoard::new(BUDGET.clone()),
            pin_confidence: BTreeMap::new(),
            closed: false,
        }
    }
}

pub(crate) struct Action {
    pub core: Session,
    pub display_core: Session,
    pub display_cap: Capture,
    pub token: Arc<CaptureToken>,
    pub pixels: Option<Pixels>,
    pub staged_frames: Vec<Frame>,
    pub composed: Option<Selection>,
    pub scroll_meta: Option<sightparcel_artifact::ScrollMetadata>,
    pub color: Option<Color>,
    pub png: Option<EncodedPng>,
    pub preview: Option<u64>,
}

impl Action {
    pub(crate) fn current_pixels(&self) -> Option<&Pixels> {
        self.pixels
            .as_ref()
            .or_else(|| self.composed.as_ref().map(Selection::pixels))
    }

    pub(crate) fn take_pixels(&mut self) -> Option<Pixels> {
        self.pixels
            .take()
            .or_else(|| self.composed.take().map(Selection::into_pixels))
    }

    pub(crate) fn has_selection(&self) -> bool {
        self.pixels.is_some() || self.composed.is_some()
    }
}

#[derive(PartialEq, Eq)]
pub(crate) enum Mode {
    Preparing,
    File,
    ClipboardReady,
    Publishing,
    Done,
    Cancelled,
}

pub struct CaptureToken {
    pub(crate) op: Operation,
    pub(crate) display_cancel: Cancellation,
    generation: u64,
    // Never hold this lock over encoding, I/O, UI calls or a session lock.
    pub(crate) mode: Mutex<Mode>,
}

impl CaptureToken {
    pub(crate) fn pending(&self) -> Call {
        self.op.cancellation().check().map_err(core_error)?;
        match *self.mode.lock().map_err(|_| PANIC)? {
            Mode::Preparing | Mode::ClipboardReady => Ok(()),
            Mode::Cancelled => Err(CANCELLED),
            _ => Err(STALE),
        }
    }

    fn retire(&self) -> Call {
        let mut mode = self.mode.lock().map_err(|_| PANIC)?;
        if *mode == Mode::Publishing {
            return Err(BUSY);
        }
        if *mode != Mode::Done {
            self.display_cancel.cancel();
            self.op.cancellation().cancel();
            *mode = Mode::Cancelled;
        }
        Ok(())
    }
}

impl CaptureSession {
    fn on_owner(&self, f: impl FnOnce(&mut State) -> Call) -> Call {
        if self.owner != thread::current().id() {
            return Err(THREAD);
        }
        let mut state = self.state.try_lock().map_err(|e| match e {
            TryLockError::Poisoned(_) => PANIC,
            TryLockError::WouldBlock => BUSY,
        })?;
        if state.closed {
            return Err(CLOSED);
        }
        f(&mut state)
    }

    pub(crate) fn action(
        &self,
        t: &CaptureToken,
        generation: u64,
        f: impl FnOnce(&mut Action) -> Call,
    ) -> Call {
        self.editing(t, generation, |a, _| f(a))
    }

    pub(crate) fn editing(
        &self,
        t: &CaptureToken,
        generation: u64,
        f: impl FnOnce(&mut Action, &mut Option<editor::Document>) -> Call,
    ) -> Call {
        self.on_owner(|s| {
            let a = s.active.as_mut().ok_or(STALE)?;
            if generation != s.generation || !std::ptr::eq(t, Arc::as_ptr(&a.token)) {
                return Err(STALE);
            }
            t.pending()?;
            f(a, &mut s.document)
        })
    }

    pub(crate) fn scrolling(
        &self,
        t: &CaptureToken,
        generation: u64,
        f: impl FnOnce(&mut Action, &mut Option<scroll::ScrollState>) -> Call,
    ) -> Call {
        self.on_owner(|s| {
            let a = s.active.as_mut().ok_or(STALE)?;
            if generation != s.generation || !std::ptr::eq(t, Arc::as_ptr(&a.token)) {
                return Err(STALE);
            }
            t.pending()?;
            f(a, &mut s.scroll)
        })
    }

    pub(crate) fn owner_state(&self, f: impl FnOnce(&mut State) -> Call) -> Call {
        self.on_owner(f)
    }

    pub(crate) fn discard_document(&self) -> Call {
        self.on_owner(|s| {
            if s.active.is_some() {
                return Err(BUSY);
            }
            s.document = None;
            Ok(())
        })
    }
}

/// # Safety
/// Supply one distinct writable handle slot and free it on the creating thread.
#[no_mangle]
pub unsafe extern "C" fn capture_session_new(
    major: u32,
    minor: u32,
    size: u32,
    out: *mut *mut CaptureSession,
) -> FfiStatus {
    guard(|| {
        // SAFETY: caller grants exclusive output access.
        let out = unsafe { initialize(out) }?;
        version(major, minor, size)?;
        *out = Box::into_raw(Box::new(CaptureSession {
            owner: thread::current().id(),
            state: Mutex::default(),
        }));
        Ok(())
    })
}

/// # Safety
/// Use a live session and an exclusive, disjoint token slot.
#[no_mangle]
pub unsafe extern "C" fn capture_cancel_token_new(
    session: *mut CaptureSession,
    generation: u64,
    epoch: u64,
    out: *mut *const CaptureToken,
) -> FfiStatus {
    guard(|| {
        // SAFETY: caller retains the handle throughout and owns the out slot.
        let (out, session) = unsafe { (initialize(out)?, input(session)?) };
        session.on_owner(|s| {
            if generation <= s.generation || epoch < s.epoch {
                return Err(STALE);
            }
            if s.active.is_some() {
                return Err(BUSY);
            }
            if epoch != s.epoch {
                s.scroll = None;
            }
            // One T02 output per ticket. Host generation and epoch survive ticket disposal.
            let mut core = Session::default();
            let cap = core.acquire().map_err(core_error)?;
            core.acquired(&cap).map_err(core_error)?;
            let op = core.prepare(&cap).map_err(core_error)?;
            let mut display_core = Session::default();
            let display_cap = display_core.acquire().map_err(core_error)?;
            let display_cancel = display_cap.cancellation().clone();
            let token = Arc::new(CaptureToken {
                op,
                display_cancel,
                generation,
                mode: Mutex::new(Mode::Preparing),
            });
            s.generation = generation;
            s.epoch = epoch;
            s.active = Some(Action {
                core,
                display_core,
                display_cap,
                token: token.clone(),
                pixels: None,
                staged_frames: Vec::new(),
                composed: None,
                scroll_meta: None,
                color: None,
                png: None,
                preview: None,
            });
            *out = Arc::into_raw(token);
            Ok(())
        })
    })
}

/// # Safety
/// Both handles must be live. The UI must finish any clipboard commit first.
#[no_mangle]
pub unsafe extern "C" fn capture_session_end(
    session: *mut CaptureSession,
    token: *const CaptureToken,
    generation: u64,
) -> FfiStatus {
    guard(|| {
        // SAFETY: handles live until return.
        let (session, t) = unsafe { (input(session)?, input(token)?) };
        session.on_owner(|s| {
            let a = s.active.as_ref().ok_or(STALE)?;
            if s.generation != generation || !std::ptr::eq(t, Arc::as_ptr(&a.token)) {
                return Err(STALE);
            }
            let cancelled = *t.mode.lock().map_err(|_| PANIC)? == Mode::Cancelled;
            t.retire()?;
            if s.scroll
                .as_ref()
                .is_some_and(|batch| batch.stitcher_open || cancelled)
            {
                s.scroll = None;
            }
            s.active = None;
            Ok(())
        })
    })
}

/// # Safety
/// Use a live handle on the owner, after stopping submissions.
#[no_mangle]
pub unsafe extern "C" fn capture_session_close(session: *mut CaptureSession) -> FfiStatus {
    guard(|| {
        // SAFETY: caller keeps the session alive through the call.
        unsafe { input(session) }?.on_owner(|s| {
            if let Some(a) = &s.active {
                a.token.retire()?;
            }
            s.active = None;
            s.document = None;
            s.scroll = None;
            s.pins.clear();
            s.pin_confidence.clear();
            s.closed = true;
            Ok(())
        })
    })
}

/// # Safety
/// On the owner after close or panic, return exclusive ownership once.
/// No other calls may overlap this one.
#[no_mangle]
pub unsafe extern "C" fn capture_session_free(session: *mut CaptureSession) -> FfiStatus {
    guard(|| {
        // SAFETY: caller has drained calls on the live handle.
        let s = unsafe { input(session) }?;
        if s.owner != thread::current().id() {
            return Err(THREAD);
        }
        if let Ok(state) = s.state.lock() {
            if !state.closed {
                return Err(BUSY);
            }
        }
        // SAFETY: the Box from capture_session_new is returned exactly once.
        drop(unsafe { Box::from_raw(session) });
        Ok(())
    })
}

/// # Safety
/// Keep an existing reference alive until the increment completes.
#[no_mangle]
pub unsafe extern "C" fn capture_cancel_token_retain(token: *const CaptureToken) -> FfiStatus {
    guard(|| {
        if token.is_null() || !token.is_aligned() {
            return Err(INVALID);
        }
        // SAFETY: a strong reference to this Arc::into_raw allocation is held.
        unsafe { Arc::increment_strong_count(token) };
        Ok(())
    })
}

/// # Safety
/// Consume one owned reference after draining calls through it.
#[no_mangle]
pub unsafe extern "C" fn capture_cancel_token_release(token: *const CaptureToken) -> FfiStatus {
    guard(|| {
        if token.is_null() || !token.is_aligned() {
            return Err(INVALID);
        }
        // SAFETY: one reference from new or retain is relinquished.
        unsafe { Arc::decrement_strong_count(token) };
        Ok(())
    })
}

/// # Safety
/// Hold a strong token reference for this call. No session access is needed.
#[no_mangle]
pub unsafe extern "C" fn capture_cancel_token_request(token: *const CaptureToken) -> FfiStatus {
    guard(|| {
        // SAFETY: caller holds a reference to this token.
        let t = unsafe { input(token) }?;
        let mut mode = t.mode.lock().map_err(|_| PANIC)?;
        if matches!(*mode, Mode::Publishing | Mode::Done) || !t.op.cancellation().cancel() {
            return Err(STALE);
        }
        t.display_cancel.cancel();
        *mode = Mode::Cancelled;
        Ok(())
    })
}

/// # Safety
/// Keep a reference through finish. All pasteboard data must be ready.
#[no_mangle]
pub unsafe extern "C" fn capture_clipboard_begin_commit(
    token: *const CaptureToken,
    generation: u64,
) -> FfiStatus {
    guard(|| {
        // SAFETY: the UI owns a live token reference.
        let t = unsafe { input(token) }?;
        if generation != t.generation {
            return Err(STALE);
        }
        let mut mode = t.mode.lock().map_err(|_| PANIC)?;
        t.op.cancellation().check().map_err(core_error)?;
        if *mode != Mode::ClipboardReady {
            return Err(STALE);
        }
        *mode = Mode::Publishing;
        Ok(())
    })
}

/// # Safety
/// Use the same live token and generation immediately after the write attempt.
#[no_mangle]
pub unsafe extern "C" fn capture_clipboard_finish(
    token: *const CaptureToken,
    generation: u64,
    written: u32,
) -> FfiStatus {
    guard(|| {
        // SAFETY: the caller holds the same token until finish returns.
        let t = unsafe { input(token) }?;
        if written > 1 {
            return Err(INVALID);
        }
        let mut mode = t.mode.lock().map_err(|_| PANIC)?;
        if generation != t.generation || *mode != Mode::Publishing {
            return Err(STALE);
        }
        *mode = Mode::Done;
        if written == 1 {
            Ok(())
        } else {
            Err(CLEARED)
        }
    })
}

#[cfg(test)]
#[test]
fn panic_poisons_only_the_current_session() {
    let s = CaptureSession {
        owner: thread::current().id(),
        state: Mutex::default(),
    };
    assert_eq!(guard(|| s.on_owner(|_| panic!("injected"))), PANIC);
    assert_eq!(guard(|| s.on_owner(|_| Ok(()))), PANIC);
}
