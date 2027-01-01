#![forbid(unsafe_code)]

use sightparcel_core::{
    publish_segments_with, Budget, Cancellation, Delivery, Error, FeedOutcome, StitchConfig,
    StitchError, Stitcher,
};
use std::time::{Duration, Instant};

fn make_document(width: usize, height: usize) -> Vec<u8> {
    let mut buf = vec![0u8; width * height * 4];
    for y in 0..height {
        let band = y / 24;
        for x in 0..width {
            let i = (y * width + x) * 4;
            let rule = x % 32 == 0 || y % 24 == 0;
            let marker = ((y * 17 + x * 3 + band * 53) & 0xFF) as u8;
            let accent = (((y * 7) ^ (x * 11)) & 0xFF) as u8;
            let blue = ((band * 37 + (y % 24) * 9) & 0xFF) as u8;
            if rule {
                buf[i..i + 4].copy_from_slice(&[240, 240, 240, 255]);
            } else {
                buf[i..i + 4].copy_from_slice(&[marker, accent, blue, 255]);
            }
        }
    }
    buf
}

fn slice_viewport(
    doc: &[u8],
    width: usize,
    offset_y: usize,
    view_h: usize,
    sticky_top: Option<&[u8]>,
    sticky_bottom: Option<&[u8]>,
    scrollbar_y: Option<usize>,
) -> Vec<u8> {
    let row = width * 4;
    let mut frame = doc[offset_y * row..(offset_y + view_h) * row].to_vec();
    if let Some(top) = sticky_top {
        frame[..top.len()].copy_from_slice(top);
    }
    if let Some(bot) = sticky_bottom {
        let start = frame.len() - bot.len();
        frame[start..].copy_from_slice(bot);
    }
    if let Some(thumb_y) = scrollbar_y {
        // Draw an independent moving thumb inside the rightmost 8 px margin.
        let thumb_lo = thumb_y.min(view_h.saturating_sub(12));
        let thumb_hi = (thumb_lo + 12).min(view_h);
        for y in thumb_lo..thumb_hi {
            for x in (width - 8)..width {
                let i = (y * width + x) * 4;
                frame[i..i + 4].copy_from_slice(&[120, 120, 120, 255]);
            }
        }
    }
    frame
}

#[test]
fn normal_downward_scroll_stitches_pixel_exact() {
    let budget = Budget::default();
    let cancel = Cancellation::default();
    let (w, view_h, doc_h) = (160usize, 120usize, 400usize);
    let doc = make_document(w, doc_h);
    let cfg = StitchConfig::for_viewport(w as u32, view_h as u32).unwrap();
    let mut st = Stitcher::new(budget.clone(), w as u32, view_h as u32, cfg).unwrap();

    let offsets = [0usize, 40, 40, 95, 160, 220, 280];
    for (idx, &off) in offsets.iter().enumerate() {
        let frame = slice_viewport(&doc, w, off, view_h, None, None, None);
        let outcome = st.feed_rgba(w * 4, &frame, &cancel).unwrap();
        match idx {
            0 => assert_eq!(outcome, FeedOutcome::Started { height: 120 }),
            2 => assert_eq!(outcome, FeedOutcome::Unchanged { height: 160 }),
            _ => match outcome {
                FeedOutcome::Appended {
                    delta_rows,
                    height,
                    confidence_bp,
                    ..
                } => {
                    assert_eq!(delta_rows, (off - offsets[idx - 1]) as u32);
                    assert_eq!(height, (off + view_h) as u32);
                    assert_eq!(confidence_bp, 10_000);
                }
                other => panic!("unexpected outcome: {other:?}"),
            },
        }
    }

    let segments = st.finish(&cancel).unwrap();
    assert_eq!(segments.len(), 1);
    let seg = &segments[0];
    assert_eq!(seg.frames_merged, 6);
    assert_eq!(seg.pixels.bounds().width(), w as u32);
    assert_eq!(seg.pixels.bounds().height(), doc_h as u32);
    assert_eq!(seg.pixels.bytes(), doc.as_slice());
    drop(segments);
    assert_eq!(budget.used(), 0);
}

