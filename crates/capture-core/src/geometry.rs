use crate::Error;

pub const MAX_SIDE: u32 = 32_768;
pub const MAX_PIXELS: usize = 32 * 1024 * 1024;

/// Signed desktop origin and positive extents. Right and bottom are exclusive.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct Rect {
    x: i64,
    y: i64,
    width: u32,
    height: u32,
}

impl Rect {
    pub fn new(x: i64, y: i64, width: u32, height: u32) -> Result<Self, Error> {
        if width == 0 || height == 0 {
            return Err(Error::Empty);
        }
        x.checked_add(i64::from(width)).ok_or(Error::Overflow)?;
        y.checked_add(i64::from(height)).ok_or(Error::Overflow)?;
        Ok(Self {
            x,
            y,
            width,
            height,
        })
    }

    pub fn x(self) -> i64 {
        self.x
    }
    pub fn y(self) -> i64 {
        self.y
    }
    pub fn width(self) -> u32 {
        self.width
    }
    pub fn height(self) -> u32 {
        self.height
    }

    pub fn contains(self, x: i64, y: i64) -> bool {
        (self.x..self.x + i64::from(self.width)).contains(&x)
            && (self.y..self.y + i64::from(self.height)).contains(&y)
    }

    pub fn contains_rect(self, other: Self) -> bool {
        self.contains(other.x, other.y)
            && other.x + i64::from(other.width) <= self.x + i64::from(self.width)
            && other.y + i64::from(other.height) <= self.y + i64::from(self.height)
    }

    pub fn rgba_len(self) -> Result<usize, Error> {
        if self.width > MAX_SIDE || self.height > MAX_SIDE {
            return Err(Error::CanvasLimit);
        }
        let count = (self.width as usize)
            .checked_mul(self.height as usize)
            .ok_or(Error::Overflow)?;
        if count > MAX_PIXELS {
            return Err(Error::CanvasLimit);
        }
        count.checked_mul(4).ok_or(Error::Overflow)
    }
}
