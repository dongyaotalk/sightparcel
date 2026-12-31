//! Headless pin ownership, shared immutable selections, independent view state
//! and deduplicated CPU sub-budget quotas. No native windows, clipboard or I/O.

use crate::{
    render, validate_annotations, Annotation, AnnotationGeometry, Budget, Cancellation, Delivery,
    Editor, Error, Operation, Pixels, Rect, RenderOptions, Reservation, Session, SubPixelPoint,
    PIN_LIMIT,
};
use std::collections::HashSet;
use std::sync::{
    atomic::{AtomicUsize, Ordering},
    Arc,
};

pub const MAX_PINS: usize = 12;
pub const MAX_VIEW_SIDE: u32 = 16_000;
pub const ZOOM_ONE: u32 = 10_000;
pub const MIN_ZOOM_BP: u32 = 500;
pub const MAX_ZOOM_BP: u32 = 160_000;
pub const MIN_OPACITY: u8 = 16;
pub const MAX_OPACITY: u8 = 255;

const SNAP_BAND_BP: u32 = 200;
const MAX_STEP_BURST: i32 = 40;

#[derive(Clone, Copy, Debug, Eq, PartialEq, Ord, PartialOrd, Hash)]
pub struct PinId(u64);

impl PinId {
    pub fn get(self) -> u64 {
        self.0
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, Ord, PartialOrd, Hash)]
pub struct PinSourceId(u64);

