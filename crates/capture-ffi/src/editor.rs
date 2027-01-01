//! A session owns at most one selection. Output pixels live on a single ticket.
use crate::{
    output::{artifact_error, selected_path},
    *,
};
use sightparcel_artifact::{
    commit_directory, prepare_directory, prepare_revision, read_canvas, ArtifactKind, ArtifactSpec,
    ConversionConfidence, Manifest, Revision, UuidV4,
};
use sightparcel_core::{
    estimate_work, Annotation, AnnotationGeometry as Shape, Cap, Editor, Join, Rect, SubPixelPoint,
    SubPixelRect,
};
use std::{
    io::Read,
    path::{Path, PathBuf},
};

#[repr(C)]
#[derive(Clone, Copy)]
pub struct CapturePoint {
    pub x16: i64,
    pub y16: i64,
}
#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct CaptureEdit {
    pub abi_major: u32,
    pub abi_minor: u32,
    pub struct_size: u32,
    pub command: u32,
    pub index: u32,
    pub rgba: u32,
    pub width16: u32,
    pub reserved: u32,
    pub generation: u64,
    pub version: u64,
    pub count: u64,
}
#[repr(C)]
#[derive(Default)]
pub struct CaptureEditorInfo {
    pub version: u64,
    pub rgba_len: u64,
    pub width: u32,
    pub height: u32,
    pub layers: u32,
    pub assumed_srgb: u32,
}
#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct CaptureGeometryInfo {
    pub version: u64,
    pub items: u64,
    pub points: u64,
    pub width: u32,
    pub height: u32,
    pub assumed_srgb: u32,
    pub reserved: u32,
}
#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct CaptureAnnotation {
    pub kind: u32,
    pub stroke_width16: u32,
    pub rgba: u32,
    pub index: u32,
    pub reserved: u32,
    pub x0_16: i64,
    pub y0_16: i64,
    pub x1_16: i64,
    pub y1_16: i64,
    pub point_offset: u64,
    pub point_count: u64,
}

const RECT: u32 = 1;
const LINE: u32 = 2;
const ARROW: u32 = 3;
const PEN: u32 = 4;
const UNDO: u32 = 5;
const REDO: u32 = 6;
const REMOVE: u32 = 7;

pub(crate) struct Document {
    pub(crate) editor: Editor,
    pub(crate) original: Option<(PathBuf, Manifest, Reservation)>,
    pub(crate) crop: Rect,
    pub(crate) confidence: ConversionConfidence,
    pub(crate) scroll: Option<sightparcel_artifact::ScrollMetadata>,
}

pub(crate) fn fresh() -> Call<UuidV4> {
    // The internal ABI targets macOS. Never use file names or source IDs as seeds.
    let mut bytes = [0; 16];
    std::fs::File::open("/dev/urandom")
        .and_then(|mut f| f.read_exact(&mut bytes))
        .map_err(|_| IO)?;
    Ok(UuidV4::from_random_bytes(bytes))
}

pub(crate) fn confidence_for(
    color: Option<sightparcel_core::display::Color>,
    assumed_srgb: u32,
) -> Call<ConversionConfidence> {
    use sightparcel_core::display::Color;
    match (color, assumed_srgb) {
        (Some(Color::VerifiedSrgb), 0) => Ok(ConversionConfidence::Verified),
        (Some(Color::ConvertedToSrgb), 0) => Ok(ConversionConfidence::Converted),
        (Some(Color::AssumedSrgb), 1) => Ok(ConversionConfidence::AssumedSrgb),
        (Some(Color::Unknown), _) => Err(COLOR),
        (Some(_), _) => Err(INVALID),
        (None, 0) => Ok(ConversionConfidence::Converted),
        (None, 1) => Ok(ConversionConfidence::AssumedSrgb),
        (None, _) => Err(INVALID),
    }
}

fn kind(a: &Annotation) -> u32 {
    if !a.visible {
        return 0;
    }
    match a.geometry {
        Shape::Rect(_) => RECT,
        Shape::Line { .. } => LINE,
        Shape::Arrow { .. } => ARROW,
        Shape::Pen(_) => PEN,
        _ => 0,
    }
}

fn geometry_point_count(a: &Annotation) -> usize {
    if kind(a) == PEN {
        if let Shape::Pen(p) = &a.geometry {
            return p.len();
        }
    }
    0
}

