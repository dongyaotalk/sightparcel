//! Local p32 coordinates preserve half-widths of odd p16 strokes.
//! Validation bounds the canvas to 32768 px before any local arithmetic.
//! Products of two coordinates fit i64. Squared cross products use i128.
use crate::{
    validate_annotations, validate_masks, Annotation, AnnotationGeometry, Cancellation, Cap, Error,
    Join, Pixels, Rect, RenderOptions, SubPixelPoint, Work,
};
use std::collections::BTreeMap;

#[derive(Clone, Copy, Debug)]
struct P(i64, i64);
impl P {
    fn add(self, b: Self) -> Self {
        Self(self.0 + b.0, self.1 + b.1)
    }
    fn sub(self, b: Self) -> Self {
        Self(self.0 - b.0, self.1 - b.1)
    }
    fn dot(self, b: Self) -> i64 {
        self.0 * b.0 + self.1 * b.1
    }
    fn cross(self, b: Self) -> i64 {
        self.0 * b.1 - self.1 * b.0
    }
    fn normal(self) -> Self {
        Self(-self.1, self.0)
    }
    fn unit_times(self, n: i64) -> Self {
        let length = (i128::from(self.dot(self)) << 32).isqrt();
        let scale = |v| (((i128::from(v) * i128::from(n)) << 16) / length) as i64;
        Self(scale(self.0), scale(self.1))
    }
}

#[derive(Clone, Copy)]
enum Piece {
    Fill(P, P),
    Disk(P, i64),
    Strip(P, P, i64),
    Triangle(P, P, P),
    // center, outer rx/ry, inner hole rx/ry (zero inner radii = filled ellipse)
    Ellipse(P, i64, i64, i64, i64),
}

#[derive(Clone, Copy)]
struct BoxPx {
    x: u32,
    y: u32,
    end_x: u32,
    end_y: u32,
}
impl BoxPx {
    fn area(self) -> u64 {
        u64::from(self.end_x - self.x) * u64::from(self.end_y - self.y)
    }
    fn tiles(self, side: u32) -> Self {
        Self {
            x: self.x / side,
            y: self.y / side,
            end_x: self.end_x.div_ceil(side),
            end_y: self.end_y.div_ceil(side),
        }
    }
}
impl Piece {
    fn clipped(self, crop: Rect) -> Option<BoxPx> {
        let (a, b, c, r) = match self {
            Self::Fill(a, b) => (a, b, b, 0),
            Self::Disk(a, r) => (a, a, a, r),
            Self::Strip(a, b, r) => (a, b, b, r),
            Self::Triangle(a, b, c) => (a, b, c, 0),
            Self::Ellipse(a, rx, ry, _, _) => (
                a,
                P(a.0 - rx.max(0), a.1 - ry.max(0)),
                P(a.0 + rx.max(0), a.1 + ry.max(0)),
                0,
            ),
        };
        let axis = |a: i64, b: i64, c: i64, limit: u32| {
            let start = (a.min(b).min(c) - r).max(0) / 32;
            let end = ((a.max(b).max(c) + r + 31).max(0) / 32).min(i64::from(limit));
            (start as u32, end as u32)
        };
        let (x, end_x) = axis(a.0, b.0, c.0, crop.width());
        let (y, end_y) = axis(a.1, b.1, c.1, crop.height());
        (x < end_x && y < end_y).then_some(BoxPx { x, y, end_x, end_y })
    }