#[test]
fn sticky_header_footer_and_moving_scrollbar_stitch_without_ghosts() {
    let budget = Budget::default();
    let cancel = Cancellation::default();
    let (w, view_h, doc_h) = (192usize, 140usize, 320usize);
    let (top_h, bot_h) = (18usize, 16usize);
    let doc = make_document(w, doc_h);
    let header = vec![30u8; top_h * w * 4];
    let footer = vec![210u8; bot_h * w * 4];
    let cfg = StitchConfig::for_viewport(w as u32, view_h as u32).unwrap();
    let mut st = Stitcher::new(budget.clone(), w as u32, view_h as u32, cfg).unwrap();

    for (i, &off) in [0usize, 45, 90, 140, 180].iter().enumerate() {
        let frame = slice_viewport(
            &doc,
            w,
            off,
            view_h,
            Some(&header),
            Some(&footer),
            Some(22 + i * 18),
        );
        let outcome = st.feed_rgba(w * 4, &frame, &cancel).unwrap();
        if i > 0 {
            match outcome {
                FeedOutcome::Appended {
                    sticky_top_px,
                    sticky_bottom_px,
                    ..
                } => {
                    assert_eq!(sticky_top_px, top_h as u32);
                    assert_eq!(sticky_bottom_px, bot_h as u32);
                }
                other => panic!("expected Appended, got {other:?}"),
            }
        }
    }

    let segments = st.finish(&cancel).unwrap();
    assert_eq!(segments.len(), 1);
    let seg = &segments[0];
    assert_eq!(seg.pixels.bounds().height(), doc_h as u32);
    assert_eq!(seg.sticky_top_px, top_h as u32);
    assert_eq!(seg.sticky_bottom_px, bot_h as u32);

    // Check interior body pixels (excluding rightmost 8-px scrollbar margin) match ground truth.
    let row = w * 4;
    let body_lo = top_h;
    let body_hi = doc_h - bot_h;
    for y in body_lo..body_hi {
        let got = &seg.pixels.bytes()[y * row..y * row + (w - 8) * 4];
        let exp = &doc[y * row..y * row + (w - 8) * 4];
        assert_eq!(got, exp, "body mismatch at row {y}");
    }
    // Single sticky header at top and single sticky footer at bottom.
    for y in 0..top_h {
        assert_eq!(
            &seg.pixels.bytes()[y * row..y * row + (w - 8) * 4],
            &header[y * row..y * row + (w - 8) * 4]
        );
    }
    for y in (doc_h - bot_h)..doc_h {
        let fy = y - (doc_h - bot_h);
        assert_eq!(
            &seg.pixels.bytes()[y * row..y * row + (w - 8) * 4],
            &footer[fy * row..fy * row + (w - 8) * 4]
        );
    }
    drop(segments);
    assert_eq!(budget.used(), 0);
}

