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
    next_step_number, validate_annotations, validate_mask_pixels, validate_masks, Annotation,
    AnnotationGeometry, Cap, Editor, Join, SubPixelPoint, SubPixelRect, MAX_FONT_SIZE_16,
    MAX_MASK_PIXELS, MAX_MASK_SIDE, MAX_MOSAIC_BLOCK_PX, MAX_STEP_NUMBER, MAX_TEXT_BYTES,
    MAX_TEXT_SCALARS, MIN_FONT_SIZE_16, MIN_MOSAIC_BLOCK_PX,
};
pub use coverage::{estimate_work, render, render_with_masks};
pub use work::{RenderOptions, Work};