impl PinSourceId {
    pub fn get(self) -> u64 {
        self.0
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct PinOrigin {
    pub generation: u64,
    pub operation_id: u64,
    pub epoch: u64,
}

#[derive(Debug)]
struct QuotaInner {
    budget: Budget,
    max_pins: usize,
    byte_limit: usize,
    active_pins: AtomicUsize,
    used_bytes: AtomicUsize,
    peak_bytes: AtomicUsize,
}

/// Deduplicated pin slot and CPU raw sub-budget ledger nested inside `Budget`.
#[derive(Clone, Debug)]
pub struct PinQuota(Arc<QuotaInner>);

#[derive(Debug)]
struct SlotLease(Arc<QuotaInner>);

impl Drop for SlotLease {
    fn drop(&mut self) {
        self.0.active_pins.fetch_sub(1, Ordering::Relaxed);
    }
}

#[derive(Debug)]
struct SubByteLease {
    quota: Arc<QuotaInner>,
    bytes: usize,
}

impl Drop for SubByteLease {
    fn drop(&mut self) {
        self.quota
            .used_bytes
            .fetch_sub(self.bytes, Ordering::Relaxed);
    }
}

#[derive(Debug)]
struct CanvasCharge {
    _global: Reservation,
    sub: SubByteLease,
}

/// Reservation-backed canvas handle for verifying 4K sub-budget quotas and
/// shared-source deduplication without unconditionally allocating large heaps.
#[derive(Debug)]
pub struct PinnedCanvas {
    quota: Arc<QuotaInner>,
    bounds: Rect,
    _slot: SlotLease,
    shared: Arc<CanvasCharge>,
}

impl PinnedCanvas {
    pub fn bounds(&self) -> Rect {
        self.bounds
    }

    pub fn bytes(&self) -> usize {
        self.shared.sub.bytes
    }

    pub fn shared_views(&self) -> usize {
        Arc::strong_count(&self.shared)
    }
}

impl PinQuota {
    pub fn new(budget: Budget) -> Self {
        let byte_limit = PIN_LIMIT.min(budget.limit());
        Self(Arc::new(QuotaInner {
            budget,
            max_pins: MAX_PINS,
            byte_limit,
            active_pins: AtomicUsize::new(0),
            used_bytes: AtomicUsize::new(0),
            peak_bytes: AtomicUsize::new(0),
        }))
    }

    pub fn with_limits(budget: Budget, max_pins: usize, byte_limit: usize) -> Result<Self, Error> {
        if max_pins == 0 {
            return Err(Error::Empty);
        }
        if max_pins > MAX_PINS || byte_limit > PIN_LIMIT || byte_limit > budget.limit() {
            return Err(Error::BudgetExceeded);
        }
        Ok(Self(Arc::new(QuotaInner {
            budget,
            max_pins,
            byte_limit,
            active_pins: AtomicUsize::new(0),
            used_bytes: AtomicUsize::new(0),
            peak_bytes: AtomicUsize::new(0),
        })))
    }

    pub fn budget(&self) -> &Budget {
        &self.0.budget
    }

    pub fn max_pins(&self) -> usize {
        self.0.max_pins
    }

    pub fn byte_limit(&self) -> usize {
        self.0.byte_limit
    }

    pub fn active_pins(&self) -> usize {
        self.0.active_pins.load(Ordering::Relaxed)
    }

    pub fn used_bytes(&self) -> usize {
        self.0.used_bytes.load(Ordering::Relaxed)
    }

    pub fn peak_bytes(&self) -> usize {
        self.0.peak_bytes.load(Ordering::Relaxed)
    }

    pub fn same(&self, other: &Self) -> bool {
        Arc::ptr_eq(&self.0, &other.0)
    }

    fn reserve_slot(&self) -> Result<SlotLease, Error> {
        self.0
            .active_pins
            .try_update(Ordering::Relaxed, Ordering::Relaxed, |used| {
                used.checked_add(1).filter(|&n| n <= self.0.max_pins)
            })
            .map_err(|_| Error::BudgetExceeded)?;
        Ok(SlotLease(self.0.clone()))
    }

    fn reserve_sub_bytes(&self, bytes: usize) -> Result<SubByteLease, Error> {
        let prev = self
            .0
            .used_bytes
            .try_update(Ordering::Relaxed, Ordering::Relaxed, |used| {
                used.checked_add(bytes)
                    .filter(|&total| total <= self.0.byte_limit)
            })
            .map_err(|_| Error::BudgetExceeded)?;
        self.0.peak_bytes.fetch_max(prev + bytes, Ordering::Relaxed);
        Ok(SubByteLease {
            quota: self.0.clone(),
            bytes,
        })
    }

    /// Reserve one pin slot and exact RGBA8 canvas bytes in both the global
    /// `Budget` and this pin sub-budget without allocating pixel heap memory.
    pub fn reserve_canvas(&self, bounds: Rect) -> Result<PinnedCanvas, Error> {
        let bytes = bounds.rgba_len()?;
        let slot = self.reserve_slot()?;
        let sub = self.reserve_sub_bytes(bytes)?;
        let global = self.0.budget.reserve(bytes)?;
        Ok(PinnedCanvas {
            quota: self.0.clone(),
            bounds,
            _slot: slot,
            shared: Arc::new(CanvasCharge {
                _global: global,
                sub,
            }),
        })
    }

    /// Share an already-reserved canvas under a second pin slot with zero
    /// additional byte reservations in either ledger.
    pub fn share_canvas(&self, existing: &PinnedCanvas) -> Result<PinnedCanvas, Error> {
        if !Arc::ptr_eq(&self.0, &existing.quota) {
            return Err(Error::Stale);
        }
        let slot = self.reserve_slot()?;
        Ok(PinnedCanvas {
            quota: self.0.clone(),
            bounds: existing.bounds,
            _slot: slot,
            shared: Arc::clone(&existing.shared),
        })
    }
}

/// Shared immutable canonical selection and committed annotation snapshot.
/// Multiple pins referencing the same `PinSource` share one owned allocation.
#[derive(Debug)]
pub struct PinSource {
    id: PinSourceId,
    source: Pixels,
    crop: Rect,
    annotations: Vec<Annotation>,
    rendered: Option<Pixels>,
    _meta_charge: Reservation,
    pin_sub_charge: SubByteLease,
}

impl PinSource {
    pub fn id(&self) -> PinSourceId {
        self.id
    }

    pub fn source(&self) -> &Pixels {
        &self.source
    }

    pub fn display_pixels(&self) -> &Pixels {
        self.rendered.as_ref().unwrap_or(&self.source)
    }

    pub fn crop(&self) -> Rect {
        self.crop
    }

    pub fn display_size(&self) -> (u32, u32) {
        (self.crop.width(), self.crop.height())
    }

    pub fn annotations(&self) -> &[Annotation] {
        &self.annotations
    }

    pub fn owned_bytes(&self) -> usize {
        self.pin_sub_charge.bytes
    }

    pub fn pixel_buffer_count(&self) -> usize {
        1 + usize::from(self.rendered.is_some())
    }
}

/// Independent per-pin presentation state. View changes never mutate source
/// coordinates or clone image pixels.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct PinView {
    origin: (i64, i64),
    viewport: (u32, u32),
    pan: (i64, i64),
    zoom_bp: u32,
    initial_fit_bp: u32,
    opacity: u8,
    visible: bool,
}

impl PinView {
    pub fn new(crop: Rect, initial_fit_bp: Option<u32>) -> Result<Self, Error> {
        let fit = match initial_fit_bp {
            None => ZOOM_ONE,
            Some(0) => return Err(Error::Empty),
            Some(v) if v > MAX_ZOOM_BP => return Err(Error::OutOfBounds),
            Some(v) => v,
        };
        let base = (crop.width(), crop.height());
        let (min_bp, max_bp) = zoom_bounds_bp(base, fit);
        let zoom_bp = fit.clamp(min_bp, max_bp);
        let viewport = scaled_dimensions(base, zoom_bp);
        crop.x()
            .checked_add(i64::from(viewport.0))
            .ok_or(Error::Overflow)?;
        crop.y()
            .checked_add(i64::from(viewport.1))
            .ok_or(Error::Overflow)?;
        Ok(Self {
            origin: (crop.x(), crop.y()),
            viewport,
            pan: (0, 0),
            zoom_bp,
            initial_fit_bp: fit,
            opacity: MAX_OPACITY,
            visible: true,
        })
    }

    pub fn origin(&self) -> (i64, i64) {
        self.origin
    }