#[test]
fn periodic_repeated_rows_reject_ambiguity_and_accept_unique_break() {
    let budget = Budget::default();
    let cancel = Cancellation::default();
    let (w, view_h, total_h) = (128usize, 128usize, 800usize);
    // Reproduces tests/fixtures/generate.py `repeated-rows`: period 64 with unique break at y = 509.
    let mut doc = vec![0u8; w * total_h * 4];
    for y in 0..total_h {
        let key = if y % 509 == 0 { y } else { y % 64 };
        let px = [(key >> 8) as u8, (key % 256) as u8, 221, 255];
        for x in 0..w {
            let i = (y * w + x) * 4;
            doc[i..i + 4].copy_from_slice(&px);
        }
    }

    // Window inside rows [1..169) contains ZERO break rows -> delta = 40 and delta = 104 match identically.
    let cfg = StitchConfig::for_viewport(w as u32, view_h as u32).unwrap();
    let mut ambiguous = Stitcher::new(budget.clone(), w as u32, view_h as u32, cfg).unwrap();
    let f0 = slice_viewport(&doc, w, 1, view_h, None, None, None);
    let f1 = slice_viewport(&doc, w, 41, view_h, None, None, None);
    ambiguous.feed_rgba(w * 4, &f0, &cancel).unwrap();
    assert_eq!(
        ambiguous.feed_rgba(w * 4, &f1, &cancel),
        Err(StitchError::AmbiguousOverlap)
    );
    // Faulted stitcher must refuse to publish incomplete output as a success.
    assert_eq!(
        ambiguous.finish(&cancel).unwrap_err(),
        StitchError::AmbiguousOverlap
    );

    // Window straddling y = 509 (`[450..578)` -> `[470..598)`) hits row 509 on every in-range alias
    // (`-44` and `+84`), leaving delta = 20 as the sole unique pixel-verified overlap.
    let mut disambiguated = Stitcher::new(budget.clone(), w as u32, view_h as u32, cfg).unwrap();
    let g0 = slice_viewport(&doc, w, 450, view_h, None, None, None);
    let g1 = slice_viewport(&doc, w, 470, view_h, None, None, None);
    disambiguated.feed_rgba(w * 4, &g0, &cancel).unwrap();
    let outcome = disambiguated.feed_rgba(w * 4, &g1, &cancel).unwrap();
    assert!(matches!(
        outcome,
        FeedOutcome::Appended {
            delta_rows: 20,
            height: 148,
            ..
        }
    ));
    let segs = disambiguated.finish(&cancel).unwrap();
    assert_eq!(
        segs[0].pixels.bytes(),
        &doc[450 * w * 4..(450 + 148) * w * 4]
    );
    drop(segs);
    assert_eq!(budget.used(), 0);
}

#[test]
fn reverse_scroll_large_jump_flat_and_animation_are_rejected() {
    let budget = Budget::default();
    let cancel = Cancellation::default();
    let (w, view_h) = (128usize, 100usize);
    let doc = make_document(w, 360);
    let cfg = StitchConfig::for_viewport(w as u32, view_h as u32).unwrap();

    // Reverse / upward scroll.
    let mut rev = Stitcher::new(budget.clone(), w as u32, view_h as u32, cfg).unwrap();
    rev.feed_rgba(
        w * 4,
        &slice_viewport(&doc, w, 80, view_h, None, None, None),
        &cancel,
    )
    .unwrap();
    assert_eq!(
        rev.feed_rgba(
            w * 4,
            &slice_viewport(&doc, w, 50, view_h, None, None, None),
            &cancel
        ),
        Err(StitchError::ReverseDirection)
    );
    assert_eq!(
        rev.finish(&cancel).unwrap_err(),
        StitchError::ReverseDirection
    );

    // Large jump with zero overlap.
    let mut jump = Stitcher::new(budget.clone(), w as u32, view_h as u32, cfg).unwrap();
    jump.feed_rgba(
        w * 4,
        &slice_viewport(&doc, w, 0, view_h, None, None, None),
        &cancel,
    )
    .unwrap();
    assert_eq!(
        jump.feed_rgba(
            w * 4,
            &slice_viewport(&doc, w, 180, view_h, None, None, None),
            &cancel
        ),
        Err(StitchError::NoOverlap)
    );

    // Flat solid page lacks structure to prove an offset.
    let mut flat = Stitcher::new(budget.clone(), w as u32, view_h as u32, cfg).unwrap();
    let blank_a = vec![200u8; w * view_h * 4];
    let mut blank_b = blank_a.clone();
    // Perturb only the bottom 2 rows so it isn't classified as unchanged, while overlap stays flat.
    for px in blank_b[(view_h - 2) * w * 4..].as_chunks_mut::<4>().0 {
        px.copy_from_slice(&[10, 20, 30, 255]);
    }
    flat.feed_rgba(w * 4, &blank_a, &cancel).unwrap();
    assert!(matches!(
        flat.feed_rgba(w * 4, &blank_b, &cancel),
        Err(StitchError::InsufficientStructure | StitchError::NoOverlap)
    ));

    // Mid-overlap animated corruption (12-row banner changed inside overlap).
    let mut anim = Stitcher::new(budget.clone(), w as u32, view_h as u32, cfg).unwrap();
    anim.feed_rgba(
        w * 4,
        &slice_viewport(&doc, w, 0, view_h, None, None, None),
        &cancel,
    )
    .unwrap();
    let mut mutated = slice_viewport(&doc, w, 30, view_h, None, None, None);
    for y in 20..32 {
        for x in 16..112 {
            let i = (y * w + x) * 4;
            mutated[i..i + 4].copy_from_slice(&[255, 0, 255, 255]);
        }
    }
    assert!(matches!(
        anim.feed_rgba(w * 4, &mutated, &cancel),
        Err(StitchError::LowConfidence { .. } | StitchError::NoOverlap)
    ));
    drop(jump);
    drop(flat);
    drop(anim);
    assert_eq!(budget.used(), 0);
}