    fn hit(self, p: P) -> bool {
        match self {
            Self::Fill(a, b) => (a.0..b.0).contains(&p.0) && (a.1..b.1).contains(&p.1),
            Self::Disk(a, r) => p.sub(a).dot(p.sub(a)) <= r * r,
            Self::Strip(a, b, r) => {
                let u = b.sub(a);
                let v = p.sub(a);
                let length = u.dot(u);
                length != 0
                    && (0..=length).contains(&u.dot(v))
                    && i128::from(u.cross(v)).pow(2) <= i128::from(length) * i128::from(r * r)
            }
            Self::Triangle(a, b, c) => {
                let side = |u: P, v: P| v.sub(u).cross(p.sub(u));
                let s = [side(a, b), side(b, c), side(c, a)];
                b.sub(a).cross(c.sub(a)) != 0
                    && (s.iter().all(|v| *v >= 0) || s.iter().all(|v| *v <= 0))
            }
            Self::Ellipse(center, rx, ry, inner_x, inner_y) => {
                let inside = |p: P, rx: i64, ry: i64| -> bool {
                    if rx <= 0 || ry <= 0 {
                        return false;
                    }
                    let dx = i128::from(p.0 - center.0);
                    let dy = i128::from(p.1 - center.1);
                    let rx = i128::from(rx);
                    let ry = i128::from(ry);
                    dx * dx * ry * ry + dy * dy * rx * rx <= rx * rx * ry * ry
                };
                inside(p, rx, ry) && !inside(p, inner_x, inner_y)
            }
        }
    }
    fn mask(self, x: u32, y: u32) -> u16 {
        let mut bits = 0;
        for j in 0..4 {
            for i in 0..4 {
                let p = P(i64::from(x) * 32 + 4 + i * 8, i64::from(y) * 32 + 4 + j * 8);
                if self.hit(p) {
                    bits |= 1 << (4 * j + i);
                }
            }
        }
        bits
    }
}

type Emit<'a> = dyn FnMut(Piece) -> Result<(), Error> + 'a;

fn path(
    a: &Annotation,
    n: usize,
    point: impl Fn(usize) -> P,
    closed: bool,
    emit: &mut Emit<'_>,
) -> Result<(), Error> {
    let r = i64::from(a.stroke_width_16);
    for i in 0..n {
        let p = point(i);
        let next = point((i + 1) % n);
        if closed || i + 1 < n {
            emit(Piece::Strip(p, next, r))?;
        }
        if !closed && (i == 0 || i + 1 == n) {
            if a.cap == Cap::Round {
                emit(Piece::Disk(p, r))?;
            }
        } else if a.join == Join::Round {
            emit(Piece::Disk(p, r))?;
        } else {
            let incoming = p.sub(point((i + n - 1) % n));
            let outgoing = next.sub(p);
            let side = -incoming.cross(outgoing).signum();
            if side != 0 {
                emit(Piece::Triangle(
                    p,
                    p.add(incoming.normal().unit_times(r * side)),
                    p.add(outgoing.normal().unit_times(r * side)),
                ))?;
            }
        }
    }
    Ok(())
}

fn ellipse_local(b: &crate::SubPixelRect, crop: Rect) -> (P, i64, i64) {
    let x = ((i128::from(b.x_16) - i128::from(crop.x()) * 16) * 2) as i64;
    let y = ((i128::from(b.y_16) - i128::from(crop.y()) * 16) * 2) as i64;
    let rx = i64::from(b.width_16);
    let ry = i64::from(b.height_16);
    (P(x + rx, y + ry), rx, ry)
}

// 5x7 deterministic digit glyphs; no font dependency. Each row is a 5-bit mask.
const DIGITS: [[u8; 7]; 10] = [
    [
        0b01110, 0b10001, 0b10011, 0b10101, 0b11001, 0b10001, 0b01110,
    ],
    [
        0b00100, 0b01100, 0b00100, 0b00100, 0b00100, 0b00100, 0b01110,
    ],
    [
        0b01110, 0b10001, 0b00001, 0b00010, 0b00100, 0b01000, 0b11111,
    ],
    [
        0b11110, 0b00001, 0b00001, 0b01110, 0b00001, 0b00001, 0b11110,
    ],
    [
        0b00010, 0b00110, 0b01010, 0b10010, 0b11111, 0b00010, 0b00010,
    ],
    [
        0b11111, 0b10000, 0b10000, 0b11110, 0b00001, 0b00001, 0b11110,
    ],
    [
        0b01110, 0b10000, 0b10000, 0b11110, 0b10001, 0b10001, 0b01110,
    ],
    [
        0b11111, 0b00001, 0b00010, 0b00100, 0b01000, 0b01000, 0b01000,
    ],
    [
        0b01110, 0b10001, 0b10001, 0b01110, 0b10001, 0b10001, 0b01110,
    ],
    [
        0b01110, 0b10001, 0b10001, 0b01111, 0b00001, 0b00001, 0b01110,
    ],
];

