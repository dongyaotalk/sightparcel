//! Local p32 coordinates preserve half-widths of odd p16 strokes.
//! Validation bounds the canvas to 32768 px before any local arithmetic.
//! Products of two coordinates fit i64. Squared cross products use i128.
use crate::{
    validate_annotations, Annotation, AnnotationGeometry, Cancellation, Cap, Error, Join, Pixels,
    Rect, RenderOptions, SubPixelPoint, Work,
};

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

fn pieces(a: &Annotation, crop: Rect, fill: bool, emit: &mut Emit<'_>) -> Result<(), Error> {
    let local = |p: SubPixelPoint| {
        P(
            ((i128::from(p.x_16) - i128::from(crop.x()) * 16) * 2) as i64,
            ((i128::from(p.y_16) - i128::from(crop.y()) * 16) * 2) as i64,
        )
    };
    use AnnotationGeometry::*;
    match &a.geometry {
        Rect(b) => {
            let p = local(SubPixelPoint {
                x_16: b.x_16,
                y_16: b.y_16,
            });
            let q = p.add(P(i64::from(b.width_16) * 2, i64::from(b.height_16) * 2));
            if fill {
                return emit(Piece::Fill(p, q));
            }
            path(a, 4, |i| [p, P(q.0, p.1), q, P(p.0, q.1)][i], true, emit)
        }
        Pen(points) => path(a, points.len(), |i| local(points[i]), false, emit),
        Line { start, end } | Arrow { start, end } => {
            let (p, q) = (local(*start), local(*end));
            path(a, 2, |i| [p, q][i], false, emit)?;
            if matches!(a.geometry, Arrow { .. }) {
                let u = q.sub(p);
                // Open head. Limit its axial length to half the shaft.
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
        _ => Err(Error::UnsupportedAnnotation),
    }
}

fn layers(
    items: &[Annotation],
    mut visit: impl FnMut(&Annotation, bool, [u8; 4]) -> Result<(), Error>,
) -> Result<(), Error> {
    for a in items {
        if !a.supported() {
            return Err(Error::UnsupportedAnnotation);
        }
        if !a.visible {
            continue;
        }
        if let Some(fill) = a.fill {
            visit(a, true, fill)?;
        }
        visit(a, false, a.color)?;
    }
    Ok(())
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
    layers(items, |a, fill, _| {
        let before = plan.work.pairs;
        let mut count = 0;
        pieces(a, crop, fill, &mut |piece| {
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

/// Evaluate paint in source coordinates only where it survives the final crop.
pub fn render(
    source: &Pixels,
    crop: Rect,
    items: &[Annotation],
    cancel: &Cancellation,
    opt: RenderOptions,
) -> Result<Pixels, Error> {
    let plan = plan(source.bounds(), crop, items, cancel, opt)?;
    let side = opt.tile_side;
    let cols = crop.width().div_ceil(side);
    let mut scratch = Scratch::new(&plan, side, source.budget())?;
    let mut out = source.crop(crop, cancel)?;
    let mut used = Work::default();
    layers(items, |a, fill, color| {
        scratch.fragments.clear();
        scratch.pairs.clear();
        pieces(a, crop, fill, &mut |piece| {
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