// Bound temporary clones of layer data independently of the pixel buffers.
fn layer_storage(items: &[Annotation]) -> Call<Reservation> {
    let bytes = items
        .iter()
        .map(|item| {
            let extra = match &item.geometry {
                Shape::Pen(p) => size_of_val(p.as_slice()),
                _ => 0,
            };
            size_of::<Annotation>() + item.id.len() + extra
        })
        .sum::<usize>();
    BUDGET.reserve(bytes.max(1)).map_err(core_error)
}

impl CapturePoint {
    fn source(self, crop: Rect) -> Call<SubPixelPoint> {
        let coord = |v: i64, origin: i64, side: u32| {
            if !(0..=i64::from(side) * 16).contains(&v) {
                return Err(INVALID);
            }
            i64::try_from(i128::from(origin) * 16 + i128::from(v)).map_err(|_| LIMIT)
        };
        Ok(SubPixelPoint {
            x_16: coord(self.x16, crop.x(), crop.width())?,
            y_16: coord(self.y16, crop.y(), crop.height())?,
        })
    }
}

impl CaptureEdit {
    fn shape(&self, crop: Rect, points: &[CapturePoint]) -> Call<Shape> {
        let start = points[0].source(crop)?;
        let end = points[1].source(crop)?;
        Ok(match self.command {
            RECT => Shape::Rect(SubPixelRect {
                x_16: start.x_16.min(end.x_16),
                y_16: start.y_16.min(end.y_16),
                width_16: u32::try_from(start.x_16.abs_diff(end.x_16)).map_err(|_| LIMIT)?,
                height_16: u32::try_from(start.y_16.abs_diff(end.y_16)).map_err(|_| LIMIT)?,
            }),
            LINE => Shape::Line { start, end },
            ARROW => Shape::Arrow { start, end },
            PEN => Shape::Pen(
                points
                    .iter()
                    .map(|p| p.source(crop))
                    .collect::<Call<Vec<_>>>()?,
            ),
            _ => return Err(INVALID),
        })
    }
}

impl Document {
    fn apply(&mut self, t: &CaptureToken, d: &CaptureEdit, points: &[CapturePoint]) -> Call {
        if self.editor.version() != d.version {
            return Err(STALE);
        }
        let index = d.index as usize;
        let items = self.editor.annotations();
        let change = match d.command {
            UNDO | REDO => None,
            REMOVE if items.get(index).is_some_and(|a| a.visible) => None,
            RECT | LINE | ARROW | PEN => {
                let geometry = d.shape(self.crop, points)?;
                let append = d.index == u32::MAX;
                let mut item = if append {
                    if items.len() >= 4096 {
                        return Err(LIMIT);
                    }
                    Annotation {
                        id: fresh()?.as_str().to_owned(),
                        order: items.len() as u32,
                        visible: true,
                        stroke_width_16: d.width16,
                        color: d.rgba.to_be_bytes(),
                        cap: Cap::Round,
                        join: Join::Round,
                        fill: None,
                        geometry,
                    }
                } else {
                    let mut previous = items
                        .get(index)
                        .filter(|a| kind(a) == d.command)
                        .ok_or(INVALID)?
                        .clone();
                    previous.geometry = geometry;
                    previous
                };
                item.stroke_width_16 = d.width16;
                item.color = d.rgba.to_be_bytes();
                // Preflight before adding an undo entry. A budget failure leaves
                // the existing preview, history cursor and version usable.
                let _charge = layer_storage(items)?;
                let mut next = Vec::with_capacity(items.len() + 1);
                next.extend_from_slice(items);
                if append {
                    next.push(item.clone());
                } else {
                    next[index] = item.clone();
                }
                estimate_work(
                    self.editor.source().bounds(),
                    self.crop,
                    &next,
                    t.op.cancellation(),
                    Default::default(),
                )
                .map_err(core_error)?;
                Some(item)
            }
            _ => return Err(INVALID),
        };
        // Cancellation competes only with a bounded in-memory journal update.
        let mode = t.mode.lock().map_err(|_| PANIC)?;
        if *mode != Mode::Preparing {
            return Err(CANCELLED);
        }
        match (d.command, change) {
            (UNDO, _) => self.editor.undo(),
            (REDO, _) => self.editor.redo(),
            (REMOVE, _) => self.editor.remove(index),
            (_, Some(a)) if d.index == u32::MAX => self.editor.push(a),
            (_, Some(a)) => self.editor.replace(index, a),
            _ => return Err(INVALID),
        }
        .map_err(core_error)
    }

