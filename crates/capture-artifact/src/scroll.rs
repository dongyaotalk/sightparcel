//! Wire metadata for bounded unidirectional vertical scroll captures.
//! Stores only local stitched dimensions, viewport size, sticky band extents,
//! frame count, segment index and minimum overlap confidence—never raw frames,
//! window titles, user paths, device IDs or timestamps.

use crate::{
    json::JsonValue as Value,
    manifest::{req_str, req_u32, require_exact_keys},
    Error,
};
use sightparcel_core::{
    stitch::{MAX_FRAMES_PER_SEGMENT, MAX_SEGMENTS, MIN_SCROLL_SIDE},
    Rect, StitchedSegment, MAX_SIDE,
};
use std::collections::BTreeMap;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct ScrollMetadata {
    pub viewport_width: u32,
    pub viewport_height: u32,
    pub frames_merged: u32,
    pub segment_index: u32,
    pub sticky_top_px: u32,
    pub sticky_bottom_px: u32,
    pub min_confidence_bp: u32,
}

impl ScrollMetadata {
    pub fn from_segment(segment: &StitchedSegment) -> Self {
        Self {
            viewport_width: segment.viewport_width,
            viewport_height: segment.viewport_height,
            frames_merged: segment.frames_merged,
            segment_index: segment.segment_index,
            sticky_top_px: segment.sticky_top_px,
            sticky_bottom_px: segment.sticky_bottom_px,
            min_confidence_bp: segment.min_confidence_bp,
        }
    }

    pub fn validate(&self, bounds: Rect) -> Result<(), Error> {
        if bounds.x() != 0 || bounds.y() != 0 {
            return Err(Error::InvalidManifest(
                "stitched scroll sources require local (0,0) canvas origin",
            ));
        }
        if !(MIN_SCROLL_SIDE..=MAX_SIDE).contains(&self.viewport_width)
            || !(MIN_SCROLL_SIDE..=MAX_SIDE).contains(&self.viewport_height)
            || self.viewport_width != bounds.width()
            || self.viewport_height > bounds.height()
        {
            return Err(Error::InvalidManifest("invalid scroll viewport dimensions"));
        }
        if !(1..=MAX_FRAMES_PER_SEGMENT).contains(&self.frames_merged)
            || self.segment_index >= MAX_SEGMENTS
            || !(1..=10_000).contains(&self.min_confidence_bp)
        {
            return Err(Error::InvalidManifest(
                "scroll metadata counters out of range",
            ));
        }
        // Each accepted translation adds at least one new row and
        // retains at least eight rows of the previous viewport.
        let shifts = self.frames_merged - 1;
        let added = bounds.height() - self.viewport_height;
        if added < shifts || added > shifts * (self.viewport_height - 8) {
            return Err(Error::InvalidManifest(
                "scroll frames_merged inconsistent with stitched canvas height",
            ));
        }
        let max_sticky = self.viewport_height / 3;
        if self.sticky_top_px > max_sticky
            || self.sticky_bottom_px > max_sticky
            || self.sticky_top_px.saturating_add(self.sticky_bottom_px) >= self.viewport_height
        {
            return Err(Error::InvalidManifest(
                "scroll sticky bands exceed viewport bounds",
            ));
        }
        Ok(())
    }
}

pub(crate) fn parse(value: &Value) -> Result<ScrollMetadata, Error> {
    let m = value
        .as_object()
        .ok_or(Error::InvalidManifest("scroll must be an object"))?;
    require_exact_keys(
        m,
        &[
            "direction",
            "frames_merged",
            "mapping",
            "method",
            "min_confidence_bp",
            "segment_index",
            "sticky_bottom_px",
            "sticky_top_px",
            "viewport_height",
            "viewport_width",
        ],
    )?;
    if req_str(m, "method")? != "scroll"
        || req_str(m, "mapping")? != "stitched"
        || req_str(m, "direction")? != "down"
    {
        return Err(Error::InvalidManifest(
            "invalid scroll method, mapping or direction",
        ));
    }
    Ok(ScrollMetadata {
        viewport_width: req_u32(m, "viewport_width")?,
        viewport_height: req_u32(m, "viewport_height")?,
        frames_merged: req_u32(m, "frames_merged")?,
        segment_index: req_u32(m, "segment_index")?,
        sticky_top_px: req_u32(m, "sticky_top_px")?,
        sticky_bottom_px: req_u32(m, "sticky_bottom_px")?,
        min_confidence_bp: req_u32(m, "min_confidence_bp")?,
    })
}

pub(crate) fn encode(meta: &ScrollMetadata) -> Value {
    let mut obj = BTreeMap::new();
    obj.insert("method".into(), Value::Str("scroll".into()));
    obj.insert("mapping".into(), Value::Str("stitched".into()));
    obj.insert("direction".into(), Value::Str("down".into()));
    obj.insert(
        "viewport_width".into(),
        Value::Uint(u64::from(meta.viewport_width)),
    );
    obj.insert(
        "viewport_height".into(),
        Value::Uint(u64::from(meta.viewport_height)),
    );
    obj.insert(
        "frames_merged".into(),
        Value::Uint(u64::from(meta.frames_merged)),
    );
    obj.insert(
        "segment_index".into(),
        Value::Uint(u64::from(meta.segment_index)),
    );
    obj.insert(
        "sticky_top_px".into(),
        Value::Uint(u64::from(meta.sticky_top_px)),
    );
    obj.insert(
        "sticky_bottom_px".into(),
        Value::Uint(u64::from(meta.sticky_bottom_px)),
    );
    obj.insert(
        "min_confidence_bp".into(),
        Value::Uint(u64::from(meta.min_confidence_bp)),
    );
    Value::Object(obj)
}
