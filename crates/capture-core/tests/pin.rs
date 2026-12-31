#![forbid(unsafe_code)]

use sightparcel_core::{
    Annotation, AnnotationGeometry, Budget, Cancellation, Cap, Editor, Error, Join, Outcome, Phase,
    PinBoard, PinQuota, PinView, Pixels, Rect, RenderOptions, Reservation, Session, SubPixelPoint,
    SubPixelRect, CPU_LIMIT, MAX_OPACITY, MAX_PINS, MAX_VIEW_SIDE, MIN_OPACITY, MIN_ZOOM_BP,
    PIN_LIMIT, ZOOM_ONE,
};
use std::sync::{Arc, Weak};

fn synthetic_rgba(width: u32, height: u32, seed: u8) -> Vec<u8> {
    let mut bytes = Vec::with_capacity(width as usize * height as usize * 4);
    for y in 0..height {
        for x in 0..width {
            let r = seed.wrapping_add((x & 0xff) as u8);
            let g = seed.wrapping_mul(3).wrapping_add((y & 0xff) as u8);
            let b = ((x ^ y) & 0xff) as u8;
            bytes.extend_from_slice(&[r, g, b, 255]);
        }
    }
    bytes
}

fn pin_selection(
    board: &mut PinBoard,
    session: &mut Session,
    frame: Pixels,
    selection: Rect,
    initial_fit_bp: Option<u32>,
) -> sightparcel_core::PinId {
    let cap = session.acquire().unwrap();
    session.acquired(&cap).unwrap();
    let op = session.prepare(&cap).unwrap();
    let prepared = board
        .prepare_selection(session, &op, frame, selection, initial_fit_bp)
        .unwrap();
    board.commit(session, prepared).unwrap()
}

fn make_rect_annotation(id: &str, origin: (i64, i64), color: [u8; 4], visible: bool) -> Annotation {
    Annotation {
        id: id.into(),
        order: 0,
        visible,
        stroke_width_16: 16,
        color,
        cap: Cap::Round,
        join: Join::Round,
        fill: Some(color),
        geometry: AnnotationGeometry::Rect(SubPixelRect {
            x_16: origin.0 * 16,
            y_16: origin.1 * 16,
            width_16: 64,
            height_16: 64,
        }),
    }
}

fn make_line_annotation(id: &str, start: (i64, i64), end: (i64, i64), visible: bool) -> Annotation {
    Annotation {
        id: id.into(),
        order: 0,
        visible,
        stroke_width_16: 32,
        color: [0, 200, 80, 255],
        cap: Cap::Round,
        join: Join::Round,
        fill: None,
        geometry: AnnotationGeometry::Line {
            start: SubPixelPoint {
                x_16: start.0 * 16,
                y_16: start.1 * 16,
            },
            end: SubPixelPoint {
                x_16: end.0 * 16,
                y_16: end.1 * 16,
            },
        },
    }
}

