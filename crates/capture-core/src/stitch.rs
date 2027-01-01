//! Bounded, unidirectional downward vertical scrolling stitcher.
//!
//! Pure safe scalar Rust (`#![forbid(unsafe_code)]`) with zero production dependencies.
//! All retained buffers and completed segments are accounted under the shared `Budget`.
//! Ambiguous periodic repeats, reverse scrolling, insufficient structure, animated or
//! mutated overlaps, excessive jumps, work/deadline exhaustion, and budget limits fail
//! closed without writing an incomplete result as a success.

use crate::{Budget, Cancellation, Delivery, Error, Operation, Pixels, Rect, Reservation, Session};
use std::{fmt, time::Instant};

pub const STRIP_COUNT: usize = 8;
pub const MIN_SCROLL_SIDE: u32 = 32;
pub const DEFAULT_MIN_OVERLAP_ROWS: u32 = 24;
pub const DEFAULT_MIN_DISTINCT_ROWS: u32 = 4;
pub const DEFAULT_MIN_CONFIDENCE_BP: u32 = 9_800;
pub const DEFAULT_MAX_CHANNEL_DELTA: u8 = 6;
pub const DEFAULT_FRAME_WORK_LIMIT: u64 = 64 * 1024 * 1024;
pub const MAX_FRAMES_PER_SEGMENT: u32 = 4_096;
pub const MAX_SEGMENTS: u32 = 4_096;

const MAX_VERIFIED_CANDIDATES: usize = 16;
const MIN_ROW_MATCH_BP: u32 = 9_800;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct StitchConfig {
    pub min_overlap_rows: u32,
    pub max_segment_rows: u32,
    pub min_distinct_rows: u32,
    pub min_confidence_bp: u32,
    pub max_channel_delta: u8,
    pub frame_work_limit: u64,
    pub deadline: Option<Instant>,
}

impl StitchConfig {
    pub fn for_viewport(width: u32, height: u32) -> Result<Self, StitchError> {
        if width < MIN_SCROLL_SIDE || height < MIN_SCROLL_SIDE {
            return Err(StitchError::DimensionMismatch);
        }
        let max_rows = max_canvas_rows(width)?;
        if height > max_rows {
            return Err(StitchError::Core(Error::CanvasLimit));
        }
        let min_overlap = DEFAULT_MIN_OVERLAP_ROWS.min(height.saturating_sub(1).max(8));
        let config = Self {
            min_overlap_rows: min_overlap,
            max_segment_rows: max_rows,
            min_distinct_rows: DEFAULT_MIN_DISTINCT_ROWS,
            min_confidence_bp: DEFAULT_MIN_CONFIDENCE_BP,
            max_channel_delta: DEFAULT_MAX_CHANNEL_DELTA,
            frame_work_limit: DEFAULT_FRAME_WORK_LIMIT,
            deadline: None,
        };
        config.validate(width, height)?;
        Ok(config)
    }

    pub fn validate(&self, width: u32, height: u32) -> Result<(), StitchError> {
        if width < MIN_SCROLL_SIDE || height < MIN_SCROLL_SIDE {
            return Err(StitchError::DimensionMismatch);
        }
        let hard_max = max_canvas_rows(width)?;
        if height > hard_max {
            return Err(StitchError::Core(Error::CanvasLimit));
        }
        if self.min_overlap_rows < 8
            || self.min_overlap_rows >= height
            || self.max_segment_rows < height
            || self.max_segment_rows > hard_max
            || self.min_distinct_rows == 0
            || !(8_000..=10_000).contains(&self.min_confidence_bp)
            || self.frame_work_limit == 0
            || self.frame_work_limit > DEFAULT_FRAME_WORK_LIMIT
        {
            return Err(StitchError::InvalidConfig);
        }
        Ok(())
    }
}

pub fn max_canvas_rows(width: u32) -> Result<u32, StitchError> {
    if width == 0 || width > crate::MAX_SIDE {
        return Err(StitchError::Core(Error::CanvasLimit));
    }
    let by_pixels = (crate::MAX_PIXELS as u64 / u64::from(width)) as u32;
    Ok(by_pixels.min(crate::MAX_SIDE))
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum StitchError {
    Core(Error),
    InvalidConfig,
    DimensionMismatch,
    NoOverlap,
    AmbiguousOverlap,
    ReverseDirection,
    LowConfidence { confidence_bp: u32 },
    InsufficientStructure,
    WorkLimitExceeded,
    DeadlineExceeded,
    IncompleteOrFaulted,
}

impl From<Error> for StitchError {
    fn from(value: Error) -> Self {
        Self::Core(value)
    }
}

impl fmt::Display for StitchError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Core(e) => e.fmt(f),
            Self::InvalidConfig => f.write_str("invalid scroll stitch configuration"),
            Self::DimensionMismatch => f.write_str("scroll frame dimensions do not match viewport"),
            Self::NoOverlap => f.write_str("no valid vertical overlap found between scroll frames"),
            Self::AmbiguousOverlap => {
                f.write_str("repeated or periodic texture produced ambiguous scroll overlaps")
            }
            Self::ReverseDirection => {
                f.write_str("upward or reverse scroll direction is unsupported")
            }
            Self::LowConfidence { confidence_bp } => write!(
                f,
                "overlap pixel confidence ({confidence_bp} bp) below threshold"
            ),
            Self::InsufficientStructure => {
                f.write_str("overlap lacks enough distinct rows to verify scroll offset")
            }
            Self::WorkLimitExceeded => f.write_str("per-frame scroll stitch work limit exceeded"),
            Self::DeadlineExceeded => f.write_str("scroll stitch deadline exceeded"),
            Self::IncompleteOrFaulted => {
                f.write_str("scroll capture stopped after an error and cannot finish as complete")
            }
        }
    }
}

