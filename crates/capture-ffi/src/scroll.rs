//! Internal ABI 1.4+ bindings for bounded unidirectional downward vertical
//! scrolling capture, segmentation and `scroll-1` artifact publication.

use crate::{
    editor::fresh,
    output::{artifact_error, check_output_parent, disjoint, selected_path},
    *,
};
use sightparcel_artifact::{
    commit_directory, prepare_directory, ArtifactSpec, ConversionConfidence, ScrollMetadata,
};
use sightparcel_core::{
    display::Color, FeedOutcome, StitchConfig, StitchError, StitchedSegment, Stitcher,
};
use std::collections::VecDeque;

pub const SCROLL_STARTED: u32 = 1;
pub const SCROLL_UNCHANGED: u32 = 2;
pub const SCROLL_APPENDED: u32 = 3;
pub const SCROLL_SEGMENT_SPLIT: u32 = 4;

#[repr(C)]
#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub struct CaptureScrollConfig {
    pub abi_major: u32,
    pub abi_minor: u32,
    pub struct_size: u32,
    pub width: u32,
    pub height: u32,
    pub color: u32,
    pub min_overlap_rows: u32,
    pub max_segment_rows: u32,
    pub min_confidence_bp: u32,
    pub reserved: u32,
    pub generation: u64,
    pub frame_work_limit: u64,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub struct CaptureScrollFrame {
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

#[repr(C)]
#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub struct CaptureScrollInfo {
    pub active_rgba_len: u64,
    pub step_kind: u32,
    pub active_width: u32,
    pub active_height: u32,
    pub delta_rows: u32,
    pub frames_merged: u32,
    pub completed_segments: u32,
    pub sticky_top_px: u32,
    pub sticky_bottom_px: u32,
    pub confidence_bp: u32,
    pub min_confidence_bp: u32,
}

pub(crate) struct ScrollState {
    pub(crate) generation: u64,
    pub(crate) stitcher_open: bool,
    pub(crate) color: Color,
    pub(crate) stitcher: Option<Stitcher>,
    pub(crate) finalized: VecDeque<StitchedSegment>,
}

fn stitch_error(err: StitchError) -> FfiStatus {
    match err {
        StitchError::Core(e) => core_error(e),
        StitchError::InvalidConfig | StitchError::DimensionMismatch => INVALID,
        StitchError::NoOverlap => STITCH_NO_OVERLAP,
        StitchError::AmbiguousOverlap => STITCH_AMBIGUOUS,
        StitchError::ReverseDirection => STITCH_REVERSE,
        StitchError::LowConfidence { .. } => STITCH_LOW_CONFIDENCE,
        StitchError::InsufficientStructure => STITCH_FLAT,
        StitchError::WorkLimitExceeded => LIMIT,
        StitchError::DeadlineExceeded => CANCELLED,
        StitchError::IncompleteOrFaulted => STALE,
    }
}

fn parse_scroll_color(raw: u32) -> Call<Color> {
    match raw {
        display::COLOR_VERIFIED_SRGB => Ok(Color::VerifiedSrgb),
        display::COLOR_CONVERTED_SRGB => Ok(Color::ConvertedToSrgb),
        display::COLOR_ASSUMED_SRGB => Ok(Color::AssumedSrgb),
        display::COLOR_UNKNOWN => Err(COLOR),
        _ => Err(INVALID),
    }
}

fn confidence_from_color(color: Color) -> Call<ConversionConfidence> {
    match color {
        Color::VerifiedSrgb => Ok(ConversionConfidence::Verified),
        Color::ConvertedToSrgb => Ok(ConversionConfidence::Converted),
        Color::AssumedSrgb => Ok(ConversionConfidence::AssumedSrgb),
        Color::Unknown => Err(COLOR),
    }
}

