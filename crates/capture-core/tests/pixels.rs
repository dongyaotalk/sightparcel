#![forbid(unsafe_code)]

use sightparcel_core::{
    blend, Budget, Cancellation, Error, Pixels, Rect, CPU_LIMIT, MAX_PIXELS, MAX_SIDE,
};

#[test]
fn signed_half_open_edges_and_limits() {
    let rect = Rect::new(i64::MIN, -2, 1, 2).unwrap();
    assert!(rect.contains(i64::MIN, -1));
    assert!(!rect.contains(i64::MIN + 1, -1));
    assert!(!rect.contains(i64::MIN, 0));
    assert_eq!(Rect::new(0, 0, 0, 1), Err(Error::Empty));
    assert_eq!(Rect::new(i64::MAX, 0, 1, 1), Err(Error::Overflow));
    assert_eq!(Rect::new(0, i64::MAX - 1, 1, 2), Err(Error::Overflow));
    let bytes = |w, h| Rect::new(0, 0, w, h).unwrap().rgba_len();
    assert_eq!(bytes(MAX_SIDE, 1024), Ok(MAX_PIXELS * 4));
    assert_eq!(bytes(MAX_SIDE, 1025), Err(Error::CanvasLimit));
    assert_eq!(bytes(1, MAX_SIDE + 1), Err(Error::CanvasLimit));
    assert_eq!(bytes(MAX_SIDE + 1, 1), Err(Error::CanvasLimit));
}

#[test]
fn independent_one_pixel_crop_ignores_padding_and_releases_frame() {
    let budget = Budget::new(34).unwrap();
    let cancel = Cancellation::default();
    let input = [
        1, 2, 3, 0, 4, 5, 6, 7, 99, 98, 8, 9, 10, 11, 12, 13, 14, 255,
    ];
    let frame = Pixels::from_rgba(
        &budget,
        Rect::new(-2, -1, 2, 2).unwrap(),
        10,
        &input,
        &cancel,
    )
    .unwrap();
    assert_eq!(frame.stride(), 8);
    assert_eq!(frame.sample(-2, -1), Ok([0; 4]));
    assert_eq!(frame.sample(-1, -1), Ok([4, 5, 6, 7]));
    assert_eq!(frame.sample(-2, 0), Ok([8, 9, 10, 11]));
    assert_eq!(frame.sample(i64::MAX, 0), Err(Error::OutOfBounds));
    assert_eq!(frame.sample(0, 0), Err(Error::OutOfBounds));
    assert_eq!(
        frame
            .crop(Rect::new(-1, 0, 2, 1).unwrap(), &cancel)
            .unwrap_err(),
        Error::OutOfBounds
    );
    let crop = frame
        .crop(Rect::new(-1, 0, 1, 1).unwrap(), &cancel)
        .unwrap();
    assert_eq!(budget.used(), 20);
    drop(frame);
    assert_eq!(budget.used(), 4);
    assert_eq!(crop.sample(-1, 0), Ok([12, 13, 14, 255]));
    assert_eq!(crop.bytes(), &[12, 13, 14, 255]);
    drop(crop);
    assert_eq!(budget.used(), 0);
}

#[test]
fn stride_span_and_peak_checked_before_copy() {
    let budget = Budget::new(16).unwrap();
    let rect = Rect::new(0, 0, 1, 2).unwrap();
    let cancel = Cancellation::default();
    let copy = |stride, len| Pixels::from_rgba(&budget, rect, stride, &[0; 10][..len], &cancel);
    assert_eq!(copy(3, 8).unwrap_err(), Error::InvalidStride);
    assert_eq!(copy(5, 8).unwrap_err(), Error::ShortBuffer);
    assert_eq!(copy(usize::MAX, 8).unwrap_err(), Error::Overflow);
    assert_eq!(copy(5, 9).unwrap_err(), Error::BudgetExceeded);
    assert_eq!(budget.used(), 0);
    let pixels = copy(4, 8).unwrap();
    let other = budget.clone().reserve(1).unwrap();
    assert_eq!(
        pixels.crop(rect, &cancel).unwrap_err(),
        Error::BudgetExceeded
    );
    drop(other);
    assert!(cancel.cancel());
    assert_eq!(pixels.crop(rect, &cancel).unwrap_err(), Error::Cancelled);
    assert_eq!(copy(4, 8).unwrap_err(), Error::Cancelled);
    assert_eq!(budget.used(), 8);
}

#[test]
fn shared_reservations_cannot_wrap_or_spend_the_same_space() {
    assert_eq!(
        Budget::new(CPU_LIMIT + 1).unwrap_err(),
        Error::BudgetExceeded
    );
    let budget = Budget::default();
    let all = budget.reserve(CPU_LIMIT).unwrap();
    let peer = budget.clone();
    std::thread::spawn(move || {
        assert_eq!(peer.reserve(usize::MAX).unwrap_err(), Error::BudgetExceeded);
        assert_eq!(peer.reserve(1).unwrap_err(), Error::BudgetExceeded);
    })
    .join()
    .unwrap();
    drop(all);
    assert_eq!(budget.used(), 0);
}

#[test]
fn straight_source_over_rounds_half_up() {
    assert_eq!(blend([9, 8, 7, 0], [6, 5, 4, 0]), [0; 4]);
    assert_eq!(blend([9, 8, 7, 0], [6, 5, 4, 3]), [6, 5, 4, 3]);
    assert_eq!(blend([255; 4], [0; 4]), [255; 4]);
    assert_eq!(blend([255, 0, 0, 128], [0, 0, 255, 128]), [170, 0, 85, 192]);
    assert_eq!(blend([1, 2, 255, 30], [0, 1, 0, 34]), [1, 2, 128, 60]);
}
