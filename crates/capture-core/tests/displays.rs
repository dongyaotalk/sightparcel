use sightparcel_core::display::*;
use sightparcel_core::frame_timing::{Evidence, FrameTime, Policy, Stamp, TimeError, Update};
use sightparcel_core::{Budget, Capture, Error, Pixels, Rect, Session};

fn rect(x: i64, y: i64, w: u32, h: u32) -> Rect {
    Rect::new(x, y, w, h).unwrap()
}
fn display(logical: Rect, n: u32, d: u32) -> Display {
    Display {
        logical,
        scale: Scale::new(n, d).unwrap(),
        rotation: Rotation::R0,
    }
}
fn frame(cap: &Capture, b: &Budget, index: usize, d: Display, first: u8) -> Frame {
    let r = d.native_bounds().unwrap();
    let data: Vec<_> = (0..r.rgba_len().unwrap() / 4)
        .flat_map(|i| [first + i as u8, 10, 255, 255])
        .collect();
    Frame {
        capture: cap.clone(),
        index,
        pixels: Pixels::from_rgba(b, r, r.width() as usize * 4, &data, cap.cancellation()).unwrap(),
        color: Color::VerifiedSrgb,
        time: FrameTime {
            start: 1,
            end: 20,
            update: Update::Static,
            stamp: None,
        },
    }
}
fn reds(selection: &Selection) -> Vec<u8> {
    selection
        .pixels()
        .bytes()
        .as_chunks::<4>()
        .0
        .iter()
        .map(|p| p[0])
        .collect()
}

#[test]
fn rotated_non_square_frames_and_one_pixel_crops_are_exact() {
    let mut session = Session::default();
    let cap = session.acquire().unwrap();
    let b = Budget::default();
    for (rotation, expected) in [
        (Rotation::R0, [1, 2, 3, 4, 5, 6]),
        (Rotation::R90, [5, 3, 1, 6, 4, 2]),
        (Rotation::R180, [6, 5, 4, 3, 2, 1]),
        (Rotation::R270, [2, 4, 6, 1, 3, 5]),
    ] {
        let d = Display {
            rotation,
            ..display(rect(-8, -6, 3, 2), 1, 1)
        };
        let select = |r| {
            Plan::new(&cap, &[d], r, Resampling::None)
                .unwrap()
                .compose(&session, vec![frame(&cap, &b, 0, d, 1)], Policy::default())
                .unwrap()
        };
        assert_eq!(reds(&select(d.logical)), expected);
        for (i, red) in expected.into_iter().enumerate() {
            let one = select(rect(-8 + (i % 3) as i64, -6 + (i / 3) as i64, 1, 1));
            assert_eq!(reds(&one), [red]);
            assert_eq!(b.used(), 4);
        }
    }
    assert_eq!(b.used(), 0);
}

#[test]
fn fractional_outer_edges_seams_and_transparent_gaps() {
    let mut session = Session::default();
    let cap = session.acquire().unwrap();
    let b = Budget::default();
    for (n, d, side) in [(1, 1, 4), (5, 4, 5), (3, 2, 6), (2, 1, 8)] {
        let ds = [
            display(rect(-4, -4, 4, 4), n, d),
            display(rect(0, -4, 4, 4), n, d),
        ];
        let p = Plan::new(&cap, &ds, rect(-3, -4, 6, 4), Resampling::None).unwrap();
        let trim = n / d;
        assert_eq!(p.canvas(), rect(0, 0, 2 * (side - trim), side));
        let result = p
            .compose(
                &session,
                vec![frame(&cap, &b, 1, ds[1], 100), frame(&cap, &b, 0, ds[0], 1)],
                Policy::default(),
            )
            .unwrap();
        for y in 0..side {
            let seam = i64::from(side - trim);
            assert_eq!(
                result.pixels().sample(seam - 1, y.into()).unwrap()[0],
                ((y + 1) * side) as u8
            );
            assert_eq!(
                result.pixels().sample(seam, y.into()).unwrap()[0],
                100 + (y * side) as u8
            );
        }
        assert!(!result.mapping().resampled());
    }
    let ds = [
        display(rect(-1, 0, 1, 1), 1, 1),
        display(rect(1, 0, 1, 1), 1, 1),
    ];
    let p = Plan::new(&cap, &ds, rect(-1, 0, 3, 1), Resampling::None).unwrap();
    let s = p
        .compose(
            &session,
            vec![frame(&cap, &b, 0, ds[0], 1), frame(&cap, &b, 1, ds[1], 2)],
            Policy::StaticOnly,
        )
        .unwrap();
    assert_eq!(s.pixels().sample(1, 0), Ok([0; 4]));
    assert!(s.sample(1, 0).is_err());
    assert!(Plan::new(&cap, &ds, rect(0, 0, 1, 1), Resampling::None).is_err());
}

