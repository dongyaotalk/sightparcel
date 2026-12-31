use crate::{Budget, Cancellation, Error, Rect, Reservation};

/// Owned, tightly packed, row-major RGBA8. Channels are straight sRGB.
/// Slices cannot outlive the allocation and its reservation.
pub struct Pixels {
    bounds: Rect,
    data: Vec<u8>,
    storage: Reservation,
}

impl std::fmt::Debug for Pixels {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Pixels")
            .field("bounds", &self.bounds)
            .finish_non_exhaustive()
    }
}

impl Pixels {
    /// Copy straight sRGB input. Account for the borrowed frame during the copy.
    /// Padding after the last row is optional and never copied.
    pub fn from_rgba(
        budget: &Budget,
        bounds: Rect,
        stride: usize,
        input: &[u8],
        cancel: &Cancellation,
    ) -> Result<Self, Error> {
        cancel.check()?;
        bounds.rgba_len()?;
        let row = bounds.width() as usize * 4;
        if stride < row {
            return Err(Error::InvalidStride);
        }
        let span = (bounds.height() as usize - 1)
            .checked_mul(stride)
            .and_then(|n| n.checked_add(row))
            .ok_or(Error::Overflow)?;
        if input.len() < span {
            return Err(Error::ShortBuffer);
        }
        let _source = budget.reserve(input.len())?;
        Self::copy_rows(budget, bounds, stride, input, cancel)
    }

    fn copy_rows(
        budget: &Budget,
        bounds: Rect,
        stride: usize,
        input: &[u8],
        cancel: &Cancellation,
    ) -> Result<Self, Error> {
        let len = bounds.rgba_len()?;
        let storage = budget.reserve(len)?;
        let mut data = allocate(len)?;
        let width = bounds.width() as usize * 4;
        for row in input.chunks(stride).take(bounds.height() as usize) {
            cancel.check()?;
            let start = data.len();
            data.extend_from_slice(&row[..width]);
            for rgba in data[start..].as_chunks_mut::<4>().0 {
                if rgba[3] == 0 {
                    rgba.fill(0);
                }
            }
        }
        cancel.check()?;
        Ok(Self {
            bounds,
            data,
            storage,
        })
    }

    pub(crate) fn transparent(budget: &Budget, bounds: Rect) -> Result<Self, Error> {
        let len = bounds.rgba_len()?;
        let storage = budget.reserve(len)?;
        let mut data = allocate(len)?;
        data.resize(len, 0);
        Ok(Self {
            bounds,
            data,
            storage,
        })
    }

    pub(crate) fn row_mut(&mut self, row: usize) -> &mut [u8] {
        let stride = self.stride();
        &mut self.data[row * stride..(row + 1) * stride]
    }

    pub(crate) fn over(&mut self, offset: usize, ink: [u8; 4]) {
        let pixel: &mut [u8; 4] = (&mut self.data[offset..offset + 4]).try_into().unwrap();
        *pixel = blend(ink, *pixel);
    }

    /// Change coordinates without copying or releasing the pixel reservation.
    pub fn into_local(mut self) -> Self {
        self.bounds = Rect::new(0, 0, self.bounds.width(), self.bounds.height()).unwrap();
        self
    }

    pub fn bounds(&self) -> Rect {
        self.bounds
    }
    pub fn bytes(&self) -> &[u8] {
        &self.data
    }
    pub fn budget(&self) -> &Budget {
        self.storage.budget()
    }
    pub fn stride(&self) -> usize {
        self.bounds.width() as usize * 4
    }

    fn offset(&self, x: i64, y: i64) -> Result<usize, Error> {
        if !self.bounds.contains(x, y) {
            return Err(Error::OutOfBounds);
        }
        // Subtract only after containment. Both differences then fit MAX_SIDE.
        let col = (x - self.bounds.x()) as usize;
        let row = (y - self.bounds.y()) as usize;
        row.checked_mul(self.stride())
            .and_then(|i| i.checked_add(col * 4))
            .ok_or(Error::Overflow)
    }

    pub fn sample(&self, x: i64, y: i64) -> Result<[u8; 4], Error> {
        let i = self.offset(x, y)?;
        Ok(self.data[i..i + 4].try_into().expect("one checked pixel"))
    }

    /// Preserve the signed origin, but copy only the selected pixels. No parent reference survives.
    pub fn crop(&self, rect: Rect, cancel: &Cancellation) -> Result<Self, Error> {
        cancel.check()?;
        if !self.bounds.contains_rect(rect) {
            return Err(Error::OutOfBounds);
        }
        let first = self.offset(rect.x(), rect.y())?;
        Self::copy_rows(
            self.budget(),
            rect,
            self.stride(),
            &self.data[first..],
            cancel,
        )
    }
}

fn allocate(len: usize) -> Result<Vec<u8>, Error> {
    let mut data = Vec::new();
    data.try_reserve_exact(len)
        .map_err(|_| Error::AllocationFailed)?;
    Ok(data)
}

/// Straight-alpha source over destination in the sRGB numeric domain.
/// The largest channel numerator is 255^3 before rounding, well within u32.
pub fn blend(source: [u8; 4], destination: [u8; 4]) -> [u8; 4] {
    let a = u32::from(source[3]);
    let b = u32::from(destination[3]);
    let foreground = a * 255;
    let background = b * (255 - a);
    let denominator = foreground + background;
    if denominator == 0 {
        return [0; 4];
    }
    let mut result = [0; 4];
    for i in 0..3 {
        let channel = u32::from(source[i]) * foreground + u32::from(destination[i]) * background;
        result[i] = ((channel + denominator / 2) / denominator) as u8;
    }
    result[3] = ((denominator + 127) / 255) as u8;
    result
}

#[cfg(test)]
#[test]
fn allocation_failure_is_reported_without_allocating_large_memory() {
    assert_eq!(allocate(usize::MAX), Err(Error::AllocationFailed));
}