impl std::error::Error for StitchError {}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum FeedOutcome {
    Started {
        height: u32,
    },
    Unchanged {
        height: u32,
    },
    Appended {
        delta_rows: u32,
        height: u32,
        sticky_top_px: u32,
        sticky_bottom_px: u32,
        confidence_bp: u32,
    },
    SegmentSplit {
        completed_index: u32,
        completed_height: u32,
        active_height: u32,
        confidence_bp: u32,
    },
}

#[derive(Debug)]
pub struct StitchedSegment {
    pub segment_index: u32,
    pub pixels: Pixels,
    pub viewport_width: u32,
    pub viewport_height: u32,
    pub frames_merged: u32,
    pub sticky_top_px: u32,
    pub sticky_bottom_px: u32,
    pub min_confidence_bp: u32,
}

#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct SegmentPublicationSummary {
    pub committed_segments: Vec<u32>,
    pub cancelled_segments: Vec<u32>,
}

/// Bind each finalized segment's preparation and publication to its own `Session` + `Operation`.
/// Cancellation before a segment's commit point skips publishing that segment; once a segment
/// commits, later cancellation never revokes or erases it from `committed_segments`.
pub fn publish_segments_with<E>(
    segments: &[StitchedSegment],
    cancel_all: &Cancellation,
    mut publish_one: impl FnMut(&StitchedSegment, &mut Session, &Operation) -> Result<Delivery, E>,
) -> Result<SegmentPublicationSummary, (SegmentPublicationSummary, E)> {
    let mut summary = SegmentPublicationSummary::default();
    for segment in segments {
        if cancel_all.check().is_err() {
            summary.cancelled_segments.push(segment.segment_index);
            continue;
        }
        let mut session = Session::default();
        let Ok(cap) = session.acquire() else {
            summary.cancelled_segments.push(segment.segment_index);
            continue;
        };
        if session.acquired(&cap).is_err() {
            summary.cancelled_segments.push(segment.segment_index);
            continue;
        }
        let Ok(op) = session.prepare(&cap) else {
            summary.cancelled_segments.push(segment.segment_index);
            continue;
        };
        if cancel_all.check().is_err() {
            op.cancellation().cancel();
            summary.cancelled_segments.push(segment.segment_index);
            continue;
        }
        match publish_one(segment, &mut session, &op) {
            Ok(Delivery::Success) => {
                summary.committed_segments.push(segment.segment_index);
            }
            Ok(Delivery::Partial { .. } | Delivery::Failed { .. }) => {
                summary.cancelled_segments.push(segment.segment_index);
            }
            Err(err) => {
                if cancel_all.check().is_err() || op.cancellation().check().is_err() {
                    summary.cancelled_segments.push(segment.segment_index);
                } else {
                    return Err((summary, err));
                }
            }
        }
    }
    Ok(summary)
}

#[derive(Clone, Copy, Debug)]
struct RowSummary {
    strips: [u64; STRIP_COUNT],
    means: [[u8; 4]; STRIP_COUNT],
    interior_sig: u64,
}

impl Default for RowSummary {
    fn default() -> Self {
        Self {
            strips: [0; STRIP_COUNT],
            means: [[0; 4]; STRIP_COUNT],
            interior_sig: 0,
        }
    }
}

#[derive(Clone, Copy, Debug)]
struct CandidateResult {
    delta: i32,
    confidence_bp: u32,
    total_l1: u64,
    distinct_rows: u32,
    all_rows_passed: bool,
}

// Fixed row blocks let a new viewport replace the previous footer in
// place. Each allocation has a lease. Only publication needs a flat buffer.
const BLOCK_ROWS: usize = 128;

struct RowBlock {
    bytes: Vec<u8>,
    _storage: Reservation,
}

pub struct Stitcher {
    budget: Budget,
    width: u32,
    height: u32,
    row_bytes: usize,
    config: StitchConfig,
    prev_frame: Vec<u8>,
    curr_frame: Vec<u8>,
    _frame_storage: Reservation,
    prev_rows: Vec<RowSummary>,
    curr_rows: Vec<RowSummary>,
    _meta_storage: Reservation,
    canvas: Vec<RowBlock>,
    active_height: u32,
    active_frames: u32,
    active_sticky_top: u32,
    active_sticky_bottom: u32,
    active_min_confidence_bp: u32,
    next_segment_index: u32,
    completed: Vec<StitchedSegment>,
    started: bool,
    fault: Option<StitchError>,
    last_frame_work: u64,
}