    fn write(&self, a: &mut Action, t: &CaptureToken, share: bool, dest: &Path) -> Call {
        let _charge = layer_storage(self.editor.annotations())?;
        let id = fresh()?;
        let artifact = if share {
            let spec = ArtifactSpec::FlattenedShare {
                artifact_id: fresh()?,
                revision_id: id,
                revision: 1,
                required_features: vec![],
                rendered_id: "rendered".into(),
                rendered_pixels: a.pixels.as_ref().ok_or(STALE)?,
            };
            prepare_directory(&mut a.core, &t.op, spec)
        } else if let Some((original, expected, _)) = &self.original {
            let next = Revision {
                id,
                branch: None,
                crop: self.crop,
                annotations: self.editor.annotations().to_vec(),
            };
            prepare_revision(&mut a.core, &t.op, original, expected, next, &BUDGET)
        } else if let Some(scroll) = self.scroll {
            let spec = ArtifactSpec::Scroll {
                artifact_id: fresh()?,
                revision_id: id,
                source_pixels: self.editor.source(),
                conversion_confidence: self.confidence,
                scroll,
                crop: self.crop,
                annotations: self.editor.annotations().to_vec(),
            };
            prepare_directory(&mut a.core, &t.op, spec)
        } else {
            let spec = ArtifactSpec::Editable {
                artifact_id: fresh()?,
                revision_id: id,
                revision: 1,
                required_features: vec![],
                source_id: "source".into(),
                source_pixels: self.editor.source(),
                conversion_confidence: self.confidence,
                crop: self.crop,
                annotations: self.editor.annotations().to_vec(),
                derived: vec![],
            };
            prepare_directory(&mut a.core, &t.op, spec)
        }
        .map_err(artifact_error)?;
        commit_directory(&mut a.core, &artifact, dest).map_err(artifact_error)
    }
}

/// # Safety
/// Hold live owner session and ticket handles for this call.
#[no_mangle]
pub unsafe extern "C" fn capture_editor_start(
    s: *mut CaptureSession,
    t: *const CaptureToken,
    generation: u64,
    assumed_srgb: u32,
) -> FfiStatus {
    guard(|| {
        // SAFETY: caller holds both handles until return.
        let (s, t) = unsafe { (input(s)?, input(t)?) };
        s.editing(t, generation, |a, doc| {
            if doc.is_some() || a.png.is_some() || !a.staged_frames.is_empty() {
                return Err(BUSY);
            }
            let confidence = confidence_for(a.color, assumed_srgb)?;
            let scroll = a.scroll_meta.take();
            let source = a.take_pixels().ok_or(STALE)?;
            let crop = source.bounds();
            let editor = Editor::open(source, vec![]).map_err(core_error)?;
            t.pending()?;
            *doc = Some(Document {
                editor,
                original: None,
                crop,
                confidence,
                scroll,
            });
            Ok(())
        })
    })
}

/// # Safety
/// Retain handles and the chosen local path (len readable bytes) until return.
#[no_mangle]
pub unsafe extern "C" fn capture_editor_load(
    s: *mut CaptureSession,
    t: *const CaptureToken,
    generation: u64,
    path: *const u8,
    len: u64,
) -> FfiStatus {
    guard(|| {
        // SAFETY: handles and path are borrowed only for this call.
        let (s, t, path) = unsafe { (input(s)?, input(t)?, selected_path(path, len, "capart")?) };
        s.editing(t, generation, |a, doc| {
            if doc.is_some() || a.has_selection() || !a.staged_frames.is_empty() {
                return Err(BUSY);
            }
            let cancel = t.op.cancellation();
            let (manifest, source) = read_canvas(path, &BUDGET, cancel).map_err(artifact_error)?;
            if manifest.kind != ArtifactKind::Editable {
                return Err(INVALID);
            }
            let confidence = manifest
                .source
                .as_ref()
                .ok_or(INVALID)?
                .conversion_confidence;
            let crop = manifest.crop;
            let lease = layer_storage(&manifest.annotations)?;
            let editor = Editor::open(source, manifest.annotations.clone()).map_err(core_error)?;
            estimate_work(
                editor.source().bounds(),
                crop,
                editor.annotations(),
                cancel,
                Default::default(),
            )
            .map_err(core_error)?;
            t.pending()?;
            *doc = Some(Document {
                editor,
                crop,
                confidence,
                scroll: manifest.source.as_ref().and_then(|s| s.scroll),
                original: Some((path.to_owned(), manifest, lease)),
            });
            Ok(())
        })
    })
}