    pub fn viewport(&self) -> (u32, u32) {
        self.viewport
    }

    pub fn pan(&self) -> (i64, i64) {
        self.pan
    }

    pub fn zoom_bp(&self) -> u32 {
        self.zoom_bp
    }

    pub fn initial_fit_bp(&self) -> u32 {
        self.initial_fit_bp
    }

    pub fn opacity(&self) -> u8 {
        self.opacity
    }

    pub fn visible(&self) -> bool {
        self.visible
    }

    pub fn scaled_size(&self, base: (u32, u32)) -> (u32, u32) {
        scaled_dimensions(base, self.zoom_bp)
    }

    pub fn zoom_bounds(&self, base: (u32, u32)) -> (u32, u32) {
        zoom_bounds_bp(base, self.initial_fit_bp)
    }

    fn clamp_pan(&mut self, base: (u32, u32)) {
        let scaled = scaled_dimensions(base, self.zoom_bp);
        let max_x = i64::from(scaled.0.saturating_sub(self.viewport.0));
        let max_y = i64::from(scaled.1.saturating_sub(self.viewport.1));
        self.pan = (self.pan.0.clamp(0, max_x), self.pan.1.clamp(0, max_y));
    }

    fn apply_zoom(&mut self, base: (u32, u32), next_bp: u32) {
        let old_scaled = scaled_dimensions(base, self.zoom_bp);
        let tracks_scaled = self.viewport == old_scaled;
        let (min_bp, max_bp) = zoom_bounds_bp(base, self.initial_fit_bp);
        self.zoom_bp = next_bp.clamp(min_bp, max_bp);
        let new_scaled = scaled_dimensions(base, self.zoom_bp);
        if tracks_scaled {
            self.viewport = new_scaled;
            self.pan = (0, 0);
        } else {
            self.clamp_pan(base);
        }
    }

    /// Discrete wheel zoom. Snaps cleanly to 1:1 when crossing or landing within
    /// 2% of 100%, and clamps to `[min(5%, initial_fit), min(16x, 16000/longest)]`.
    pub fn step_zoom(&mut self, base: (u32, u32), steps: i32) {
        let old = self.zoom_bp;
        let next = if steps == 0 {
            old
        } else {
            let clamped = steps.clamp(-MAX_STEP_BURST, MAX_STEP_BURST);
            let mut z = u64::from(old);
            if clamped > 0 {
                let cap = u64::from(MAX_ZOOM_BP) * 2;
                for _ in 0..clamped {
                    z = ((z * 11) + 5) / 10;
                    z = z.min(cap);
                }
            } else {
                for _ in 0..clamped.unsigned_abs() {
                    z = ((z * 10) + 5) / 11;
                    z = z.max(1);
                }
            }
            let mut z = z.min(u64::from(u32::MAX)) as u32;
            if (old < ZOOM_ONE && z > ZOOM_ONE)
                || (old > ZOOM_ONE && z < ZOOM_ONE)
                || z.abs_diff(ZOOM_ONE) <= SNAP_BAND_BP
            {
                z = ZOOM_ONE;
            }
            z
        };
        self.apply_zoom(base, next);
    }

    /// Continuous zoom (e.g. pinch or drag) clamped without snapping to 1:1.
    pub fn set_zoom_bp(&mut self, base: (u32, u32), zoom_bp: u32) -> Result<(), Error> {
        if zoom_bp == 0 {
            return Err(Error::Empty);
        }
        self.apply_zoom(base, zoom_bp);
        Ok(())
    }

    pub fn set_opacity(&mut self, opacity: u8) -> Result<(), Error> {
        if opacity < MIN_OPACITY {
            return Err(Error::OutOfBounds);
        }
        self.opacity = opacity;
        Ok(())
    }

    pub fn set_visible(&mut self, visible: bool) {
        self.visible = visible;
    }

    pub fn move_to(&mut self, x: i64, y: i64) -> Result<(), Error> {
        x.checked_add(i64::from(self.viewport.0))
            .ok_or(Error::Overflow)?;
        y.checked_add(i64::from(self.viewport.1))
            .ok_or(Error::Overflow)?;
        self.origin = (x, y);
        Ok(())
    }

    pub fn set_viewport(&mut self, base: (u32, u32), width: u32, height: u32) -> Result<(), Error> {
        if width == 0 || height == 0 {
            return Err(Error::Empty);
        }
        if width > MAX_VIEW_SIDE || height > MAX_VIEW_SIDE {
            return Err(Error::OutOfBounds);
        }
        self.origin
            .0
            .checked_add(i64::from(width))
            .ok_or(Error::Overflow)?;
        self.origin
            .1
            .checked_add(i64::from(height))
            .ok_or(Error::Overflow)?;
        self.viewport = (width, height);
        self.clamp_pan(base);
        Ok(())
    }