impl Stitcher {
    pub fn new(
        budget: Budget,
        width: u32,
        height: u32,
        config: StitchConfig,
    ) -> Result<Self, StitchError> {
        config.validate(width, height)?;
        let frame_rect = Rect::new(0, 0, width, height)?;
        let frame_bytes = frame_rect.rgba_len()?;
        let row_bytes = (width as usize) * 4;

        let both_frames = frame_bytes.checked_mul(2).ok_or(Error::Overflow)?;
        let frame_storage = budget.reserve(both_frames)?;
        let prev_frame = alloc_zeroed(frame_bytes)?;
        let curr_frame = alloc_zeroed(frame_bytes)?;

        let meta_bytes = (height as usize)
            .checked_mul(2 * size_of::<RowSummary>())
            .ok_or(Error::Overflow)?;
        let max_blocks = (config.max_segment_rows as usize).div_ceil(BLOCK_ROWS);
        let index_size = max_blocks * size_of::<RowBlock>();
        // Include candidate scoring and preview indexing.
        let scratch = 2 * height as usize * size_of::<(u32, i32)>()
            + MAX_VERIFIED_CANDIDATES * (size_of::<CandidateResult>() + size_of::<i32>());
        let meta_storage = budget.reserve(meta_bytes + index_size + scratch)?;
        let mut canvas = Vec::new();
        canvas
            .try_reserve_exact(max_blocks)
            .map_err(|_| Error::AllocationFailed)?;
        let mut prev_rows = Vec::new();
        prev_rows
            .try_reserve_exact(height as usize)
            .map_err(|_| Error::AllocationFailed)?;
        prev_rows.resize(height as usize, RowSummary::default());
        let mut curr_rows = Vec::new();
        curr_rows
            .try_reserve_exact(height as usize)
            .map_err(|_| Error::AllocationFailed)?;
        curr_rows.resize(height as usize, RowSummary::default());

        Ok(Self {
            budget,
            width,
            height,
            row_bytes,
            config,
            prev_frame,
            curr_frame,
            _frame_storage: frame_storage,
            prev_rows,
            curr_rows,
            _meta_storage: meta_storage,
            canvas,
            active_height: 0,
            active_frames: 0,
            active_sticky_top: 0,
            active_sticky_bottom: 0,
            active_min_confidence_bp: 10_000,
            next_segment_index: 0,
            completed: Vec::new(),
            started: false,
            fault: None,
            last_frame_work: 0,
        })
    }

    pub fn viewport(&self) -> (u32, u32) {
        (self.width, self.height)
    }

    /// Downsample the active canvas into a small caller-owned preview. Preview
    /// bytes are never fed back into matching, publication or the stored PNG.
    pub fn thumbnail(&self, dst: &mut [u8]) -> Result<(), StitchError> {
        if !self.started || self.fault.is_some() || dst.len() != 64 * 48 * 4 {
            return Err(StitchError::IncompleteOrFaulted);
        }
        let w = self.width as usize;
        let h = self.active_height as usize;
        let scale = (w * 48).max(h * 64);
        let tw = (w * 64 * 48 / scale).max(1);
        let th = (h * 64 * 48 / scale).max(1);
        dst.fill(0);
        for y in 0..th {
            for x in 0..tw {
                let src = (x * w / tw) * 4;
                let pos = ((y + (48 - th) / 2) * 64 + x + (64 - tw) / 2) * 4;
                dst[pos..pos + 4].copy_from_slice(&self.row(y * h / th)[src..src + 4]);
            }
        }
        Ok(())
    }

    pub fn active_height(&self) -> u32 {
        self.active_height
    }

    pub fn active_frames(&self) -> u32 {
        self.active_frames
    }

    pub fn completed_segment_count(&self) -> usize {
        self.completed.len()
    }

    pub fn last_frame_work(&self) -> u64 {
        self.last_frame_work
    }

    pub fn fault(&self) -> Option<StitchError> {
        self.fault
    }

    pub fn active_sticky_top(&self) -> u32 {
        self.active_sticky_top
    }

    pub fn active_sticky_bottom(&self) -> u32 {
        self.active_sticky_bottom
    }

    pub fn active_min_confidence_bp(&self) -> u32 {
        self.active_min_confidence_bp
    }

    fn fail(&mut self, err: StitchError) -> Result<FeedOutcome, StitchError> {
        self.fault = Some(err);
        Err(err)
    }

    fn check_limits(&self, cancel: &Cancellation, work: u64) -> Result<(), StitchError> {
        cancel.check()?;
        if self
            .config
            .deadline
            .is_some_and(|limit| Instant::now() >= limit)
        {
            return Err(StitchError::DeadlineExceeded);
        }
        if work > self.config.frame_work_limit {
            return Err(StitchError::WorkLimitExceeded);
        }
        Ok(())
    }

