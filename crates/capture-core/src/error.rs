use std::fmt;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Error {
    Empty,
    Overflow,
    CanvasLimit,
    OutOfBounds,
    InvalidStride,
    ShortBuffer,
    BudgetExceeded,
    AllocationFailed,
    InvalidPhase,
    InvalidAnnotation,
    UnsupportedAnnotation,
    Stale,
    Cancelled,
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{self:?}")
    }
}

impl std::error::Error for Error {}
