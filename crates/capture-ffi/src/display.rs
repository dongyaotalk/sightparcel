//! Internal ABI 1.3 bindings for display geometry mapping, frame timing policy,
//! composite artifact publication and canonical sRGB color sampling.

use crate::{
    editor::fresh,
    output::{self, artifact_error, check_output_parent, disjoint, selected_path},
    *,
};
use sightparcel_artifact::{commit_directory, prepare_directory, ArtifactSpec};
use sightparcel_core::{
    display::{
        sample_exact, Color, Display, DisplayError, Frame, Plan, Resampling, Rotation, Scale,
        MAX_DISPLAYS,
    },
    frame_timing::{Evidence, FrameTime, Policy, Stamp, Update},
    Pixels, Rect,
};

pub const COLOR_VERIFIED_SRGB: u32 = 0;
pub const COLOR_CONVERTED_SRGB: u32 = 1;
pub const COLOR_ASSUMED_SRGB: u32 = 2;
pub const COLOR_UNKNOWN: u32 = 3;

pub const ROTATE_0: u32 = 0;
pub const ROTATE_90: u32 = 90;
pub const ROTATE_180: u32 = 180;
pub const ROTATE_270: u32 = 270;

pub const RESAMPLE_NONE: u32 = 0;
pub const RESAMPLE_NEAREST: u32 = 1;

pub const UPDATE_STATIC: u32 = 0;
pub const UPDATE_POINTER_EXCLUDED: u32 = 1;
pub const UPDATE_POINTER_INCLUDED: u32 = 2;
pub const UPDATE_DESKTOP: u32 = 3;
pub const UPDATE_UNKNOWN: u32 = 4;

pub const STAMP_NONE: u32 = 0;
pub const STAMP_DESKTOP_PRESENT: u32 = 1;
pub const STAMP_POINTER_MOVE: u32 = 2;

pub const TIMING_STATIC_ONLY: u32 = 0;
pub const TIMING_PRESENT_SKEW: u32 = 1;
pub const TIMING_ACQUISITION_SPAN: u32 = 2;

pub const SAMPLE_HEX: u32 = 0;
pub const SAMPLE_RGB: u32 = 1;

pub const EVIDENCE_SINGLE: u32 = 0;
pub const EVIDENCE_UNCHANGED: u32 = 1;
pub const EVIDENCE_PRESENT_SKEW: u32 = 2;
pub const EVIDENCE_ACQUISITION_SPAN: u32 = 3;