    /// Feed the next straight-sRGB RGBA8 frame matching the viewport dimensions.
    /// The caller's slice is borrowed only until this method returns.
    pub fn feed_rgba(
        &mut self,
        stride: usize,
        input: &[u8],
        cancel: &Cancellation,
    ) -> Result<FeedOutcome, StitchError> {
        // The per-frame bound also applies when no session deadline was supplied.
        let absolute = self.config.deadline;
        let stop = Instant::now() + std::time::Duration::from_secs(2);
        self.config.deadline = Some(absolute.map_or(stop, |d| d.min(stop)));
        let result = self.feed_inner(stride, input, cancel).and_then(|step| {
            self.check_limits(cancel, self.last_frame_work)
                .map(|()| step)
        });
        self.config.deadline = absolute;
        if let Err(err) = result {
            self.fault = Some(err);
        }
        result
    }

    fn feed_inner(
        &mut self,
        stride: usize,
        input: &[u8],
        cancel: &Cancellation,
    ) -> Result<FeedOutcome, StitchError> {
        if let Some(err) = self.fault {
            return Err(err);
        }
        if let Err(err) = self.check_limits(cancel, 0) {
            return self.fail(err);
        }
        if stride < self.row_bytes {
            return self.fail(StitchError::Core(Error::InvalidStride));
        }
        let Some(needed) = (self.height as usize - 1)
            .checked_mul(stride)
            .and_then(|n| n.checked_add(self.row_bytes))
        else {
            return self.fail(Error::Overflow.into());
        };
        if input.len() < needed {
            return self.fail(StitchError::Core(Error::ShortBuffer));
        }

        // Normalize incoming straight-sRGB pixels (clearing RGB at zero alpha) into reusable buffer.
        for y in 0..self.height as usize {
            if y % 32 == 0 {
                if let Err(err) = self.check_limits(cancel, 0) {
                    return self.fail(err);
                }
            }
            let src_row = &input[y * stride..y * stride + self.row_bytes];
            let dst_row = &mut self.curr_frame[y * self.row_bytes..(y + 1) * self.row_bytes];
            dst_row.copy_from_slice(src_row);
            for px in dst_row.as_chunks_mut::<4>().0 {
                if px[3] == 0 {
                    px.fill(0);
                }
            }
            self.curr_rows[y] = summarize_row(dst_row, self.width as usize);
        }

        let mut work = u64::from(self.width) * u64::from(self.height);
        if let Err(err) = self.check_limits(cancel, work) {
            return self.fail(err);
        }

        if !self.started {
            if let Err(e) = self.write_tail(0, 0, cancel) {
                return self.fail(e);
            }
            self.active_height = self.height;
            self.active_frames = 1;
            self.active_sticky_top = 0;
            self.active_sticky_bottom = 0;
            self.active_min_confidence_bp = 10_000;
            self.started = true;
            std::mem::swap(&mut self.prev_frame, &mut self.curr_frame);
            std::mem::swap(&mut self.prev_rows, &mut self.curr_rows);
            self.last_frame_work = work;
            return Ok(FeedOutcome::Started {
                height: self.height,
            });
        }

        // Check for a stationary / unchanged frame (ignoring at most one outer scrollbar strip).
        if self.frames_unchanged() {
            self.last_frame_work = work;
            return Ok(FeedOutcome::Unchanged {
                height: self.active_height,
            });
        }

        // Detect stationary sticky top/bottom bands (capped at height / 3 each).
        let max_sticky = (self.height / 3) as usize;
        let sticky_top = self.count_sticky_rows(false, max_sticky);
        let sticky_bottom =
            self.count_sticky_rows(true, max_sticky.min(self.height as usize - sticky_top));
        let moving_top = sticky_top;
        let moving_bottom = self.height as usize - sticky_bottom;
        let moving_h = moving_bottom.saturating_sub(moving_top);
        let min_overlap = self.config.min_overlap_rows as usize;
        if moving_h <= min_overlap {
            self.last_frame_work = work;
            return self.fail(StitchError::NoOverlap);
        }

        let max_shift = (moving_h - min_overlap) as i32;
        let candidates =
            match self.find_candidates(moving_top, moving_bottom, max_shift, cancel, &mut work) {
                Ok(c) => c,
                Err(e) => {
                    self.last_frame_work = work;
                    return self.fail(e);
                }
            };

        if candidates.is_empty() {
            self.last_frame_work = work;
            return self.fail(StitchError::NoOverlap);
        }

        let mut passing: Vec<CandidateResult> = Vec::with_capacity(MAX_VERIFIED_CANDIDATES);
        let mut saw_flat_match = false;
        let mut best_partial_bp = 0u32;

        for delta in candidates {
            if let Err(err) = self.check_limits(cancel, work) {
                self.last_frame_work = work;
                return self.fail(err);
            }
            let eval =
                match self.verify_candidate(moving_top, moving_bottom, delta, cancel, &mut work) {
                    Ok(v) => v,
                    Err(e) => {
                        self.last_frame_work = work;
                        return self.fail(e);
                    }
                };
            if eval.all_rows_passed && eval.confidence_bp >= self.config.min_confidence_bp {
                if eval.distinct_rows >= self.config.min_distinct_rows {
                    passing.push(eval);
                } else {
                    saw_flat_match = true;
                }
            } else if eval.confidence_bp > best_partial_bp {
                best_partial_bp = eval.confidence_bp;
            }
        }

        self.last_frame_work = work;

        let best = if passing.is_empty() {
            if saw_flat_match {
                return self.fail(StitchError::InsufficientStructure);
            }
            if best_partial_bp >= 5_000 {
                return self.fail(StitchError::LowConfidence {
                    confidence_bp: best_partial_bp,
                });
            }
            return self.fail(StitchError::NoOverlap);
        } else {
            passing.sort_unstable_by(|a, b| {
                a.total_l1
                    .cmp(&b.total_l1)
                    .then_with(|| b.confidence_bp.cmp(&a.confidence_bp))
                    .then_with(|| a.delta.abs().cmp(&b.delta.abs()))
            });
            let winner = passing[0];
            let local_radius = i32::from(self.config.max_channel_delta);
            let ambiguous = passing[1..].iter().any(|other| {
                let dist = (other.delta - winner.delta).abs();
                dist > local_radius || other.total_l1 == winner.total_l1
            });
            if ambiguous {
                return self.fail(StitchError::AmbiguousOverlap);
            }
            winner
        };

        if best.delta < 0 {
            return self.fail(StitchError::ReverseDirection);
        }

        let delta_rows = best.delta as u32;
        let sticky_top_u32 = sticky_top as u32;
        let sticky_bottom_u32 = sticky_bottom as u32;
        let next_height = self
            .active_height
            .checked_add(delta_rows)
            .ok_or(Error::Overflow)?;

        if next_height > self.config.max_segment_rows
            || self.active_frames >= MAX_FRAMES_PER_SEGMENT
        {
            if self.next_segment_index + 1 >= MAX_SEGMENTS {
                return self.fail(StitchError::Core(Error::CanvasLimit));
            }
            let completed_segment = match self.finalize_active_segment(cancel) {
                Ok(seg) => seg,
                Err(e) => return self.fail(e),
            };
            let completed_index = completed_segment.segment_index;
            let completed_height = completed_segment.pixels.bounds().height();
            self.completed.push(completed_segment);

            // Seed next segment with the full current frame.
            if let Err(e) = self.write_tail(0, 0, cancel) {
                return self.fail(e);
            }
            self.active_height = self.height;
            self.active_frames = 1;
            self.active_sticky_top = sticky_top_u32;
            self.active_sticky_bottom = sticky_bottom_u32;
            self.active_min_confidence_bp = best.confidence_bp;
            std::mem::swap(&mut self.prev_frame, &mut self.curr_frame);
            std::mem::swap(&mut self.prev_rows, &mut self.curr_rows);

            return Ok(FeedOutcome::SegmentSplit {
                completed_index,
                completed_height,
                active_height: self.active_height,
                confidence_bp: best.confidence_bp,
            });
        }

        // Grow active canvas under Budget, replacing any trailing sticky footer with
        // newly revealed body rows followed by the current sticky footer.
        let keep_rows = self.active_height as usize - sticky_bottom;
        let src_start_row = moving_bottom - delta_rows as usize;
        if let Err(e) = self.write_tail(keep_rows, src_start_row, cancel) {
            return self.fail(e);
        }
        self.active_height = next_height;
        self.active_frames += 1;
        self.active_sticky_top = self.active_sticky_top.max(sticky_top_u32);
        self.active_sticky_bottom = sticky_bottom_u32;
        self.active_min_confidence_bp = self.active_min_confidence_bp.min(best.confidence_bp);
        std::mem::swap(&mut self.prev_frame, &mut self.curr_frame);
        std::mem::swap(&mut self.prev_rows, &mut self.curr_rows);

        Ok(FeedOutcome::Appended {
            delta_rows,
            height: self.active_height,
            sticky_top_px: sticky_top_u32,
            sticky_bottom_px: sticky_bottom_u32,
            confidence_bp: best.confidence_bp,
        })
    }

