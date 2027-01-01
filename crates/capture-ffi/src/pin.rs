//! Owner-thread FFI bindings for shared pin selections, independent view state
//! and deduplicated CPU quotas (internal ABI 1.2).

use crate::{editor::Document, output, *};
use sightparcel_artifact::{encode_png, ConversionConfidence};
use sightparcel_core::{estimate_work, Pin, PinBoard, PinId, PinSourceId};
use std::collections::HashSet;
use std::sync::Arc;

pub const PIN_VISIBLE: u32 = 1;
pub const PIN_OPACITY: u32 = 2;
pub const PIN_STEP_ZOOM: u32 = 3;
pub const PIN_SET_ZOOM: u32 = 4;
pub const PIN_MOVE: u32 = 5;
pub const PIN_PAN: u32 = 6;
pub const PIN_VIEWPORT: u32 = 7;
pub const PIN_RESIZE_FIT: u32 = 8;
pub const PIN_RESET: u32 = 9;

#[repr(C)]
#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub struct CapturePinInfo {
    pub pin_id: u64,
    pub source_id: u64,
    pub rgba_len: u64,
    pub origin_x: i64,
    pub origin_y: i64,
    pub pan_x: i64,
    pub pan_y: i64,
    pub width: u32,
    pub height: u32,
    pub viewport_w: u32,
    pub viewport_h: u32,
    pub zoom_bp: u32,
    pub opacity: u32,
    pub visible: u32,
    pub assumed_srgb: u32,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub struct CapturePinViewOp {
    pub abi_major: u32,
    pub abi_minor: u32,
    pub struct_size: u32,
    pub command: u32,
    pub u0: u32,
    pub u1: u32,
    pub i0: i64,
    pub i1: i64,
    pub pin_id: u64,
}

fn find_pin_id(board: &PinBoard, raw: u64) -> Call<PinId> {
    if raw == 0 {
        return Err(INVALID);
    }
    board.ids().find(|id| id.get() == raw).ok_or(STALE)
}

fn fill_info(pin: &Pin, confidence: ConversionConfidence) -> CapturePinInfo {
    let view = pin.view();
    let display = pin.display_pixels();
    CapturePinInfo {
        pin_id: pin.id().get(),
        source_id: pin.source_handle().id().get(),
        rgba_len: display.bytes().len() as u64,
        origin_x: view.origin().0,
        origin_y: view.origin().1,
        pan_x: view.pan().0,
        pan_y: view.pan().1,
        width: display.bounds().width(),
        height: display.bounds().height(),
        viewport_w: view.viewport().0,
        viewport_h: view.viewport().1,
        zoom_bp: view.zoom_bp(),
        opacity: u32::from(view.opacity()),
        visible: u32::from(view.visible()),
        assumed_srgb: u32::from(confidence == ConversionConfidence::AssumedSrgb),
    }
}

fn prune_confidence(
    pins: &PinBoard,
    map: &mut std::collections::BTreeMap<PinSourceId, ConversionConfidence>,
) {
    let live: HashSet<PinSourceId> = pins
        .ids()
        .filter_map(|id| pins.get(id).map(|p| p.source_handle().id()))
        .collect();
    map.retain(|k, _| live.contains(k));
}

fn check_info_size(info_size: u32) -> Call {
    if info_size as usize != size_of::<CapturePinInfo>() {
        Err(VERSION)
    } else {
        Ok(())
    }
}

fn parse_fit(initial_fit_bp: u32) -> Option<u32> {
    if initial_fit_bp == 0 {
        None
    } else {
        Some(initial_fit_bp)
    }
}