/// # Safety
/// Hold live owner session, token, and complete CaptureScrollConfig for this call.
#[no_mangle]
pub unsafe extern "C" fn capture_scroll_start(
    session: *mut CaptureSession,
    token: *const CaptureToken,
    config: *const CaptureScrollConfig,
) -> FfiStatus {
    guard(|| {
        // SAFETY: caller guarantees live handles and complete POD for this call.
        let (s, t, cfg) = unsafe { (input(session)?, input(token)?, input(config)?) };
        if cfg.abi_major != 1
            || !(4..=6).contains(&cfg.abi_minor)
            || cfg.struct_size as usize != size_of::<CaptureScrollConfig>()
        {
            return Err(VERSION);
        }
        if cfg.reserved != 0 {
            return Err(INVALID);
        }
        let color = parse_scroll_color(cfg.color)?;
        let mut core_cfg =
            StitchConfig::for_viewport(cfg.width, cfg.height).map_err(stitch_error)?;
        if cfg.min_overlap_rows != 0 {
            core_cfg.min_overlap_rows = cfg.min_overlap_rows;
        }
        if cfg.max_segment_rows != 0 {
            core_cfg.max_segment_rows = cfg.max_segment_rows;
        }
        if cfg.min_confidence_bp != 0 {
            core_cfg.min_confidence_bp = cfg.min_confidence_bp;
        }
        if cfg.frame_work_limit != 0 {
            core_cfg.frame_work_limit = cfg.frame_work_limit;
        }
        core_cfg
            .validate(cfg.width, cfg.height)
            .map_err(stitch_error)?;

        s.scrolling(t, cfg.generation, |a, slot| {
            if slot.is_some() || a.has_selection() || !a.staged_frames.is_empty() || a.png.is_some()
            {
                return Err(BUSY);
            }
            let stitcher = Stitcher::new(BUDGET.clone(), cfg.width, cfg.height, core_cfg)
                .map_err(stitch_error)?;
            *slot = Some(ScrollState {
                generation: cfg.generation,
                stitcher_open: true,
                color,
                stitcher: Some(stitcher),
                finalized: VecDeque::new(),
            });
            Ok(())
        })
    })
}

/// # Safety
/// Hold live owner session, token, complete CaptureScrollFrame, at least frame.len
/// readable RGBA bytes, and a disjoint CaptureScrollInfo output slot.
#[no_mangle]
pub unsafe extern "C" fn capture_scroll_feed(
    session: *mut CaptureSession,
    token: *const CaptureToken,
    frame: *const CaptureScrollFrame,
    rgba: *const u8,
    info_size: u32,
    out: *mut CaptureScrollInfo,
) -> FfiStatus {
    guard(|| {
        // SAFETY: caller guarantees aligned, live, disjoint inputs and output slot.
        let (out, s, t, f) = unsafe {
            (
                initialize(out)?,
                input(session)?,
                input(token)?,
                input(frame)?,
            )
        };
        if f.abi_major != 1
            || !(4..=6).contains(&f.abi_minor)
            || f.struct_size as usize != size_of::<CaptureScrollFrame>()
            || info_size as usize != size_of::<CaptureScrollInfo>()
        {
            return Err(VERSION);
        }
        if f.reserved != 0 || rgba.is_null() {
            return Err(INVALID);
        }
        let (stride, len) = (length(f.stride)?, length(f.len)?);
        disjoint(rgba, len, frame)?;
        disjoint(rgba, len, out)?;
        if len > sightparcel_core::CPU_LIMIT {
            return Err(LIMIT);
        }

        s.scrolling(t, f.generation, |_a, slot| {
            let state = slot.as_mut().ok_or(STALE)?;
            let st = state.stitcher.as_mut().ok_or(STALE)?;
            if st.viewport() != (f.width, f.height) {
                return Err(INVALID);
            }
            // SAFETY: non-null, checked byte length, disjoint from descriptor/output.
            let slice = unsafe { std::slice::from_raw_parts(rgba, len) };
            let outcome = st
                .feed_rgba(stride, slice, t.op.cancellation())
                .map_err(stitch_error)?;
            let (step_kind, delta_rows, confidence_bp) = match outcome {
                FeedOutcome::Started { .. } => (SCROLL_STARTED, 0, 10_000),
                FeedOutcome::Unchanged { .. } => {
                    (SCROLL_UNCHANGED, 0, st.active_min_confidence_bp())
                }
                FeedOutcome::Appended {
                    delta_rows,
                    confidence_bp,
                    ..
                } => (SCROLL_APPENDED, delta_rows, confidence_bp),
                FeedOutcome::SegmentSplit { confidence_bp, .. } => {
                    (SCROLL_SEGMENT_SPLIT, 0, confidence_bp)
                }
            };
            let (w, _) = st.viewport();
            let h = st.active_height();
            *out = CaptureScrollInfo {
                active_rgba_len: u64::from(w) * u64::from(h) * 4,
                step_kind,
                active_width: w,
                active_height: h,
                delta_rows,
                frames_merged: st.active_frames(),
                completed_segments: st.completed_segment_count() as u32,
                sticky_top_px: st.active_sticky_top(),
                sticky_bottom_px: st.active_sticky_bottom(),
                confidence_bp,
                min_confidence_bp: st.active_min_confidence_bp(),
            };
            Ok(())
        })
    })
}