#[test]
fn shared_source_views_keep_independent_zoom_pan_opacity_visibility_and_zero_clones() {
    let budget = Budget::default();
    let mut board = PinBoard::new(budget.clone());
    let mut session = Session::default();
    let cancel = Cancellation::default();

    let frame_bounds = Rect::new(-160, -80, 128, 96).unwrap();
    let selection = Rect::new(-120, -40, 64, 48).unwrap();
    let frame_bytes = synthetic_rgba(128, 96, 17);
    let frame = Pixels::from_rgba(&budget, frame_bounds, 128 * 4, &frame_bytes, &cancel).unwrap();

    // prepare_selection crops the compact 64x48 region (1 copy) and drops the outer 128x96 frame.
    let pin_a = pin_selection(&mut board, &mut session, frame, selection, None);
    let expected_bytes = selection.rgba_len().unwrap();
    assert_eq!(board.len(), 1);
    assert_eq!(board.unique_source_count(), 1);
    assert_eq!(board.pixel_buffer_count(), 1);
    assert_eq!(board.total_pixel_copies(), 1);
    assert_eq!(board.pinned_bytes(), expected_bytes);
    assert_eq!(budget.used(), expected_bytes);

    let pin_b = board.duplicate(pin_a).unwrap();
    let pin_c = board.duplicate(pin_a).unwrap();
    assert_eq!(board.len(), 3);
    assert_eq!(board.unique_source_count(), 1);
    assert_eq!(board.pixel_buffer_count(), 1);
    assert_eq!(
        board.source_pin_count(board.get(pin_a).unwrap().source_handle().id()),
        3
    );
    assert_eq!(board.pinned_bytes(), expected_bytes);
    assert_eq!(budget.used(), expected_bytes);
    assert_eq!(board.total_pixel_copies(), 1);

    // Independent view operations on pin_a, pin_b, pin_c perform zero pixel clones.
    board.move_to(pin_a, 400, 220).unwrap();
    board.set_zoom_bp(pin_a, 20_000).unwrap(); // 2.0x -> 128x96 scaled
    board.set_viewport(pin_a, 64, 48).unwrap();
    board.pan_by(pin_a, 20, 10).unwrap();
    board.set_opacity(pin_a, 180).unwrap();

    board.hide(pin_b).unwrap();
    board.resize_to_fit(pin_b, 32, 24).unwrap();
    assert_eq!(board.set_opacity(pin_b, 0), Err(Error::OutOfBounds));
    assert_eq!(
        board.set_opacity(pin_b, MIN_OPACITY - 1),
        Err(Error::OutOfBounds)
    );
    board.set_opacity(pin_b, MIN_OPACITY).unwrap();

    for step in [1, 1, -1, -1, -1, 1, 5, -5] {
        board.step_zoom(pin_c, step).unwrap();
    }
    // Verify 1:1 crossing snap on discrete step vs continuous set_zoom_bp non-snap.
    board.set_zoom_bp(pin_c, 9_500).unwrap();
    assert_eq!(board.get(pin_c).unwrap().view().zoom_bp(), 9_500);
    board.step_zoom(pin_c, 1).unwrap();
    assert_eq!(board.get(pin_c).unwrap().view().zoom_bp(), ZOOM_ONE);
    board.set_zoom_bp(pin_c, 9_900).unwrap();
    assert_eq!(board.get(pin_c).unwrap().view().zoom_bp(), 9_900);

    // Verify 0 pixel copies across all view mutations.
    assert_eq!(board.total_pixel_copies(), 1);
    assert_eq!(board.pinned_bytes(), expected_bytes);
    assert_eq!(budget.used(), expected_bytes);

    // Verify source coordinates remain untouched while views are independent.
    let va = board.get(pin_a).unwrap();
    let vb = board.get(pin_b).unwrap();
    let vc = board.get(pin_c).unwrap();
    assert_eq!(va.crop(), selection);
    assert_eq!(vb.crop(), selection);
    assert_eq!(vc.crop(), selection);
    assert_eq!(va.source().bounds(), selection);
    assert_eq!(va.view().origin(), (400, 220));
    assert_eq!(vb.view().origin(), (-120, -40));
    assert_eq!(va.view().opacity(), 180);
    assert_eq!(vb.view().opacity(), MIN_OPACITY);
    assert_eq!(vc.view().opacity(), MAX_OPACITY);
    assert!(va.view().visible());
    assert!(!vb.view().visible());
    assert!(vc.view().visible());
    // At 2.0x with pan (20, 10), viewport pixel (0, 0) maps to source (-120 + 10, -40 + 5).
    assert_eq!(va.view().view_to_source(selection, 0, 0), Ok((-110, -35)));
    assert_eq!(
        va.view().view_to_source(selection, 64, 0),
        Err(Error::OutOfBounds)
    );

    // Verify initial_fit below 5% floor (e.g. 936 / 24_000 = 390 bp) and MAX_VIEW_SIDE cap.
    let wide = Rect::new(0, 0, 24_000, 100).unwrap();
    let mut wide_view = PinView::new(wide, Some(390)).unwrap();
    assert_eq!(wide_view.zoom_bp(), 390);
    assert_eq!(wide_view.viewport().0, 936);
    wide_view.step_zoom((24_000, 100), -1);
    assert_eq!(wide_view.zoom_bp(), 390);
    wide_view.step_zoom((24_000, 100), 1);
    assert!(wide_view.zoom_bp() > 390 && wide_view.zoom_bp() < MIN_ZOOM_BP);
    wide_view.step_zoom((24_000, 100), -1);
    assert_eq!(wide_view.zoom_bp(), 390);
    assert_eq!(wide_view.scaled_size((24_000, 100)).0, 936);
    wide_view.step_zoom((24_000, 100), 40);
    assert!(wide_view.scaled_size((24_000, 100)).0 <= MAX_VIEW_SIDE);

    // Closing one sibling preserves the remaining views and shared allocation.
    let expected_px = va.display_pixels().bytes().to_vec();
    board.close(pin_a).unwrap();
    assert_eq!(board.close(pin_a), Err(Error::Stale));
    assert_eq!(board.len(), 2);
    assert_eq!(board.unique_source_count(), 1);
    assert_eq!(board.pinned_bytes(), expected_bytes);
    assert_eq!(
        board.get(pin_b).unwrap().display_pixels().bytes(),
        expected_px
    );
    board.show(pin_b).unwrap();
    assert!(board.get(pin_b).unwrap().view().visible());

    // Closing the final views releases both pin sub-budget and global Budget with no recall history.
    board.close(pin_b).unwrap();
    board.close(pin_c).unwrap();
    assert!(board.is_empty());
    assert_eq!(board.unique_source_count(), 0);
    assert_eq!(board.pinned_bytes(), 0);
    assert_eq!(budget.used(), 0);
}