    fn row(&self, y: usize) -> &[u8] {
        let block = &self.canvas[y / BLOCK_ROWS];
        let start = (y % BLOCK_ROWS) * self.row_bytes;
        &block.bytes[start..start + self.row_bytes]
    }

    fn write_tail(
        &mut self,
        dest_y: usize,
        src_y: usize,
        cancel: &Cancellation,
    ) -> Result<(), StitchError> {
        let end = dest_y + self.height as usize - src_y;
        let limit = self.config.max_segment_rows as usize;
        if end > limit {
            return Err(Error::CanvasLimit.into());
        }
        while self.canvas.len() < end.div_ceil(BLOCK_ROWS) {
            self.check_limits(cancel, 0)?;
            let rows = BLOCK_ROWS.min(limit - self.canvas.len() * BLOCK_ROWS);
            let size = rows.checked_mul(self.row_bytes).ok_or(Error::Overflow)?;
            let storage = self.budget.reserve(size)?;
            self.canvas.push(RowBlock {
                bytes: alloc_zeroed(size)?,
                _storage: storage,
            });
        }
        for y in dest_y..end {
            if (y - dest_y).is_multiple_of(32) {
                self.check_limits(cancel, 0)?;
            }
            let dest = y % BLOCK_ROWS * self.row_bytes;
            let src = (src_y + y - dest_y) * self.row_bytes;
            self.canvas[y / BLOCK_ROWS].bytes[dest..dest + self.row_bytes]
                .copy_from_slice(&self.curr_frame[src..src + self.row_bytes]);
        }
        Ok(())
    }