#[test]
fn segmentation_and_per_segment_commit_cancel_accounting() {
    let budget = Budget::default();
    let cancel = Cancellation::default();
    let (w, view_h, doc_h) = (128usize, 100usize, 320usize);
    let doc = make_document(w, doc_h);
    let mut cfg = StitchConfig::for_viewport(w as u32, view_h as u32).unwrap();
    cfg.max_segment_rows = 160; // Force split when segment would exceed 160 rows.

    let mut st = Stitcher::new(budget.clone(), w as u32, view_h as u32, cfg).unwrap();
    st.feed_rgba(
        w * 4,
        &slice_viewport(&doc, w, 0, view_h, None, None, None),
        &cancel,
    )
    .unwrap();
    st.feed_rgba(
        w * 4,
        &slice_viewport(&doc, w, 50, view_h, None, None, None),
        &cancel,
    )
    .unwrap();
    // Next step would reach 190 > 160 -> splits segment 0 (150 rows) and starts segment 1 at offset 90.
    let split = st
        .feed_rgba(
            w * 4,
            &slice_viewport(&doc, w, 90, view_h, None, None, None),
            &cancel,
        )
        .unwrap();
    assert!(matches!(
        split,
        FeedOutcome::SegmentSplit {
            completed_index: 0,
            completed_height: 150,
            active_height: 100,
            ..
        }
    ));
    st.feed_rgba(
        w * 4,
        &slice_viewport(&doc, w, 130, view_h, None, None, None),
        &cancel,
    )
    .unwrap();

    let segments = st.finish(&cancel).unwrap();
    assert_eq!(segments.len(), 2);
    assert_eq!(segments[0].segment_index, 0);
    assert_eq!(segments[0].pixels.bounds().height(), 150);
    assert_eq!(segments[1].segment_index, 1);
    assert_eq!(segments[1].pixels.bounds().height(), 140);

    // Commit segment 0, then cancel before segment 1's commit point.
    let batch_cancel = Cancellation::default();
    let mut published_indices = Vec::new();
    let summary =
        publish_segments_with::<&'static str>(&segments, &batch_cancel, |seg, session, op| {
            if seg.segment_index == 1 {
                batch_cancel.cancel();
                op.cancellation().cancel();
                return Err("cancelled before commit");
            }
            session
                .commit(op, || {
                    published_indices.push(seg.segment_index);
                    (Delivery::Success, ())
                })
                .unwrap();
            Ok(Delivery::Success)
        })
        .unwrap();

    assert_eq!(published_indices, vec![0]);
    assert_eq!(summary.committed_segments, vec![0]);
    assert_eq!(summary.cancelled_segments, vec![1]);
    drop(segments);
    assert_eq!(budget.used(), 0);
}