#[test]
fn twelve_simulated_4k_frames_release_full_frames_while_cropped_256_pins_stay_open() {
    struct SimulatedNativeFrame {
        _provider: Arc<()>,
        _gpu_or_cpu_lease: Reservation,
        bounds: Rect,
    }

    let budget = Budget::default();
    let mut board = PinBoard::new(budget.clone());
    let mut session = Session::default();
    let four_k = Rect::new(0, 0, 3840, 2160).unwrap();
    let four_k_bytes = four_k.rgba_len().unwrap(); // 33,177,600 bytes (~31.64 MiB)
    let tile_bytes = Rect::new(0, 0, 256, 256).unwrap().rgba_len().unwrap(); // 262,144 bytes

    let mut frame_watchers: Vec<Weak<()>> = Vec::with_capacity(MAX_PINS);
    let mut pin_ids = Vec::with_capacity(MAX_PINS);

    for i in 0..MAX_PINS {
        let cap = session.acquire().unwrap();
        let provider = Arc::new(());
        frame_watchers.push(Arc::downgrade(&provider));
        let simulated_frame = SimulatedNativeFrame {
            _provider: provider,
            _gpu_or_cpu_lease: budget.reserve(four_k_bytes).unwrap(),
            bounds: four_k,
        };
        assert_eq!(simulated_frame.bounds, four_k);
        session.acquired(&cap).unwrap();
        let op = session.prepare(&cap).unwrap();

        // Copy only the 256x256 selection (reserving transient peak alongside the live 4K handle),
        // then drop the simulated 4K native frame BEFORE preparing/committing the pin.
        let sel = Rect::new((i as i64) * 256, 0, 256, 256).unwrap();
        let raw_tile = synthetic_rgba(256, 256, i as u8);
        let compact =
            Pixels::from_rgba(&budget, sel, 256 * 4, &raw_tile, op.cancellation()).unwrap();
        drop(simulated_frame);

        let prepared = board
            .prepare_selection(&mut session, &op, compact, sel, None)
            .unwrap();
        let id = board.commit(&mut session, prepared).unwrap();
        pin_ids.push(id);
    }

    // All 12 pins remain open simultaneously while every single 4K frame handle is already released.
    assert_eq!(board.len(), MAX_PINS);
    assert_eq!(board.unique_source_count(), MAX_PINS);
    assert_eq!(board.pixel_buffer_count(), MAX_PINS);
    assert_eq!(board.total_pixel_copies(), 0); // compact selections moved directly with zero recopy
    for watcher in &frame_watchers {
        assert!(
            watcher.upgrade().is_none(),
            "full 4K frame must be released"
        );
    }
    assert_eq!(board.pinned_bytes(), MAX_PINS * tile_bytes); // exactly 3 MiB
    assert_eq!(budget.used(), MAX_PINS * tile_bytes);
    // Peak stayed bounded to 1 full 4K frame + existing small selections + 1 selection staging copy.
    assert!(budget.peak() < four_k_bytes + (MAX_PINS + 2) * tile_bytes);

    // A 13th pin is rejected without silently evicting any of the 12 existing pins.
    let cap13 = session.acquire().unwrap();
    session.acquired(&cap13).unwrap();
    let op13 = session.prepare(&cap13).unwrap();
    let sel13 = Rect::new(0, 256, 256, 256).unwrap();
    let tile13 = Pixels::from_rgba(
        &budget,
        sel13,
        256 * 4,
        &synthetic_rgba(256, 256, 99),
        op13.cancellation(),
    )
    .unwrap();
    assert_eq!(
        board
            .prepare_selection(&mut session, &op13, tile13, sel13, None)
            .unwrap_err(),
        Error::BudgetExceeded
    );
    assert_eq!(session.phase(), Phase::Finished(Outcome::PreparationFailed));
    assert_eq!(board.len(), MAX_PINS);
    for id in &pin_ids {
        assert!(board.get(*id).is_some());
    }

    // Drop/clear releases everything with zero residual usage.
    board.clear();
    assert!(board.is_empty());
    assert_eq!(board.pinned_bytes(), 0);
    assert_eq!(budget.used(), 0);
}

