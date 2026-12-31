use crate::Error;
use std::sync::{
    atomic::{AtomicUsize, Ordering},
    Arc,
};

pub const CPU_LIMIT: usize = 384 * 1024 * 1024;
pub const PIN_LIMIT: usize = 192 * 1024 * 1024;

/// Clone this ledger for all concurrent work in one application.
#[derive(Clone, Debug)]
pub struct Budget(Arc<Ledger>);

#[derive(Debug)]
struct Ledger {
    limit: usize,
    used: AtomicUsize,
    peak: AtomicUsize,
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
            peak: AtomicUsize::new(0),
        })))
    }

    pub fn limit(&self) -> usize {
        self.0.limit
    }

    pub fn used(&self) -> usize {
        self.0.used.load(Ordering::Relaxed)
    }

    pub fn peak(&self) -> usize {
        self.0.peak.load(Ordering::Relaxed)
    }

    pub fn same(&self, other: &Self) -> bool {
        Arc::ptr_eq(&self.0, &other.0)
    }

    /// Reservations are indivisible. No caller can spend another live buffer's bytes.
    pub fn reserve(&self, bytes: usize) -> Result<Reservation, Error> {
        let previous = self
            .0
            .used
            .try_update(Ordering::Relaxed, Ordering::Relaxed, |used| {
                used.checked_add(bytes)
                    .filter(|&total| total <= self.0.limit)
            })
            .map_err(|_| Error::BudgetExceeded)?;
        self.0.peak.fetch_max(previous + bytes, Ordering::Relaxed);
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

    pub fn bytes(&self) -> usize {
        self.bytes
    }
}

impl Drop for Reservation {
    fn drop(&mut self) {
        self.budget.0.used.fetch_sub(self.bytes, Ordering::Relaxed);
    }
}