#[test]
fn mixed_density_requires_opt_in_and_renders_pixel_centers() {
    let mut session = Session::default();
    let cap = session.acquire().unwrap();
    let b = Budget::default();
    let ds = [
        display(rect(-2, -1, 2, 1), 1, 1),
        display(rect(0, -1, 1, 1), 2, 1),
    ];
    let r = rect(-2, -1, 3, 1);
    assert_eq!(
        Plan::new(&cap, &ds, r, Resampling::None).unwrap_err(),
        DisplayError::ResamplingRequired
    );
    let p = Plan::new(&cap, &ds, r, Resampling::Nearest).unwrap();
    assert_eq!(p.mapping().canvas_scale.ratio(), (2, 1));
    assert_eq!(p.mapping().segments[0].dest, rect(0, 0, 4, 2));
    let mut right = frame(&cap, &b, 1, ds[1], 3);
    right.color = Color::ConvertedToSrgb;
    let s = p
        .compose(
            &session,
            vec![right, frame(&cap, &b, 0, ds[0], 1)],
            Policy::default(),
        )
        .unwrap();
    assert_eq!(reds(&s), [1, 1, 2, 2, 3, 4, 1, 1, 2, 2, 5, 6]);
    assert_eq!(s.color(), Color::ConvertedToSrgb);
    assert_eq!(s.sample(4, 0).unwrap().hex(), "#030AFF");
    assert_eq!(s.sample(4, 0).unwrap().rgb(), "rgb(3, 10, 255)");
    assert!(s.sample(6, 0).is_err());
    assert_eq!(b.used(), 48);
    assert_eq!(b.peak(), 72);
}

#[test]
fn stale_cancelled_foreign_or_partial_inputs_never_publish() {
    let mut session = Session::default();
    let cap = session.acquire().unwrap();
    let b = Budget::default();
    let d = display(rect(0, 0, 1, 1), 1, 1);
    let plan = || Plan::new(&cap, &[d], d.logical, Resampling::None).unwrap();
    let make = || frame(&cap, &b, 0, d, 1);
    let mut foreign = Session::default();
    let other = foreign.acquire().unwrap();
    assert_eq!(
        plan()
            .compose(
                &session,
                vec![frame(&other, &b, 0, d, 1)],
                Policy::default()
            )
            .unwrap_err(),
        DisplayError::Core(Error::Stale)
    );
    assert!(plan().compose(&session, vec![], Policy::default()).is_err());
    let mut unknown = make();
    unknown.color = Color::Unknown;
    assert!(plan()
        .compose(&session, vec![unknown], Policy::default())
        .is_err());
    let mut assumed = make();
    assumed.color = Color::AssumedSrgb;
    let s = plan()
        .compose(&session, vec![assumed], Policy::default())
        .unwrap();
    assert_eq!(s.sample(0, 0), Err(DisplayError::UnverifiedColor));
    drop(s);
    let pending = plan();
    let frames = vec![make()];
    session.topology_changed().unwrap();
    assert_eq!(
        pending
            .compose(&session, frames, Policy::default())
            .unwrap_err(),
        DisplayError::Core(Error::Stale)
    );
    let cap = session.acquire().unwrap();
    let p = Plan::new(&cap, &[d], d.logical, Resampling::None).unwrap();
    let f = frame(&cap, &b, 0, d, 1);
    cap.cancellation().cancel();
    assert_eq!(
        p.compose(&session, vec![f], Policy::default()).unwrap_err(),
        DisplayError::Core(Error::Cancelled)
    );
    assert_eq!(b.used(), 0);
}

#[test]
fn numbered_motion_requires_time_evidence_and_allows_explicit_single_fallback() {
    let mut session = Session::default();
    let cap = session.acquire().unwrap();
    let b = Budget::default();
    let ds = [
        display(rect(-2, 0, 2, 1), 1, 1),
        display(rect(0, 0, 2, 1), 1, 1),
    ];
    let plan = || Plan::new(&cap, &ds, rect(-2, 0, 4, 1), Resampling::None).unwrap();
    let moving = |i, first, stamp| {
        let mut f = frame(&cap, &b, i, ds[i], first);
        f.time.update = Update::Desktop;
        f.time.stamp = Some(Stamp::DesktopPresent(stamp));
        f
    };
    let policy = Policy::Present { max_skew: 1 };
    for step in 1..5 {
        let s = plan()
            .compose(
                &session,
                vec![moving(0, step, 4), moving(1, step + 2, 5)],
                policy,
            )
            .unwrap();
        assert_eq!(reds(&s), [step, step + 1, step + 2, step + 3]);
        assert_eq!(s.timing().0, Evidence::PresentationSkew(1));
    }
    assert_eq!(
        plan()
            .compose(&session, vec![moving(0, 1, 4), moving(1, 2, 12)], policy)
            .unwrap_err(),
        DisplayError::Timing(TimeError::OutsideTolerance)
    );
    let single = Plan::new(&cap, &ds, ds[1].logical, Resampling::None).unwrap();
    let result = single
        .compose(&session, vec![moving(1, 2, 12)], Policy::default())
        .unwrap();
    assert_eq!(reds(&result), [2, 3]);
    assert_eq!(result.timing().0, Evidence::Single);
}

