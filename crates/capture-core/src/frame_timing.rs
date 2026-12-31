//! Evidence for one acquisition, in microseconds on the host's monotonic clock.
//! These values never enter an artifact. An interval is not a presentation time.

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Update {
    /// Host verified unchanged content throughout this acquisition.
    Static,
    PointerOnly {
        cursor_excluded: bool,
    },
    Desktop,
    Unknown,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Stamp {
    DesktopPresent(u64),
    PointerMove(u64),
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct FrameTime {
    pub start: u64,
    pub end: u64,
    pub stamp: Option<Stamp>,
    pub update: Update,
}

#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub enum Policy {
    #[default]
    StaticOnly,
    /// A device-verified bound on the spread of actual desktop presentation times.
    Present { max_skew: u64 },
    /// A separate, explicit bound on the entire acquisition envelope.
    Acquisition { max_span: u64 },
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Evidence {
    Single,
    Unchanged,
    PresentationSkew(u64),
    AcquisitionSpan(u64),
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum TimeError {
    MissingFrame,
    InvalidInterval,
    Incomparable,
    OutsideTolerance,
}

/// The caller must supply one clock domain. Missing/zero desktop timestamps
/// and pointer-only updates cannot stand in for fresh desktop presentations.
pub fn assess(times: &[FrameTime], policy: Policy) -> Result<Evidence, TimeError> {
    let first = times.first().ok_or(TimeError::MissingFrame)?;
    if times.iter().any(|t| t.start > t.end) {
        return Err(TimeError::InvalidInterval);
    }
    if times.len() == 1 {
        return Ok(Evidence::Single);
    }
    if times.iter().all(|t| {
        matches!(
            t.update,
            Update::Static
                | Update::PointerOnly {
                    cursor_excluded: true
                }
        )
    }) {
        return Ok(Evidence::Unchanged);
    }
    match policy {
        Policy::StaticOnly => Err(TimeError::Incomparable),
        Policy::Present { max_skew } => {
            let mut min = u64::MAX;
            let mut max = 0;
            for time in times {
                let (Update::Desktop, Some(Stamp::DesktopPresent(stamp))) =
                    (time.update, time.stamp)
                else {
                    return Err(TimeError::Incomparable);
                };
                if stamp == 0 || stamp > time.end {
                    return Err(TimeError::Incomparable);
                }
                min = min.min(stamp);
                max = max.max(stamp);
            }
            if max - min > max_skew {
                return Err(TimeError::OutsideTolerance);
            }
            Ok(Evidence::PresentationSkew(max - min))
        }
        Policy::Acquisition { max_span } => {
            let (start, end) = times.iter().fold((first.start, first.end), |(lo, hi), t| {
                (lo.min(t.start), hi.max(t.end))
            });
            if end - start > max_span {
                return Err(TimeError::OutsideTolerance);
            }
            Ok(Evidence::AcquisitionSpan(end - start))
        }
    }
}
