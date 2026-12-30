use sightparcel_core::*;

#[test]
fn counters_are_checked_as_one_transaction() {
    let cap = Work::LIMIT;
    let mut used = Work::default();
    used.charge(cap.pixels, cap.pairs, cap).unwrap();
    assert_eq!(used, cap);
    for (pixels, pairs) in [(1, 0), (0, 1), (u64::MAX, 0)] {
        assert_eq!(used.charge(pixels, pairs, cap), Err(Error::BudgetExceeded));
        assert_eq!(used, cap);
    }
    let mut used = Work::default();
    assert_eq!(
        used.charge(1, 1, Work { samples: 15, ..cap }),
        Err(Error::BudgetExceeded)
    );
    assert_eq!(used, Work::default());
}

fn fill(n: u32) -> Annotation {
    Annotation {
        id: format!("rect{n}"),
        order: n,
        visible: true,
        stroke_width_16: 16,
        color: [1, 2, 3, 128],
        cap: Cap::Round,
        join: Join::Round,
        fill: Some([10, 30, 90, 127]),
        geometry: AnnotationGeometry::Rect(SubPixelRect {
            x_16: 0,
            y_16: 0,
            width_16: 3840 * 16,
            height_16: 2160 * 16,
        }),
    }
}
#[test]
fn uhd_stack_rejected_in_preflight_without_expanding_fragments() {
    let items: Vec<_> = (0..4096).map(fill).collect();
    let r = Rect::new(0, 0, 3840, 2160).unwrap();
    let c = Cancellation::default();
    let start = std::time::Instant::now();
    assert_eq!(
        estimate_work(r, r, &items, &c, Default::default()),
        Err(Error::BudgetExceeded)
    );
    eprintln!(
        "rejected 4096 filled UHD rectangles in {:?}",
        start.elapsed()
    );
    let crop = Rect::new(2, 2, 3, 4).unwrap();
    assert_eq!(
        estimate_work(r, crop, &items, &c, Default::default()).unwrap(),
        Work {
            pixels: 12 * 4096,
            pairs: 4096,
            samples: 192 * 4096
        }
    );
    let expired = RenderOptions {
        deadline: Some(std::time::Instant::now()),
        ..Default::default()
    };
    assert_eq!(
        estimate_work(r, r, &items, &c, expired),
        Err(Error::Cancelled)
    );
}

#[test]
fn budget_cancellation_and_copy_out_release_scratch() {
    let b = Budget::default();
    let r = Rect::new(0, 0, 3840, 2160).unwrap();
    let c = Cancellation::default();
    let bytes = r.rgba_len().unwrap();
    let src = Pixels::from_rgba(&b, r, 3840 * 4, &vec![0; bytes], &c).unwrap();
    let task = std::thread::scope(|scope| {
        let task = scope.spawn(|| render(&src, r, &[fill(0)], &c, Default::default()));
        while b.used() < 2 * bytes && !task.is_finished() {
            std::thread::yield_now();
        }
        assert!(c.cancel());
        task.join().unwrap()
    });
    assert_eq!(task.unwrap_err(), Error::Cancelled);
    assert_eq!(b.used(), bytes);
    drop(src);
    assert_eq!(b.used(), 0);
    let tiny = Budget::new(8).unwrap();
    let c = Cancellation::default();
    let r = Rect::new(0, 0, 1, 1).unwrap();
    let src = Pixels::from_rgba(&tiny, r, 4, &[0; 4], &c).unwrap();
    let mut item = fill(0);
    item.geometry = AnnotationGeometry::Rect(SubPixelRect {
        x_16: 0,
        y_16: 0,
        width_16: 16,
        height_16: 16,
    });
    assert_eq!(
        render(&src, r, &[item], &c, Default::default()).unwrap_err(),
        Error::BudgetExceeded
    );
    assert_eq!(tiny.used(), 4);
}

#[test]
fn one_operation_charges_the_sum_of_all_tiles_and_layers() {
    let c = Cancellation::default();
    let src = Rect::new(0, 0, 3840, 2160).unwrap();
    let crop = Rect::new(10, 10, 9, 9).unwrap();
    let items = [fill(0), fill(1)];
    let opt = RenderOptions {
        tile_side: 4,
        ..Default::default()
    };
    let cost = estimate_work(src, crop, &items, &c, opt).unwrap();
    assert_eq!(
        cost,
        Work {
            pixels: 162,
            pairs: 18,
            samples: 2592
        }
    );
    assert_eq!(
        estimate_work(src, crop, &items, &c, RenderOptions { limit: cost, ..opt }).unwrap(),
        cost
    );
    for limit in [
        Work {
            pixels: 161,
            ..cost
        },
        Work { pairs: 17, ..cost },
        Work {
            samples: 2591,
            ..cost
        },
    ] {
        assert_eq!(
            estimate_work(src, crop, &items, &c, RenderOptions { limit, ..opt }),
            Err(Error::BudgetExceeded)
        );
    }
}