    pub fn resize_to_fit(
        &mut self,
        base: (u32, u32),
        max_width: u32,
        max_height: u32,
    ) -> Result<(), Error> {
        if max_width == 0 || max_height == 0 {
            return Err(Error::Empty);
        }
        if max_width > MAX_VIEW_SIDE || max_height > MAX_VIEW_SIDE {
            return Err(Error::OutOfBounds);
        }
        let fit_w = (u64::from(max_width) * u64::from(ZOOM_ONE)) / u64::from(base.0.max(1));
        let fit_h = (u64::from(max_height) * u64::from(ZOOM_ONE)) / u64::from(base.1.max(1));
        let target = fit_w.min(fit_h).max(1).min(u64::from(MAX_ZOOM_BP)) as u32;
        let (min_bp, max_bp) = zoom_bounds_bp(base, self.initial_fit_bp);
        self.zoom_bp = target.clamp(min_bp, max_bp);
        let scaled = scaled_dimensions(base, self.zoom_bp);
        self.origin
            .0
            .checked_add(i64::from(scaled.0))
            .ok_or(Error::Overflow)?;
        self.origin
            .1
            .checked_add(i64::from(scaled.1))
            .ok_or(Error::Overflow)?;
        self.viewport = scaled;
        self.pan = (0, 0);
        Ok(())
    }

    pub fn set_pan(&mut self, base: (u32, u32), x: i64, y: i64) {
        self.pan = (x, y);
        self.clamp_pan(base);
    }

    pub fn pan_by(&mut self, base: (u32, u32), dx: i64, dy: i64) {
        self.pan = (self.pan.0.saturating_add(dx), self.pan.1.saturating_add(dy));
        self.clamp_pan(base);
    }

    pub fn reset(&mut self, crop: Rect) {
        let base = (crop.width(), crop.height());
        let (min_bp, max_bp) = zoom_bounds_bp(base, self.initial_fit_bp);
        self.zoom_bp = self.initial_fit_bp.clamp(min_bp, max_bp);
        self.viewport = scaled_dimensions(base, self.zoom_bp);
        self.pan = (0, 0);
        self.opacity = MAX_OPACITY;
        self.visible = true;
    }

    /// Map a viewport pixel coordinate back to signed source coordinates inside `crop`.
    pub fn view_to_source(&self, crop: Rect, vx: u32, vy: u32) -> Result<(i64, i64), Error> {
        if vx >= self.viewport.0 || vy >= self.viewport.1 {
            return Err(Error::OutOfBounds);
        }
        let base = (crop.width(), crop.height());
        let scaled = scaled_dimensions(base, self.zoom_bp);
        let sx_view = (self.pan.0 + i64::from(vx)).clamp(0, i64::from(scaled.0 - 1)) as u64;
        let sy_view = (self.pan.1 + i64::from(vy)).clamp(0, i64::from(scaled.1 - 1)) as u64;
        let sx = ((sx_view * u64::from(crop.width())) / u64::from(scaled.0))
            .min(u64::from(crop.width() - 1)) as i64;
        let sy = ((sy_view * u64::from(crop.height())) / u64::from(scaled.1))
            .min(u64::from(crop.height() - 1)) as i64;
        Ok((crop.x() + sx, crop.y() + sy))
    }

    fn reconcile_base(&mut self, old_base: (u32, u32), new_base: (u32, u32)) {
        let old_scaled = scaled_dimensions(old_base, self.zoom_bp);
        let tracks_scaled = self.viewport == old_scaled;
        let (min_bp, max_bp) = zoom_bounds_bp(new_base, self.initial_fit_bp);
        self.zoom_bp = self.zoom_bp.clamp(min_bp, max_bp);
        let new_scaled = scaled_dimensions(new_base, self.zoom_bp);
        if tracks_scaled {
            self.viewport = new_scaled;
            self.pan = (0, 0);
        } else {
            self.clamp_pan(new_base);
        }
    }
}

fn zoom_bounds_bp(base: (u32, u32), initial_fit_bp: u32) -> (u32, u32) {
    let min_bp = MIN_ZOOM_BP.min(initial_fit_bp).max(1);
    let longest = u64::from(base.0.max(base.1).max(1));
    let side_cap = ((u64::from(MAX_VIEW_SIDE) * u64::from(ZOOM_ONE)) / longest)
        .max(1)
        .min(u64::from(MAX_ZOOM_BP)) as u32;
    let max_bp = side_cap.max(min_bp);
    (min_bp, max_bp)
}

fn scaled_dimensions(base: (u32, u32), zoom_bp: u32) -> (u32, u32) {
    let scale = |side: u32| -> u32 {
        (((u64::from(side) * u64::from(zoom_bp)) + u64::from(ZOOM_ONE / 2)) / u64::from(ZOOM_ONE))
            .clamp(1, u64::from(MAX_VIEW_SIDE)) as u32
    };
    (scale(base.0), scale(base.1))
}

#[derive(Debug)]
pub struct Pin {
    id: PinId,
    origin_ticket: PinOrigin,
    source: Arc<PinSource>,
    view: PinView,
    _slot: SlotLease,
}

impl Pin {
    pub fn id(&self) -> PinId {
        self.id
    }