/// # Safety
/// Supply live handles, a full POD and count aligned, initialized points.
/// The points pointer may be null only for a zero count.
#[no_mangle]
pub unsafe extern "C" fn capture_editor_apply(
    s: *mut CaptureSession,
    t: *const CaptureToken,
    desc: *const CaptureEdit,
    points: *const CapturePoint,
) -> FfiStatus {
    guard(|| {
        // SAFETY: caller guarantees aligned, complete inputs.
        let (s, t, d) = unsafe { (input(s)?, input(t)?, input(desc)?) };
        if d.abi_major != 1
            || !(1..=5).contains(&d.abi_minor)
            || d.struct_size as usize != size_of::<CaptureEdit>()
        {
            return Err(VERSION);
        }
        if d.reserved != 0 {
            return Err(INVALID);
        }
        match d.command {
            RECT | LINE | ARROW if d.count == 2 => (),
            PEN if (2..=8192).contains(&d.count) => (),
            REMOVE | UNDO | REDO if d.count == 0 => (),
            _ => return Err(INVALID),
        }
        let pts = if d.count == 0 {
            &[][..]
        } else {
            if points.is_null() || !points.is_aligned() {
                return Err(INVALID);
            }
            // SAFETY: count is bounded and caller owns this many complete PODs.
            unsafe { std::slice::from_raw_parts(points, d.count as usize) }
        };
        s.editing(t, d.generation, |a, doc| {
            if a.has_selection() || !a.staged_frames.is_empty() {
                return Err(STALE);
            }
            doc.as_mut().ok_or(STALE)?.apply(t, d, pts)
        })
    })
}

/// # Safety
/// Supply live handles and an exclusive, disjoint output slot of the indicated size.
#[no_mangle]
pub unsafe extern "C" fn capture_editor_render(
    s: *mut CaptureSession,
    t: *const CaptureToken,
    generation: u64,
    info_size: u32,
    out: *mut CaptureEditorInfo,
) -> FfiStatus {
    guard(|| {
        if info_size as usize != size_of::<CaptureEditorInfo>() {
            return Err(VERSION);
        }
        // SAFETY: full, independent output slot and live owner handles.
        let (out, s, t) = unsafe { (initialize(out)?, input(s)?, input(t)?) };
        s.editing(t, generation, |a, doc| {
            if a.has_selection() || !a.staged_frames.is_empty() {
                return Err(STALE);
            }
            let doc = doc.as_ref().ok_or(STALE)?;
            let version = doc.editor.version();
            let pixels = doc
                .editor
                .render(version, doc.crop, t.op.cancellation())
                .map_err(core_error)?
                .into_local();
            t.pending()?;
            *out = CaptureEditorInfo {
                version,
                rgba_len: pixels.bytes().len() as u64,
                width: doc.crop.width(),
                height: doc.crop.height(),
                layers: doc.editor.annotations().len() as u32,
                assumed_srgb: u32::from(doc.confidence == ConversionConfidence::AssumedSrgb),
            };
            a.pixels = Some(pixels);
            a.preview = Some(version);
            Ok(())
        })
    })
}

/// # Safety
/// Provide live handles and disjoint writable capacity bytes and length slot.
#[no_mangle]
pub unsafe extern "C" fn capture_editor_layers(
    s: *mut CaptureSession,
    t: *const CaptureToken,
    generation: u64,
    dst: *mut u8,
    capacity: u64,
    out: *mut u64,
) -> FfiStatus {
    guard(|| {
        // SAFETY: caller retains all storage throughout this call.
        let (out, s, t) = unsafe { (initialize(out)?, input(s)?, input(t)?) };
        s.editing(t, generation, |a, doc| {
            let doc = doc.as_ref().ok_or(STALE)?;
            if a.preview != Some(doc.editor.version()) {
                return Err(STALE);
            }
            let kinds: Vec<u8> = doc
                .editor
                .annotations()
                .iter()
                .map(|a| kind(a) as u8)
                .collect();
            if kinds.is_empty() {
                return Ok(());
            }
            // SAFETY: caller supplies independent output storage.
            unsafe { output::copy(&kinds, dst, capacity, out) }
        })
    })
}