fn step_digits(
    number: u32,
    crop: Rect,
    b: &crate::SubPixelRect,
    emit: &mut Emit<'_>,
) -> Result<(), Error> {
    let (center, rx, ry) = ellipse_local(b, crop);
    let d = rx.min(ry) * 2; // p32 diameter
    let text: Vec<u8> = number.to_string().bytes().map(|c| c - b'0').collect();
    let n = text.len() as i64;
    let cols = n * 5 + (n - 1);
    let max_w = (d * 78) / 100;
    let max_h = (d * 62) / 100;
    let cell = (max_w / cols).min(max_h / 7).max(1);
    let w = cols * cell;
    let h = 7 * cell;
    let x0 = center.0 - w / 2;
    let y0 = center.1 - h / 2;
    for (i, digit) in text.into_iter().enumerate() {
        let gx = x0 + i as i64 * 6 * cell;
        for (row, bits) in DIGITS[digit as usize].iter().enumerate() {
            for col in 0..5 {
                if bits & (1 << (4 - col)) != 0 {
                    let px = gx + col as i64 * cell;
                    let py = y0 + row as i64 * cell;
                    emit(Piece::Fill(P(px, py), P(px + cell, py + cell)))?;
                }
            }
        }
    }
    Ok(())
}

#[derive(Clone, Copy)]
enum Pass {
    Fill,
    Stroke,
    Badge,
    Digits(u32),
    Mosaic,
    Text,
}

fn contrast(color: [u8; 4]) -> [u8; 4] {
    let lum =
        (77 * u32::from(color[0]) + 150 * u32::from(color[1]) + 29 * u32::from(color[2])) >> 8;
    if lum >= 150 {
        [0, 0, 0, 255]
    } else {
        [255, 255, 255, 255]
    }
}

fn pieces(a: &Annotation, crop: Rect, pass: Pass, emit: &mut Emit<'_>) -> Result<(), Error> {
    let local = |p: SubPixelPoint| {
        P(
            ((i128::from(p.x_16) - i128::from(crop.x()) * 16) * 2) as i64,
            ((i128::from(p.y_16) - i128::from(crop.y()) * 16) * 2) as i64,
        )
    };
    let rect_pieces =
        |b: &crate::SubPixelRect, fill: bool, emit: &mut Emit<'_>| -> Result<(), Error> {
            let p = local(SubPixelPoint {
                x_16: b.x_16,
                y_16: b.y_16,
            });
            let q = p.add(P(i64::from(b.width_16) * 2, i64::from(b.height_16) * 2));
            if fill {
                emit(Piece::Fill(p, q))
            } else {
                path(a, 4, |i| [p, P(q.0, p.1), q, P(p.0, q.1)][i], true, emit)
            }
        };
    use AnnotationGeometry::*;
    match (&a.geometry, pass) {
        (Rect(b) | Highlight(b), Pass::Fill) => rect_pieces(b, true, emit),
        (Rect(b) | Highlight(b), Pass::Stroke) => rect_pieces(b, false, emit),
        (Ellipse(b), Pass::Fill) => {
            let (c, rx, ry) = ellipse_local(b, crop);
            if rx > 0 && ry > 0 {
                emit(Piece::Ellipse(c, rx, ry, 0, 0))?;
            }
            Ok(())
        }
        (Ellipse(b), Pass::Stroke) => {
            let (c, rx, ry) = ellipse_local(b, crop);
            if rx > 0 && ry > 0 {
                let h = i64::from(a.stroke_width_16);
                emit(Piece::Ellipse(
                    c,
                    rx + h,
                    ry + h,
                    (rx - h).max(0),
                    (ry - h).max(0),
                ))?;
            }
            Ok(())
        }
        (Step { rect, .. }, Pass::Badge) => {
            let (c, rx, ry) = ellipse_local(rect, crop);
            if rx > 0 && ry > 0 {
                emit(Piece::Ellipse(c, rx, ry, 0, 0))?;
            }
            Ok(())
        }
        (Step { rect, number }, Pass::Digits(n)) if *number == n => {
            step_digits(*number, crop, rect, emit)
        }
        (Pen(points), Pass::Stroke) => path(a, points.len(), |i| local(points[i]), false, emit),
        (Line { start, end } | Arrow { start, end }, Pass::Stroke) => {
            let (p, q) = (local(*start), local(*end));
            path(a, 2, |i| [p, q][i], false, emit)?;
            if matches!(a.geometry, Arrow { .. }) {
                let u = q.sub(p);
                let length = (6 * i64::from(a.stroke_width_16)).min(u.dot(u).isqrt() / 2);
                let base = q.sub(u.unit_times(length));
                let wing = u.normal().unit_times(length / 2);
                if length >= 2 {
                    path(
                        a,
                        3,
                        |i| [base.add(wing), q, base.sub(wing)][i],
                        false,
                        emit,
                    )?;
                }
            }
            Ok(())
        }
        (Mosaic { .. }, Pass::Mosaic) | (Text { .. }, Pass::Text) => Ok(()),
        _ => Err(Error::UnsupportedAnnotation),
    }
}

