use crate::Error;
use std::sync::{
    atomic::{AtomicU8, Ordering},
    Arc,
};

const PENDING: u8 = 0;
const CANCELLED: u8 = 1;
const SEALED: u8 = 2;

/// A fresh, non-resettable arbitration cell per capture or output.
/// Only the owner can seal it. Anyone with a clone may request cancellation.
#[derive(Clone, Debug)]
pub struct Cancellation(Arc<AtomicU8>);

impl Default for Cancellation {
    fn default() -> Self {
        Self(Arc::new(AtomicU8::new(PENDING)))
    }
}

impl Cancellation {
    pub fn cancel(&self) -> bool {
        self.0
            .compare_exchange(PENDING, CANCELLED, Ordering::AcqRel, Ordering::Acquire)
            .is_ok()
    }

    pub fn check(&self) -> Result<(), Error> {
        match self.0.load(Ordering::Acquire) {
            PENDING => Ok(()),
            CANCELLED => Err(Error::Cancelled),
            _ => Err(Error::Stale),
        }
    }

    pub(crate) fn seal(&self) -> Result<(), Error> {
        self.0
            .compare_exchange(PENDING, SEALED, Ordering::AcqRel, Ordering::Acquire)
            .map(|_| ())
            .map_err(|state| {
                if state == CANCELLED {
                    Error::Cancelled
                } else {
                    Error::Stale
                }
            })
    }

    pub(crate) fn same(&self, other: &Self) -> bool {
        Arc::ptr_eq(&self.0, &other.0)
    }
}

/// Immutable output ticket. Clones refer to the same single-use permission.
#[derive(Clone, Debug)]
pub struct Operation {
    pub(crate) generation: u64,
    pub(crate) id: u64,
    pub(crate) epoch: u64,
    pub(crate) token: Cancellation,
}

impl Operation {
    pub fn generation(&self) -> u64 {
        self.generation
    }
    pub fn id(&self) -> u64 {
        self.id
    }
    pub fn epoch(&self) -> u64 {
        self.epoch
    }
    pub fn cancellation(&self) -> &Cancellation {
        &self.token
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum ClipboardFormat {
    Png,
    DibV5,
}

/// Actual result after winning the irreversible boundary. Cancellation is no longer possible.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Delivery {
    Success,
    Partial { available: ClipboardFormat },
    Failed { clipboard_cleared: bool },
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Outcome {
    Cancelled,
    PreparationFailed,
    Committed(Delivery),
}