/// # Safety
/// Supply live handles and one exclusive output slot of info_size bytes.
#[no_mangle]
pub unsafe extern "C" fn capture_editor_geometry_info(
    s: *mut CaptureSession,
    t: *const CaptureToken,
    generation: u64,
    info_size: u32,
    out: *mut CaptureGeometryInfo,
) -> FfiStatus {
    guard(|| {
        if info_size as usize != size_of::<CaptureGeometryInfo>() {
            return Err(VERSION);
        }
        // SAFETY: full independent output slot and live handles.
        let (out, s, t) = unsafe { (initialize(out)?, input(s)?, input(t)?) };
        s.editing(t, generation, |a, doc| {
            let doc = doc.as_ref().ok_or(STALE)?;
            if a.preview != Some(doc.editor.version()) {
                return Err(STALE);
            }
            let items = doc.editor.annotations();
            let points = items.iter().try_fold(0u64, |sum, a| {
                sum.checked_add(geometry_point_count(a) as u64).ok_or(LIMIT)
            })?;
            *out = CaptureGeometryInfo {
                version: doc.editor.version(),
                items: items.len() as u64,
                points,
                width: doc.crop.width(),
                height: doc.crop.height(),
                assumed_srgb: u32::from(doc.confidence == ConversionConfidence::AssumedSrgb),
                reserved: 0,
            };
            Ok(())
        })
    })
}

/// # Safety
/// Provide live handles, distinct writable length slots and exclusive storage
/// for the capacities reported by geometry_info.
#[no_mangle]
pub unsafe extern "C" fn capture_editor_geometry_copy(
    s: *mut CaptureSession,
    t: *const CaptureToken,
    generation: u64,
    items: *mut CaptureAnnotation,
    item_capacity: u64,
    points: *mut CapturePoint,
    point_capacity: u64,
    out_items: *mut u64,
    out_points: *mut u64,
) -> FfiStatus {
    guard(|| {
        // SAFETY: caller provides independent writable length slots and handles.
        let (out_items, out_points, s, t) = unsafe {
            (
                initialize(out_items)?,
                initialize(out_points)?,
                input(s)?,
                input(t)?,
            )
        };
        s.editing(t, generation, |a, doc| {
            let doc = doc.as_ref().ok_or(STALE)?;
            if a.preview != Some(doc.editor.version()) {
                return Err(STALE);
            }
            let list = doc.editor.annotations();
            let count = list.len();
            let total = list.iter().try_fold(0u64, |sum, a| {
                sum.checked_add(geometry_point_count(a) as u64).ok_or(LIMIT)
            })?;
            *out_items = count as u64;
            *out_points = total;
            let item_cap = length(item_capacity)?;
            let point_cap = length(point_capacity)?;
            if item_cap < count || point_cap < total as usize {
                return Err(CAPACITY);
            }
            let item_bytes = count
                .checked_mul(size_of::<CaptureAnnotation>())
                .ok_or(LIMIT)?;
            let point_bytes = (total as usize)
                .checked_mul(size_of::<CapturePoint>())
                .ok_or(LIMIT)?;
            if item_bytes > 0 {
                if items.is_null() || !items.is_aligned() {
                    return Err(INVALID);
                }
                // SAFETY: linear ownership is checked before any output write.
                output::disjoint(items.cast::<u8>(), item_bytes, out_items)?;
                output::disjoint(items.cast::<u8>(), item_bytes, out_points)?;
            }
            if point_bytes > 0 {
                if points.is_null() || !points.is_aligned() {
                    return Err(INVALID);
                }
                output::disjoint(points.cast::<u8>(), point_bytes, out_items)?;
                output::disjoint(points.cast::<u8>(), point_bytes, out_points)?;
            }
            if item_bytes > 0 && point_bytes > 0 {
                output::disjoint(points.cast::<u8>(), point_bytes, items)?;
            }
            let ox = i128::from(doc.crop.x()) * 16;
            let oy = i128::from(doc.crop.y()) * 16;
            let local = |v: i64, origin: i128| -> Call<i64> {
                i64::try_from(i128::from(v) - origin).map_err(|_| LIMIT)
            };
            let mut written = 0usize;
            if count > 0 {
                // SAFETY: caller supplies capacity for `count` items and disjoint storage.
                let dst = unsafe { std::slice::from_raw_parts_mut(items, count) };
                for (index, a) in list.iter().enumerate() {
                    let k = kind(a);
                    let mut item = CaptureAnnotation {
                        kind: k,
                        stroke_width16: a.stroke_width_16,
                        rgba: u32::from_be_bytes(a.color),
                        index: index as u32,
                        ..CaptureAnnotation::default()
                    };
                    if k != 0 {
                        match &a.geometry {
                            Shape::Rect(r) if k == RECT => {
                                let x0 = local(r.x_16, ox)?;
                                let y0 = local(r.y_16, oy)?;
                                item.x0_16 = x0;
                                item.y0_16 = y0;
                                item.x1_16 = x0.checked_add(i64::from(r.width_16)).ok_or(LIMIT)?;
                                item.y1_16 = y0.checked_add(i64::from(r.height_16)).ok_or(LIMIT)?;
                            }
                            Shape::Line { start, end } | Shape::Arrow { start, end }
                                if k == LINE || k == ARROW =>
                            {
                                item.x0_16 = local(start.x_16, ox)?;
                                item.y0_16 = local(start.y_16, oy)?;
                                item.x1_16 = local(end.x_16, ox)?;
                                item.y1_16 = local(end.y_16, oy)?;
                            }
                            Shape::Pen(p) if k == PEN => {
                                if written + p.len() > point_cap {
                                    return Err(CAPACITY);
                                }
                                item.point_offset = written as u64;
                                item.point_count = p.len() as u64;
                                if let (Some(first), Some(last)) = (p.first(), p.last()) {
                                    item.x0_16 = local(first.x_16, ox)?;
                                    item.y0_16 = local(first.y_16, oy)?;
                                    item.x1_16 = local(last.x_16, ox)?;
                                    item.y1_16 = local(last.y_16, oy)?;
                                }
                                // SAFETY: capacity checked above and storage is aligned, disjoint and writable.
                                let dst = unsafe {
                                    std::slice::from_raw_parts_mut(points.add(written), p.len())
                                };
                                for (slot, point) in dst.iter_mut().zip(p) {
                                    *slot = CapturePoint {
                                        x16: local(point.x_16, ox)?,
                                        y16: local(point.y_16, oy)?,
                                    };
                                }
                                written += p.len();
                            }
                            _ => {}
                        }
                    }
                    dst[index] = item;
                }
            }
            Ok(())
        })
    })
}