fn layers(
    items: &[Annotation],
    mut visit: impl FnMut(&Annotation, Pass, [u8; 4]) -> Result<(), Error>,
) -> Result<(), Error> {
    for a in items {
        if !a.supported() {
            return Err(Error::UnsupportedAnnotation);
        }
        if !a.visible {
            continue;
        }
        match &a.geometry {
            AnnotationGeometry::Redact(_) => return Err(Error::UnsupportedAnnotation),
            AnnotationGeometry::Mosaic { .. } => visit(a, Pass::Mosaic, a.color)?,
            AnnotationGeometry::Text { .. } => visit(a, Pass::Text, a.color)?,
            AnnotationGeometry::Step { number, .. } => {
                visit(a, Pass::Badge, a.color)?;
                visit(a, Pass::Digits(*number), contrast(a.color))?;
            }
            _ => {
                if let Some(fill) = a.fill {
                    visit(a, Pass::Fill, fill)?;
                }
                visit(a, Pass::Stroke, a.color)?;
            }
        }
    }
    Ok(())
}

fn floor_div16(v: i64) -> i64 {
    v.div_euclid(16)
}

fn ceil_div16(v: i64) -> i64 {
    (v + 15).div_euclid(16)
}

// Pixel bounds relative to crop: (x, y, width, height) clipped to the crop.
fn raster_box(rect: &crate::SubPixelRect, crop: Rect) -> Option<(u32, u32, u32, u32)> {
    let x0 = floor_div16(rect.x_16).max(crop.x());
    let y0 = floor_div16(rect.y_16).max(crop.y());
    let x1 =
        ceil_div16(rect.x_16 + i64::from(rect.width_16)).min(crop.x() + i64::from(crop.width()));
    let y1 =
        ceil_div16(rect.y_16 + i64::from(rect.height_16)).min(crop.y() + i64::from(crop.height()));
    if x1 <= x0 || y1 <= y0 {
        return None;
    }
    Some((
        (x0 - crop.x()) as u32,
        (y0 - crop.y()) as u32,
        (x1 - x0) as u32,
        (y1 - y0) as u32,
    ))
}

#[derive(Default)]
struct Plan {
    work: Work,
    max_pairs: usize,
    max_pieces: usize,
}

