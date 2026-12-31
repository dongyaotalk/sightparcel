//! A host supplies normalized, top-left logical rectangles and owned native
//! frames. Only display-local pixel rectangles and a local canvas survive.
use crate::frame_timing::{assess, Evidence, FrameTime, Policy, TimeError};
use crate::{Capture, Error, Pixels, Rect, Session, MAX_SIDE};
use std::cmp::Ordering;

pub const MAX_DISPLAYS: usize = 32;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum DisplayError {
    Core(Error),
    InvalidMapping,
    MissingFrame,
    ResamplingRequired,
    UnverifiedColor,
    Timing(TimeError),
}

impl From<Error> for DisplayError {
    fn from(error: Error) -> Self {
        Self::Core(error)
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct Scale {
    num: u32,
    den: u32,
}

impl Scale {
    pub fn new(num: u32, den: u32) -> Result<Self, DisplayError> {
        if num == 0 || den == 0 {
            return Err(DisplayError::InvalidMapping);
        }
        let (mut a, mut b) = (num, den);
        while b != 0 {
            (a, b) = (b, a % b);
        }
        Ok(Self {
            num: num / a,
            den: den / a,
        })
    }
    pub fn ratio(self) -> (u32, u32) {
        (self.num, self.den)
    }

    // For a native crop both edges round out. For a destination an
    // interior edge may instead round to nearest. Bound the logical length
    // that could have produced each extent, without persisting the origin.
    fn logical_range(self, pixels: u32, destination: bool) -> (u64, u64) {
        let (n, d) = (u64::from(self.num), u64::from(self.den));
        let length = u64::from(pixels) * d;
        let min = length.saturating_sub(2 * (d - 1)).div_ceil(n).max(1);
        let max = (length + if destination { d - 1 } else { 0 }) / n;
        (min, max.min(u64::from(u32::MAX)))
    }

    // Subtract in i128 before scaling signed desktop coordinates. All
    // products are bounded by a 64-bit distance times a 32-bit numerator.
    fn edge(self, point: i64, origin: i64, round: Round) -> i128 {
        let n = (i128::from(point) - i128::from(origin)) * i128::from(self.num);
        let d = i128::from(self.den);
        let bias = match round {
            Round::Down => 0,
            Round::Up => d - 1,
            Round::Nearest => d / 2,
        };
        (n + bias).div_euclid(d)
    }
}

impl Ord for Scale {
    fn cmp(&self, other: &Self) -> Ordering {
        (u64::from(self.num) * u64::from(other.den))
            .cmp(&(u64::from(other.num) * u64::from(self.den)))
    }
}
impl PartialOrd for Scale {
    fn partial_cmp(&self, other: &Self) -> Option<Ordering> {
        Some(self.cmp(other))
    }
}

enum Round {
    Down,
    Up,
    Nearest,
}

/// Clockwise quarter turns from native storage to upright display.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Rotation {
    R0,
    R90,
    R180,
    R270,
}

impl Rotation {
    fn oriented(self, w: u32, h: u32) -> (u32, u32) {
        match self {
            Self::R0 | Self::R180 => (w, h),
            _ => (h, w),
        }
    }