/// # Safety
/// Supply live handles and len readable bytes for a new selected local path.
#[no_mangle]
pub unsafe extern "C" fn capture_editor_save(
    s: *mut CaptureSession,
    t: *const CaptureToken,
    generation: u64,
    version: u64,
    kind: u32,
    path: *const u8,
    len: u64,
) -> FfiStatus {
    guard(|| {
        if kind > 1 {
            return Err(INVALID);
        }
        // SAFETY: handles and selected path live until return.
        let (s, t, dest) = unsafe { (input(s)?, input(t)?, selected_path(path, len, "capart")?) };
        s.editing(t, generation, |a, doc| {
            let doc = doc.as_ref().ok_or(STALE)?;
            if a.preview != Some(version) || doc.editor.version() != version || a.png.is_some() {
                return Err(STALE);
            }
            output::check_output_parent(dest)?;
            t.file(|| doc.write(a, t, kind == 1, dest))
        })
    })
}

/// # Safety
/// Call on the live owner session between tickets.
#[no_mangle]
pub unsafe extern "C" fn capture_editor_close(s: *mut CaptureSession) -> FfiStatus {
    guard(|| {
        // SAFETY: caller holds a live handle for the duration.
        unsafe { input(s) }?.discard_document()
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn local_points_include_the_signed_crop_offset() {
        let crop = Rect::new(-9, -3, 20, 6).unwrap();
        let p = CapturePoint { x16: 35, y16: 19 };
        assert_eq!(
            p.source(crop),
            Ok(SubPixelPoint {
                x_16: -109,
                y_16: -29
            })
        );
        let outside = CapturePoint { x16: 321, y16: 1 };
        assert_eq!(outside.source(crop), Err(INVALID));
        let far = Rect::new(i64::MIN, 0, 20, 6).unwrap();
        assert_eq!(p.source(far), Err(LIMIT));
    }
}