    fn finalize_active_segment(
        &mut self,
        cancel: &Cancellation,
    ) -> Result<StitchedSegment, StitchError> {
        cancel.check()?;
        let bounds = Rect::new(0, 0, self.width, self.active_height)?;
        // Keep the old reservation until its bytes are actually dropped.
        let mut pixels = Pixels::transparent(&self.budget, bounds)?;
        for i in 0..self.active_height as usize {
            self.check_limits(cancel, 0)?;
            pixels.row_mut(i).copy_from_slice(self.row(i));
        }
        self.canvas.clear();
        let segment = StitchedSegment {
            segment_index: self.next_segment_index,
            pixels,
            viewport_width: self.width,
            viewport_height: self.height,
            frames_merged: self.active_frames,
            sticky_top_px: self.active_sticky_top,
            sticky_bottom_px: self.active_sticky_bottom,
            min_confidence_bp: self.active_min_confidence_bp,
        };
        self.next_segment_index += 1;
        self.active_height = 0;
        self.active_frames = 0;
        Ok(segment)
    }

    /// Consume the stitcher and return all finalized segments in order.
    /// Fails closed if no frames were started or if a prior stitch error occurred.
    pub fn finish(mut self, cancel: &Cancellation) -> Result<Vec<StitchedSegment>, StitchError> {
        if let Some(err) = self.fault {
            return Err(err);
        }
        if !self.started || self.active_frames == 0 {
            return Err(StitchError::IncompleteOrFaulted);
        }
        let last = self.finalize_active_segment(cancel)?;
        let mut out = std::mem::take(&mut self.completed);
        out.push(last);
        Ok(out)
    }