/// # Safety
/// Hold live owner session, token and an exclusive writable CapturePinInfo slot.
#[no_mangle]
pub unsafe extern "C" fn capture_pin_from_ingest(
    session: *mut CaptureSession,
    token: *const CaptureToken,
    generation: u64,
    origin_x: i64,
    origin_y: i64,
    initial_fit_bp: u32,
    assumed_srgb: u32,
    info_size: u32,
    out: *mut CapturePinInfo,
) -> FfiStatus {
    guard(|| {
        // SAFETY: caller provides live handles and an exclusive output slot.
        let (out, s, t) = unsafe { (initialize(out)?, input(session)?, input(token)?) };
        check_info_size(info_size)?;
        s.owner_state(|st| {
            let a = st.active.as_mut().ok_or(STALE)?;
            if generation != st.generation || !std::ptr::eq(t, Arc::as_ptr(&a.token)) {
                return Err(STALE);
            }
            t.pending()?;
            if a.png.is_some() || !a.staged_frames.is_empty() {
                return Err(BUSY);
            }
            let confidence = editor::confidence_for(a.color, assumed_srgb)?;
            let pixels = a.take_pixels().ok_or(STALE)?;
            let bounds = pixels.bounds();
            let prepared = st
                .pins
                .prepare_selection(
                    &mut a.core,
                    &t.op,
                    pixels,
                    bounds,
                    parse_fit(initial_fit_bp),
                )
                .map_err(core_error)?;
            let mut created = None;
            t.file(|| {
                let id = st.pins.commit(&mut a.core, prepared).map_err(core_error)?;
                created = Some(id);
                Ok(())
            })?;
            let id = created.ok_or(STALE)?;
            if let Err(err) = st.pins.move_to(id, origin_x, origin_y) {
                let _ = st.pins.close(id);
                return Err(core_error(err));
            }
            let pin = st.pins.get(id).ok_or(STALE)?;
            st.pin_confidence
                .insert(pin.source_handle().id(), confidence);
            *out = fill_info(pin, confidence);
            Ok(())
        })
    })
}

/// # Safety
/// Hold live owner session, token and an exclusive writable CapturePinInfo slot.
#[no_mangle]
pub unsafe extern "C" fn capture_pin_from_editor(
    session: *mut CaptureSession,
    token: *const CaptureToken,
    generation: u64,
    version: u64,
    replace_pin_id: u64,
    origin_x: i64,
    origin_y: i64,
    initial_fit_bp: u32,
    info_size: u32,
    out: *mut CapturePinInfo,
) -> FfiStatus {
    guard(|| {
        // SAFETY: caller provides live handles and an exclusive output slot.
        let (out, s, t) = unsafe { (initialize(out)?, input(session)?, input(token)?) };
        check_info_size(info_size)?;
        s.owner_state(|st| {
            let a = st.active.as_mut().ok_or(STALE)?;
            if generation != st.generation || !std::ptr::eq(t, Arc::as_ptr(&a.token)) {
                return Err(STALE);
            }
            t.pending()?;
            let doc = st.document.as_ref().ok_or(STALE)?;
            if a.preview != Some(version) || doc.editor.version() != version || a.png.is_some() {
                return Err(STALE);
            }
            let prepared = if replace_pin_id == 0 {
                st.pins
                    .prepare_from_editor(
                        &mut a.core,
                        &t.op,
                        &doc.editor,
                        version,
                        doc.crop,
                        Default::default(),
                        parse_fit(initial_fit_bp),
                    )
                    .map_err(core_error)?
            } else {
                let target = find_pin_id(&st.pins, replace_pin_id)?;
                st.pins
                    .prepare_replace(
                        target,
                        &mut a.core,
                        &t.op,
                        &doc.editor,
                        version,
                        doc.crop,
                        Default::default(),
                    )
                    .map_err(core_error)?
            };
            let mut committed = None;
            t.file(|| {
                let id = st.pins.commit(&mut a.core, prepared).map_err(core_error)?;
                committed = Some(id);
                Ok(())
            })?;
            let id = committed.ok_or(STALE)?;
            if replace_pin_id == 0 {
                if let Err(err) = st.pins.move_to(id, origin_x, origin_y) {
                    let _ = st.pins.close(id);
                    return Err(core_error(err));
                }
            }
            let confidence = doc.confidence;
            let pin = st.pins.get(id).ok_or(STALE)?;
            let src_id = pin.source_handle().id();
            *out = fill_info(pin, confidence);
            st.pin_confidence.insert(src_id, confidence);
            prune_confidence(&st.pins, &mut st.pin_confidence);
            Ok(())
        })
    })
}

/// # Safety
/// Hold a live owner session and an exclusive writable CapturePinInfo slot.
#[no_mangle]
pub unsafe extern "C" fn capture_pin_duplicate(
    session: *mut CaptureSession,
    pin_id: u64,
    origin_x: i64,
    origin_y: i64,
    info_size: u32,
    out: *mut CapturePinInfo,
) -> FfiStatus {
    guard(|| {
        // SAFETY: caller provides live handles and an exclusive output slot.
        let (out, s) = unsafe { (initialize(out)?, input(session)?) };
        check_info_size(info_size)?;
        s.owner_state(|st| {
            let id = find_pin_id(&st.pins, pin_id)?;
            let new_id = st.pins.duplicate(id).map_err(core_error)?;
            if let Err(err) = st.pins.move_to(new_id, origin_x, origin_y) {
                let _ = st.pins.close(new_id);
                return Err(core_error(err));
            }
            let pin = st.pins.get(new_id).ok_or(STALE)?;
            let confidence = st
                .pin_confidence
                .get(&pin.source_handle().id())
                .copied()
                .unwrap_or(ConversionConfidence::AssumedSrgb);
            *out = fill_info(pin, confidence);
            Ok(())
        })
    })
}

