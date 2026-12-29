use crate::Error;
use std::sync::{
    atomic::{AtomicUsize, Ordering},
    Arc,
};

pub const CPU_LIMIT: usize = 384 * 1024 * 1024;

/// Clone this ledger for all concurrent work in one application.
#[derive(Clone, Debug)]
pub struct Budget(Arc<Ledger>);

#[derive(Debug)]
struct Ledger {
    limit: usize,
    used: AtomicUsize,
}

impl Default for Budget {
    fn default() -> Self {
        Self::new(CPU_LIMIT).expect("the default limit is valid")
    }
}

impl Budget {
    pub fn new(limit: usize) -> Result<Self, Error> {
        if limit > CPU_LIMIT {
            return Err(Error::BudgetExceeded);
        }
        Ok(Self(Arc::new(Ledger {
            limit,
            used: AtomicUsize::new(0),
        })))
    }

    pub fn used(&self) -> usize {
        self.0.used.load(Ordering::Relaxed)
    }

    /// Reservations are indivisible. No caller can spend another live buffer's bytes.
    pub fn reserve(&self, bytes: usize) -> Result<Reservation, Error> {
        self.0
            .used
            .try_update(Ordering::Relaxed, Ordering::Relaxed, |used| {
                used.checked_add(bytes)
                    .filter(|&total| total <= self.0.limit)
            })
            .map_err(|_| Error::BudgetExceeded)?;
        Ok(Reservation {
            budget: self.clone(),
            bytes,
        })
    }
}

#[must_use = "keep this reservation alive until its storage is released"]
#[derive(Debug)]
pub struct Reservation {
    budget: Budget,
    bytes: usize,
}

impl Reservation {
    pub fn budget(&self) -> &Budget {
        &self.budget
    }
}

impl Drop for Reservation {
    fn drop(&mut self) {
        self.budget.0.used.fetch_sub(self.bytes, Ordering::Relaxed);
    }
}
