use sightparcel_ffi::*;
use std::{
    fs, ptr,
    sync::atomic::{AtomicU64, Ordering},
};

fn owner() -> *mut CaptureSession {
    let mut s = ptr::null_mut();
    // SAFETY: exclusive writable slot on creating thread.
    assert_eq!(
        unsafe { capture_session_new(1, 3, size_of::<CaptureInput>() as u32, &mut s) },
        OK
    );
    s
}

fn next_gen(counter: &AtomicU64) -> u64 {
    counter.fetch_add(1, Ordering::Relaxed)
}

fn start(s: *mut CaptureSession, generation: u64, epoch: u64) -> *const CaptureToken {
    let mut t = ptr::null();
    // SAFETY: live owner session and disjoint slot.
    assert_eq!(
        unsafe { capture_cancel_token_new(s, generation, epoch, &mut t) },
        OK
    );
    t
}

#[allow(clippy::too_many_arguments)]
fn frame_meta(
    generation: u64,
    display_index: u32,
    width: u32,
    height: u32,
    color: u32,
    update: u32,
    stamp_kind: u32,
    start_us: u64,
    end_us: u64,
    stamp_us: u64,
) -> CaptureFrameMeta {
    let stride = u64::from(width) * 4;
    CaptureFrameMeta {
        abi_major: 1,
        abi_minor: 3,
        struct_size: size_of::<CaptureFrameMeta>() as u32,
        display_index,
        width,
        height,
        color,
        update,
        stamp_kind,
        reserved: 0,
        generation,
        stride,
        len: stride * u64::from(height),
        start_us,
        end_us,
        stamp_us,
    }
}

fn compose_op(
    generation: u64,
    display_count: u32,
    filter: u32,
    timing_policy: u32,
    select: (i64, i64, u32, u32),
    tolerance_us: u64,
) -> CaptureComposeOp {
    CaptureComposeOp {
        abi_major: 1,
        abi_minor: 3,
        struct_size: size_of::<CaptureComposeOp>() as u32,
        display_count,
        filter,
        timing_policy,
        select_x: select.0,
        select_y: select.1,
        select_w: select.2,
        select_h: select.3,
        generation,
        tolerance_us,
    }
}