#[test]
fn budget_work_deadline_and_cancellation_fail_closed() {
    let cancel = Cancellation::default();
    let (w, view_h) = (128usize, 100usize);
    let doc = make_document(w, 220);

    // Tiny budget rejects stitcher allocation before growing.
    let tiny = Budget::new(w * view_h * 4).unwrap();
    let cfg = StitchConfig::for_viewport(w as u32, view_h as u32).unwrap();
    assert_eq!(
        Stitcher::new(tiny.clone(), w as u32, view_h as u32, cfg)
            .err()
            .unwrap(),
        StitchError::Core(Error::BudgetExceeded)
    );
    assert_eq!(tiny.used(), 0);

    // Work limit exceeded fails closed.
    let budget = Budget::default();
    let mut low_work = cfg;
    low_work.frame_work_limit = 500;
    let mut st = Stitcher::new(budget.clone(), w as u32, view_h as u32, low_work).unwrap();
    assert_eq!(
        st.feed_rgba(
            w * 4,
            &slice_viewport(&doc, w, 0, view_h, None, None, None),
            &cancel
        ),
        Err(StitchError::WorkLimitExceeded)
    );
    drop(st);
    assert_eq!(budget.used(), 0);

    // Expired deadline fails closed.
    let mut expired = cfg;
    expired.deadline = Some(Instant::now() - Duration::from_millis(1));
    let mut st_dead = Stitcher::new(budget.clone(), w as u32, view_h as u32, expired).unwrap();
    assert_eq!(
        st_dead.feed_rgba(
            w * 4,
            &slice_viewport(&doc, w, 0, view_h, None, None, None),
            &cancel
        ),
        Err(StitchError::DeadlineExceeded)
    );
    drop(st_dead);

    // Pre-cancelled token fails immediately.
    let cancelled = Cancellation::default();
    cancelled.cancel();
    let mut st_cancel = Stitcher::new(budget.clone(), w as u32, view_h as u32, cfg).unwrap();
    assert_eq!(
        st_cancel.feed_rgba(
            w * 4,
            &slice_viewport(&doc, w, 0, view_h, None, None, None),
            &cancelled
        ),
        Err(StitchError::Core(Error::Cancelled))
    );
    drop(st_cancel);
    assert_eq!(budget.used(), 0);
}

#[test]
fn retina_compositor_jitter_wide_scrollbar_and_scroll_shadow_stitch_cleanly() {
    let budget = Budget::default();
    let cancel = Cancellation::default();
    let (w, view_h, doc_h) = (320usize, 240usize, 480usize);
    let top_h = 28usize;
    let doc = make_document(w, doc_h);
    let header = vec![34u8; top_h * w * 4];
    let cfg = StitchConfig::for_viewport(w as u32, view_h as u32).unwrap();
    let mut st = Stitcher::new(budget.clone(), w as u32, view_h as u32, cfg).unwrap();

    // Frame 0: initial frame with sticky header.
    let f0 = slice_viewport(&doc, w, 0, view_h, Some(&header), None, None);
    assert_eq!(
        st.feed_rgba(w * 4, &f0, &cancel).unwrap(),
        FeedOutcome::Started { height: 240 }
    );

    // Frame 1: stationary frame with ±5 GPU dithering + 40px (w/8) overlay scrollbar -> Unchanged.
    let mut f1 = f0.clone();
    for y in 0..view_h {
        // 40px wide outer right scrollbar strip (w / 8 = 40px).
        for x in (w - 40)..w {
            let i = (y * w + x) * 4;
            f1[i..i + 4].copy_from_slice(&[90, 95, 100, 255]);
        }
        // Isolated ±5 compositor jitter inside interior.
        let j = (y * w + 60) * 4;
        f1[j] = f1[j].saturating_add(5);
    }
    assert_eq!(
        st.feed_rgba(w * 4, &f1, &cancel).unwrap(),
        FeedOutcome::Unchanged { height: 240 }
    );

    // Frame 2: scrolled down by 80 rows, with ±5 sticky-header glyph jitter, 40px scrollbar,
    // and a 4px top scroll-edge shadow directly below the sticky header.
    let mut f2 = slice_viewport(&doc, w, 80, view_h, Some(&header), None, None);
    for y in 6..14 {
        let j = (y * w + 80) * 4;
        f2[j] = f2[j].saturating_add(5);
    }
    for y in top_h..(top_h + 4) {
        for x in 0..w {
            let i = (y * w + x) * 4;
            f2[i] = f2[i].saturating_sub(28);
            f2[i + 1] = f2[i + 1].saturating_sub(28);
            f2[i + 2] = f2[i + 2].saturating_sub(28);
        }
    }
    for y in 40..140 {
        for x in (w - 40)..w {
            let i = (y * w + x) * 4;
            f2[i..i + 4].copy_from_slice(&[130, 130, 135, 255]);
        }
    }
    let out = st.feed_rgba(w * 4, &f2, &cancel).unwrap();
    assert!(matches!(
        out,
        FeedOutcome::Appended {
            delta_rows: 80,
            height: 320,
            sticky_top_px: 28,
            ..
        }
    ));

    let segs = st.finish(&cancel).unwrap();
    assert_eq!(segs.len(), 1);
    assert_eq!(segs[0].pixels.bounds().height(), 320);
    drop(segs);
    assert_eq!(budget.used(), 0);
}