fn plan(
    bounds: Rect,
    crop: Rect,
    items: &[Annotation],
    cancel: &Cancellation,
    opt: RenderOptions,
) -> Result<Plan, Error> {
    opt.check(cancel)?;
    if !bounds.contains_rect(crop) {
        return Err(Error::OutOfBounds);
    }
    validate_annotations(items, bounds)?;
    let mut plan = Plan::default();
    layers(items, |a, pass, _| {
        let before = plan.work.pairs;
        let mut count = 0;
        if matches!(pass, Pass::Mosaic | Pass::Text) {
            match &a.geometry {
                AnnotationGeometry::Mosaic {
                    rect,
                    block_size_px,
                } => {
                    let work = mosaic_sample_pixels(bounds, crop, rect, i64::from(*block_size_px))?;
                    plan.work.charge(work, 0, opt.limit)?;
                }
                AnnotationGeometry::Text { rect, .. } => {
                    if let Some((_, _, w, h)) = raster_box(rect, crop) {
                        plan.work
                            .charge(u64::from(w) * u64::from(h), 0, opt.limit)?;
                    }
                }
                _ => return Err(Error::UnsupportedAnnotation),
            }
            return Ok(());
        }
        pieces(a, crop, pass, &mut |piece| {
            opt.check(cancel)?;
            if let Some(b) = piece.clipped(crop) {
                plan.work
                    .charge(b.area(), b.tiles(opt.tile_side).area(), opt.limit)?;
                count += 1;
            }
            Ok(())
        })?;
        plan.max_pieces = plan.max_pieces.max(count);
        plan.max_pairs = plan.max_pairs.max((plan.work.pairs - before) as usize);
        Ok(())
    })?;
    Ok(plan)
}

/// Calculate the entire cost before allocating output or expanding tile pairs.
pub fn estimate_work(
    bounds: Rect,
    crop: Rect,
    items: &[Annotation],
    cancel: &Cancellation,
    opt: RenderOptions,
) -> Result<Work, Error> {
    Ok(plan(bounds, crop, items, cancel, opt)?.work)
}

fn reserved<T>(count: usize) -> Result<Vec<T>, Error> {
    let mut v = Vec::new();
    v.try_reserve_exact(count)
        .map_err(|_| Error::AllocationFailed)?;
    Ok(v)
}

#[derive(Clone, Copy)]
struct Pair {
    tile: u32,
    fragment: u32,
}

struct Scratch {
    fragments: Vec<(Piece, BoxPx)>,
    pairs: Vec<Pair>,
    masks: Vec<u16>,
    touched: Vec<u16>,
    _charge: crate::Reservation,
}

impl Scratch {
    fn new(plan: &Plan, side: u32, budget: &crate::Budget) -> Result<Self, Error> {
        // The checked plan caps pairs at 2^20, pieces at the same bound
        // and the tile at 256^2. Each mask index fits u16.
        let count = if plan.max_pairs == 0 {
            0
        } else {
            (side * side) as usize
        };
        let charge = budget.reserve(
            plan.max_pairs * size_of::<Pair>()
                + plan.max_pieces * size_of::<(Piece, BoxPx)>()
                + count * 2 * size_of::<u16>(),
        )?;
        let mut masks = reserved(count)?;
        masks.resize(count, 0);
        Ok(Self {
            fragments: reserved(plan.max_pieces)?,
            pairs: reserved(plan.max_pairs)?,
            masks,
            touched: reserved(count)?,
            _charge: charge,
        })
    }
    fn index(
        &mut self,
        piece: Piece,
        b: BoxPx,
        opt: RenderOptions,
        cols: u32,
        cancel: &Cancellation,
    ) -> Result<(), Error> {
        let t = b.tiles(opt.tile_side);
        let fragment = self.fragments.len() as u32;
        self.fragments.push((piece, b));
        for y in t.y..t.end_y {
            opt.check(cancel)?;
            for x in t.x..t.end_x {
                self.pairs.push(Pair {
                    tile: y * cols + x,
                    fragment,
                });
            }
        }
        Ok(())
    }
    fn collect(
        &mut self,
        pair: Pair,
        x: u32,
        y: u32,
        side: u32,
        used: &mut Work,
        limit: Work,
    ) -> Result<(), Error> {
        let (piece, b) = self.fragments[pair.fragment as usize];
        let clip = BoxPx {
            x: b.x.max(x),
            y: b.y.max(y),
            end_x: b.end_x.min(x + side),
            end_y: b.end_y.min(y + side),
        };
        used.charge(clip.area(), 1, limit)?;
        for row in clip.y..clip.end_y {
            for col in clip.x..clip.end_x {
                let i = ((row - y) * side + col - x) as usize;
                let bits = piece.mask(col, row);
                if bits != 0 && self.masks[i] == 0 {
                    self.touched.push(i as u16);
                }
                self.masks[i] |= bits;
            }
        }
        Ok(())
    }
    fn flush(&mut self, out: &mut Pixels, x: u32, y: u32, side: u32, color: [u8; 4]) {
        for i in self.touched.drain(..) {
            let count = std::mem::take(&mut self.masks[i as usize]).count_ones();
            let mut ink = color;
            let cov = (255 * count + 8) / 16;
            ink[3] = ((u32::from(ink[3]) * cov + 127) / 255) as u8;
            let row = y + u32::from(i) / side;
            let col = x + u32::from(i) % side;
            out.over(row as usize * out.stride() + col as usize * 4, ink);
        }
    }
}