    pub fn origin_ticket(&self) -> PinOrigin {
        self.origin_ticket
    }

    pub fn source_handle(&self) -> &PinSource {
        &self.source
    }

    pub fn source(&self) -> &Pixels {
        self.source.source()
    }

    pub fn display_pixels(&self) -> &Pixels {
        self.source.display_pixels()
    }

    pub fn crop(&self) -> Rect {
        self.source.crop()
    }

    pub fn annotations(&self) -> &[Annotation] {
        self.source.annotations()
    }

    pub fn view(&self) -> &PinView {
        &self.view
    }
}

#[derive(Debug)]
enum PreparedTarget {
    New { slot: SlotLease, view: PinView },
    Replace { id: PinId },
}

/// Prepared, budget-checked pin publication bound to one `PinBoard` and one `Operation`.
/// Dropping an uncommitted `PreparedPin` releases its slot and byte reservations immediately.
#[derive(Debug)]
pub struct PreparedPin {
    quota: PinQuota,
    op: Operation,
    source: Arc<PinSource>,
    target: PreparedTarget,
}

impl PreparedPin {
    pub fn operation(&self) -> &Operation {
        &self.op
    }

    pub fn source_handle(&self) -> &PinSource {
        &self.source
    }
}

/// Single-owner headless pin manager. Retains no private recall history or
/// background persistence on close or drop.
#[derive(Debug)]
pub struct PinBoard {
    quota: PinQuota,
    pins: Vec<Pin>,
    next_pin_id: u64,
    next_source_id: u64,
    pixel_copies: u64,
}

impl PinBoard {
    pub fn new(budget: Budget) -> Self {
        Self {
            quota: PinQuota::new(budget),
            pins: Vec::new(),
            next_pin_id: 0,
            next_source_id: 0,
            pixel_copies: 0,
        }
    }

    pub fn with_limits(budget: Budget, max_pins: usize, byte_limit: usize) -> Result<Self, Error> {
        Ok(Self {
            quota: PinQuota::with_limits(budget, max_pins, byte_limit)?,
            pins: Vec::new(),
            next_pin_id: 0,
            next_source_id: 0,
            pixel_copies: 0,
        })
    }

    pub fn quota(&self) -> &PinQuota {
        &self.quota
    }

    pub fn budget(&self) -> &Budget {
        self.quota.budget()
    }

    pub fn len(&self) -> usize {
        self.pins.len()
    }

    pub fn is_empty(&self) -> bool {
        self.pins.is_empty()
    }

    pub fn active_and_prepared(&self) -> usize {
        self.quota.active_pins()
    }

    pub fn pinned_bytes(&self) -> usize {
        self.quota.used_bytes()
    }

    pub fn peak_pinned_bytes(&self) -> usize {
        self.quota.peak_bytes()
    }

    pub fn unique_source_count(&self) -> usize {
        let ids: HashSet<PinSourceId> = self.pins.iter().map(|p| p.source.id).collect();
        ids.len()
    }

    pub fn source_pin_count(&self, source_id: PinSourceId) -> usize {
        self.pins
            .iter()
            .filter(|p| p.source.id == source_id)
            .count()
    }

    pub fn pixel_buffer_count(&self) -> usize {
        let mut seen = HashSet::new();
        self.pins
            .iter()
            .filter(|p| seen.insert(p.source.id))
            .map(|p| p.source.pixel_buffer_count())
            .sum()
    }

    pub fn total_pixel_copies(&self) -> u64 {
        self.pixel_copies
    }

    pub fn get(&self, id: PinId) -> Option<&Pin> {
        self.pins.iter().find(|p| p.id == id)
    }

    pub fn ids(&self) -> impl Iterator<Item = PinId> + '_ {
        self.pins.iter().map(|p| p.id)
    }

    fn alloc_pin_id(&mut self) -> Result<PinId, Error> {
        self.next_pin_id = self.next_pin_id.checked_add(1).ok_or(Error::Overflow)?;
        Ok(PinId(self.next_pin_id))
    }

    fn alloc_source_id(&mut self) -> Result<PinSourceId, Error> {
        self.next_source_id = self.next_source_id.checked_add(1).ok_or(Error::Overflow)?;
        Ok(PinSourceId(self.next_source_id))
    }

