//! Ordinary static PNG output from a frozen, canonical selection.
#![forbid(unsafe_code)]

mod commit;
mod png_io;

pub use commit::save_new;
pub use png_io::{encode_png, EncodedPng};

use sightparcel_core::{Operation, Session};
use std::{fmt, io};

#[derive(Debug)]
pub enum Error {
    Core(sightparcel_core::Error),
    Encoding(png::EncodingError),
    InvalidPng,
    InvalidDestination,
    StageChanged,
    Io(io::Error),
}

impl From<sightparcel_core::Error> for Error {
    fn from(error: sightparcel_core::Error) -> Self {
        Self::Core(error)
    }
}

impl From<io::Error> for Error {
    fn from(error: io::Error) -> Self {
        Self::Io(error)
    }
}

impl From<png::EncodingError> for Error {
    fn from(error: png::EncodingError) -> Self {
        Self::Encoding(error)
    }
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Core(e) => e.fmt(f),
            Self::Encoding(e) => e.fmt(f),
            Self::InvalidPng => f.write_str("PNG readback failed"),
            Self::InvalidDestination => f.write_str("expected a file in a controlled directory"),
            Self::StageChanged => f.write_str("staging file identity changed"),
            Self::Io(e) => e.fmt(f),
        }
    }
}

impl std::error::Error for Error {}

/// A racing cancellation may win even as preparation returns an error.
fn prepare<T>(
    session: &mut Session,
    op: &Operation,
    work: impl FnOnce() -> Result<T, Error>,
) -> Result<T, Error> {
    session.check(op)?;
    match work() {
        Ok(value) => {
            session.check(op)?;
            Ok(value)
        }
        Err(error) => {
            session.fail_preparation(op)?;
            Err(error)
        }
    }
}