#[test]
fn bounded_peak_and_extreme_signed_positions() {
    let mut session = Session::default();
    let cap = session.acquire().unwrap();
    let b = Budget::new(12).unwrap();
    let ds = [
        display(rect(i64::MIN, 0, 1, 1), 1, 1),
        display(rect(i64::MIN + 1, 0, 1, 1), 1, 1),
    ];
    let p = Plan::new(&cap, &ds, rect(i64::MIN, 0, 2, 1), Resampling::None).unwrap();
    let frames = vec![frame(&cap, &b, 0, ds[0], 1), frame(&cap, &b, 1, ds[1], 2)];
    assert_eq!(
        p.compose(&session, frames, Policy::default()).unwrap_err(),
        DisplayError::Core(Error::BudgetExceeded)
    );
    assert_eq!(b.used(), 0);
    assert!(Plan::new(&cap, &[ds[0], ds[0]], ds[0].logical, Resampling::None).is_err());
    assert!(Plan::new(&cap, &ds, rect(i64::MAX - 1, 0, 1, 1), Resampling::None).is_err());
    assert!(Plan::new(&cap, &ds, rect(i64::MIN, 0, u32::MAX, 1), Resampling::None).is_err());
    assert!(Scale::new(1, 0).is_err());
    assert!(display(rect(0, 0, u32::MAX, 1), u32::MAX, 1)
        .native_bounds()
        .is_err());
}

#[test]
fn one_global_fractional_seam_and_golden_numbered_row() {
    let mut session = Session::default();
    let cap = session.acquire().unwrap();
    let b = Budget::default();
    let displays = [
        display(rect(-2, -4, 1, 4), 1, 1),
        display(rect(-1, -4, 1, 4), 1, 1),
        display(rect(0, -4, 4, 4), 5, 4),
    ];
    let plan = Plan::new(&cap, &displays, rect(-2, -4, 6, 4), Resampling::Nearest).unwrap();
    let dest: Vec<_> = plan.mapping().segments.iter().map(|s| s.dest).collect();
    // floor(-2.5), nearest(-1.25), 0 and 5 define a single eight-pixel row.
    assert_eq!(dest, [rect(0, 0, 2, 5), rect(2, 0, 1, 5), rect(3, 0, 5, 5)]);
    let frames = displays
        .iter()
        .enumerate()
        .map(|(i, d)| frame(&cap, &b, i, *d, (i * 10 + 1) as u8))
        .collect();
    let selection = plan.compose(&session, frames, Policy::default()).unwrap();
    assert_eq!(&reds(&selection)[..8], &[1, 1, 11, 21, 22, 23, 24, 25]);
    let mut changed = selection.mapping().clone();
    changed.segments[2].dest = rect(2, 0, 5, 5);
    assert!(changed.validate(selection.pixels().bounds()).is_err());
}

#[test]
fn wrong_scale_ledger_or_duplicate_screen_is_rejected() {
    let mut session = Session::default();
    let cap = session.acquire().unwrap();
    let b = Budget::default();
    let ds = [
        display(rect(-1, 0, 1, 1), 1, 1),
        display(rect(0, 0, 1, 1), 1, 1),
    ];
    let plan = || Plan::new(&cap, &ds, rect(-1, 0, 2, 1), Resampling::None).unwrap();
    for second in [
        frame(&cap, &b, 0, ds[0], 1),
        frame(&cap, &Budget::default(), 1, ds[1], 2),
        frame(&cap, &b, 1, display(ds[1].logical, 2, 1), 2),
    ] {
        assert!(plan()
            .compose(
                &session,
                vec![frame(&cap, &b, 0, ds[0], 1), second],
                Policy::default()
            )
            .is_err());
    }
    assert_eq!(b.used(), 0);
    assert!(Plan::new(
        &cap,
        &[ds[0]; MAX_DISPLAYS + 1],
        ds[0].logical,
        Resampling::None
    )
    .is_err());
    let partial =
        Pixels::from_rgba(&b, rect(0, 0, 1, 1), 4, &[1, 2, 3, 128], cap.cancellation()).unwrap();
    assert_eq!(
        sample_exact(&partial, Color::VerifiedSrgb, 0, 0),
        Err(DisplayError::UnverifiedColor)
    );
}