#[test]
fn display_abi_layout_mixed_dpi_gap_rotation_and_composite_reopen() {
    assert_eq!(
        (size_of::<CaptureDisplay>(), align_of::<CaptureDisplay>()),
        (40, 8)
    );
    assert_eq!(
        (
            size_of::<CaptureFrameMeta>(),
            align_of::<CaptureFrameMeta>()
        ),
        (88, 8)
    );
    assert_eq!(
        (
            size_of::<CaptureComposeOp>(),
            align_of::<CaptureComposeOp>()
        ),
        (64, 8)
    );
    assert_eq!(
        (
            size_of::<CaptureComposeInfo>(),
            align_of::<CaptureComposeInfo>()
        ),
        (40, 8)
    );

    let s = owner();
    let gen = AtomicU64::new(1);

    // 1. Mixed-density 1x (left, with 1-pt gap) + 2x (right): reject RESAMPLE_NONE, succeed with RESAMPLE_NEAREST,
    // verify gap transparency, exact color sampling, and composite-1 .capart save/reopen/share!
    let displays = [
        CaptureDisplay {
            logical_x: -2,
            logical_y: 0,
            logical_w: 2,
            logical_h: 1,
            scale_num: 1,
            scale_den: 1,
            rotation: ROTATE_0,
            reserved: 0,
        },
        CaptureDisplay {
            logical_x: 1,
            logical_y: 0,
            logical_w: 1,
            logical_h: 1,
            scale_num: 2,
            scale_den: 1,
            rotation: ROTATE_0,
            reserved: 0,
        },
    ];
    let left_rgba: [u8; 8] = [18, 171, 239, 255, 0, 255, 127, 255];
    let right_rgba: [u8; 2 * 2 * 4] = [
        203, 85, 71, 255, 10, 20, 30, 255, 40, 50, 60, 255, 70, 80, 90, 255,
    ];

    // SAFETY: all buffers and handles are valid, aligned, disjoint and live across each call.
    unsafe {
        // First reject mixed density under RESAMPLE_NONE; confirm all staged frames are released!
        let g1 = next_gen(&gen);
        let t1 = start(s, g1, 1);
        let m0 = frame_meta(
            g1,
            0,
            2,
            1,
            COLOR_VERIFIED_SRGB,
            UPDATE_STATIC,
            STAMP_NONE,
            10,
            20,
            0,
        );
        let m1 = frame_meta(
            g1,
            1,
            2,
            2,
            COLOR_CONVERTED_SRGB,
            UPDATE_STATIC,
            STAMP_NONE,
            12,
            24,
            0,
        );
        assert_eq!(
            capture_display_stage_frame(s, t1, &m0, left_rgba.as_ptr()),
            OK
        );
        assert_eq!(
            capture_display_stage_frame(s, t1, &m1, right_rgba.as_ptr()),
            OK
        );
        assert_eq!(
            capture_budget_used(),
            (left_rgba.len() + right_rgba.len()) as u64
        );
        let op_no_resample = compose_op(g1, 2, RESAMPLE_NONE, TIMING_STATIC_ONLY, (-2, 0, 4, 1), 0);
        let mut info = CaptureComposeInfo::default();
        assert_eq!(
            capture_display_compose(
                s,
                t1,
                &op_no_resample,
                displays.as_ptr(),
                size_of::<CaptureComposeInfo>() as u32,
                &mut info
            ),
            RESAMPLE
        );
        // Staged frames must have been released immediately on failure.
        assert_eq!(capture_budget_used(), 0);
        assert_eq!(capture_session_end(s, t1, g1), OK);
        assert_eq!(capture_cancel_token_release(t1), OK);

        // Now opt into RESAMPLE_NEAREST -> 8x2 canvas (4px left + 2px transparent gap + 2px right).
        let g2 = next_gen(&gen);
        let t2 = start(s, g2, 1);
        let m0 = frame_meta(
            g2,
            0,
            2,
            1,
            COLOR_VERIFIED_SRGB,
            UPDATE_STATIC,
            STAMP_NONE,
            10,
            20,
            0,
        );
        let m1 = frame_meta(
            g2,
            1,
            2,
            2,
            COLOR_CONVERTED_SRGB,
            UPDATE_STATIC,
            STAMP_NONE,
            12,
            24,
            0,
        );
        assert_eq!(
            capture_display_stage_frame(s, t2, &m0, left_rgba.as_ptr()),
            OK
        );
        assert_eq!(
            capture_display_stage_frame(s, t2, &m1, right_rgba.as_ptr()),
            OK
        );
        let op_nearest = compose_op(
            g2,
            2,
            RESAMPLE_NEAREST,
            TIMING_STATIC_ONLY,
            (-2, 0, 4, 1),
            0,
        );
        let mut info = CaptureComposeInfo::default();
        assert_eq!(
            capture_display_compose(
                s,
                t2,
                &op_nearest,
                displays.as_ptr(),
                size_of::<CaptureComposeInfo>() as u32,
                &mut info
            ),
            OK
        );
        assert_eq!(
            (info.width, info.height, info.segment_count, info.resampled),
            (8, 2, 2, 1)
        );
        assert_eq!(
            (info.color, info.evidence, info.rgba_len),
            (COLOR_CONVERTED_SRGB, EVIDENCE_UNCHANGED, 64)
        );
        assert_eq!(capture_budget_used(), 64);

        // Inspect canonical HEX & RGB without arming clipboard, and verify gap returns COLOR.
        let mut buf = [0u8; 32];
        let mut out_len = 0u64;
        assert_eq!(
            capture_sample_color(
                s,
                t2,
                g2,
                0,
                0,
                SAMPLE_HEX,
                0,
                buf.as_mut_ptr(),
                4,
                &mut out_len
            ),
            CAPACITY
        );
        assert_eq!(out_len, 7);
        assert_eq!(
            capture_sample_color(
                s,
                t2,
                g2,
                0,
                0,
                SAMPLE_HEX,
                0,
                buf.as_mut_ptr(),
                32,
                &mut out_len
            ),
            OK
        );
        assert_eq!(&buf[..out_len as usize], b"#12ABEF");
        assert_eq!(
            capture_sample_color(
                s,
                t2,
                g2,
                6,
                0,
                SAMPLE_RGB,
                0,
                buf.as_mut_ptr(),
                32,
                &mut out_len
            ),
            OK
        );
        assert_eq!(&buf[..out_len as usize], b"rgb(203, 85, 71)");
        // Transparent gap pixel at x=4 must refuse exact color with SP_COLOR.
        assert_eq!(
            capture_sample_color(
                s,
                t2,
                g2,
                4,
                0,
                SAMPLE_HEX,
                0,
                buf.as_mut_ptr(),
                32,
                &mut out_len
            ),
            COLOR
        );

        // Save composite-1 .capart directory and reopen it in the native editor!
        let dir = std::env::temp_dir().join(format!("sp-ffi-comp-{}.capart", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        let path_bytes = dir.to_str().unwrap().as_bytes();
        assert_eq!(
            capture_save_composite_new(s, t2, g2, path_bytes.as_ptr(), path_bytes.len() as u64),
            OK
        );
        let manifest = fs::read_to_string(dir.join("manifest.json")).unwrap();
        assert!(manifest.contains("\"composite-1\""));
        assert!(manifest.contains("\"resampled_composite\""));
        assert_eq!(capture_session_end(s, t2, g2), OK);
        assert_eq!(capture_cancel_token_release(t2), OK);

        // Reopen composite .capart via capture_editor_load and verify render + close.
        let g3 = next_gen(&gen);
        let t3 = start(s, g3, 1);
        assert_eq!(
            capture_editor_load(s, t3, g3, path_bytes.as_ptr(), path_bytes.len() as u64),
            OK
        );
        let mut einfo = CaptureEditorInfo::default();
        assert_eq!(
            capture_editor_render(s, t3, g3, size_of::<CaptureEditorInfo>() as u32, &mut einfo),
            OK
        );
        assert_eq!((einfo.width, einfo.height, einfo.assumed_srgb), (8, 2, 0));
        assert_eq!(capture_session_end(s, t3, g3), OK);
        assert_eq!(capture_cancel_token_release(t3), OK);
        assert_eq!(capture_editor_close(s), OK);
        let _ = fs::remove_dir_all(&dir);

        // 2. Rotated 90-degree single display 1x1 pixel crop + single-winner text clipboard commit.
        let g4 = next_gen(&gen);
        let t4 = start(s, g4, 1);
        let rot_disp = CaptureDisplay {
            logical_x: -10,
            logical_y: -4,
            logical_w: 3,
            logical_h: 2,
            scale_num: 1,
            scale_den: 1,
            rotation: ROTATE_90,
            reserved: 0,
        };
        // Native 2x3 raster rotated 90 CW -> upright 3x2: top-left upright pixel is native (0, 2) = [50, 60, 70, 255].
        let native_rot: [u8; 2 * 3 * 4] = [
            10, 0, 0, 255, 20, 0, 0, 255, 30, 0, 0, 255, 40, 0, 0, 255, 50, 60, 70, 255, 80, 90,
            100, 255,
        ];
        let mr = frame_meta(
            g4,
            0,
            2,
            3,
            COLOR_VERIFIED_SRGB,
            UPDATE_UNKNOWN,
            STAMP_NONE,
            100,
            140,
            0,
        );
        assert_eq!(
            capture_display_stage_frame(s, t4, &mr, native_rot.as_ptr()),
            OK
        );
        let op_rot = compose_op(g4, 1, RESAMPLE_NONE, TIMING_STATIC_ONLY, (-10, -4, 1, 1), 0);
        assert_eq!(
            capture_display_compose(
                s,
                t4,
                &op_rot,
                &rot_disp,
                size_of::<CaptureComposeInfo>() as u32,
                &mut info
            ),
            OK
        );
        assert_eq!(
            (info.width, info.height, info.evidence),
            (1, 1, EVIDENCE_SINGLE)
        );
        assert_eq!(
            capture_sample_color(
                s,
                t4,
                g4,
                0,
                0,
                SAMPLE_HEX,
                1,
                buf.as_mut_ptr(),
                32,
                &mut out_len
            ),
            OK
        );
        assert_eq!(&buf[..out_len as usize], b"#323C46");
        // Second armed sample on the same ticket fails with STALE.
        assert_eq!(
            capture_sample_color(
                s,
                t4,
                g4,
                0,
                0,
                SAMPLE_RGB,
                1,
                buf.as_mut_ptr(),
                32,
                &mut out_len
            ),
            STALE
        );
        assert_eq!(capture_clipboard_begin_commit(t4, g4), OK);
        assert_eq!(capture_clipboard_finish(t4, g4, 1), OK);
        assert_eq!(capture_session_end(s, t4, g4), OK);
        assert_eq!(capture_cancel_token_release(t4), OK);

        assert_eq!(capture_session_close(s), OK);
        assert_eq!(capture_session_free(s), OK);
    }
    assert_eq!(capture_budget_used(), 0);
}

#[test]
fn frame_timing_policies_and_color_refusals_fail_closed_without_leaks() {
    let s = owner();
    let gen = AtomicU64::new(100);
    let ds = [
        CaptureDisplay {
            logical_x: 0,
            logical_y: 0,
            logical_w: 2,
            logical_h: 2,
            scale_num: 1,
            scale_den: 1,
            rotation: ROTATE_0,
            reserved: 0,
        },
        CaptureDisplay {
            logical_x: 2,
            logical_y: 0,
            logical_w: 2,
            logical_h: 2,
            scale_num: 1,
            scale_den: 1,
            rotation: ROTATE_0,
            reserved: 0,
        },
    ];
    let solid_a = [200u8, 100, 50, 255].repeat(4);
    let solid_b = [10u8, 20, 30, 255].repeat(4);

    // SAFETY: valid handles and disjoint buffers across every synchronous call.
    unsafe {
        // 1. Moving desktop without presentation stamps (interval-only SCK uncertainty) rejected with TIMING.
        let g1 = next_gen(&gen);
        let t1 = start(s, g1, 1);
        let m0 = frame_meta(
            g1,
            0,
            2,
            2,
            COLOR_VERIFIED_SRGB,
            UPDATE_UNKNOWN,
            STAMP_NONE,
            100,
            120,
            0,
        );
        let m1 = frame_meta(
            g1,
            1,
            2,
            2,
            COLOR_VERIFIED_SRGB,
            UPDATE_UNKNOWN,
            STAMP_NONE,
            110,
            130,
            0,
        );
        assert_eq!(
            capture_display_stage_frame(s, t1, &m0, solid_a.as_ptr()),
            OK
        );
        assert_eq!(
            capture_display_stage_frame(s, t1, &m1, solid_b.as_ptr()),
            OK
        );
        let mut info = CaptureComposeInfo::default();
        let op = compose_op(g1, 2, RESAMPLE_NONE, TIMING_STATIC_ONLY, (0, 0, 4, 2), 0);
        assert_eq!(
            capture_display_compose(
                s,
                t1,
                &op,
                ds.as_ptr(),
                size_of::<CaptureComposeInfo>() as u32,
                &mut info
            ),
            TIMING
        );
        assert_eq!(capture_budget_used(), 0);
        assert_eq!(capture_session_end(s, t1, g1), OK);
        assert_eq!(capture_cancel_token_release(t1), OK);

        // 2. Static + pointer-only excluded passes StaticOnly; pointer-only included fails TIMING.
        let g2 = next_gen(&gen);
        let t2 = start(s, g2, 1);
        let m0 = frame_meta(
            g2,
            0,
            2,
            2,
            COLOR_VERIFIED_SRGB,
            UPDATE_STATIC,
            STAMP_NONE,
            10,
            20,
            0,
        );
        let m1 = frame_meta(
            g2,
            1,
            2,
            2,
            COLOR_VERIFIED_SRGB,
            UPDATE_POINTER_EXCLUDED,
            STAMP_POINTER_MOVE,
            12,
            22,
            18,
        );
        assert_eq!(
            capture_display_stage_frame(s, t2, &m0, solid_a.as_ptr()),
            OK
        );
        assert_eq!(
            capture_display_stage_frame(s, t2, &m1, solid_b.as_ptr()),
            OK
        );
        let op2 = compose_op(g2, 2, RESAMPLE_NONE, TIMING_STATIC_ONLY, (0, 0, 4, 2), 0);
        assert_eq!(
            capture_display_compose(
                s,
                t2,
                &op2,
                ds.as_ptr(),
                size_of::<CaptureComposeInfo>() as u32,
                &mut info
            ),
            OK
        );
        assert_eq!(info.evidence, EVIDENCE_UNCHANGED);
        assert_eq!(capture_session_end(s, t2, g2), OK);
        assert_eq!(capture_cancel_token_release(t2), OK);

        // 3. Presentation skew within tolerance passes; excessive skew fails with TIMING.
        let g3 = next_gen(&gen);
        let t3 = start(s, g3, 1);
        let m0 = frame_meta(
            g3,
            0,
            2,
            2,
            COLOR_VERIFIED_SRGB,
            UPDATE_DESKTOP,
            STAMP_DESKTOP_PRESENT,
            100,
            140,
            110,
        );
        let m1 = frame_meta(
            g3,
            1,
            2,
            2,
            COLOR_VERIFIED_SRGB,
            UPDATE_DESKTOP,
            STAMP_DESKTOP_PRESENT,
            105,
            145,
            114,
        );
        assert_eq!(
            capture_display_stage_frame(s, t3, &m0, solid_a.as_ptr()),
            OK
        );
        assert_eq!(
            capture_display_stage_frame(s, t3, &m1, solid_b.as_ptr()),
            OK
        );
        let op3 = compose_op(g3, 2, RESAMPLE_NONE, TIMING_PRESENT_SKEW, (0, 0, 4, 2), 5);
        assert_eq!(
            capture_display_compose(
                s,
                t3,
                &op3,
                ds.as_ptr(),
                size_of::<CaptureComposeInfo>() as u32,
                &mut info
            ),
            OK
        );
        assert_eq!(
            (info.evidence, info.timing_value_us),
            (EVIDENCE_PRESENT_SKEW, 4)
        );
        assert_eq!(capture_session_end(s, t3, g3), OK);
        assert_eq!(capture_cancel_token_release(t3), OK);

        let g4 = next_gen(&gen);
        let t4 = start(s, g4, 1);
        let m0 = frame_meta(
            g4,
            0,
            2,
            2,
            COLOR_VERIFIED_SRGB,
            UPDATE_DESKTOP,
            STAMP_DESKTOP_PRESENT,
            100,
            140,
            110,
        );
        let m1 = frame_meta(
            g4,
            1,
            2,
            2,
            COLOR_VERIFIED_SRGB,
            UPDATE_DESKTOP,
            STAMP_DESKTOP_PRESENT,
            105,
            145,
            130,
        );
        assert_eq!(
            capture_display_stage_frame(s, t4, &m0, solid_a.as_ptr()),
            OK
        );
        assert_eq!(
            capture_display_stage_frame(s, t4, &m1, solid_b.as_ptr()),
            OK
        );
        let op4 = compose_op(g4, 2, RESAMPLE_NONE, TIMING_PRESENT_SKEW, (0, 0, 4, 2), 5);
        assert_eq!(
            capture_display_compose(
                s,
                t4,
                &op4,
                ds.as_ptr(),
                size_of::<CaptureComposeInfo>() as u32,
                &mut info
            ),
            TIMING
        );
        assert_eq!(capture_budget_used(), 0);
        assert_eq!(capture_session_end(s, t4, g4), OK);
        assert_eq!(capture_cancel_token_release(t4), OK);

        // 4. Assumed sRGB composes for image/editor/pin, but strictly refuses exact color sampling with SP_COLOR.
        let g5 = next_gen(&gen);
        let t5 = start(s, g5, 1);
        let m0 = frame_meta(
            g5,
            0,
            2,
            2,
            COLOR_ASSUMED_SRGB,
            UPDATE_UNKNOWN,
            STAMP_NONE,
            10,
            20,
            0,
        );
        assert_eq!(
            capture_display_stage_frame(s, t5, &m0, solid_a.as_ptr()),
            OK
        );
        let op5 = compose_op(g5, 1, RESAMPLE_NONE, TIMING_STATIC_ONLY, (0, 0, 2, 2), 0);
        assert_eq!(
            capture_display_compose(
                s,
                t5,
                &op5,
                ds.as_ptr(),
                size_of::<CaptureComposeInfo>() as u32,
                &mut info
            ),
            OK
        );
        assert_eq!(info.color, COLOR_ASSUMED_SRGB);
        let mut buf = [0u8; 32];
        let mut out_len = 99u64;
        assert_eq!(
            capture_sample_color(
                s,
                t5,
                g5,
                0,
                0,
                SAMPLE_HEX,
                1,
                buf.as_mut_ptr(),
                32,
                &mut out_len
            ),
            COLOR
        );
        assert_eq!(out_len, 0);
        assert_eq!(capture_clipboard_begin_commit(t5, g5), STALE);
        assert_eq!(capture_session_end(s, t5, g5), OK);
        assert_eq!(capture_cancel_token_release(t5), OK);

        // 5. Unknown color space rejected during compose with SP_COLOR and drops all staged frames.
        let g6 = next_gen(&gen);
        let t6 = start(s, g6, 1);
        let m0 = frame_meta(
            g6,
            0,
            2,
            2,
            COLOR_UNKNOWN,
            UPDATE_UNKNOWN,
            STAMP_NONE,
            10,
            20,
            0,
        );
        assert_eq!(
            capture_display_stage_frame(s, t6, &m0, solid_a.as_ptr()),
            OK
        );
        let op6 = compose_op(g6, 1, RESAMPLE_NONE, TIMING_STATIC_ONLY, (0, 0, 2, 2), 0);
        assert_eq!(
            capture_display_compose(
                s,
                t6,
                &op6,
                ds.as_ptr(),
                size_of::<CaptureComposeInfo>() as u32,
                &mut info
            ),
            COLOR
        );
        assert_eq!(capture_budget_used(), 0);
        assert_eq!(capture_session_end(s, t6, g6), OK);
        assert_eq!(capture_cancel_token_release(t6), OK);

        assert_eq!(capture_session_close(s), OK);
        assert_eq!(capture_session_free(s), OK);
    }
    assert_eq!(capture_budget_used(), 0);
}
