use crate::{render, Cancellation, Error, Pixels, Rect, RenderOptions, Reservation};

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Cap {
    Round,
    Butt,
}
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Join {
    Round,
    Bevel,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct SubPixelPoint {
    pub x_16: i64,
    pub y_16: i64,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct SubPixelRect {
    pub x_16: i64,
    pub y_16: i64,
    pub width_16: u32,
    pub height_16: u32,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub enum AnnotationGeometry {
    Rect(SubPixelRect),
    Highlight(SubPixelRect),
    Redact(SubPixelRect),
    Line {
        start: SubPixelPoint,
        end: SubPixelPoint,
    },
    Pen(Vec<SubPixelPoint>),
    Arrow {
        start: SubPixelPoint,
        end: SubPixelPoint,
    },
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct Annotation {
    pub id: String,
    pub order: u32,
    pub visible: bool,
    pub stroke_width_16: u32,
    pub color: [u8; 4],
    pub cap: Cap,
    pub join: Join,
    pub fill: Option<[u8; 4]>,
    pub geometry: AnnotationGeometry,
}

const MAX_ITEMS: usize = 4096;
const MAX_POINTS: usize = 65536;

impl Annotation {
    pub fn supported(&self) -> bool {
        (16..=4096).contains(&self.stroke_width_16)
            && !matches!(
                self.geometry,
                AnnotationGeometry::Highlight(_) | AnnotationGeometry::Redact(_)
            )
    }

    fn checked_points(&self, bounds: Rect) -> Result<usize, Error> {
        use AnnotationGeometry::*;
        let valid_color = |c: [u8; 4]| c[3] != 0 || c == [0; 4];
        if self.id.is_empty()
            || self.id.len() > 64
            || !(1..=4096).contains(&self.stroke_width_16)
            || !valid_color(self.color)
            || self
                .fill
                .is_some_and(|c| !valid_color(c) || !matches!(self.geometry, Rect(_)))
        {
            return Err(Error::InvalidAnnotation);
        }
        // Normalize in i128 before narrowing. A signed desktop origin may
        // be close to i64::MIN even when the selection itself is tiny.
        let left = i128::from(bounds.x()) * 16;
        let top = i128::from(bounds.y()) * 16;
        let right = left + i128::from(bounds.width()) * 16;
        let bottom = top + i128::from(bounds.height()) * 16;
        let inside = |p: &SubPixelPoint| {
            (left..=right).contains(&i128::from(p.x_16))
                && (top..=bottom).contains(&i128::from(p.y_16))
        };
        match &self.geometry {
            Rect(r) | Highlight(r) | Redact(r)
                if r.width_16 > 0
                    && r.height_16 > 0
                    && i128::from(r.x_16) >= left
                    && i128::from(r.y_16) >= top
                    && i128::from(r.x_16) + i128::from(r.width_16) <= right
                    && i128::from(r.y_16) + i128::from(r.height_16) <= bottom =>
            {
                Ok(4)
            }
            Arrow { start, end } | Line { start, end }
                if start != end && inside(start) && inside(end) =>
            {
                Ok(2)
            }
            Pen(p)
                if (2..=8192).contains(&p.len())
                    && p.iter().all(inside)
                    && p.windows(2).all(|ab| ab[0] != ab[1]) =>
            {
                Ok(p.len())
            }
            _ => Err(Error::InvalidAnnotation),
        }
    }
}

/// Check structure independently of renderer support. Old or narrow styles
/// may be inspectable even when this renderer cannot paint them.
pub fn validate_annotations(items: &[Annotation], bounds: Rect) -> Result<(), Error> {
    bounds.rgba_len()?;
    if items.len() > MAX_ITEMS {
        return Err(Error::InvalidAnnotation);
    }
    let mut points = 0;
    let mut ids = std::collections::HashSet::new();
    for (i, a) in items.iter().enumerate() {
        points += a.checked_points(bounds)?;
        if points > MAX_POINTS || a.order as usize != i || !ids.insert(&a.id) {
            return Err(Error::InvalidAnnotation);
        }
    }
    Ok(())
}

const HISTORY: usize = 256;

// A single journal stores reversible deltas. Moving its cursor never
// allocates, clones pixels or replays earlier strokes.
enum Delta {
    Layer(usize, usize),
    Splice {
        index: usize,
        remove: bool,
        put: Option<(Annotation, Reservation)>,
    },
}

/// An immutable selected source, the current annotations and up to 256 edits.
pub struct Editor {
    source: Pixels,
    commands: Vec<Annotation>,
    charges: Vec<Reservation>,
    journal: Vec<Delta>,
    cursor: usize,
    version: u64,
    output: Option<Cancellation>,
    _slots: Reservation,
}

impl Editor {
    pub fn from_selection(frame: Pixels, crop: Rect, cancel: &Cancellation) -> Result<Self, Error> {
        let source = frame.crop(crop, cancel)?;
        drop(frame);
        Self::open(source, Vec::new())
    }

    pub fn open(source: Pixels, items: Vec<Annotation>) -> Result<Self, Error> {
        validate_annotations(&items, source.bounds())?;
        let slots = source.budget().reserve(
            MAX_ITEMS * (size_of::<Annotation>() + size_of::<Reservation>())
                + HISTORY * size_of::<Delta>(),
        )?;
        let mut journal = Vec::new();
        journal
            .try_reserve_exact(HISTORY)
            .map_err(|_| Error::AllocationFailed)?;
        let mut commands = Vec::new();
        let mut charges = Vec::new();
        commands
            .try_reserve_exact(MAX_ITEMS)
            .map_err(|_| Error::AllocationFailed)?;
        charges
            .try_reserve_exact(MAX_ITEMS)
            .map_err(|_| Error::AllocationFailed)?;
        for item in items {
            charges.push(Self::charge(&source, &item)?);
            commands.push(item);
        }
        Ok(Self {
            source,
            cursor: 0,
            journal,
            commands,
            charges,
            version: 0,
            output: None,
            _slots: slots,
        })
    }

    fn charge(source: &Pixels, item: &Annotation) -> Result<Reservation, Error> {
        if !item.supported() {
            return Err(Error::UnsupportedAnnotation);
        }
        let extra = match &item.geometry {
            AnnotationGeometry::Pen(p) => p.capacity() * size_of::<SubPixelPoint>(),
            _ => 0,
        };
        source.budget().reserve(
            extra
                .checked_add(item.id.capacity())
                .ok_or(Error::Overflow)?,
        )
    }
    pub fn source(&self) -> &Pixels {
        &self.source
    }
    pub fn annotations(&self) -> &[Annotation] {
        &self.commands
    }
    pub fn version(&self) -> u64 {
        self.version
    }
    fn flip(&mut self, index: usize) {
        match &mut self.journal[index] {
            Delta::Layer(a, b) => {
                let ann = self.commands.remove(*a);
                let charge = self.charges.remove(*a);
                self.commands.insert(*b, ann);
                self.charges.insert(*b, charge);
                std::mem::swap(a, b);
            }
            Delta::Splice { index, remove, put } => {
                let old =
                    remove.then(|| (self.commands.remove(*index), self.charges.remove(*index)));
                *remove = put.is_some();
                if let Some((item, charge)) = put.take() {
                    self.commands.insert(*index, item);
                    self.charges.insert(*index, charge);
                }
                *put = old;
            }
        }
        for (i, a) in self.commands.iter_mut().enumerate() {
            a.order = i as u32;
        }
    }

    fn advance(&mut self) -> Result<(), Error> {
        self.version = self.version.checked_add(1).ok_or(Error::Overflow)?;
        if let Some(output) = self.output.take() {
            output.cancel();
        }
        Ok(())
    }

    fn record(&mut self, delta: Delta) -> Result<(), Error> {
        self.advance()?;
        self.journal.truncate(self.cursor);
        if self.cursor == HISTORY {
            self.journal.remove(0);
            self.cursor -= 1;
        }
        self.journal.push(delta);
        self.flip(self.cursor);
        self.cursor += 1;
        Ok(())
    }

    fn store(&mut self, index: usize, item: Annotation) -> Result<(), Error> {
        let replace = index < self.commands.len();
        if !replace && index == MAX_ITEMS {
            return Err(Error::BudgetExceeded);
        }
        let bounds = self.source.bounds();
        let mut points = item.checked_points(bounds)?;
        for (i, existing) in self.commands.iter().enumerate() {
            if i == index {
                continue;
            }
            points += existing.checked_points(bounds)?;
            if points > MAX_POINTS || existing.id == item.id {
                return Err(Error::InvalidAnnotation);
            }
        }
        let charge = Self::charge(&self.source, &item)?;
        self.record(Delta::Splice {
            index,
            remove: replace,
            put: Some((item, charge)),
        })
    }

    pub fn push(&mut self, item: Annotation) -> Result<(), Error> {
        self.store(self.commands.len(), item)
    }

    pub fn replace(&mut self, index: usize, item: Annotation) -> Result<(), Error> {
        if self.commands.get(index).ok_or(Error::OutOfBounds)?.id != item.id {
            return Err(Error::InvalidAnnotation);
        }
        self.store(index, item)
    }

    pub fn remove(&mut self, index: usize) -> Result<(), Error> {
        if index >= self.commands.len() {
            return Err(Error::OutOfBounds);
        }
        self.record(Delta::Splice {
            index,
            remove: true,
            put: None,
        })
    }

    pub fn move_layer(&mut self, from: usize, to: usize) -> Result<(), Error> {
        if from.max(to) >= self.commands.len() {
            return Err(Error::OutOfBounds);
        }
        if from == to {
            return Ok(());
        }
        self.record(Delta::Layer(from, to))
    }

    pub fn undo(&mut self) -> Result<(), Error> {
        if self.cursor == 0 {
            return Err(Error::InvalidPhase);
        }
        self.advance()?;
        self.cursor -= 1;
        self.flip(self.cursor);
        Ok(())
    }

    pub fn redo(&mut self) -> Result<(), Error> {
        if self.cursor == self.journal.len() {
            return Err(Error::InvalidPhase);
        }
        self.advance()?;
        self.flip(self.cursor);
        self.cursor += 1;
        Ok(())
    }

    /// Bind one pending output to this edit generation. A later successful
    /// edit cancels its commit permit through the session arbitration cell.
    pub fn prepare_output(
        &mut self,
        session: &mut crate::Session,
        capture: &crate::Capture,
        version: u64,
    ) -> Result<crate::Operation, Error> {
        if version != self.version {
            return Err(Error::Stale);
        }
        let op = session.prepare(capture)?;
        if let Some(previous) = self.output.replace(op.cancellation().clone()) {
            previous.cancel();
        }
        Ok(op)
    }

    pub fn render(&self, version: u64, crop: Rect, cancel: &Cancellation) -> Result<Pixels, Error> {
        if self.version != version {
            return Err(Error::Stale);
        }
        render(
            &self.source,
            crop,
            self.annotations(),
            cancel,
            RenderOptions::default(),
        )
    }
}