#[repr(C)]
#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub struct CaptureDisplay {
    pub logical_x: i64,
    pub logical_y: i64,
    pub logical_w: u32,
    pub logical_h: u32,
    pub scale_num: u32,
    pub scale_den: u32,
    pub rotation: u32,
    pub reserved: u32,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub struct CaptureFrameMeta {
    pub abi_major: u32,
    pub abi_minor: u32,
    pub struct_size: u32,
    pub display_index: u32,
    pub width: u32,
    pub height: u32,
    pub color: u32,
    pub update: u32,
    pub stamp_kind: u32,
    pub reserved: u32,
    pub generation: u64,
    pub stride: u64,
    pub len: u64,
    pub start_us: u64,
    pub end_us: u64,
    pub stamp_us: u64,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub struct CaptureComposeOp {
    pub abi_major: u32,
    pub abi_minor: u32,
    pub struct_size: u32,
    pub display_count: u32,
    pub filter: u32,
    pub timing_policy: u32,
    pub select_x: i64,
    pub select_y: i64,
    pub select_w: u32,
    pub select_h: u32,
    pub generation: u64,
    pub tolerance_us: u64,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub struct CaptureComposeInfo {
    pub rgba_len: u64,
    pub timing_value_us: u64,
    pub width: u32,
    pub height: u32,
    pub segment_count: u32,
    pub resampled: u32,
    pub color: u32,
    pub evidence: u32,
}

fn display_error(error: DisplayError) -> FfiStatus {
    match error {
        DisplayError::Core(e) => core_error(e),
        DisplayError::InvalidMapping | DisplayError::MissingFrame => INVALID,
        DisplayError::ResamplingRequired => RESAMPLE,
        DisplayError::UnverifiedColor => COLOR,
        DisplayError::Timing(_) => TIMING,
    }
}

fn parse_color(raw: u32) -> Call<Color> {
    match raw {
        COLOR_VERIFIED_SRGB => Ok(Color::VerifiedSrgb),
        COLOR_CONVERTED_SRGB => Ok(Color::ConvertedToSrgb),
        COLOR_ASSUMED_SRGB => Ok(Color::AssumedSrgb),
        COLOR_UNKNOWN => Ok(Color::Unknown),
        _ => Err(INVALID),
    }
}

fn encode_color(color: Color) -> u32 {
    match color {
        Color::VerifiedSrgb => COLOR_VERIFIED_SRGB,
        Color::ConvertedToSrgb => COLOR_CONVERTED_SRGB,
        Color::AssumedSrgb => COLOR_ASSUMED_SRGB,
        Color::Unknown => COLOR_UNKNOWN,
    }
}

fn parse_update(raw: u32) -> Call<Update> {
    match raw {
        UPDATE_STATIC => Ok(Update::Static),
        UPDATE_POINTER_EXCLUDED => Ok(Update::PointerOnly {
            cursor_excluded: true,
        }),
        UPDATE_POINTER_INCLUDED => Ok(Update::PointerOnly {
            cursor_excluded: false,
        }),
        UPDATE_DESKTOP => Ok(Update::Desktop),
        UPDATE_UNKNOWN => Ok(Update::Unknown),
        _ => Err(INVALID),
    }
}

fn parse_stamp(kind: u32, stamp_us: u64) -> Call<Option<Stamp>> {
    match kind {
        STAMP_NONE if stamp_us == 0 => Ok(None),
        STAMP_DESKTOP_PRESENT => Ok(Some(Stamp::DesktopPresent(stamp_us))),
        STAMP_POINTER_MOVE => Ok(Some(Stamp::PointerMove(stamp_us))),
        _ => Err(INVALID),
    }
}

fn parse_rotation(raw: u32) -> Call<Rotation> {
    match raw {
        ROTATE_0 => Ok(Rotation::R0),
        ROTATE_90 => Ok(Rotation::R90),
        ROTATE_180 => Ok(Rotation::R180),
        ROTATE_270 => Ok(Rotation::R270),
        _ => Err(INVALID),
    }
}

fn parse_filter(raw: u32) -> Call<Resampling> {
    match raw {
        RESAMPLE_NONE => Ok(Resampling::None),
        RESAMPLE_NEAREST => Ok(Resampling::Nearest),
        _ => Err(INVALID),
    }
}

fn parse_policy(kind: u32, tolerance_us: u64) -> Call<Policy> {
    match kind {
        TIMING_STATIC_ONLY if tolerance_us == 0 => Ok(Policy::StaticOnly),
        TIMING_PRESENT_SKEW => Ok(Policy::Present {
            max_skew: tolerance_us,
        }),
        TIMING_ACQUISITION_SPAN => Ok(Policy::Acquisition {
            max_span: tolerance_us,
        }),
        _ => Err(INVALID),
    }
}

fn encode_evidence(ev: Evidence) -> (u32, u64) {
    match ev {
        Evidence::Single => (EVIDENCE_SINGLE, 0),
        Evidence::Unchanged => (EVIDENCE_UNCHANGED, 0),
        Evidence::PresentationSkew(v) => (EVIDENCE_PRESENT_SKEW, v),
        Evidence::AcquisitionSpan(v) => (EVIDENCE_ACQUISITION_SPAN, v),
    }
}

/// # Safety
/// Hold live owner session, token, complete CaptureFrameMeta and at least
/// meta.len readable, disjoint RGBA bytes for this synchronous call.
#[no_mangle]
pub unsafe extern "C" fn capture_display_stage_frame(
    session: *mut CaptureSession,
    token: *const CaptureToken,
    meta: *const CaptureFrameMeta,
    src: *const u8,
) -> FfiStatus {
    guard(|| {
        // SAFETY: caller guarantees aligned, complete, live inputs for this call.
        let (s, t, m) = unsafe { (input(session)?, input(token)?, input(meta)?) };
        if m.abi_major != 1
            || !(3..=4).contains(&m.abi_minor)
            || m.struct_size as usize != size_of::<CaptureFrameMeta>()
        {
            return Err(VERSION);
        }
        if m.reserved != 0 || src.is_null() || m.display_index as usize >= MAX_DISPLAYS {
            return Err(INVALID);
        }
        let color = parse_color(m.color)?;
        let update = parse_update(m.update)?;
        let stamp = parse_stamp(m.stamp_kind, m.stamp_us)?;
        let bounds = Rect::new(0, 0, m.width, m.height).map_err(core_error)?;
        let tight = bounds.rgba_len().map_err(core_error)?;
        let (stride, len) = (length(m.stride)?, length(m.len)?);
        disjoint(src, len, meta)?;
        let row = bounds.width() as usize * 4;
        let span = (bounds.height() as usize - 1)
            .checked_mul(stride)
            .and_then(|n| n.checked_add(row))
            .ok_or(LIMIT)?;
        if len > sightparcel_core::CPU_LIMIT || len < tight || stride < row || span > len {
            return Err(INVALID);
        }
        s.action(t, m.generation, |a| {
            if a.has_selection() || a.png.is_some() {
                return Err(STALE);
            }
            let index = m.display_index as usize;
            if a.staged_frames.len() >= MAX_DISPLAYS
                || a.staged_frames.iter().any(|f| f.index == index)
            {
                return Err(INVALID);
            }
            // SAFETY: checked byte bounds and non-null pointer; caller owns storage.
            let slice = unsafe { std::slice::from_raw_parts(src, len) };
            let pixels = Pixels::from_rgba(&BUDGET, bounds, stride, slice, t.op.cancellation())
                .map_err(core_error)?;
            a.staged_frames.push(Frame {
                capture: a.display_cap.clone(),
                index,
                pixels,
                color,
                time: FrameTime {
                    start: m.start_us,
                    end: m.end_us,
                    stamp,
                    update,
                },
            });
            Ok(())
        })
    })
}

/// # Safety
/// Hold live owner session and active ticket handles for this call.
#[no_mangle]
pub unsafe extern "C" fn capture_display_clear_frames(
    session: *mut CaptureSession,
    token: *const CaptureToken,
    generation: u64,
) -> FfiStatus {
    guard(|| {
        // SAFETY: caller keeps session and token live for this synchronous call.
        let (s, t) = unsafe { (input(session)?, input(token)?) };
        s.action(t, generation, |a| {
            a.staged_frames.clear();
            Ok(())
        })
    })
}

/// # Safety
/// Hold live owner session, token, complete CaptureComposeOp, op.display_count
/// aligned CaptureDisplay entries and an exclusive CaptureComposeInfo slot.
#[no_mangle]
pub unsafe extern "C" fn capture_display_compose(
    session: *mut CaptureSession,
    token: *const CaptureToken,
    op: *const CaptureComposeOp,
    displays: *const CaptureDisplay,
    info_size: u32,
    out: *mut CaptureComposeInfo,
) -> FfiStatus {
    guard(|| {
        // SAFETY: caller guarantees aligned, live, disjoint output and inputs.
        let (out, s, t, d) =
            unsafe { (initialize(out)?, input(session)?, input(token)?, input(op)?) };
        if d.abi_major != 1
            || !(3..=4).contains(&d.abi_minor)
            || d.struct_size as usize != size_of::<CaptureComposeOp>()
            || info_size as usize != size_of::<CaptureComposeInfo>()
        {
            return Err(VERSION);
        }
        let count = d.display_count as usize;
        if !(1..=MAX_DISPLAYS).contains(&count) || displays.is_null() || !displays.is_aligned() {
            return Err(INVALID);
        }
        let byte_len = count
            .checked_mul(size_of::<CaptureDisplay>())
            .ok_or(LIMIT)?;
        disjoint(displays.cast::<u8>(), byte_len, out)?;
        // SAFETY: count is in 1..=MAX_DISPLAYS, pointer is non-null and aligned.
        let raw_displays = unsafe { std::slice::from_raw_parts(displays, count) };
        let filter = parse_filter(d.filter)?;
        let policy = parse_policy(d.timing_policy, d.tolerance_us)?;
        let selection =
            Rect::new(d.select_x, d.select_y, d.select_w, d.select_h).map_err(core_error)?;
        let mut core_displays = Vec::with_capacity(count);
        for item in raw_displays {
            if item.reserved != 0 {
                return Err(INVALID);
            }
            core_displays.push(Display {
                logical: Rect::new(
                    item.logical_x,
                    item.logical_y,
                    item.logical_w,
                    item.logical_h,
                )
                .map_err(core_error)?,
                scale: Scale::new(item.scale_num, item.scale_den).map_err(display_error)?,
                rotation: parse_rotation(item.rotation)?,
            });
        }
        s.action(t, d.generation, |a| {
            // Always consume staged full-display snapshots, even on error.
            let staged = std::mem::take(&mut a.staged_frames);
            if a.has_selection() || a.png.is_some() {
                return Err(STALE);
            }
            let plan = Plan::new(&a.display_cap, &core_displays, selection, filter)
                .map_err(display_error)?;
            let composed = plan
                .compose(&a.display_core, staged, policy)
                .map_err(display_error)?;
            t.pending()?;
            let (ev_kind, ev_us) = encode_evidence(composed.timing().0);
            let bounds = composed.pixels().bounds();
            *out = CaptureComposeInfo {
                rgba_len: composed.pixels().bytes().len() as u64,
                timing_value_us: ev_us,
                width: bounds.width(),
                height: bounds.height(),
                segment_count: composed.mapping().segments.len() as u32,
                resampled: u32::from(composed.mapping().resampled()),
                color: encode_color(composed.color()),
                evidence: ev_kind,
            };
            a.color = Some(composed.color());
            a.composed = Some(composed);
            Ok(())
        })
    })
}

/// # Safety
/// Hold live owner session, token and len readable UTF-8 path bytes for a fresh
/// local `.capart` directory outside existing `.capart` folders.
#[no_mangle]
pub unsafe extern "C" fn capture_save_composite_new(
    session: *mut CaptureSession,
    token: *const CaptureToken,
    generation: u64,
    path: *const u8,
    len: u64,
) -> FfiStatus {
    guard(|| {
        // SAFETY: caller keeps handles and path alive for this call.
        let (s, t, dest) = unsafe {
            (
                input(session)?,
                input(token)?,
                selected_path(path, len, "capart")?,
            )
        };
        s.action(t, generation, |a| {
            if a.png.is_some() {
                return Err(STALE);
            }
            let sel = a.composed.as_ref().ok_or(STALE)?;
            if sel.mapping().segments.len() < 2 {
                return Err(INVALID);
            }
            check_output_parent(dest)?;
            let artifact_id = fresh()?;
            let revision_id = fresh()?;
            let spec = ArtifactSpec::Composite {
                artifact_id,
                revision_id,
                selection: sel,
            };
            t.file(|| {
                a.display_core
                    .acquired(&a.display_cap)
                    .map_err(core_error)?;
                let comp_op = a.display_core.prepare(&a.display_cap).map_err(core_error)?;
                let prepared = prepare_directory(&mut a.display_core, &comp_op, spec)
                    .map_err(artifact_error)?;
                t.op.cancellation().check().map_err(core_error)?;
                commit_directory(&mut a.display_core, &prepared, dest).map_err(artifact_error)
            })
        })
    })
}

/// # Safety
/// Hold live owner session, token and disjoint writable dst[..capacity] and out slot.
#[no_mangle]
pub unsafe extern "C" fn capture_sample_color(
    session: *mut CaptureSession,
    token: *const CaptureToken,
    generation: u64,
    x: i64,
    y: i64,
    format: u32,
    arm_clipboard: u32,
    dst: *mut u8,
    capacity: u64,
    out: *mut u64,
) -> FfiStatus {
    guard(|| {
        // SAFETY: caller keeps handles, dst and out live and disjoint.
        let (out, s, t) = unsafe { (initialize(out)?, input(session)?, input(token)?) };
        if format > SAMPLE_RGB || arm_clipboard > 1 {
            return Err(INVALID);
        }
        s.action(t, generation, |a| {
            let pixels = a.current_pixels().ok_or(STALE)?;
            // Never claim exact color on legacy/unverified buffers without explicit color evidence.
            let color = a.color.unwrap_or(Color::AssumedSrgb);
            match *t.mode.lock().map_err(|_| PANIC)? {
                Mode::Preparing => {}
                Mode::Cancelled => return Err(CANCELLED),
                _ if arm_clipboard == 1 => return Err(STALE),
                _ => {}
            }
            let sample = sample_exact(pixels, color, x, y).map_err(display_error)?;
            let text = if format == SAMPLE_HEX {
                sample.hex()
            } else {
                sample.rgb()
            };
            // SAFETY: destination bounds and disjointness checked inside output::copy.
            unsafe { output::copy(text.as_bytes(), dst, capacity, out) }?;
            if arm_clipboard == 1 {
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
            }
            Ok(())
        })
    })
}