    fn build_source(
        &mut self,
        source: Pixels,
        crop: Rect,
        annotations: Vec<Annotation>,
        cancel: &Cancellation,
        opt: RenderOptions,
    ) -> Result<Arc<PinSource>, Error> {
        if !source.budget().same(self.budget()) {
            return Err(Error::InvalidPhase);
        }
        if !source.bounds().contains_rect(crop) {
            return Err(Error::OutOfBounds);
        }
        validate_annotations(&annotations, source.bounds())?;
        let needs_render = crop != source.bounds() || annotations.iter().any(|a| a.visible);
        let rendered = if needs_render {
            let px = render(&source, crop, &annotations, cancel, opt)?.into_local();
            self.pixel_copies = self.pixel_copies.checked_add(1).ok_or(Error::Overflow)?;
            Some(px)
        } else {
            None
        };
        let meta_bytes = annotation_meta_bytes(&annotations, annotations.capacity())?;
        let meta_charge = self.budget().reserve(meta_bytes)?;
        let source_bytes = source.bounds().rgba_len()?;
        let rendered_bytes = match &rendered {
            Some(px) => px.bounds().rgba_len()?,
            None => 0,
        };
        let owned_bytes = source_bytes
            .checked_add(rendered_bytes)
            .and_then(|n| n.checked_add(meta_bytes))
            .ok_or(Error::Overflow)?;
        let pin_sub_charge = self.quota.reserve_sub_bytes(owned_bytes)?;
        let id = self.alloc_source_id()?;
        Ok(Arc::new(PinSource {
            id,
            source,
            crop,
            annotations,
            rendered,
            _meta_charge: meta_charge,
            pin_sub_charge,
        }))
    }

    /// Crop only the selected region from `frame` and drop `frame` immediately
    /// before preparing the pin so full-screen buffers never linger in pins.
    pub fn prepare_selection(
        &mut self,
        session: &mut Session,
        op: &Operation,
        frame: Pixels,
        selection: Rect,
        initial_fit_bp: Option<u32>,
    ) -> Result<PreparedPin, Error> {
        run_prepare(session, op, || {
            if !frame.budget().same(self.budget()) {
                return Err(Error::InvalidPhase);
            }
            if !frame.bounds().contains_rect(selection) {
                return Err(Error::OutOfBounds);
            }
            let slot = self.quota.reserve_slot()?;
            let view = PinView::new(selection, initial_fit_bp)?;
            let compact = if selection == frame.bounds() {
                frame
            } else {
                let cropped = frame.crop(selection, op.cancellation())?;
                self.pixel_copies = self.pixel_copies.checked_add(1).ok_or(Error::Overflow)?;
                drop(frame);
                cropped
            };
            let source = self.build_source(
                compact,
                selection,
                Vec::new(),
                op.cancellation(),
                RenderOptions::default(),
            )?;
            Ok(PreparedPin {
                quota: self.quota.clone(),
                op: op.clone(),
                source,
                target: PreparedTarget::New { slot, view },
            })
        })
    }

    /// Prepare a pin snapshot from an `Editor` at `version`. Editing the editor
    /// afterwards cancels `op` if bound via `Editor::prepare_output`.
    #[allow(clippy::too_many_arguments)]
    pub fn prepare_from_editor(
        &mut self,
        session: &mut Session,
        op: &Operation,
        editor: &Editor,
        version: u64,
        crop: Rect,
        opt: RenderOptions,
        initial_fit_bp: Option<u32>,
    ) -> Result<PreparedPin, Error> {
        run_prepare(session, op, || {
            if editor.version() != version {
                return Err(Error::Stale);
            }
            if !editor.source().budget().same(self.budget()) {
                return Err(Error::InvalidPhase);
            }
            if !editor.source().bounds().contains_rect(crop) {
                return Err(Error::OutOfBounds);
            }
            let slot = self.quota.reserve_slot()?;
            let view = PinView::new(crop, initial_fit_bp)?;
            let copied = editor
                .source()
                .crop(editor.source().bounds(), op.cancellation())?;
            self.pixel_copies = self.pixel_copies.checked_add(1).ok_or(Error::Overflow)?;
            let annotations = editor.annotations().to_vec();
            let source = self.build_source(copied, crop, annotations, op.cancellation(), opt)?;
            Ok(PreparedPin {
                quota: self.quota.clone(),
                op: op.clone(),
                source,
                target: PreparedTarget::New { slot, view },
            })
        })
    }

    /// Prepare an atomic in-place replacement for an existing pin from a re-edited
    /// `Editor`. Consumes zero additional pin slots while reserving peak bytes
    /// until commit, preserving the existing pin on failure or cancellation.
    #[allow(clippy::too_many_arguments)]
    pub fn prepare_replace(
        &mut self,
        id: PinId,
        session: &mut Session,
        op: &Operation,
        editor: &Editor,
        version: u64,
        crop: Rect,
        opt: RenderOptions,
    ) -> Result<PreparedPin, Error> {
        run_prepare(session, op, || {
            if !self.pins.iter().any(|p| p.id == id) {
                return Err(Error::Stale);
            }
            if editor.version() != version {
                return Err(Error::Stale);
            }
            if !editor.source().budget().same(self.budget()) {
                return Err(Error::InvalidPhase);
            }
            if !editor.source().bounds().contains_rect(crop) {
                return Err(Error::OutOfBounds);
            }
            let copied = editor
                .source()
                .crop(editor.source().bounds(), op.cancellation())?;
            self.pixel_copies = self.pixel_copies.checked_add(1).ok_or(Error::Overflow)?;
            let annotations = editor.annotations().to_vec();
            let source = self.build_source(copied, crop, annotations, op.cancellation(), opt)?;
            Ok(PreparedPin {
                quota: self.quota.clone(),
                op: op.clone(),
                source,
                target: PreparedTarget::Replace { id },
            })
        })
    }

