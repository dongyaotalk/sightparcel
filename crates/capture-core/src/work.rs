use crate::{Cancellation, Error};
use std::time::Instant;

/// One operation-wide ledger, including overlaps before their mask union.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Work {
    pub pixels: u64,
    pub pairs: u64,
    pub samples: u64,
}
impl Work {
    pub const LIMIT: Self = Self {
        pixels: 1 << 28,
        pairs: 1 << 20,
        samples: 1 << 32,
    };
    pub fn charge(&mut self, pixels: u64, pairs: u64, limit: Self) -> Result<(), Error> {
        let add = |used: u64, n, max| {
            used.checked_add(n)
                .filter(|v| *v <= max)
                .ok_or(Error::BudgetExceeded)
        };
        *self = Self {
            pixels: add(self.pixels, pixels, limit.pixels.min(Self::LIMIT.pixels))?,
            pairs: add(self.pairs, pairs, limit.pairs.min(Self::LIMIT.pairs))?,
            samples: add(
                self.samples,
                pixels.checked_mul(16).ok_or(Error::BudgetExceeded)?,
                limit.samples.min(Self::LIMIT.samples),
            )?,
        };
        Ok(())
    }
}
#[derive(Clone, Copy, Debug)]
pub struct RenderOptions {
    pub limit: Work,
    pub deadline: Option<Instant>,
    pub tile_side: u32,
}
impl Default for RenderOptions {
    fn default() -> Self {
        Self {
            limit: Work::LIMIT,
            deadline: None,
            tile_side: 64,
        }
    }
}
impl RenderOptions {
    pub(crate) fn check(self, cancel: &Cancellation) -> Result<(), Error> {
        cancel.check()?;
        if self.deadline.is_some_and(|end| Instant::now() >= end) {
            return Err(Error::Cancelled);
        }
        if !(1..=256).contains(&self.tile_side) {
            return Err(Error::OutOfBounds);
        }
        Ok(())
    }
}