/// # Safety
/// Hold live owner session, token, and exclusive CaptureScrollInfo output slot.
#[no_mangle]
pub unsafe extern "C" fn capture_scroll_finish(
    session: *mut CaptureSession,
    token: *const CaptureToken,
    generation: u64,
    info_size: u32,
    out: *mut CaptureScrollInfo,
) -> FfiStatus {
    guard(|| {
        // SAFETY: caller provides live handles and disjoint output slot.
        let (out, s, t) = unsafe { (initialize(out)?, input(session)?, input(token)?) };
        if info_size as usize != size_of::<CaptureScrollInfo>() {
            return Err(VERSION);
        }
        s.scrolling(t, generation, |_a, slot| {
            let state = slot.as_mut().ok_or(STALE)?;
            let st = state.stitcher.take().ok_or(STALE)?;
            let segments = st.finish(t.op.cancellation()).map_err(stitch_error)?;
            let first = segments.first().ok_or(STALE)?;
            let count = segments.len() as u32;
            *out = CaptureScrollInfo {
                active_rgba_len: first.pixels.bytes().len() as u64,
                step_kind: 0,
                active_width: first.pixels.bounds().width(),
                active_height: first.pixels.bounds().height(),
                delta_rows: 0,
                frames_merged: first.frames_merged,
                completed_segments: count,
                sticky_top_px: first.sticky_top_px,
                sticky_bottom_px: first.sticky_bottom_px,
                confidence_bp: first.min_confidence_bp,
                min_confidence_bp: first.min_confidence_bp,
            };
            state.stitcher_open = false;
            state.finalized.extend(segments);
            Ok(())
        })
    })
}