fn mosaic_box_pixels(rect: &crate::SubPixelRect) -> (i64, i64, i64, i64) {
    let x0 = floor_div16(rect.x_16);
    let y0 = floor_div16(rect.y_16);
    let x1 = ceil_div16(rect.x_16 + i64::from(rect.width_16));
    let y1 = ceil_div16(rect.y_16 + i64::from(rect.height_16));
    (x0, y0, x1, y1)
}

type MosaicRange = (i64, i64, i64, i64, i64, i64, i64, i64, i64, i64);

fn mosaic_block_range(rect: &crate::SubPixelRect, crop: Rect, block: i64) -> Option<MosaicRange> {
    let (lx, ly, w, h) = raster_box(rect, crop)?;
    let (bx0, by0, _, _) = mosaic_box_pixels(rect);
    let vis_x0 = crop.x() + i64::from(lx);
    let vis_y0 = crop.y() + i64::from(ly);
    let vis_x1 = vis_x0 + i64::from(w);
    let vis_y1 = vis_y0 + i64::from(h);
    let first_x = (vis_x0 - bx0).div_euclid(block);
    let last_x = (vis_x1 - 1 - bx0).div_euclid(block);
    let first_y = (vis_y0 - by0).div_euclid(block);
    let last_y = (vis_y1 - 1 - by0).div_euclid(block);
    Some((
        bx0, by0, first_x, last_x, first_y, last_y, vis_x0, vis_y0, vis_x1, vis_y1,
    ))
}

fn mosaic_sample_pixels(
    bounds: Rect,
    crop: Rect,
    rect: &crate::SubPixelRect,
    block: i64,
) -> Result<u64, Error> {
    let Some((bx0, by0, first_x, last_x, first_y, last_y, ..)) =
        mosaic_block_range(rect, crop, block)
    else {
        return Ok(0);
    };
    let (_, _, bx1, by1) = mosaic_box_pixels(rect);
    let left = bx0.max(bounds.x());
    let right = bx1.min(bounds.x() + i64::from(bounds.width()));
    let top = by0.max(bounds.y());
    let bottom = by1.min(bounds.y() + i64::from(bounds.height()));
    let mut total = 0u64;
    for byi in first_y..=last_y {
        let block_y = by0 + byi * block;
        let sy0 = block_y.max(top);
        let sy1 = (block_y + block).min(bottom);
        if sy1 <= sy0 {
            continue;
        }
        for bxi in first_x..=last_x {
            let block_x = bx0 + bxi * block;
            let sx0 = block_x.max(left);
            let sx1 = (block_x + block).min(right);
            if sx1 > sx0 {
                total = total
                    .checked_add(
                        u64::try_from(sx1 - sx0).map_err(|_| Error::Overflow)?
                            * u64::try_from(sy1 - sy0).map_err(|_| Error::Overflow)?,
                    )
                    .ok_or(Error::Overflow)?;
            }
        }
    }
    Ok(total)
}