    fn frames_unchanged(&self) -> bool {
        let w = self.width as usize;
        let h = self.height as usize;
        let margin = w / STRIP_COUNT;
        let spans = [(0usize, w), (0usize, w.saturating_sub(margin)), (margin, w)];
        'span: for (col_lo, col_hi) in spans {
            if col_hi <= col_lo + 16 {
                continue;
            }
            for y in 0..h {
                if !rows_match_interior(
                    &self.prev_rows[y],
                    &self.curr_rows[y],
                    self.config.max_channel_delta,
                ) || self.row_match_bp_span(y, y, col_lo, col_hi) < MIN_ROW_MATCH_BP
                {
                    continue 'span;
                }
            }
            return true;
        }
        false
    }

    fn count_sticky_rows(&self, from_bottom: bool, limit: usize) -> usize {
        let w = self.width as usize;
        let h = self.height as usize;
        let col_lo = w / STRIP_COUNT;
        let col_hi = w.saturating_sub(col_lo);
        for i in 0..limit {
            let y = if from_bottom { h - 1 - i } else { i };
            if !rows_match_interior(
                &self.prev_rows[y],
                &self.curr_rows[y],
                self.config.max_channel_delta,
            ) || self.row_match_bp_span(y, y, col_lo, col_hi) < MIN_ROW_MATCH_BP
            {
                return i;
            }
        }
        limit
    }

    fn find_candidates(
        &self,
        moving_top: usize,
        moving_bottom: usize,
        max_shift: i32,
        cancel: &Cancellation,
        work: &mut u64,
    ) -> Result<Vec<i32>, StitchError> {
        let moving_h = moving_bottom - moving_top;
        let mut scored: Vec<(u32, i32)> = Vec::new();
        scored
            .try_reserve_exact(2 * max_shift as usize)
            .map_err(|_| Error::AllocationFailed)?;
        let tol = u16::from(self.config.max_channel_delta) + 1;

        for delta in -max_shift..=max_shift {
            if delta == 0 {
                continue;
            }
            if delta & 31 == 0 {
                self.check_limits(cancel, *work)?;
            }
            let abs_d = delta.unsigned_abs() as usize;
            let overlap = moving_h - abs_d;
            let (prev_start, curr_start) = if delta > 0 {
                (moving_top + abs_d, moving_top)
            } else {
                (moving_top, moving_top + abs_d)
            };

            // Quick stride-sampled pre-filter before full overlap scan.
            let step = (overlap / 16).max(1);
            let mut probe_total = 0u32;
            let mut probe_hits = 0u32;
            let mut k = 0usize;
            while k < overlap {
                let p = &self.prev_rows[prev_start + k];
                let c = &self.curr_rows[curr_start + k];
                if p.interior_sig == c.interior_sig || interior_means_close(p, c, tol) {
                    probe_hits += 1;
                }
                probe_total += 1;
                k += step;
            }
            *work = work.saturating_add(u64::from(probe_total) * 6);
            if probe_hits * 100 < probe_total * 85 {
                continue;
            }

            // Full overlap row-summary score.
            let mut exact_hits = 0u32;
            let mut close_hits = 0u32;
            for j in 0..overlap {
                let p = &self.prev_rows[prev_start + j];
                let c = &self.curr_rows[curr_start + j];
                if p.interior_sig == c.interior_sig {
                    exact_hits += 1;
                    close_hits += 1;
                } else if interior_means_close(p, c, tol) {
                    close_hits += 1;
                }
            }
            *work = work.saturating_add(overlap as u64 * 6);
            self.check_limits(cancel, *work)?;

            let score_bp = (u64::from(close_hits) * 10_000 / overlap as u64) as u32;
            let exact_bp = (u64::from(exact_hits) * 10_000 / overlap as u64) as u32;
            if score_bp >= 8_500 {
                // Prefer exact signature agreement slightly over mean-only agreement.
                let rank = score_bp.saturating_add(exact_bp / 4);
                scored.push((rank, delta));
            }
        }

        scored.sort_unstable_by(|a, b| b.0.cmp(&a.0).then_with(|| a.1.abs().cmp(&b.1.abs())));
        scored.truncate(MAX_VERIFIED_CANDIDATES);
        Ok(scored.into_iter().map(|(_, d)| d).collect())
    }

    fn verify_candidate(
        &self,
        moving_top: usize,
        moving_bottom: usize,
        delta: i32,
        cancel: &Cancellation,
        work: &mut u64,
    ) -> Result<CandidateResult, StitchError> {
        let abs_d = delta.unsigned_abs() as usize;
        let moving_h = moving_bottom - moving_top;
        let overlap = moving_h - abs_d;
        let (prev_start, curr_start) = if delta > 0 {
            (moving_top + abs_d, moving_top)
        } else {
            (moving_top, moving_top + abs_d)
        };

        let w = self.width as usize;
        let scrollbar_margin = w / STRIP_COUNT;
        // Evaluate full width first; if mismatches occur only inside a single outer
        // scrollbar strip (left or right), evaluate that reduced interior span.
        let spans = [
            (0usize, w),
            (0usize, w.saturating_sub(scrollbar_margin)),
            (scrollbar_margin, w),
        ];
        let raw_guard = (overlap / 32).min(6);
        let edge_guard = if overlap >= self.config.min_overlap_rows as usize + raw_guard * 2 {
            raw_guard
        } else {
            0
        };
        let verified_start = edge_guard;
        let verified_end = overlap - edge_guard;
        let verified_rows = verified_end - verified_start;

        let mut best: Option<CandidateResult> = None;
        for (col_lo, col_hi) in spans {
            if col_hi <= col_lo + 16 {
                continue;
            }
            let col_count = col_hi - col_lo;
            let row_cost = (verified_rows as u64).saturating_mul(col_count as u64);
            *work = work.saturating_add(row_cost);
            self.check_limits(cancel, *work)?;

            let mut matched_pixels = 0u64;
            let mut total_l1 = 0u64;
            let total_pixels = row_cost;
            let mut all_rows_passed = true;
            let mut distinct_rows = 0u32;
            let mut min_ch = [255u8; 4];
            let mut max_ch = [0u8; 4];

            for k in verified_start..verified_end {
                if k % 32 == 0 {
                    self.check_limits(cancel, *work)?;
                }
                let py = prev_start + k;
                let cy = curr_start + k;
                let p_row = &self.prev_frame[py * self.row_bytes..(py + 1) * self.row_bytes];
                let c_row = &self.curr_frame[cy * self.row_bytes..(cy + 1) * self.row_bytes];

                let mut row_matches = 0usize;
                for x in col_lo..col_hi {
                    let i = x * 4;
                    let pp = &p_row[i..i + 4];
                    let cp = &c_row[i..i + 4];
                    let d = pp[0]
                        .abs_diff(cp[0])
                        .max(pp[1].abs_diff(cp[1]))
                        .max(pp[2].abs_diff(cp[2]))
                        .max(pp[3].abs_diff(cp[3]));
                    total_l1 = total_l1.saturating_add(u64::from(d));
                    if d <= self.config.max_channel_delta {
                        row_matches += 1;
                    }
                    for ch in 0..4 {
                        min_ch[ch] = min_ch[ch].min(cp[ch]);
                        max_ch[ch] = max_ch[ch].max(cp[ch]);
                    }
                }
                matched_pixels += row_matches as u64;
                let row_bp = (row_matches as u64 * 10_000 / col_count as u64) as u32;
                if row_bp < MIN_ROW_MATCH_BP {
                    all_rows_passed = false;
                }

                if k > verified_start {
                    let prev_cy = curr_start + k - 1;
                    let prev_c_row =
                        &self.curr_frame[prev_cy * self.row_bytes..(prev_cy + 1) * self.row_bytes];
                    if rows_differ_in_span(prev_c_row, c_row, col_lo, col_hi, 0) {
                        distinct_rows = distinct_rows.saturating_add(1);
                    }
                }
            }

            let contrast = (0..4)
                .map(|ch| max_ch[ch].saturating_sub(min_ch[ch]))
                .max()
                .unwrap_or(0);
            if contrast <= self.config.max_channel_delta.saturating_mul(2) {
                distinct_rows = 0;
            }

            let confidence_bp = (matched_pixels * 10_000)
                .checked_div(total_pixels)
                .unwrap_or(0) as u32;
            let current = CandidateResult {
                delta,
                confidence_bp,
                total_l1,
                distinct_rows,
                all_rows_passed,
            };
            if current.all_rows_passed && current.confidence_bp >= self.config.min_confidence_bp {
                return Ok(current);
            }
            if best.is_none_or(|b| current.confidence_bp > b.confidence_bp) {
                best = Some(current);
            }
        }

        Ok(best.unwrap_or(CandidateResult {
            delta,
            confidence_bp: 0,
            total_l1: u64::MAX,
            distinct_rows: 0,
            all_rows_passed: false,
        }))
    }

    fn row_match_bp_span(&self, prev_y: usize, curr_y: usize, col_lo: usize, col_hi: usize) -> u32 {
        let count = col_hi.saturating_sub(col_lo);
        if count == 0 {
            return 0;
        }
        let p_row = &self.prev_frame[prev_y * self.row_bytes..(prev_y + 1) * self.row_bytes];
        let c_row = &self.curr_frame[curr_y * self.row_bytes..(curr_y + 1) * self.row_bytes];
        let mut matches = 0usize;
        for x in col_lo..col_hi {
            let i = x * 4;
            if pixels_close(
                &p_row[i..i + 4],
                &c_row[i..i + 4],
                self.config.max_channel_delta,
            ) {
                matches += 1;
            }
        }
        (matches as u64 * 10_000 / count as u64) as u32
    }
}