/// # Safety
/// Hold a live owner session and an exclusive writable CapturePinInfo slot.
#[no_mangle]
pub unsafe extern "C" fn capture_pin_info(
    session: *mut CaptureSession,
    pin_id: u64,
    info_size: u32,
    out: *mut CapturePinInfo,
) -> FfiStatus {
    guard(|| {
        // SAFETY: caller provides live handles and an exclusive output slot.
        let (out, s) = unsafe { (initialize(out)?, input(session)?) };
        check_info_size(info_size)?;
        s.owner_state(|st| {
            let id = find_pin_id(&st.pins, pin_id)?;
            let pin = st.pins.get(id).ok_or(STALE)?;
            let confidence = st
                .pin_confidence
                .get(&pin.source_handle().id())
                .copied()
                .unwrap_or(ConversionConfidence::AssumedSrgb);
            *out = fill_info(pin, confidence);
            Ok(())
        })
    })
}

/// # Safety
/// Hold a live owner session and three disjoint writable output slots.
#[no_mangle]
pub unsafe extern "C" fn capture_pin_counts(
    session: *mut CaptureSession,
    out_pins: *mut u32,
    out_sources: *mut u32,
    out_pinned_bytes: *mut u64,
) -> FfiStatus {
    guard(|| {
        // SAFETY: caller provides live session and three disjoint output slots.
        let (s, p, src, bytes) = unsafe {
            (
                input(session)?,
                initialize(out_pins)?,
                initialize(out_sources)?,
                initialize(out_pinned_bytes)?,
            )
        };
        s.owner_state(|st| {
            *p = st.pins.len() as u32;
            *src = st.pins.unique_source_count() as u32;
            *bytes = st.pins.pinned_bytes() as u64;
            Ok(())
        })
    })
}

/// # Safety
/// Hold a live owner session and disjoint writable dst[..capacity] and out slot.
#[no_mangle]
pub unsafe extern "C" fn capture_pin_copy_rgba(
    session: *mut CaptureSession,
    pin_id: u64,
    dst: *mut u8,
    capacity: u64,
    out: *mut u64,
) -> FfiStatus {
    guard(|| {
        // SAFETY: caller keeps session, dst and out alive and disjoint.
        let (out, s) = unsafe { (initialize(out)?, input(session)?) };
        s.owner_state(|st| {
            let id = find_pin_id(&st.pins, pin_id)?;
            let bytes = st.pins.get(id).ok_or(STALE)?.display_pixels().bytes();
            // SAFETY: destination bounds and disjointness checked inside output::copy.
            unsafe { output::copy(bytes, dst, capacity, out) }
        })
    })
}

/// # Safety
/// Hold a live owner session, a complete CapturePinViewOp and an exclusive output slot.
#[no_mangle]
pub unsafe extern "C" fn capture_pin_view(
    session: *mut CaptureSession,
    op: *const CapturePinViewOp,
    info_size: u32,
    out: *mut CapturePinInfo,
) -> FfiStatus {
    guard(|| {
        // SAFETY: caller keeps session, op and out live and disjoint.
        let (out, s, d) = unsafe { (initialize(out)?, input(session)?, input(op)?) };
        check_info_size(info_size)?;
        if d.abi_major != 1
            || !(2..=6).contains(&d.abi_minor)
            || d.struct_size != size_of::<CapturePinViewOp>() as u32
        {
            return Err(VERSION);
        }
        s.owner_state(|st| {
            let id = find_pin_id(&st.pins, d.pin_id)?;
            let result = match d.command {
                PIN_VISIBLE => match d.u0 {
                    0 => st.pins.hide(id),
                    1 => st.pins.show(id),
                    _ => return Err(INVALID),
                },
                PIN_OPACITY => {
                    let opacity = u8::try_from(d.u0).map_err(|_| INVALID)?;
                    st.pins.set_opacity(id, opacity)
                }
                PIN_STEP_ZOOM => {
                    let steps = i32::try_from(d.i0).map_err(|_| INVALID)?;
                    st.pins.step_zoom(id, steps)
                }
                PIN_SET_ZOOM => st.pins.set_zoom_bp(id, d.u0),
                PIN_MOVE => st.pins.move_to(id, d.i0, d.i1),
                PIN_PAN => st.pins.pan_by(id, d.i0, d.i1),
                PIN_VIEWPORT => st.pins.set_viewport(id, d.u0, d.u1),
                PIN_RESIZE_FIT => st.pins.resize_to_fit(id, d.u0, d.u1),
                PIN_RESET => st.pins.reset_view(id),
                _ => return Err(INVALID),
            };
            result.map_err(core_error)?;
            let pin = st.pins.get(id).ok_or(STALE)?;
            let confidence = st
                .pin_confidence
                .get(&pin.source_handle().id())
                .copied()
                .unwrap_or(ConversionConfidence::AssumedSrgb);
            *out = fill_info(pin, confidence);
            Ok(())
        })
    })
}

