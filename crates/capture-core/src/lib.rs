//! Bounded straight sRGB pixels and single-owner capture sessions.
#![forbid(unsafe_code)]

mod annotation;
mod budget;
mod coverage;
mod error;
mod geometry;
mod operation;
mod pixels;
mod session;
mod work;

pub use budget::{Budget, Reservation, CPU_LIMIT};
pub use error::Error;
pub use geometry::{Rect, MAX_PIXELS, MAX_SIDE};
pub use operation::{Cancellation, ClipboardFormat, Delivery, Operation, Outcome};
pub use pixels::{blend, Pixels};
pub use session::{Capture, Phase, Session};

pub use annotation::{
    validate_annotations, Annotation, AnnotationGeometry, Cap, Editor, Join, SubPixelPoint,
    SubPixelRect,
};
pub use coverage::{estimate_work, render};
pub use work::{RenderOptions, Work};