#[allow(clippy::too_many_arguments)]
fn render_mosaic(
    a: &Annotation,
    block: u32,
    source: &Pixels,
    crop: Rect,
    out: &mut Pixels,
    cancel: &Cancellation,
    opt: RenderOptions,
    used: &mut Work,
    limit: Work,
) -> Result<(), Error> {
    let rect = match &a.geometry {
        AnnotationGeometry::Mosaic { rect, .. } => rect,
        _ => return Err(Error::UnsupportedAnnotation),
    };
    let block = i64::from(block.max(1));
    let Some((bx0, by0, first_x, last_x, first_y, last_y, vis_x0, vis_y0, vis_right, vis_bottom)) =
        mosaic_block_range(rect, crop, block)
    else {
        return Ok(());
    };
    let work = mosaic_sample_pixels(source.bounds(), crop, rect, block)?;
    used.charge(work, 0, limit)?;
    let (_, _, bx1, by1) = mosaic_box_pixels(rect);
    let bounds = source.bounds();
    let left = bx0.max(bounds.x());
    let right = bx1.min(bounds.x() + i64::from(bounds.width()));
    let top = by0.max(bounds.y());
    let bottom = by1.min(bounds.y() + i64::from(bounds.height()));
    let stride = out.stride();
    let cx = crop.x();
    let cy = crop.y();
    let layer_alpha = u32::from(a.color[3]);
    for byi in first_y..=last_y {
        opt.check(cancel)?;
        let block_y = by0 + byi * block;
        let sy0 = block_y.max(top);
        let sy1 = (block_y + block).min(bottom);
        if sy1 <= sy0 {
            continue;
        }
        let out_y0 = block_y.max(vis_y0);
        let out_y1 = (block_y + block).min(vis_bottom);
        if out_y1 <= out_y0 {
            continue;
        }
        for bxi in first_x..=last_x {
            opt.check(cancel)?;
            let block_x = bx0 + bxi * block;
            let sx0 = block_x.max(left);
            let sx1 = (block_x + block).min(right);
            if sx1 <= sx0 {
                continue;
            }
            let out_x0 = block_x.max(vis_x0);
            let out_x1 = (block_x + block).min(vis_right);
            if out_x1 <= out_x0 {
                continue;
            }
            let mut sr = 0u64;
            let mut sg = 0u64;
            let mut sb = 0u64;
            let mut sa = 0u64;
            let mut count = 0u64;
            for yy in sy0..sy1 {
                for xx in sx0..sx1 {
                    let p = source.sample(xx, yy)?;
                    let alpha = u64::from(p[3]);
                    sr += u64::from(p[0]) * alpha;
                    sg += u64::from(p[1]) * alpha;
                    sb += u64::from(p[2]) * alpha;
                    sa += alpha;
                    count += 1;
                }
            }
            if count == 0 {
                continue;
            }
            let avg_a = ((sa + count / 2) / count) as u8;
            let avg = if sa == 0 {
                [0, 0, 0, 0]
            } else {
                let chan = |sum: u64| ((sum + sa / 2) / sa) as u8;
                [chan(sr), chan(sg), chan(sb), avg_a]
            };
            let ink_alpha = ((u32::from(avg_a) * layer_alpha + 127) / 255) as u8;
            if ink_alpha == 0 {
                continue;
            }
            let ink = [avg[0], avg[1], avg[2], ink_alpha];
            for yy in out_y0..out_y1 {
                let row = (yy - cy) as usize * stride;
                for xx in out_x0..out_x1 {
                    out.over(row + (xx - cx) as usize * 4, ink);
                }
            }
        }
    }
    Ok(())
}

