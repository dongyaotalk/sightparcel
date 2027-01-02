//! A session owns at most one selection. Output pixels live on a single ticket.
use crate::{
    output::{artifact_error, selected_path},
    *,
};
use sightparcel_artifact::{
    commit_directory, prepare_directory, prepare_revision_with_masks, read_canvas_with_masks,
    ArtifactKind, ArtifactSpec, ConversionConfidence, Manifest, MaskResourceSpec, Revision, UuidV4,
};
use sightparcel_core::{
    estimate_work, Annotation, AnnotationGeometry as Shape, Cap, Editor, Join, Pixels, Rect,
    SubPixelPoint, SubPixelRect, MAX_FONT_SIZE_16, MAX_MASK_PIXELS, MAX_MASK_SIDE,
    MAX_MOSAIC_BLOCK_PX, MAX_STEP_NUMBER, MAX_TEXT_BYTES, MIN_FONT_SIZE_16, MIN_MOSAIC_BLOCK_PX,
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

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct CaptureEditV2 {
    pub abi_major: u32,
    pub abi_minor: u32,
    pub struct_size: u32,
    pub command: u32,
    pub index: u32,
    pub rgba: u32,
    pub fill_rgba: u32,
    pub width16: u32,
    pub flags: u32,
    pub aux: u32,
    pub reserved: u32,
    pub reserved2: u32,
    pub generation: u64,
    pub version: u64,
    pub count: u64,
    pub text_len: u64,
    pub mask_len: u64,
    pub mask_width: u32,
    pub mask_height: u32,
    pub reserved3: u32,
    pub reserved4: u32,
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct CaptureGeometryInfoV2 {
    pub version: u64,
    pub items: u64,
    pub points: u64,
    pub text_bytes: u64,
    pub width: u32,
    pub height: u32,
    pub assumed_srgb: u32,
    pub reserved: u32,
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
pub struct CaptureAnnotationV2 {
    pub kind: u32,
    pub stroke_width16: u32,
    pub rgba: u32,
    pub fill_rgba: u32,
    pub index: u32,
    pub flags: u32,
    pub aux: u32,
    pub reserved: u32,
    pub x0_16: i64,
    pub y0_16: i64,
    pub x1_16: i64,
    pub y1_16: i64,
    pub point_offset: u64,
    pub point_count: u64,
    pub text_offset: u64,
    pub text_count: u64,
    pub mask_width: u32,
    pub mask_height: u32,
    pub reserved2: u32,
    pub reserved3: u32,
}

const FILL_FLAG: u32 = 1;

const RECT: u32 = 1;
const LINE: u32 = 2;
const ARROW: u32 = 3;
const PEN: u32 = 4;
const UNDO: u32 = 5;
const REDO: u32 = 6;
const REMOVE: u32 = 7;
const ELLIPSE: u32 = 8;
const HIGHLIGHT: u32 = 9;
const MOSAIC: u32 = 10;
const STEP: u32 = 11;
const TEXT: u32 = 12;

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
        Shape::Ellipse(_) => ELLIPSE,
        Shape::Highlight(_) => HIGHLIGHT,
        Shape::Mosaic { .. } => MOSAIC,
        Shape::Step { .. } => STEP,
        Shape::Text { .. } => TEXT,
        _ => 0,
    }
}

fn kind_v1(a: &Annotation) -> u32 {
    match kind(a) {
        RECT | LINE | ARROW | PEN => kind(a),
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

impl CaptureEditV2 {
    fn box_rect(&self, crop: Rect, points: &[CapturePoint]) -> Call<SubPixelRect> {
        let (a, b) = (points[0].source(crop)?, points[1].source(crop)?);
        let x = a.x_16.min(b.x_16);
        let y = a.y_16.min(b.y_16);
        let width = u32::try_from(a.x_16.abs_diff(b.x_16)).map_err(|_| LIMIT)?;
        let height = u32::try_from(a.y_16.abs_diff(b.y_16)).map_err(|_| LIMIT)?;
        if width == 0 || height == 0 {
            return Err(INVALID);
        }
        Ok(SubPixelRect {
            x_16: x,
            y_16: y,
            width_16: width,
            height_16: height,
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

    fn apply_v2(
        &mut self,
        t: &CaptureToken,
        d: &CaptureEditV2,
        points: &[CapturePoint],
        text: &[u8],
        mask: &[u8],
    ) -> Call {
        if self.editor.version() != d.version {
            return Err(STALE);
        }
        let index = d.index as usize;
        let items = self.editor.annotations();
        if matches!(d.command, UNDO | REDO) {
            let mode = t.mode.lock().map_err(|_| PANIC)?;
            if *mode != Mode::Preparing {
                return Err(CANCELLED);
            }
            return match d.command {
                UNDO => self.editor.undo().map_err(core_error),
                _ => self.editor.redo().map_err(core_error),
            };
        }
        if d.command == REMOVE {
            if items.get(index).is_none_or(|a| !a.visible) {
                return Err(INVALID);
            }
            let mode = t.mode.lock().map_err(|_| PANIC)?;
            if *mode != Mode::Preparing {
                return Err(CANCELLED);
            }
            return self.editor.remove(index).map_err(core_error);
        }
        if d.flags & !FILL_FLAG != 0 {
            return Err(INVALID);
        }
        let has_fill = d.flags & FILL_FLAG != 0;
        let append = d.index == u32::MAX;
        let existing = if append {
            None
        } else {
            Some(
                items
                    .get(index)
                    .filter(|a| kind(a) == d.command)
                    .ok_or(INVALID)?
                    .clone(),
            )
        };
        let (geometry, new_mask): (Shape, Option<(String, Pixels)>) = match d.command {
            RECT => {
                let r = d.box_rect(self.crop, points)?;
                (Shape::Rect(r), None)
            }
            ELLIPSE => {
                let r = d.box_rect(self.crop, points)?;
                (Shape::Ellipse(r), None)
            }
            HIGHLIGHT => {
                let r = d.box_rect(self.crop, points)?;
                (Shape::Highlight(r), None)
            }
            LINE | ARROW => {
                let start = points[0].source(self.crop)?;
                let end = points[1].source(self.crop)?;
                if start == end || has_fill {
                    return Err(INVALID);
                }
                (
                    if d.command == LINE {
                        Shape::Line { start, end }
                    } else {
                        Shape::Arrow { start, end }
                    },
                    None,
                )
            }
            PEN => {
                if has_fill {
                    return Err(INVALID);
                }
                let pts = points
                    .iter()
                    .map(|p| p.source(self.crop))
                    .collect::<Call<Vec<_>>>()?;
                (Shape::Pen(pts), None)
            }
            MOSAIC => {
                if has_fill {
                    return Err(INVALID);
                }
                let r = d.box_rect(self.crop, points)?;
                if d.aux == 0
                    || d.aux == u32::MAX
                    || !(MIN_MOSAIC_BLOCK_PX..=MAX_MOSAIC_BLOCK_PX).contains(&d.aux)
                {
                    return Err(INVALID);
                }
                (
                    Shape::Mosaic {
                        rect: r,
                        block_size_px: d.aux,
                    },
                    None,
                )
            }
            STEP => {
                if has_fill {
                    return Err(INVALID);
                }
                let r = d.box_rect(self.crop, points)?;
                if r.width_16 != r.height_16 || d.aux == 0 || d.aux > MAX_STEP_NUMBER {
                    return Err(INVALID);
                }
                (
                    Shape::Step {
                        rect: r,
                        number: d.aux,
                    },
                    None,
                )
            }
            TEXT => {
                if has_fill || d.aux < MIN_FONT_SIZE_16 || d.aux > MAX_FONT_SIZE_16 {
                    return Err(INVALID);
                }
                let r = d.box_rect(self.crop, points)?;
                if r.x_16.rem_euclid(16) != 0
                    || r.y_16.rem_euclid(16) != 0
                    || r.width_16 % 16 != 0
                    || r.height_16 % 16 != 0
                {
                    return Err(INVALID);
                }
                let value = std::str::from_utf8(text).map_err(|_| INVALID)?.to_owned();
                let (mask_id, created) = if d.mask_len > 0 {
                    let w = d.mask_width as usize;
                    if d.mask_width == 0
                        || d.mask_height == 0
                        || d.mask_width > MAX_MASK_SIDE
                        || d.mask_height > MAX_MASK_SIDE
                        || u64::from(d.mask_width) * u64::from(d.mask_height) > MAX_MASK_PIXELS
                        || r.width_16 / 16 != d.mask_width
                        || r.height_16 / 16 != d.mask_height
                        || d.mask_len != u64::from(d.mask_width) * u64::from(d.mask_height) * 4
                    {
                        return Err(INVALID);
                    }
                    let bounds =
                        Rect::new(0, 0, d.mask_width, d.mask_height).map_err(core_error)?;
                    let pixels =
                        Pixels::from_rgba(&BUDGET, bounds, w * 4, mask, t.op.cancellation())
                            .map_err(core_error)?;
                    let id = format!("mask-{}", fresh()?.as_str());
                    (id.clone(), Some((id, pixels)))
                } else {
                    match existing.as_ref().map(|a| &a.geometry) {
                        Some(Shape::Text {
                            rect: prev_rect,
                            text: prev_text,
                            font_size_16: prev_size,
                            mask_resource_id,
                        }) if *prev_text == value
                            && *prev_size == d.aux
                            && prev_rect.width_16 == r.width_16
                            && prev_rect.height_16 == r.height_16 =>
                        {
                            (mask_resource_id.clone(), None)
                        }
                        _ => return Err(INVALID),
                    }
                };
                (
                    Shape::Text {
                        rect: r,
                        text: value,
                        font_size_16: d.aux,
                        mask_resource_id: mask_id,
                    },
                    created,
                )
            }
            _ => return Err(INVALID),
        };
        let fill = if has_fill {
            if !matches!(
                geometry,
                Shape::Rect(_) | Shape::Ellipse(_) | Shape::Highlight(_)
            ) {
                return Err(INVALID);
            }
            Some(d.fill_rgba.to_be_bytes())
        } else {
            None
        };
        let mut item = if let Some(mut previous) = existing {
            previous.geometry = geometry;
            previous
        } else {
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
        };
        item.stroke_width_16 = d.width16;
        item.color = d.rgba.to_be_bytes();
        item.fill = fill;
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
        // Reject cancellation before installing a new mask so a cancelled
        // request cannot leave an orphan resource on the ledger.
        let mode = t.mode.lock().map_err(|_| PANIC)?;
        if *mode != Mode::Preparing {
            return Err(CANCELLED);
        }
        drop(mode);
        if let Some((id, pixels)) = new_mask {
            self.editor.insert_mask(id, pixels).map_err(core_error)?;
        }
        let result = if append {
            self.editor.push(item)
        } else {
            self.editor.replace(index, item)
        };
        if result.is_err() {
            // The transaction did not become current or reachable history.
            self.editor.prune_masks();
        }
        result.map_err(core_error)
    }

    fn write(&self, a: &mut Action, t: &CaptureToken, share: bool, dest: &Path) -> Call {
        let _charge = layer_storage(self.editor.annotations())?;
        let id = fresh()?;
        // Editable files retain only masks referenced by current layers. Masks
        // kept solely for undo/redo stay in memory and are never serialized.
        let current_masks: std::collections::BTreeSet<&str> = self
            .editor
            .annotations()
            .iter()
            .filter_map(|a| match &a.geometry {
                Shape::Text {
                    mask_resource_id, ..
                } => Some(mask_resource_id.as_str()),
                _ => None,
            })
            .collect();
        let mask_specs: Vec<MaskResourceSpec<'_>> = self
            .editor
            .masks()
            .iter()
            .filter(|(id, _)| current_masks.contains(id.as_str()))
            .map(|(id, pixels)| MaskResourceSpec {
                id: id.clone(),
                pixels,
            })
            .collect();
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
            prepare_revision_with_masks(
                &mut a.core,
                &t.op,
                original,
                expected,
                next,
                mask_specs,
                &BUDGET,
            )
        } else if let Some(scroll) = self.scroll {
            let spec = ArtifactSpec::Scroll {
                artifact_id: fresh()?,
                revision_id: id,
                source_pixels: self.editor.source(),
                conversion_confidence: self.confidence,
                scroll,
                crop: self.crop,
                annotations: self.editor.annotations().to_vec(),
                masks: mask_specs,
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
                masks: mask_specs,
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
            let (manifest, source, masks) =
                read_canvas_with_masks(path, &BUDGET, cancel).map_err(artifact_error)?;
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
            let editor = Editor::open_with_masks(source, manifest.annotations.clone(), masks)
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
            || !(1..=6).contains(&d.abi_minor)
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

fn box_local(b: &SubPixelRect, ox: i128, oy: i128) -> Call<(i64, i64, i64, i64)> {
    let local = |v: i64, origin: i128| -> Call<i64> {
        i64::try_from(i128::from(v) - origin).map_err(|_| LIMIT)
    };
    let x0 = local(b.x_16, ox)?;
    let y0 = local(b.y_16, oy)?;
    let x1 = x0.checked_add(i64::from(b.width_16)).ok_or(LIMIT)?;
    let y1 = y0.checked_add(i64::from(b.height_16)).ok_or(LIMIT)?;
    Ok((x0, y0, x1, y1))
}

/// # Safety
/// Supply live handles, a full POD and bounded aligned points, UTF-8 and mask bytes.
#[no_mangle]
pub unsafe extern "C" fn capture_editor_apply_v2(
    s: *mut CaptureSession,
    t: *const CaptureToken,
    desc: *const CaptureEditV2,
    points: *const CapturePoint,
    text: *const u8,
    mask: *const u8,
) -> FfiStatus {
    guard(|| {
        // SAFETY: caller guarantees aligned, complete inputs for the declared lengths.
        let (s, t, d) = unsafe { (input(s)?, input(t)?, input(desc)?) };
        if d.abi_major != 1
            || d.abi_minor != 6
            || d.struct_size as usize != size_of::<CaptureEditV2>()
        {
            return Err(VERSION);
        }
        if d.reserved != 0
            || d.reserved2 != 0
            || d.reserved3 != 0
            || d.reserved4 != 0
            || d.flags & !FILL_FLAG != 0
        {
            return Err(INVALID);
        }
        match d.command {
            RECT | ELLIPSE | HIGHLIGHT | LINE | ARROW | MOSAIC | STEP | TEXT if d.count == 2 => {}
            PEN if (2..=8192).contains(&d.count) => {}
            REMOVE | UNDO | REDO if d.count == 0 => {}
            _ => return Err(INVALID),
        }
        let pts = if d.count == 0 {
            &[][..]
        } else {
            if points.is_null() || !points.is_aligned() {
                return Err(INVALID);
            }
            // SAFETY: bounded by command validation above and caller-owned.
            unsafe { std::slice::from_raw_parts(points, d.count as usize) }
        };
        if d.command != TEXT {
            if d.text_len != 0 || d.mask_len != 0 || d.mask_width != 0 || d.mask_height != 0 {
                return Err(INVALID);
            }
        } else {
            if d.text_len == 0 || d.text_len > MAX_TEXT_BYTES as u64 {
                return Err(INVALID);
            }
            if d.mask_len == 0 {
                if d.index == u32::MAX || d.mask_width != 0 || d.mask_height != 0 {
                    return Err(INVALID);
                }
            } else if d.mask_width == 0
                || d.mask_height == 0
                || d.mask_width > MAX_MASK_SIDE
                || d.mask_height > MAX_MASK_SIDE
                || u64::from(d.mask_width) * u64::from(d.mask_height) > MAX_MASK_PIXELS
                || d.mask_len != u64::from(d.mask_width) * u64::from(d.mask_height) * 4
            {
                return Err(INVALID);
            }
        }
        let text_bytes: &[u8] = if d.text_len == 0 {
            &[]
        } else {
            if text.is_null() || !text.is_aligned() {
                return Err(INVALID);
            }
            let len = length(d.text_len)?;
            // SAFETY: checked length and aligned readable caller storage.
            unsafe { std::slice::from_raw_parts(text, len) }
        };
        let mask_bytes: &[u8] = if d.mask_len == 0 {
            &[]
        } else {
            if mask.is_null() || !mask.is_aligned() {
                return Err(INVALID);
            }
            let len = length(d.mask_len)?;
            // SAFETY: checked length and aligned readable caller storage.
            unsafe { std::slice::from_raw_parts(mask, len) }
        };
        s.editing(t, d.generation, |a, doc| {
            if a.has_selection() || !a.staged_frames.is_empty() {
                return Err(STALE);
            }
            doc.as_mut()
                .ok_or(STALE)?
                .apply_v2(t, d, pts, text_bytes, mask_bytes)
        })
    })
}

/// # Safety
/// Supply live handles and one exclusive output slot of info_size bytes.
#[no_mangle]
pub unsafe extern "C" fn capture_editor_geometry_info_v2(
    s: *mut CaptureSession,
    t: *const CaptureToken,
    generation: u64,
    info_size: u32,
    out: *mut CaptureGeometryInfoV2,
) -> FfiStatus {
    guard(|| {
        if info_size as usize != size_of::<CaptureGeometryInfoV2>() {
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
            let mut points = 0u64;
            let mut text_bytes = 0u64;
            for a in items {
                let k = kind(a);
                if k == 0 {
                    continue;
                }
                points = points
                    .checked_add(geometry_point_count(a) as u64)
                    .ok_or(LIMIT)?;
                if let Shape::Text { text, .. } = &a.geometry {
                    text_bytes = text_bytes.checked_add(text.len() as u64).ok_or(LIMIT)?;
                }
            }
            *out = CaptureGeometryInfoV2 {
                version: doc.editor.version(),
                items: items.len() as u64,
                points,
                text_bytes,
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
/// Provide live handles, distinct output slots and exclusive storage for the
/// capacities reported by geometry_info_v2.
#[no_mangle]
pub unsafe extern "C" fn capture_editor_geometry_copy_v2(
    s: *mut CaptureSession,
    t: *const CaptureToken,
    generation: u64,
    items: *mut CaptureAnnotationV2,
    item_capacity: u64,
    points: *mut CapturePoint,
    point_capacity: u64,
    text: *mut u8,
    text_capacity: u64,
    out_items: *mut u64,
    out_points: *mut u64,
    out_text: *mut u64,
) -> FfiStatus {
    guard(|| {
        // SAFETY: caller provides independent writable length slots and handles.
        let (out_items, out_points, out_text, s, t) = unsafe {
            (
                initialize(out_items)?,
                initialize(out_points)?,
                initialize(out_text)?,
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
            let mut total_points = 0u64;
            let mut total_text = 0u64;
            for a in list {
                if kind(a) == 0 {
                    continue;
                }
                total_points = total_points
                    .checked_add(geometry_point_count(a) as u64)
                    .ok_or(LIMIT)?;
                if let Shape::Text { text, .. } = &a.geometry {
                    total_text = total_text.checked_add(text.len() as u64).ok_or(LIMIT)?;
                }
            }
            *out_items = count as u64;
            *out_points = total_points;
            *out_text = total_text;
            let item_cap = length(item_capacity)?;
            let point_cap = length(point_capacity)?;
            let text_cap = length(text_capacity)?;
            if item_cap < count
                || point_cap < total_points as usize
                || text_cap < total_text as usize
            {
                return Err(CAPACITY);
            }
            let item_bytes = count
                .checked_mul(size_of::<CaptureAnnotationV2>())
                .ok_or(LIMIT)?;
            let point_bytes = (total_points as usize)
                .checked_mul(size_of::<CapturePoint>())
                .ok_or(LIMIT)?;
            let text_bytes = total_text as usize;
            if item_bytes > 0 {
                if items.is_null() || !items.is_aligned() {
                    return Err(INVALID);
                }
                let p = items.cast::<u8>();
                output::disjoint(p, item_bytes, out_items)?;
                output::disjoint(p, item_bytes, out_points)?;
                output::disjoint(p, item_bytes, out_text)?;
                if point_bytes > 0 {
                    if points.is_null() || !points.is_aligned() {
                        return Err(INVALID);
                    }
                    output::disjoint(p, item_bytes, points)?;
                }
                if text_bytes > 0 {
                    if text.is_null() || !text.is_aligned() {
                        return Err(INVALID);
                    }
                    output::disjoint(p, item_bytes, text)?;
                }
            }
            if point_bytes > 0 {
                if points.is_null() || !points.is_aligned() {
                    return Err(INVALID);
                }
                output::disjoint(points.cast::<u8>(), point_bytes, out_items)?;
                output::disjoint(points.cast::<u8>(), point_bytes, out_points)?;
                output::disjoint(points.cast::<u8>(), point_bytes, out_text)?;
                if text_bytes > 0 {
                    if text.is_null() || !text.is_aligned() {
                        return Err(INVALID);
                    }
                    output::disjoint(points.cast::<u8>(), point_bytes, text)?;
                }
            }
            if text_bytes > 0 {
                if text.is_null() || !text.is_aligned() {
                    return Err(INVALID);
                }
                output::disjoint(text, text_bytes, out_items)?;
                output::disjoint(text, text_bytes, out_points)?;
                output::disjoint(text, text_bytes, out_text)?;
            }
            let ox = i128::from(doc.crop.x()) * 16;
            let oy = i128::from(doc.crop.y()) * 16;
            let local = |v: i64, origin: i128| -> Call<i64> {
                i64::try_from(i128::from(v) - origin).map_err(|_| LIMIT)
            };
            let mut point_written = 0usize;
            let mut text_written = 0usize;
            if count > 0 {
                // SAFETY: caller supplies capacity for `count` items and disjoint storage.
                let dst = unsafe { std::slice::from_raw_parts_mut(items, count) };
                for (index, a) in list.iter().enumerate() {
                    let k = kind(a);
                    let mut rec = CaptureAnnotationV2 {
                        kind: k,
                        stroke_width16: a.stroke_width_16,
                        rgba: u32::from_be_bytes(a.color),
                        index: index as u32,
                        ..CaptureAnnotationV2::default()
                    };
                    if k == 0 {
                        dst[index] = rec;
                        continue;
                    }
                    if let Some(fill) = a.fill {
                        rec.fill_rgba = u32::from_be_bytes(fill);
                        rec.flags |= FILL_FLAG;
                    }
                    match &a.geometry {
                        Shape::Rect(r) | Shape::Ellipse(r) | Shape::Highlight(r) => {
                            let (x0, y0, x1, y1) = box_local(r, ox, oy)?;
                            rec.x0_16 = x0;
                            rec.y0_16 = y0;
                            rec.x1_16 = x1;
                            rec.y1_16 = y1;
                        }
                        Shape::Mosaic {
                            rect,
                            block_size_px,
                        } => {
                            let (x0, y0, x1, y1) = box_local(rect, ox, oy)?;
                            rec.x0_16 = x0;
                            rec.y0_16 = y0;
                            rec.x1_16 = x1;
                            rec.y1_16 = y1;
                            rec.aux = *block_size_px;
                        }
                        Shape::Step { rect, number } => {
                            let (x0, y0, x1, y1) = box_local(rect, ox, oy)?;
                            rec.x0_16 = x0;
                            rec.y0_16 = y0;
                            rec.x1_16 = x1;
                            rec.y1_16 = y1;
                            rec.aux = *number;
                        }
                        Shape::Text {
                            rect,
                            text: value,
                            font_size_16,
                            mask_resource_id,
                        } => {
                            let (x0, y0, x1, y1) = box_local(rect, ox, oy)?;
                            rec.x0_16 = x0;
                            rec.y0_16 = y0;
                            rec.x1_16 = x1;
                            rec.y1_16 = y1;
                            rec.aux = *font_size_16;
                            let mask = doc.editor.mask(mask_resource_id).ok_or(INVALID)?;
                            rec.mask_width = mask.bounds().width();
                            rec.mask_height = mask.bounds().height();
                            rec.text_offset = text_written as u64;
                            rec.text_count = value.len() as u64;
                            if text_written + value.len() > text_cap {
                                return Err(CAPACITY);
                            }
                            if !value.is_empty() {
                                // SAFETY: capacity checked above and disjoint storage validated.
                                unsafe {
                                    std::ptr::copy_nonoverlapping(
                                        value.as_ptr(),
                                        text.add(text_written),
                                        value.len(),
                                    );
                                }
                                text_written += value.len();
                            }
                        }
                        Shape::Line { start, end } | Shape::Arrow { start, end } => {
                            rec.x0_16 = local(start.x_16, ox)?;
                            rec.y0_16 = local(start.y_16, oy)?;
                            rec.x1_16 = local(end.x_16, ox)?;
                            rec.y1_16 = local(end.y_16, oy)?;
                        }
                        Shape::Pen(p) => {
                            if point_written + p.len() > point_cap {
                                return Err(CAPACITY);
                            }
                            rec.point_offset = point_written as u64;
                            rec.point_count = p.len() as u64;
                            if let (Some(first), Some(last)) = (p.first(), p.last()) {
                                rec.x0_16 = local(first.x_16, ox)?;
                                rec.y0_16 = local(first.y_16, oy)?;
                                rec.x1_16 = local(last.x_16, ox)?;
                                rec.y1_16 = local(last.y_16, oy)?;
                            }
                            // SAFETY: capacity checked above and disjoint storage validated.
                            let out = unsafe {
                                std::slice::from_raw_parts_mut(points.add(point_written), p.len())
                            };
                            for (slot, point) in out.iter_mut().zip(p) {
                                *slot = CapturePoint {
                                    x16: local(point.x_16, ox)?,
                                    y16: local(point.y_16, oy)?,
                                };
                            }
                            point_written += p.len();
                        }
                        Shape::Redact(_) => {}
                    }
                    dst[index] = rec;
                }
            }
            Ok(())
        })
    })
}

/// # Safety
/// Supply live handles, one exclusive length slot and disjoint writable storage.
#[no_mangle]
pub unsafe extern "C" fn capture_editor_mask_copy(
    s: *mut CaptureSession,
    t: *const CaptureToken,
    generation: u64,
    index: u32,
    dst: *mut u8,
    capacity: u64,
    out: *mut u64,
) -> FfiStatus {
    guard(|| {
        // SAFETY: full independent output slots and live handles.
        let (out, s, t) = unsafe { (initialize(out)?, input(s)?, input(t)?) };
        s.editing(t, generation, |a, doc| {
            let doc = doc.as_ref().ok_or(STALE)?;
            if a.preview != Some(doc.editor.version()) {
                return Err(STALE);
            }
            let item = doc
                .editor
                .annotations()
                .get(index as usize)
                .ok_or(INVALID)?;
            if kind(item) != TEXT {
                return Err(INVALID);
            }
            let id = match &item.geometry {
                Shape::Text {
                    mask_resource_id, ..
                } => mask_resource_id,
                _ => return Err(INVALID),
            };
            let mask = doc.editor.mask(id).ok_or(INVALID)?;
            let bytes = mask.bytes();
            *out = bytes.len() as u64;
            let cap = length(capacity)?;
            if cap < bytes.len() {
                return Err(CAPACITY);
            }
            if dst.is_null() || !dst.is_aligned() {
                return Err(INVALID);
            }
            output::disjoint(dst, bytes.len(), out)?;
            // SAFETY: capacity and disjointness checked; caller owns destination.
            unsafe { std::ptr::copy_nonoverlapping(bytes.as_ptr(), dst, bytes.len()) };
            Ok(())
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
                    let k = kind_v1(a);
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