/// # Safety
/// Pop the next finalized scroll segment onto this fresh output ticket's Action so
/// copy/save PNG, save `.capart` (`scroll-1`), editor and pin commits bind to this ticket.
#[no_mangle]
pub unsafe extern "C" fn capture_scroll_pop_segment(
    session: *mut CaptureSession,
    token: *const CaptureToken,
    generation: u64,
    info_size: u32,
    out: *mut CaptureScrollInfo,
) -> FfiStatus {
    guard(|| {
        // SAFETY: caller provides live handles and disjoint output slot.
        let (out, s, t) = unsafe { (initialize(out)?, input(session)?, input(token)?) };
        if info_size as usize != size_of::<CaptureScrollInfo>() {
            return Err(VERSION);
        }
        s.scrolling(t, generation, |a, slot| {
            if a.has_selection() || !a.staged_frames.is_empty() || a.png.is_some() {
                return Err(STALE);
            }
            let state = slot.as_mut().ok_or(STALE)?;
            if state.stitcher.is_some() {
                return Err(BUSY);
            }
            if generation <= state.generation {
                return Err(STALE);
            }
            state.generation = generation;
            let seg = state.finalized.pop_front().ok_or(STALE)?;
            let remaining = state.finalized.len() as u32;
            let meta = ScrollMetadata::from_segment(&seg);
            let bounds = seg.pixels.bounds();
            *out = CaptureScrollInfo {
                active_rgba_len: seg.pixels.bytes().len() as u64,
                step_kind: seg.segment_index,
                active_width: bounds.width(),
                active_height: bounds.height(),
                delta_rows: 0,
                frames_merged: seg.frames_merged,
                completed_segments: remaining,
                sticky_top_px: seg.sticky_top_px,
                sticky_bottom_px: seg.sticky_bottom_px,
                confidence_bp: seg.min_confidence_bp,
                min_confidence_bp: seg.min_confidence_bp,
            };
            a.color = Some(state.color);
            a.scroll_meta = Some(meta);
            a.pixels = Some(seg.pixels);
            if remaining == 0 {
                *slot = None;
            }
            Ok(())
        })
    })
}

/// # Safety
/// Hold live owner session, token, and len readable UTF-8 path bytes for a fresh
/// local `.capart` directory outside existing `.capart` folders.
#[no_mangle]
pub unsafe extern "C" fn capture_save_scroll_new(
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
            let scroll = a.scroll_meta.ok_or(STALE)?;
            let pixels = a.pixels.as_ref().ok_or(STALE)?;
            let confidence = confidence_from_color(a.color.unwrap_or(Color::AssumedSrgb))?;
            check_output_parent(dest)?;
            let artifact_id = fresh()?;
            let revision_id = fresh()?;
            let spec = ArtifactSpec::Scroll {
                artifact_id,
                revision_id,
                source_pixels: pixels,
                conversion_confidence: confidence,
                scroll,
                crop: pixels.bounds(),
                annotations: Vec::new(),
                masks: vec![],
            };
            t.file(|| {
                let prepared =
                    prepare_directory(&mut a.core, &t.op, spec).map_err(artifact_error)?;
                t.op.cancellation().check().map_err(core_error)?;
                commit_directory(&mut a.core, &prepared, dest).map_err(artifact_error)
            })
        })
    })
}

/// # Safety
/// Call on the live owner session to discard any active or queued scroll buffers.
#[no_mangle]
pub unsafe extern "C" fn capture_scroll_close(session: *mut CaptureSession) -> FfiStatus {
    guard(|| {
        // SAFETY: caller holds live session handle on owner thread.
        unsafe { input(session) }?.owner_state(|s| {
            s.scroll = None;
            Ok(())
        })
    })
}

/// # Safety
/// The caller holds live handles and a writable, disjoint 64 × 48 RGBA8 slot.
#[no_mangle]
pub unsafe extern "C" fn capture_scroll_thumbnail(
    session: *mut CaptureSession,
    token: *const CaptureToken,
    generation: u64,
    dst: *mut u8,
    len: u64,
) -> FfiStatus {
    guard(|| {
        if dst.is_null() || len != 64 * 48 * 4 {
            return Err(INVALID);
        }
        // SAFETY: handles and exactly this many exclusive bytes are live for the call.
        let (s, t, preview) = unsafe {
            (
                input(session)?,
                input(token)?,
                std::slice::from_raw_parts_mut(dst, len as usize),
            )
        };
        s.scrolling(t, generation, |_, slot| {
            let st = slot
                .as_ref()
                .and_then(|v| v.stitcher.as_ref())
                .ok_or(STALE)?;
            st.thumbnail(preview).map_err(stitch_error)
        })
    })
}