#[allow(clippy::too_many_arguments)]
fn render_text(
    a: &Annotation,
    masks: &BTreeMap<String, Pixels>,
    crop: Rect,
    out: &mut Pixels,
    cancel: &Cancellation,
    _opt: RenderOptions,
    used: &mut Work,
    limit: Work,
) -> Result<(), Error> {
    let (rect, mask_id) = match &a.geometry {
        AnnotationGeometry::Text {
            rect,
            mask_resource_id,
            ..
        } => (rect, mask_resource_id),
        _ => return Err(Error::UnsupportedAnnotation),
    };
    let mask = masks.get(mask_id).ok_or(Error::InvalidAnnotation)?;
    let Some((lx, ly, w, h)) = raster_box(rect, crop) else {
        return Ok(());
    };
    used.charge(u64::from(w) * u64::from(h), 0, limit)?;
    let mw = mask.bounds().width() as usize;
    let mh = mask.bounds().height() as usize;
    let tx = (rect.x_16 / 16) - crop.x();
    let ty = (rect.y_16 / 16) - crop.y();
    let stride = out.stride();
    let mb = mask.bytes();
    let color = a.color;
    for row in 0..h {
        cancel.check()?;
        let local_y = ly + row;
        let my = i64::from(local_y) - ty;
        if my < 0 || my >= mh as i64 {
            continue;
        }
        for col in 0..w {
            let local_x = lx + col;
            let mx = i64::from(local_x) - tx;
            if mx < 0 || mx >= mw as i64 {
                continue;
            }
            let mi = ((my as usize) * mw + mx as usize) * 4;
            let cov = u32::from(mb[mi + 3]);
            if cov == 0 {
                continue;
            }
            let alpha = ((u32::from(color[3]) * cov + 127) / 255) as u8;
            let ink = [color[0], color[1], color[2], alpha];
            out.over(local_y as usize * stride + local_x as usize * 4, ink);
        }
    }
    Ok(())
}

/// Evaluate paint in source coordinates only where it survives the final crop.
pub fn render(
    source: &Pixels,
    crop: Rect,
    items: &[Annotation],
    cancel: &Cancellation,
    opt: RenderOptions,
) -> Result<Pixels, Error> {
    static EMPTY: std::sync::LazyLock<BTreeMap<String, Pixels>> =
        std::sync::LazyLock::new(BTreeMap::new);
    render_with_masks(source, crop, items, &EMPTY, cancel, opt)
}

/// Render with immutable text coverage masks resolved by resource id.
pub fn render_with_masks(
    source: &Pixels,
    crop: Rect,
    items: &[Annotation],
    masks: &BTreeMap<String, Pixels>,
    cancel: &Cancellation,
    opt: RenderOptions,
) -> Result<Pixels, Error> {
    validate_masks(items, masks)?;
    let plan = plan(source.bounds(), crop, items, cancel, opt)?;
    let side = opt.tile_side;
    let cols = crop.width().div_ceil(side);
    let mut scratch = Scratch::new(&plan, side, source.budget())?;
    let mut out = source.crop(crop, cancel)?;
    let mut used = Work::default();
    layers(items, |a, pass, color| {
        match pass {
            Pass::Mosaic => {
                let block = match &a.geometry {
                    AnnotationGeometry::Mosaic { block_size_px, .. } => *block_size_px,
                    _ => return Err(Error::UnsupportedAnnotation),
                };
                return render_mosaic(
                    a, block, source, crop, &mut out, cancel, opt, &mut used, plan.work,
                );
            }
            Pass::Text => {
                return render_text(a, masks, crop, &mut out, cancel, opt, &mut used, plan.work);
            }
            _ => {}
        }
        scratch.fragments.clear();
        scratch.pairs.clear();
        pieces(a, crop, pass, &mut |piece| {
            opt.check(cancel)?;
            if let Some(b) = piece.clipped(crop) {
                scratch.index(piece, b, opt, cols, cancel)?;
            }
            Ok(())
        })?;
        scratch.pairs.sort_unstable_by_key(|p| p.tile);
        let mut current = None;
        for i in 0..scratch.pairs.len() {
            opt.check(cancel)?;
            let pair = scratch.pairs[i];
            let x = (pair.tile % cols) * side;
            let y = (pair.tile / cols) * side;
            if current != Some((x, y)) {
                if let Some((px, py)) = current {
                    scratch.flush(&mut out, px, py, side, color);
                }
                current = Some((x, y));
            }
            scratch.collect(pair, x, y, side, &mut used, plan.work)?;
        }
        if let Some((x, y)) = current {
            scratch.flush(&mut out, x, y, side, color);
        }
        Ok(())
    })?;
    opt.check(cancel)?;
    debug_assert_eq!(used, plan.work);
    Ok(out)
}