    /// Prepare a second pin view sharing an existing pin's immutable `PinSource`
    /// under a capture `Operation`, adding zero pixel copies or raw bytes.
    pub fn prepare_shared(
        &mut self,
        id: PinId,
        session: &mut Session,
        op: &Operation,
        initial_fit_bp: Option<u32>,
    ) -> Result<PreparedPin, Error> {
        run_prepare(session, op, || {
            let existing = self.get(id).ok_or(Error::Stale)?;
            let source = Arc::clone(&existing.source);
            let crop = source.crop();
            let slot = self.quota.reserve_slot()?;
            let view = PinView::new(crop, initial_fit_bp)?;
            Ok(PreparedPin {
                quota: self.quota.clone(),
                op: op.clone(),
                source,
                target: PreparedTarget::New { slot, view },
            })
        })
    }

    /// Atomically publish a prepared pin through `Session::commit`. If
    /// cancellation or staleness won before commit, `prepared` is dropped and
    /// all slot/byte reservations are released immediately.
    pub fn commit(&mut self, session: &mut Session, prepared: PreparedPin) -> Result<PinId, Error> {
        if !self.quota.same(&prepared.quota) {
            return Err(Error::Stale);
        }
        let replace_pos = match &prepared.target {
            PreparedTarget::New { .. } => None,
            PreparedTarget::Replace { id } => {
                let pos = self
                    .pins
                    .iter()
                    .position(|p| p.id == *id)
                    .ok_or(Error::Stale)?;
                Some(pos)
            }
        };
        let origin_ticket = PinOrigin {
            generation: prepared.op.generation(),
            operation_id: prepared.op.id(),
            epoch: prepared.op.epoch(),
        };
        let next_id = if replace_pos.is_none() {
            Some(self.alloc_pin_id()?)
        } else {
            None
        };
        session.commit(&prepared.op, || (Delivery::Success, ()))?;
        match (replace_pos, prepared.target) {
            (None, PreparedTarget::New { slot, view }) => {
                let id = next_id.expect("allocated for new pin");
                self.pins.push(Pin {
                    id,
                    origin_ticket,
                    source: prepared.source,
                    view,
                    _slot: slot,
                });
                Ok(id)
            }
            (Some(pos), PreparedTarget::Replace { id }) => {
                let pin = &mut self.pins[pos];
                let old_base = pin.source.display_size();
                let new_base = prepared.source.display_size();
                pin.source = prepared.source;
                pin.origin_ticket = origin_ticket;
                pin.view.reconcile_base(old_base, new_base);
                Ok(id)
            }
            _ => unreachable!("target variant matches replace_pos"),
        }
    }

    /// Create an independent sibling view sharing the exact same `PinSource`
    /// without cloning pixels or charging additional raw bytes.
    pub fn duplicate(&mut self, id: PinId) -> Result<PinId, Error> {
        let (source, view, origin_ticket) = {
            let existing = self.get(id).ok_or(Error::Stale)?;
            (
                Arc::clone(&existing.source),
                existing.view,
                existing.origin_ticket,
            )
        };
        let slot = self.quota.reserve_slot()?;
        let new_id = self.alloc_pin_id()?;
        self.pins.push(Pin {
            id: new_id,
            origin_ticket,
            source,
            view,
            _slot: slot,
        });
        Ok(new_id)
    }

    fn pin_mut(&mut self, id: PinId) -> Result<&mut Pin, Error> {
        self.pins
            .iter_mut()
            .find(|p| p.id == id)
            .ok_or(Error::Stale)
    }

    pub fn hide(&mut self, id: PinId) -> Result<(), Error> {
        self.set_visible(id, false)
    }

    pub fn show(&mut self, id: PinId) -> Result<(), Error> {
        self.set_visible(id, true)
    }

    pub fn set_visible(&mut self, id: PinId, visible: bool) -> Result<(), Error> {
        self.pin_mut(id)?.view.set_visible(visible);
        Ok(())
    }

    pub fn set_opacity(&mut self, id: PinId, opacity: u8) -> Result<(), Error> {
        self.pin_mut(id)?.view.set_opacity(opacity)
    }

    pub fn step_zoom(&mut self, id: PinId, steps: i32) -> Result<(), Error> {
        let pin = self.pin_mut(id)?;
        let base = pin.source.display_size();
        pin.view.step_zoom(base, steps);
        Ok(())
    }

    pub fn set_zoom_bp(&mut self, id: PinId, zoom_bp: u32) -> Result<(), Error> {
        let pin = self.pin_mut(id)?;
        let base = pin.source.display_size();
        pin.view.set_zoom_bp(base, zoom_bp)
    }

    pub fn reset_view(&mut self, id: PinId) -> Result<(), Error> {
        let pin = self.pin_mut(id)?;
        let crop = pin.source.crop();
        pin.view.reset(crop);
        Ok(())
    }