#[test]
fn overflow_after_first_frame_disables_publication() {
    let budget = Budget::default();
    let cancel = Cancellation::default();
    let mut st = Stitcher::new(
        budget.clone(),
        64,
        64,
        StitchConfig::for_viewport(64, 64).unwrap(),
    )
    .unwrap();
    let doc = make_document(64, 64);
    st.feed_rgba(256, &doc, &cancel).unwrap();
    assert_eq!(
        st.feed_rgba(usize::MAX, &doc, &cancel),
        Err(StitchError::Core(Error::Overflow))
    );
    assert_eq!(
        st.finish(&cancel).unwrap_err(),
        StitchError::Core(Error::Overflow)
    );
    assert_eq!(budget.used(), 0);
}

#[test]
#[ignore = "opt-in 32 MiPixel release benchmark, approximately 300 MiB peak"]
fn full_canvas_rollover() {
    const W: usize = 2048;
    const H: usize = 1024;
    let cancel = Cancellation::default();
    let budget = Budget::default();
    let config = StitchConfig::for_viewport(W as u32, H as u32).unwrap();
    assert_eq!(config.max_segment_rows, 16384);
    let mut st = Stitcher::new(budget.clone(), W as u32, H as u32, config).unwrap();
    let input_lease = budget.reserve(W * H * 4).unwrap();
    let mut view = vec![0u8; W * H * 4];
    let color = |y: usize| [(y * 73) as u8, (y >> 8) as u8, (y * 127 / 31) as u8, 255];
    let mut times = vec![];
    for i in 0..=21 {
        for (row, dst) in view.as_chunks_mut::<{ W * 4 }>().0.iter_mut().enumerate() {
            dst.as_chunks_mut::<4>().0.fill(color(i * 768 + row));
        }
        let start = Instant::now();
        let step = st.feed_rgba(W * 4, &view, &cancel).unwrap();
        times.push(start.elapsed().as_micros());
        assert_eq!(matches!(step, FeedOutcome::SegmentSplit { .. }), i == 21);
    }
    drop(view);
    drop(input_lease);
    let segments = st.finish(&cancel).unwrap();
    assert_eq!(segments.len(), 2);
    assert_eq!(segments[0].pixels.bounds().height(), 16384);
    assert_eq!(segments[1].pixels.bounds().height(), H as u32);
    for (seg, origin) in segments.iter().zip([0, 21 * 768]) {
        for (y, row) in seg
            .pixels
            .bytes()
            .as_chunks::<{ W * 4 }>()
            .0
            .iter()
            .enumerate()
        {
            let expected = color(origin + y);
            assert!(row.as_chunks::<4>().0.iter().all(|px| *px == expected));
        }
    }
    drop(segments);
    assert_eq!(budget.used(), 0);
    println!(
        "feed_us={times:?} peak_bytes={} final_bytes={}",
        budget.peak(),
        budget.used()
    );
}
