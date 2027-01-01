//! Bounded straight sRGB pixels and single-owner capture sessions.
#![forbid(unsafe_code)]

mod annotation;
mod budget;
mod coverage;
pub mod display;
mod error;
pub mod frame_timing;
mod geometry;
mod operation;
mod pin;
mod pixels;
mod session;
pub mod stitch;
mod work;

pub use budget::{Budget, Reservation, CPU_LIMIT, PIN_LIMIT};
pub use error::Error;
pub use geometry::{Rect, MAX_PIXELS, MAX_SIDE};
pub use operation::{Cancellation, ClipboardFormat, Delivery, Operation, Outcome};
pub use pin::{
    Pin, PinBoard, PinId, PinOrigin, PinQuota, PinSource, PinSourceId, PinView, PinnedCanvas,
    PreparedPin, MAX_OPACITY, MAX_PINS, MAX_VIEW_SIDE, MAX_ZOOM_BP, MIN_OPACITY, MIN_ZOOM_BP,
    ZOOM_ONE,
};
pub use pixels::{blend, Pixels};
pub use session::{Capture, Phase, Session};
pub use stitch::{
    publish_segments_with, FeedOutcome, SegmentPublicationSummary, StitchConfig, StitchError,
    StitchedSegment, Stitcher,
};

pub use annotation::{
    validate_annotations, Annotation, AnnotationGeometry, Cap, Editor, Join, SubPixelPoint,
    SubPixelRect,
};
pub use coverage::{estimate_work, render};
pub use work::{RenderOptions, Work};