fn alloc_zeroed(len: usize) -> Result<Vec<u8>, Error> {
    let mut buf = Vec::new();
    buf.try_reserve_exact(len)
        .map_err(|_| Error::AllocationFailed)?;
    buf.resize(len, 0);
    Ok(buf)
}

#[inline]
fn pixels_close(a: &[u8], b: &[u8], tol: u8) -> bool {
    a[0].abs_diff(b[0]) <= tol
        && a[1].abs_diff(b[1]) <= tol
        && a[2].abs_diff(b[2]) <= tol
        && a[3].abs_diff(b[3]) <= tol
}

fn rows_differ_in_span(a: &[u8], b: &[u8], col_lo: usize, col_hi: usize, tol: u8) -> bool {
    for x in col_lo..col_hi {
        let i = x * 4;
        if !pixels_close(&a[i..i + 4], &b[i..i + 4], tol) {
            return true;
        }
    }
    false
}

fn summarize_row(row: &[u8], width: usize) -> RowSummary {
    let mut out = RowSummary::default();
    let mut interior_mix = 0xcbf2_9ce4_8422_2325u64;
    for s in 0..STRIP_COUNT {
        let x0 = s * width / STRIP_COUNT;
        let x1 = ((s + 1) * width / STRIP_COUNT).max(x0 + 1).min(width);
        let count = (x1 - x0) as u64;
        let mut h = 0xcbf2_9ce4_8422_2325u64 ^ (s as u64).wrapping_mul(0x9e37_79b9_7f4a_7c15);
        let mut sums = [0u64; 4];
        for x in x0..x1 {
            let i = x * 4;
            let word = u32::from_le_bytes([row[i], row[i + 1], row[i + 2], row[i + 3]]);
            h = (h ^ u64::from(word)).wrapping_mul(0x1000_0000_01b3);
            sums[0] += u64::from(row[i]);
            sums[1] += u64::from(row[i + 1]);
            sums[2] += u64::from(row[i + 2]);
            sums[3] += u64::from(row[i + 3]);
        }
        let strip_hash = h ^ (h >> 33);
        out.strips[s] = strip_hash;
        out.means[s] = [
            (sums[0] / count) as u8,
            (sums[1] / count) as u8,
            (sums[2] / count) as u8,
            (sums[3] / count) as u8,
        ];
        if (1..(STRIP_COUNT - 1)).contains(&s) {
            interior_mix = (interior_mix ^ strip_hash).wrapping_mul(0x1000_0000_01b3);
        }
    }
    out.interior_sig = interior_mix ^ (interior_mix >> 29);
    out
}

fn rows_match_interior(a: &RowSummary, b: &RowSummary, max_delta: u8) -> bool {
    if a.interior_sig == b.interior_sig {
        return true;
    }
    interior_means_close(a, b, u16::from(max_delta) + 1)
}

fn interior_means_close(a: &RowSummary, b: &RowSummary, tol: u16) -> bool {
    for s in 1..(STRIP_COUNT - 1) {
        let ma = a.means[s];
        let mb = b.means[s];
        if u16::from(ma[0].abs_diff(mb[0])) > tol
            || u16::from(ma[1].abs_diff(mb[1])) > tol
            || u16::from(ma[2].abs_diff(mb[2])) > tol
            || u16::from(ma[3].abs_diff(mb[3])) > tol
        {
            return false;
        }
    }
    true
}