#[test]
fn six_4k_sub_budget_rejects_seventh_preserves_capture_headroom_and_recovers_after_close() {
    // Part A: Exact unscaled 4K UHD (3840x2160) quota math on 384 MiB / 192 MiB ledgers
    // without unconditionally allocating 200+ MiB of heap vectors.
    let global = Budget::default();
    assert_eq!(global.limit(), CPU_LIMIT);
    let quota = PinQuota::new(global.clone());
    assert_eq!(quota.max_pins(), MAX_PINS);
    assert_eq!(quota.byte_limit(), PIN_LIMIT);

    let four_k = Rect::new(0, 0, 3840, 2160).unwrap();
    let one_4k = four_k.rgba_len().unwrap(); // 33,177,600 bytes
    assert_eq!(one_4k, 33_177_600);
    assert!(6 * one_4k <= PIN_LIMIT);
    assert!(7 * one_4k > PIN_LIMIT);

    let mut canvases: Vec<_> = (0..6)
        .map(|_| quota.reserve_canvas(four_k).unwrap())
        .collect();
    assert_eq!(quota.active_pins(), 6);
    assert_eq!(quota.used_bytes(), 6 * one_4k);
    assert_eq!(global.used(), 6 * one_4k);

    // 7th independent 4K source exceeds 192 MiB pin sub-budget even though 384 MiB has headroom.
    assert_eq!(
        quota.reserve_canvas(four_k).unwrap_err(),
        Error::BudgetExceeded
    );
    assert_eq!(quota.active_pins(), 6);
    assert_eq!(quota.used_bytes(), 6 * one_4k);

    // A 7th view sharing an existing 4K source counts its allocation once and succeeds.
    let shared_view = quota.share_canvas(&canvases[0]).unwrap();
    assert_eq!(shared_view.shared_views(), 2);
    assert_eq!(quota.active_pins(), 7);
    assert_eq!(quota.used_bytes(), 6 * one_4k);
    assert_eq!(global.used(), 6 * one_4k);

    // Global 384 MiB budget still has headroom for a fresh 4K capture + 4K copy while 6 pins live.
    {
        let _new_capture_frame = global.reserve(one_4k).unwrap();
        let _new_capture_copy = global.reserve(one_4k).unwrap();
        assert_eq!(global.used(), 8 * one_4k);
        assert!(global.used() <= CPU_LIMIT);
    }
    assert_eq!(global.used(), 6 * one_4k);

    // Closing only the shared view keeps the first 4K allocation alive (7th independent still fails).
    drop(shared_view);
    assert_eq!(canvases[0].shared_views(), 1);
    assert_eq!(quota.active_pins(), 6);
    assert_eq!(quota.used_bytes(), 6 * one_4k);
    assert_eq!(
        quota.reserve_canvas(four_k).unwrap_err(),
        Error::BudgetExceeded
    );

    // Closing the last handle of canvas #0 frees 33,177,600 bytes; pinning a new 4K now succeeds.
    canvases.remove(0);
    assert_eq!(quota.active_pins(), 5);
    assert_eq!(quota.used_bytes(), 5 * one_4k);
    let replacement = quota.reserve_canvas(four_k).unwrap();
    assert_eq!(quota.active_pins(), 6);
    assert_eq!(quota.used_bytes(), 6 * one_4k);

    drop(replacement);
    drop(canvases);
    assert_eq!(quota.active_pins(), 0);
    assert_eq!(quota.used_bytes(), 0);
    assert_eq!(global.used(), 0);

    // Part B: End-to-end PinBoard with real Pixels under a scaled simulated budget
    // (384 KiB global, 192 KiB pin sub-budget, six 90x90 = 32,400-byte selections).
    let sim_budget = Budget::new(384 * 1024).unwrap();
    let mut board = PinBoard::with_limits(sim_budget.clone(), MAX_PINS, 192 * 1024).unwrap();
    let mut session = Session::default();
    let cancel = Cancellation::default();
    let rect = Rect::new(0, 0, 90, 90).unwrap();
    let one_tile = rect.rgba_len().unwrap(); // 32,400 bytes; 6 * 32,400 = 194,400 <= 196,608 < 7 * 32,400

    let mut ids = Vec::new();
    for i in 0..6u8 {
        let raw = synthetic_rgba(90, 90, i);
        let px = Pixels::from_rgba(&sim_budget, rect, 90 * 4, &raw, &cancel).unwrap();
        ids.push(pin_selection(&mut board, &mut session, px, rect, None));
    }
    assert_eq!(board.len(), 6);
    assert_eq!(board.pinned_bytes(), 6 * one_tile);

    // 7th independent pin fails preparation without evicting the existing 6 pins.
    let cap = session.acquire().unwrap();
    session.acquired(&cap).unwrap();
    let raw7 = synthetic_rgba(90, 90, 77);
    let px7 = Pixels::from_rgba(&sim_budget, rect, 90 * 4, &raw7, cap.cancellation()).unwrap();
    let op7 = session.prepare(&cap).unwrap();
    assert_eq!(
        board
            .prepare_selection(&mut session, &op7, px7, rect, None)
            .unwrap_err(),
        Error::BudgetExceeded
    );
    assert_eq!(session.phase(), Phase::Finished(Outcome::PreparationFailed));
    assert_eq!(board.len(), 6);

    // Shared sibling view succeeds at 0 extra bytes, and a fresh capture succeeds in global headroom.
    let shared_id = board.duplicate(ids[0]).unwrap();
    assert_eq!(board.len(), 7);
    assert_eq!(board.pinned_bytes(), 6 * one_tile);
    {
        let fresh_raw = synthetic_rgba(90, 90, 88);
        let _fresh_capture =
            Pixels::from_rgba(&sim_budget, rect, 90 * 4, &fresh_raw, &cancel).unwrap();
    }

    // Closing both views of ids[0] frees one slot/source; retrying on the same capture succeeds.
    board.close(shared_id).unwrap();
    assert_eq!(board.pinned_bytes(), 6 * one_tile);
    board.close(ids[0]).unwrap();
    assert_eq!(board.pinned_bytes(), 5 * one_tile);

    let retry_op = session.prepare(&cap).unwrap();
    let retry_px =
        Pixels::from_rgba(&sim_budget, rect, 90 * 4, &raw7, retry_op.cancellation()).unwrap();
    let prepared = board
        .prepare_selection(&mut session, &retry_op, retry_px, rect, None)
        .unwrap();
    let pin7 = board.commit(&mut session, prepared).unwrap();
    assert_eq!(board.len(), 6);
    assert_eq!(board.pinned_bytes(), 6 * one_tile);
    assert_eq!(board.get(pin7).unwrap().display_pixels().bytes(), raw7);

    drop(board);
    assert_eq!(sim_budget.used(), 0);
}