/// # Safety
/// Hold live owner session and active ticket handles for this call.
#[no_mangle]
pub unsafe extern "C" fn capture_pin_prepare_png(
    session: *mut CaptureSession,
    token: *const CaptureToken,
    generation: u64,
    pin_id: u64,
) -> FfiStatus {
    guard(|| {
        // SAFETY: caller holds both handles through the synchronous call.
        let (s, t) = unsafe { (input(session)?, input(token)?) };
        s.owner_state(|st| {
            let a = st.active.as_mut().ok_or(STALE)?;
            if generation != st.generation || !std::ptr::eq(t, Arc::as_ptr(&a.token)) {
                return Err(STALE);
            }
            t.pending()?;
            if a.png.is_some() {
                return Err(STALE);
            }
            let id = find_pin_id(&st.pins, pin_id)?;
            let pin = st.pins.get(id).ok_or(STALE)?;
            a.png = Some(
                encode_png(&mut a.core, &t.op, pin.display_pixels())
                    .map_err(output::artifact_error)?,
            );
            Ok(())
        })
    })
}

/// # Safety
/// Hold live owner session and active ticket handles for this call.
#[no_mangle]
pub unsafe extern "C" fn capture_pin_reedit(
    session: *mut CaptureSession,
    token: *const CaptureToken,
    generation: u64,
    pin_id: u64,
    close_pin: u32,
) -> FfiStatus {
    guard(|| {
        if close_pin > 1 {
            return Err(INVALID);
        }
        // SAFETY: caller holds both handles through the synchronous call.
        let (s, t) = unsafe { (input(session)?, input(token)?) };
        s.owner_state(|st| {
            let a = st.active.as_mut().ok_or(STALE)?;
            if generation != st.generation || !std::ptr::eq(t, Arc::as_ptr(&a.token)) {
                return Err(STALE);
            }
            t.pending()?;
            if st.document.is_some() || a.has_selection() || !a.staged_frames.is_empty() {
                return Err(BUSY);
            }
            let id = find_pin_id(&st.pins, pin_id)?;
            let confidence = st
                .pins
                .get(id)
                .and_then(|p| st.pin_confidence.get(&p.source_handle().id()).copied())
                .unwrap_or(ConversionConfidence::AssumedSrgb);
            let cancel = t.op.cancellation();
            let (editor, crop) = if close_pin == 1 {
                st.pins.close_into_editor(id, cancel)
            } else {
                st.pins.re_edit(id, cancel)
            }
            .map_err(core_error)?;
            estimate_work(
                editor.source().bounds(),
                crop,
                editor.annotations(),
                cancel,
                Default::default(),
            )
            .map_err(core_error)?;
            t.pending()?;
            if close_pin == 1 {
                prune_confidence(&st.pins, &mut st.pin_confidence);
            }
            st.document = Some(Document {
                editor,
                original: None,
                crop,
                confidence,
                scroll: None,
            });
            Ok(())
        })
    })
}

/// # Safety
/// Hold a live owner session handle on the creating thread.
#[no_mangle]
pub unsafe extern "C" fn capture_pin_close(session: *mut CaptureSession, pin_id: u64) -> FfiStatus {
    guard(|| {
        // SAFETY: caller holds the live session handle.
        unsafe { input(session) }?.owner_state(|st| {
            let id = find_pin_id(&st.pins, pin_id)?;
            st.pins.close(id).map_err(core_error)?;
            prune_confidence(&st.pins, &mut st.pin_confidence);
            Ok(())
        })
    })
}

/// # Safety
/// Hold a live owner session handle on the creating thread.
#[no_mangle]
pub unsafe extern "C" fn capture_pin_close_all(session: *mut CaptureSession) -> FfiStatus {
    guard(|| {
        // SAFETY: caller holds the live session handle.
        unsafe { input(session) }?.owner_state(|st| {
            st.pins.clear();
            st.pin_confidence.clear();
            Ok(())
        })
    })
}