    pub fn move_to(&mut self, id: PinId, x: i64, y: i64) -> Result<(), Error> {
        self.pin_mut(id)?.view.move_to(x, y)
    }

    pub fn set_pan(&mut self, id: PinId, x: i64, y: i64) -> Result<(), Error> {
        let pin = self.pin_mut(id)?;
        let base = pin.source.display_size();
        pin.view.set_pan(base, x, y);
        Ok(())
    }

    pub fn pan_by(&mut self, id: PinId, dx: i64, dy: i64) -> Result<(), Error> {
        let pin = self.pin_mut(id)?;
        let base = pin.source.display_size();
        pin.view.pan_by(base, dx, dy);
        Ok(())
    }

    pub fn set_viewport(&mut self, id: PinId, width: u32, height: u32) -> Result<(), Error> {
        let pin = self.pin_mut(id)?;
        let base = pin.source.display_size();
        pin.view.set_viewport(base, width, height)
    }

    pub fn resize_to_fit(
        &mut self,
        id: PinId,
        max_width: u32,
        max_height: u32,
    ) -> Result<(), Error> {
        let pin = self.pin_mut(id)?;
        let base = pin.source.display_size();
        pin.view.resize_to_fit(base, max_width, max_height)
    }

    /// Reopen a fresh `Editor` (empty undo history, `version == 0`) from the
    /// pin's immutable compact source and committed annotations while keeping
    /// the live pin untouched.
    pub fn re_edit(&mut self, id: PinId, cancel: &Cancellation) -> Result<(Editor, Rect), Error> {
        cancel.check()?;
        let pin = self.get(id).ok_or(Error::Stale)?;
        let crop = pin.source.crop();
        let copied = pin
            .source
            .source()
            .crop(pin.source.source().bounds(), cancel)?;
        let annotations = pin.source.annotations().to_vec();
        let editor = Editor::open(copied, annotations)?;
        self.pixel_copies = self.pixel_copies.checked_add(1).ok_or(Error::Overflow)?;
        Ok((editor, crop))
    }

    /// Close a pin and transfer its compact source into a fresh `Editor`.
    /// When this pin is the sole owner of its `PinSource`, ownership moves with
    /// zero pixel copies; otherwise a compact copy preserves surviving sibling views.
    pub fn close_into_editor(
        &mut self,
        id: PinId,
        cancel: &Cancellation,
    ) -> Result<(Editor, Rect), Error> {
        cancel.check()?;
        let pos = self
            .pins
            .iter()
            .position(|p| p.id == id)
            .ok_or(Error::Stale)?;
        if Arc::strong_count(&self.pins[pos].source) > 1 {
            let result = self.re_edit(id, cancel)?;
            self.pins.remove(pos);
            return Ok(result);
        }
        let pin = self.pins.remove(pos);
        let Pin { source, .. } = pin;
        match Arc::try_unwrap(source) {
            Ok(owned) => {
                let PinSource {
                    source: pixels,
                    crop,
                    annotations,
                    rendered,
                    _meta_charge,
                    pin_sub_charge,
                    ..
                } = owned;
                drop(rendered);
                drop(_meta_charge);
                drop(pin_sub_charge);
                Ok((Editor::open(pixels, annotations)?, crop))
            }
            Err(shared) => {
                let crop = shared.crop;
                let copied = shared.source.crop(shared.source.bounds(), cancel)?;
                let editor = Editor::open(copied, shared.annotations.clone())?;
                self.pixel_copies = self.pixel_copies.checked_add(1).ok_or(Error::Overflow)?;
                Ok((editor, crop))
            }
        }
    }

    pub fn close(&mut self, id: PinId) -> Result<(), Error> {
        let pos = self
            .pins
            .iter()
            .position(|p| p.id == id)
            .ok_or(Error::Stale)?;
        self.pins.remove(pos);
        Ok(())
    }

    /// Close all open pins immediately. Retains zero recall history.
    pub fn clear(&mut self) {
        self.pins.clear();
    }
}

fn annotation_meta_bytes(items: &[Annotation], vec_capacity: usize) -> Result<usize, Error> {
    let mut total = vec_capacity
        .checked_mul(size_of::<Annotation>())
        .ok_or(Error::Overflow)?;
    for item in items {
        total = total
            .checked_add(item.id.capacity())
            .ok_or(Error::Overflow)?;
        if let AnnotationGeometry::Pen(points) = &item.geometry {
            let extra = points
                .capacity()
                .checked_mul(size_of::<SubPixelPoint>())
                .ok_or(Error::Overflow)?;
            total = total.checked_add(extra).ok_or(Error::Overflow)?;
        }
    }
    Ok(total)
}

fn run_prepare<T>(
    session: &mut Session,
    op: &Operation,
    work: impl FnOnce() -> Result<T, Error>,
) -> Result<T, Error> {
    session.check(op)?;
    match work() {
        Ok(value) => {
            session.check(op)?;
            Ok(value)
        }
        Err(error) => {
            session.fail_preparation(op)?;
            Err(error)
        }
    }
}