#[test]
fn re_edit_restores_annotations_without_history_and_supports_atomic_in_place_replace() {
    let budget = Budget::default();
    let mut board = PinBoard::new(budget.clone());
    let mut session = Session::default();
    let cancel = Cancellation::default();

    let src_bounds = Rect::new(-20, -10, 32, 32).unwrap();
    let crop = Rect::new(-16, -8, 24, 24).unwrap();
    let raw = vec![10u8; src_bounds.rgba_len().unwrap()];
    let frame = Pixels::from_rgba(&budget, src_bounds, 32 * 4, &raw, &cancel).unwrap();

    let cap = session.acquire().unwrap();
    session.acquired(&cap).unwrap();
    session.edit(&cap).unwrap();
    let mut editor = Editor::from_selection(frame, src_bounds, cap.cancellation()).unwrap();
    let red = [240, 20, 20, 255];
    let blue = [20, 40, 240, 255];
    editor
        .push(make_rect_annotation("box-1", (-16, -8), red, true))
        .unwrap();
    editor
        .push(make_line_annotation("hidden-1", (-14, -6), (4, 12), false))
        .unwrap();
    // Run undo/redo before pinning to prove undo history is NOT retained inside the pin.
    editor.undo().unwrap();
    editor.redo().unwrap();
    assert_eq!(editor.version(), 4);

    let op = editor
        .prepare_output(&mut session, &cap, editor.version())
        .unwrap();
    let prepared = board
        .prepare_from_editor(
            &mut session,
            &op,
            &editor,
            editor.version(),
            crop,
            RenderOptions::default(),
            None,
        )
        .unwrap();
    let pin_id = board.commit(&mut session, prepared).unwrap();
    drop(editor);

    {
        let pin = board.get(pin_id).unwrap();
        assert_eq!(pin.crop(), crop);
        assert_eq!(pin.source().bounds(), src_bounds);
        assert_eq!(pin.annotations().len(), 2);
        assert_eq!(pin.source_handle().pixel_buffer_count(), 2); // source + composited crop
        assert_eq!(pin.display_pixels().sample(0, 0).unwrap(), red);
    }

    // Move and zoom the pin; re_edit must still restore original signed source coordinates
    // and both annotations with a fresh (empty) undo journal.
    board.move_to(pin_id, 500, 300).unwrap();
    board.set_zoom_bp(pin_id, 20_000).unwrap();
    board.set_opacity(pin_id, 200).unwrap();

    let (mut reopened, reopened_crop) = board.re_edit(pin_id, &cancel).unwrap();
    assert_eq!(reopened_crop, crop);
    assert_eq!(reopened.source().bounds(), src_bounds);
    assert_eq!(reopened.annotations().len(), 2);
    assert_eq!(reopened.version(), 0);
    assert_eq!(reopened.undo(), Err(Error::InvalidPhase));

    // Mutating the reopened Editor does not touch the still-open pin.
    reopened
        .replace(0, make_rect_annotation("box-1", (-16, -8), blue, true))
        .unwrap();
    assert_eq!(
        board
            .get(pin_id)
            .unwrap()
            .display_pixels()
            .sample(0, 0)
            .unwrap(),
        red
    );

    // Fill remaining 11 slots so board is at MAX_PINS (12) to verify in-place replacement needs 0 extra slots.
    let mut siblings = Vec::new();
    for _ in 0..(MAX_PINS - 1) {
        siblings.push(board.duplicate(pin_id).unwrap());
    }
    assert_eq!(board.len(), MAX_PINS);

    // Late edit after prepare_replace cancels the pending commit via Editor::prepare_output.
    let cap_edit = session.acquire().unwrap();
    session.acquired(&cap_edit).unwrap();
    session.edit(&cap_edit).unwrap();
    let stale_op = reopened
        .prepare_output(&mut session, &cap_edit, reopened.version())
        .unwrap();
    let stale_prepared = board
        .prepare_replace(
            pin_id,
            &mut session,
            &stale_op,
            &reopened,
            reopened.version(),
            crop,
            RenderOptions::default(),
        )
        .unwrap();
    reopened
        .push(make_line_annotation("late", (-12, -4), (2, 10), true))
        .unwrap();
    assert_eq!(
        board.commit(&mut session, stale_prepared),
        Err(Error::Cancelled)
    );
    assert_eq!(
        board
            .get(pin_id)
            .unwrap()
            .display_pixels()
            .sample(0, 0)
            .unwrap(),
        red
    );

    // Valid in-place replacement succeeds even at 12/12 pins and preserves pin view origin/opacity.
    let cap_ok = session.acquire().unwrap();
    session.acquired(&cap_ok).unwrap();
    session.edit(&cap_ok).unwrap();
    let ok_op = reopened
        .prepare_output(&mut session, &cap_ok, reopened.version())
        .unwrap();
    let ok_prepared = board
        .prepare_replace(
            pin_id,
            &mut session,
            &ok_op,
            &reopened,
            reopened.version(),
            crop,
            RenderOptions::default(),
        )
        .unwrap();
    let replaced_id = board.commit(&mut session, ok_prepared).unwrap();
    assert_eq!(replaced_id, pin_id);
    assert_eq!(board.len(), MAX_PINS);
    let updated = board.get(pin_id).unwrap();
    assert_eq!(updated.display_pixels().sample(0, 0).unwrap(), blue);
    assert_eq!(updated.annotations().len(), 3);
    assert_eq!(updated.view().origin(), (500, 300));
    assert_eq!(updated.view().opacity(), 200);
    drop(reopened);

    // Close the 11 siblings so pin_id is the sole owner, then close_into_editor moves source with 0 copies.
    for sib in siblings {
        board.close(sib).unwrap();
    }
    let copies_before = board.total_pixel_copies();
    let (sole_editor, sole_crop) = board.close_into_editor(pin_id, &cancel).unwrap();
    assert_eq!(sole_crop, crop);
    assert_eq!(board.total_pixel_copies(), copies_before);
    assert!(board.is_empty());
    assert_eq!(board.pinned_bytes(), 0);
    assert_eq!(sole_editor.annotations().len(), 3);
    drop(sole_editor);
    assert_eq!(budget.used(), 0);
}

