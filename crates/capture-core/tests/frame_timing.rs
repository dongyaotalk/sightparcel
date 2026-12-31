use sightparcel_core::frame_timing::{
    assess, Evidence, FrameTime, Policy, Stamp, TimeError, Update,
};

fn at(start: u64) -> FrameTime {
    FrameTime {
        start,
        end: start + 10,
        stamp: None,
        update: Update::Desktop,
    }
}

#[test]
fn absent_and_pointer_times_are_never_fresh_desktop_frames() {
    let mut a = at(10);
    let b = at(12);
    let policy = Policy::Present { max_skew: 5 };
    assert_eq!(assess(&[], policy), Err(TimeError::MissingFrame));
    assert_eq!(assess(&[a, b], policy), Err(TimeError::Incomparable));
    assert_eq!(assess(&[a], policy), Ok(Evidence::Single));
    a.update = Update::Static;
    assert_eq!(assess(&[a, b], policy), Err(TimeError::Incomparable));
    let mut pointer = FrameTime {
        update: Update::PointerOnly {
            cursor_excluded: true,
        },
        stamp: Some(Stamp::PointerMove(18)),
        ..b
    };
    assert_eq!(
        assess(&[a, pointer], Policy::StaticOnly),
        Ok(Evidence::Unchanged)
    );
    pointer.update = Update::PointerOnly {
        cursor_excluded: false,
    };
    assert_eq!(assess(&[a, pointer], policy), Err(TimeError::Incomparable));
    assert_eq!(
        assess(&[FrameTime { end: 9, ..a }], policy),
        Err(TimeError::InvalidInterval)
    );
}

#[test]
fn interval_envelope_uses_both_extremes_and_requires_opt_in() {
    let times = [at(17), at(0), at(10)];
    assert_eq!(
        assess(&times, Policy::default()),
        Err(TimeError::Incomparable)
    );
    assert_eq!(
        assess(&times, Policy::Acquisition { max_span: 26 }),
        Err(TimeError::OutsideTolerance)
    );
    assert_eq!(
        assess(&times, Policy::Acquisition { max_span: 27 }),
        Ok(Evidence::AcquisitionSpan(27))
    );
    let full = FrameTime {
        end: u64::MAX,
        ..at(0)
    };
    assert_eq!(
        assess(
            &[full, at(1)],
            Policy::Acquisition {
                max_span: u64::MAX - 1
            }
        ),
        Err(TimeError::OutsideTolerance)
    );
}

#[test]
fn only_comparable_desktop_presentations_can_meet_skew_limit() {
    let fresh = |tick| FrameTime {
        stamp: Some(Stamp::DesktopPresent(tick)),
        ..at(10)
    };
    let policy = Policy::Present { max_skew: 3 };
    assert_eq!(
        assess(&[fresh(13), fresh(10)], policy),
        Ok(Evidence::PresentationSkew(3))
    );
    assert_eq!(
        assess(&[fresh(10), fresh(14)], policy),
        Err(TimeError::OutsideTolerance)
    );
    for invalid in [
        fresh(0),
        fresh(21),
        FrameTime {
            update: Update::Unknown,
            ..fresh(10)
        },
        FrameTime {
            stamp: Some(Stamp::PointerMove(10)),
            ..fresh(10)
        },
    ] {
        assert_eq!(
            assess(&[fresh(10), invalid], policy),
            Err(TimeError::Incomparable)
        );
    }
}