    // Inverse transform of a half-open upright rectangle within a native image.
    fn native(self, r: Rect, w: u32, h: u32) -> Result<Rect, Error> {
        let (w, h) = (i64::from(w), i64::from(h));
        let (x, y) = match self {
            Self::R0 => (r.x(), r.y()),
            Self::R90 => (r.y(), h - right(r)),
            Self::R180 => (w - right(r), h - bottom(r)),
            Self::R270 => (w - bottom(r), r.x()),
        };
        let (width, height) = self.oriented(r.width(), r.height());
        Rect::new(x, y, width, height)
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Resampling {
    None,
    Nearest,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct Display {
    pub logical: Rect,
    pub scale: Scale,
    pub rotation: Rotation,
}

impl Display {
    /// Reject a claimed density inconsistent with the actual native raster.
    pub fn native_bounds(self) -> Result<Rect, DisplayError> {
        let component = |size: u32| {
            let n = u64::from(size) * u64::from(self.scale.num);
            let d = u64::from(self.scale.den);
            if !n.is_multiple_of(d) || n / d > u64::from(MAX_SIDE) {
                return Err(DisplayError::InvalidMapping);
            }
            Ok((n / d) as u32)
        };
        let (w, h) = self.rotation.oriented(
            component(self.logical.width())?,
            component(self.logical.height())?,
        );
        let bounds = Rect::new(0, 0, w, h)?;
        bounds.rgba_len()?;
        Ok(bounds)
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct Segment {
    pub source: Rect,
    pub dest: Rect,
    pub rotation: Rotation,
    pub scale: Scale,
    pub resampling: Resampling,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct Mapping {
    pub canvas_scale: Scale,
    /// The position in this vector is the only persisted display identifier.
    pub segments: Vec<Segment>,
}

fn right(r: Rect) -> i64 {
    r.x() + i64::from(r.width())
}
fn bottom(r: Rect) -> i64 {
    r.y() + i64::from(r.height())
}

fn intersection(a: Rect, b: Rect) -> Option<Rect> {
    let (x, y) = (a.x().max(b.x()), a.y().max(b.y()));
    let (end_x, end_y) = (right(a).min(right(b)), bottom(a).min(bottom(b)));
    if end_x <= x || end_y <= y {
        return None;
    }
    // Intersection dimensions cannot exceed either u32 input extent.
    Rect::new(x, y, (end_x - x) as u32, (end_y - y) as u32).ok()
}

impl Mapping {
    pub fn resampled(&self) -> bool {
        self.segments
            .iter()
            .any(|s| s.resampling != Resampling::None)
    }

    /// Also used on untrusted 0.1 metadata, before decoding the source PNG.
    pub fn validate(&self, canvas: Rect) -> Result<(), DisplayError> {
        let invalid = DisplayError::InvalidMapping;
        canvas.rgba_len()?;
        if canvas.x() != 0
            || canvas.y() != 0
            || !(1..=MAX_DISPLAYS).contains(&self.segments.len())
            || self.segments.iter().map(|s| s.scale).max() != Some(self.canvas_scale)
        {
            return Err(invalid);
        }
        for (i, s) in self.segments.iter().enumerate() {
            let r = s.source;
            r.rgba_len()?;
            if r.x() < 0
                || r.y() < 0
                || right(r) > i64::from(MAX_SIDE)
                || bottom(r) > i64::from(MAX_SIDE)
                || right(r) * bottom(r) > crate::MAX_PIXELS as i64
                || !canvas.contains_rect(s.dest)
                || self.segments[..i]
                    .iter()
                    .any(|p| intersection(p.dest, s.dest).is_some())
            {
                return Err(invalid);
            }
            let (w, h) = s.rotation.oriented(r.width(), r.height());
            for (src, dst) in [(w, s.dest.width()), (h, s.dest.height())] {
                let (a, b) = s.scale.logical_range(src, false);
                let (c, d) = self.canvas_scale.logical_range(dst, true);
                if a.max(c) > b.min(d) {
                    return Err(invalid);
                }
            }
            if s.scale == self.canvas_scale {
                if s.resampling != Resampling::None || (w, h) != (s.dest.width(), s.dest.height()) {
                    return Err(invalid);
                }
            } else if s.resampling != Resampling::Nearest {
                return Err(invalid);
            }
        }
        Ok(())
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Color {
    VerifiedSrgb,
    ConvertedToSrgb,
    AssumedSrgb,
    Unknown,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct Sample([u8; 3]);

impl Sample {
    pub fn hex(self) -> String {
        let [r, g, b] = self.0;
        format!("#{r:02X}{g:02X}{b:02X}")
    }
    pub fn rgb(self) -> String {
        let [r, g, b] = self.0;
        format!("rgb({r}, {g}, {b})")
    }
}

/// Only opaque, verified canonical sRGB has an unambiguous three-channel value.
pub fn sample_exact(pixels: &Pixels, color: Color, x: i64, y: i64) -> Result<Sample, DisplayError> {
    let [r, g, b, a] = pixels.sample(x, y)?;
    if a != 255 || !matches!(color, Color::VerifiedSrgb | Color::ConvertedToSrgb) {
        return Err(DisplayError::UnverifiedColor);
    }
    Ok(Sample([r, g, b]))
}

/// One native snapshot. The capture token ties it to one generation and topology.
#[derive(Debug)]
pub struct Frame {
    pub capture: Capture,
    pub index: usize,
    pub pixels: Pixels,
    pub color: Color,
    pub time: FrameTime,
}

/// Source pixels outlive the frame providers. Only the map is portable.
#[derive(Debug)]
pub struct Selection {
    capture: Capture,
    pixels: Pixels,
    mapping: Mapping,
    color: Color,
    evidence: Evidence,
    times: Vec<FrameTime>,
}

impl Selection {
    /// A new operation must not publish a selection from a previous topology
    /// or from a different session with the same generation number.
    pub fn check_capture(&self, session: &Session) -> Result<(), Error> {
        session.validate(&self.capture)
    }

    pub fn pixels(&self) -> &Pixels {
        &self.pixels
    }
    pub fn into_pixels(self) -> Pixels {
        self.pixels
    }
    pub fn mapping(&self) -> &Mapping {
        &self.mapping
    }
    pub fn color(&self) -> Color {
        self.color
    }
    pub fn timing(&self) -> (Evidence, &[FrameTime]) {
        (self.evidence, &self.times)
    }
    pub fn sample(&self, x: i64, y: i64) -> Result<Sample, DisplayError> {
        sample_exact(&self.pixels, self.color, x, y)
    }
}

#[derive(Debug)]
pub struct Plan {
    capture: Capture,
    canvas: Rect,
    mapping: Mapping,
    inputs: Vec<(usize, Rect)>,
}

fn edge_pair(scale: Scale, origin: i64, start: i64, end: i64, outer: (i64, i64)) -> (i128, i128) {
    let lo = if start == outer.0 {
        Round::Down
    } else {
        Round::Nearest
    };
    let hi = if end == outer.1 {
        Round::Up
    } else {
        Round::Nearest
    };
    (scale.edge(start, origin, lo), scale.edge(end, origin, hi))
}

fn scaled_rect(x: (i128, i128), y: (i128, i128), left: i128, top: i128) -> Result<Rect, Error> {
    let coord = |v| i64::try_from(v).map_err(|_| Error::Overflow);
    let side = |v| u32::try_from(v).map_err(|_| Error::Overflow);
    Rect::new(
        coord(x.0 - left)?,
        coord(y.0 - top)?,
        side(x.1 - x.0)?,
        side(y.1 - y.0)?,
    )
}

impl Plan {
    /// Input order is the host's ephemeral topology order. Never persist it.
    /// Logical gaps stay in the selection. The densest touched screen sets
    /// one common grid including a single rounding rule for interior seams.
    pub fn new(
        capture: &Capture,
        displays: &[Display],
        selection: Rect,
        filter: Resampling,
    ) -> Result<Self, DisplayError> {
        capture.cancellation().check()?;
        if !(1..=MAX_DISPLAYS).contains(&displays.len()) {
            return Err(DisplayError::InvalidMapping);
        }
        let mut touched = Vec::new();
        for (index, &display) in displays.iter().enumerate() {
            if let Some(clip) = intersection(display.logical, selection) {
                if touched
                    .iter()
                    .any(|&(_, _, other)| intersection(clip, other).is_some())
                {
                    return Err(DisplayError::InvalidMapping);
                }
                touched.push((index, display, clip));
            }
        }
        let &(_, anchor, _) = touched
            .iter()
            .max_by_key(|(_, d, _)| d.scale)
            .ok_or(Error::OutOfBounds)?;
        let target = anchor.scale;
        let (ox, oy) = (anchor.logical.x(), anchor.logical.y());
        let xs = (selection.x(), right(selection));
        let ys = (selection.y(), bottom(selection));
        let x = edge_pair(target, ox, xs.0, xs.1, xs);
        let y = edge_pair(target, oy, ys.0, ys.1, ys);
        let canvas = scaled_rect(x, y, x.0, y.0)?;
        canvas.rgba_len()?;
        let mut mapping = Mapping {
            canvas_scale: target,
            segments: Vec::new(),
        };
        let mut inputs = Vec::new();
        for (index, display, clip) in touched {
            let bounds = display.native_bounds()?;
            let d = display.logical;
            let scale = display.scale;
            let resampling = if scale == target {
                // A fractional phase shift would silently resample a peer.
                for (point, origin) in [(d.x(), ox), (d.y(), oy)] {
                    if scale.edge(point, origin, Round::Down)
                        != scale.edge(point, origin, Round::Up)
                    {
                        return Err(DisplayError::InvalidMapping);
                    }
                }
                Resampling::None
            } else if filter == Resampling::Nearest {
                filter
            } else {
                return Err(DisplayError::ResamplingRequired);
            };
            let native_x = (clip.x(), right(clip));
            let native_y = (clip.y(), bottom(clip));
            let upright = scaled_rect(
                edge_pair(scale, d.x(), native_x.0, native_x.1, native_x),
                edge_pair(scale, d.y(), native_y.0, native_y.1, native_y),
                0,
                0,
            )?;
            let source = display
                .rotation
                .native(upright, bounds.width(), bounds.height())?;
            if !bounds.contains_rect(source) {
                return Err(Error::OutOfBounds.into());
            }
            let dest = scaled_rect(
                edge_pair(target, ox, clip.x(), right(clip), xs),
                edge_pair(target, oy, clip.y(), bottom(clip), ys),
                x.0,
                y.0,
            )?;
            inputs.push((index, bounds));
            mapping.segments.push(Segment {
                source,
                dest,
                rotation: display.rotation,
                scale,
                resampling,
            });
        }
        mapping.validate(canvas)?;
        Ok(Self {
            capture: capture.clone(),
            canvas,
            mapping,
            inputs,
        })
    }

    pub fn canvas(&self) -> Rect {
        self.canvas
    }
    pub fn mapping(&self) -> &Mapping {
        &self.mapping
    }
    pub fn required_inputs(&self) -> &[(usize, Rect)] {
        &self.inputs
    }

    /// Consume frames on success and on every failure. The caller can narrow
    /// the selection before calling this method if timing evidence is missing.
    pub fn compose(
        self,
        session: &Session,
        mut frames: Vec<Frame>,
        policy: Policy,
    ) -> Result<Selection, DisplayError> {
        session.validate(&self.capture)?;
        let cancel = self.capture.cancellation();
        cancel.check()?;
        if frames.len() != self.inputs.len() {
            return Err(DisplayError::MissingFrame);
        }
        frames.sort_unstable_by_key(|f| f.index);
        let budget = frames[0].pixels.budget();
        let mut color = Color::VerifiedSrgb;
        let mut times = Vec::with_capacity(frames.len());
        for (frame, &(index, bounds)) in frames.iter().zip(&self.inputs) {
            session.validate(&frame.capture)?;
            if frame.index != index {
                return Err(DisplayError::MissingFrame);
            }
            if frame.pixels.bounds() != bounds || !budget.same(frame.pixels.budget()) {
                return Err(DisplayError::InvalidMapping);
            }
            match frame.color {
                Color::Unknown => return Err(DisplayError::UnverifiedColor),
                Color::AssumedSrgb => color = Color::AssumedSrgb,
                Color::ConvertedToSrgb if color == Color::VerifiedSrgb => {
                    color = Color::ConvertedToSrgb
                }
                _ => {}
            }
            times.push(frame.time);
        }
        let evidence = assess(&times, policy).map_err(DisplayError::Timing)?;
        let mut pixels = Pixels::transparent(budget, self.canvas)?;
        for (frame, segment) in frames.into_iter().zip(&self.mapping.segments) {
            segment.copy(&frame.pixels, &mut pixels, cancel)?;
        }
        cancel.check()?;
        Ok(Selection {
            capture: self.capture,
            pixels,
            mapping: self.mapping,
            color,
            evidence,
            times,
        })
    }
}

impl Segment {
    /// Inverse destination pixel-center sampling. Both extents are <= MAX_SIDE.
    pub fn native_pixel(&self, x: i64, y: i64) -> Result<(i64, i64), Error> {
        if !self.dest.contains(x, y) {
            return Err(Error::OutOfBounds);
        }
        let (w, h) = self
            .rotation
            .oriented(self.source.width(), self.source.height());
        let nearest = |offset: i64, src: u32, dst: u32| {
            ((2 * i128::from(offset) + 1) * i128::from(src) / (2 * i128::from(dst))) as i64
        };
        let u = nearest(x - self.dest.x(), w, self.dest.width());
        let v = nearest(y - self.dest.y(), h, self.dest.height());
        let r = self.source;
        let (last_x, last_y) = (right(r) - 1, bottom(r) - 1);
        Ok(match self.rotation {
            Rotation::R0 => (r.x() + u, r.y() + v),
            Rotation::R90 => (r.x() + v, last_y - u),
            Rotation::R180 => (last_x - u, last_y - v),
            Rotation::R270 => (last_x - v, r.y() + u),
        })
    }

    fn copy(
        &self,
        src: &Pixels,
        dst: &mut Pixels,
        cancel: &crate::Cancellation,
    ) -> Result<(), Error> {
        let r = self.dest;
        for y in r.y()..bottom(r) {
            cancel.check()?;
            let row = &mut dst.row_mut(y as usize)[r.x() as usize * 4..right(r) as usize * 4];
            if self.rotation == Rotation::R0 && self.resampling == Resampling::None {
                let offset = (self.source.y() + y - r.y()) as usize * src.stride()
                    + self.source.x() as usize * 4;
                row.copy_from_slice(&src.bytes()[offset..offset + row.len()]);
            } else {
                for (col, pixel) in row.as_chunks_mut::<4>().0.iter_mut().enumerate() {
                    let (sx, sy) = self.native_pixel(r.x() + col as i64, y)?;
                    pixel.copy_from_slice(&src.sample(sx, sy)?);
                }
            }
        }
        Ok(())
    }
}