#[test]
fn cancelled_stale_revoked_and_cross_board_operations_release_all_reservations() {
    let budget = Budget::default();
    let mut board_a = PinBoard::new(budget.clone());
    let mut board_b = PinBoard::new(budget.clone());
    let foreign_budget = Budget::default();
    let mut session = Session::default();
    let cancel = Cancellation::default();

    let rect = Rect::new(0, 0, 16, 16).unwrap();
    let raw = synthetic_rgba(16, 16, 5);

    // 1. Foreign budget is rejected without mutating board_a.
    let cap_foreign = session.acquire().unwrap();
    session.acquired(&cap_foreign).unwrap();
    let op_foreign = session.prepare(&cap_foreign).unwrap();
    let foreign_px = Pixels::from_rgba(
        &foreign_budget,
        rect,
        16 * 4,
        &raw,
        op_foreign.cancellation(),
    )
    .unwrap();
    assert_eq!(
        board_a
            .prepare_selection(&mut session, &op_foreign, foreign_px, rect, None)
            .unwrap_err(),
        Error::InvalidPhase
    );
    assert!(board_a.is_empty());
    assert_eq!(board_a.pinned_bytes(), 0);
    assert_eq!(foreign_budget.used(), 0);

    // 2. Cancelled operation before commit drops PreparedPin and releases slot + bytes.
    let cap_cancel = session.acquire().unwrap();
    session.acquired(&cap_cancel).unwrap();
    let op_cancel = session.prepare(&cap_cancel).unwrap();
    let px_cancel =
        Pixels::from_rgba(&budget, rect, 16 * 4, &raw, op_cancel.cancellation()).unwrap();
    let prepared_cancel = board_a
        .prepare_selection(&mut session, &op_cancel, px_cancel, rect, None)
        .unwrap();
    assert_eq!(board_a.active_and_prepared(), 1);
    assert_eq!(board_a.pinned_bytes(), rect.rgba_len().unwrap());
    assert!(op_cancel.cancellation().cancel());
    assert_eq!(
        board_a.commit(&mut session, prepared_cancel),
        Err(Error::Cancelled)
    );
    assert!(board_a.is_empty());
    assert_eq!(board_a.active_and_prepared(), 0);
    assert_eq!(board_a.pinned_bytes(), 0);
    assert_eq!(budget.used(), 0);

    // 3. Cross-board commit is rejected as Stale and drops PreparedPin cleanly.
    let cap_cross = session.acquire().unwrap();
    session.acquired(&cap_cross).unwrap();
    let op_cross = session.prepare(&cap_cross).unwrap();
    let px_cross = Pixels::from_rgba(&budget, rect, 16 * 4, &raw, op_cross.cancellation()).unwrap();
    let prepared_cross = board_a
        .prepare_selection(&mut session, &op_cross, px_cross, rect, None)
        .unwrap();
    assert_eq!(
        board_b.commit(&mut session, prepared_cross),
        Err(Error::Stale)
    );
    assert!(board_a.is_empty());
    assert!(board_b.is_empty());
    assert_eq!(board_a.active_and_prepared(), 0);
    assert_eq!(board_a.pinned_bytes(), 0);
    assert_eq!(budget.used(), 0);
    session.revoke();

    // 4. Already-committed pin survives later topology_changed() and revoke(), while an
    //    uncommitted prepared pin from the revoked epoch is rejected and releases its bytes.
    let committed_px = Pixels::from_rgba(&budget, rect, 16 * 4, &raw, &cancel).unwrap();
    let live_pin = pin_selection(&mut board_a, &mut session, committed_px, rect, None);
    let ticket = board_a.get(live_pin).unwrap().origin_ticket();
    assert_eq!(ticket.generation, session.generation());
    assert_eq!(ticket.epoch, session.epoch());

    let cap_old_epoch = session.acquire().unwrap();
    session.acquired(&cap_old_epoch).unwrap();
    let op_old_epoch = session.prepare(&cap_old_epoch).unwrap();
    let px_old =
        Pixels::from_rgba(&budget, rect, 16 * 4, &raw, op_old_epoch.cancellation()).unwrap();
    let prepared_old = board_a
        .prepare_selection(&mut session, &op_old_epoch, px_old, rect, None)
        .unwrap();
    session.topology_changed().unwrap();
    assert_eq!(
        board_a.commit(&mut session, prepared_old),
        Err(Error::Stale)
    );
    session.revoke();

    assert_eq!(board_a.len(), 1);
    assert_eq!(board_a.active_and_prepared(), 1);
    assert_eq!(board_a.pinned_bytes(), rect.rgba_len().unwrap());
    assert_eq!(board_a.get(live_pin).unwrap().display_pixels().bytes(), raw);

    drop(board_a);
    assert_eq!(budget.used(), 0);
}
