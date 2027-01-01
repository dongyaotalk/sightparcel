use sightparcel_artifact::validate_directory;
use sightparcel_core::{Budget, Cancellation};
use sightparcel_ffi::*;
use std::{
    fs,
    hash::{BuildHasher, RandomState},
    path::PathBuf,
    ptr,
};

struct TempRoot(PathBuf);

impl TempRoot {
    fn new(label: &str) -> Self {
        let suffix = RandomState::new().hash_one((std::process::id(), label));
        let path =
            std::env::temp_dir().join(format!("sightparcel-ffi-scroll-{label}-{suffix:016x}"));
        fs::create_dir(&path).unwrap();
        Self(path)
    }
}

impl Drop for TempRoot {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn synthetic_doc(w: usize, h: usize) -> Vec<u8> {
    let mut out = vec![0u8; w * h * 4];
    for y in 0..h {
        for x in 0..w {
            let i = (y * w + x) * 4;
            out[i..i + 4].copy_from_slice(&[
                ((y * 17 + x * 3) & 0xFF) as u8,
                ((y * 9) ^ (x * 13)) as u8,
                ((y / 12) * 31) as u8,
                255,
            ]);
        }
    }
    out
}

#[test]
fn scroll_abi_layout_stitch_save_reopen_and_pin() {
    assert_eq!(size_of::<CaptureScrollConfig>(), 56);
    assert_eq!(align_of::<CaptureScrollConfig>(), 8);
    assert_eq!(size_of::<CaptureScrollFrame>(), 48);
    assert_eq!(align_of::<CaptureScrollFrame>(), 8);
    assert_eq!(size_of::<CaptureScrollInfo>(), 48);
    assert_eq!(align_of::<CaptureScrollInfo>(), 8);
    assert_eq!(capture_api_version(), (1 << 16) | 5);

    let tmp = TempRoot::new("roundtrip");
    let mut s: *mut CaptureSession = ptr::null_mut();
    unsafe {
        assert_eq!(
            capture_session_new(1, 4, size_of::<CaptureInput>() as u32, &mut s),
            OK
        );

        let (w, vh, dh) = (64usize, 48usize, 112usize);
        let doc = synthetic_doc(w, dh);

        // Ticket 1: start, feed 3 frames + 1 unchanged, finish.
        let mut t: *const CaptureToken = ptr::null();
        assert_eq!(capture_cancel_token_new(s, 1, 0, &mut t), OK);
        let cfg = CaptureScrollConfig {
            abi_major: 1,
            abi_minor: 4,
            struct_size: size_of::<CaptureScrollConfig>() as u32,
            width: w as u32,
            height: vh as u32,
            color: COLOR_VERIFIED_SRGB,
            min_overlap_rows: 16,
            max_segment_rows: 0,
            min_confidence_bp: 9800,
            reserved: 0,
            generation: 1,
            frame_work_limit: 0,
        };
        assert_eq!(capture_scroll_start(s, t, &cfg), OK);

        let mut info = CaptureScrollInfo::default();
        for (idx, &off) in [0usize, 32, 32, 64].iter().enumerate() {
            let slice = &doc[off * w * 4..(off + vh) * w * 4];
            let f = CaptureScrollFrame {
                abi_major: 1,
                abi_minor: 4,
                struct_size: size_of::<CaptureScrollFrame>() as u32,
                width: w as u32,
                height: vh as u32,
                reserved: 0,
                generation: 1,
                stride: (w * 4) as u64,
                len: slice.len() as u64,
            };
            assert_eq!(
                capture_scroll_feed(
                    s,
                    t,
                    &f,
                    slice.as_ptr(),
                    size_of::<CaptureScrollInfo>() as u32,
                    &mut info
                ),
                OK
            );
            match idx {
                0 => assert_eq!(info.step_kind, SCROLL_STARTED),
                2 => assert_eq!(info.step_kind, SCROLL_UNCHANGED),
                _ => {
                    assert_eq!(info.step_kind, SCROLL_APPENDED);
                    assert_eq!(info.delta_rows, 32);
                }
            }
        }
        let mut preview = [0u8; 64 * 48 * 4];
        assert_eq!(
            capture_scroll_thumbnail(s, t, 1, preview.as_mut_ptr(), 1),
            INVALID
        );
        assert_eq!(
            capture_scroll_thumbnail(s, t, 1, preview.as_mut_ptr(), preview.len() as u64),
            OK
        );
        assert!(preview.as_chunks::<4>().0.iter().any(|px| px[3] == 255));
        assert_eq!(
            capture_scroll_finish(s, t, 1, size_of::<CaptureScrollInfo>() as u32, &mut info),
            OK
        );
        assert_eq!(info.completed_segments, 1);
        assert_eq!(info.active_width, w as u32);
        assert_eq!(info.active_height, dh as u32);
        assert_eq!(
            capture_scroll_pop_segment(s, t, 1, size_of::<CaptureScrollInfo>() as u32, &mut info),
            STALE
        );
        assert_eq!(capture_session_end(s, t, 1), OK);
        assert_eq!(capture_cancel_token_release(t), OK);

        // Ticket 2: pop segment 0, verify RGBA bytes, save scroll-1 .capart.
        assert_eq!(capture_cancel_token_new(s, 2, 0, &mut t), OK);
        assert_eq!(
            capture_scroll_pop_segment(s, t, 2, size_of::<CaptureScrollInfo>() as u32, &mut info),
            OK
        );
        assert_eq!(info.completed_segments, 0);
        let mut rgba = vec![0u8; doc.len()];
        let mut out_len = 0u64;
        assert_eq!(
            capture_result_copy_rgba(s, t, 2, rgba.as_mut_ptr(), rgba.len() as u64, &mut out_len),
            OK
        );
        assert_eq!(out_len as usize, doc.len());
        assert_eq!(rgba, doc);

        let capart = tmp.0.join("stitched.capart");
        let path_bytes = capart.to_str().unwrap().as_bytes();
        assert_eq!(
            capture_save_scroll_new(s, t, 2, path_bytes.as_ptr(), path_bytes.len() as u64),
            OK
        );
        assert_eq!(capture_session_end(s, t, 2), OK);
        assert_eq!(capture_cancel_token_release(t), OK);

        // Validate written scroll-1 .capart with sightparcel-artifact.
        let b = Budget::default();
        let manifest = validate_directory(&capart, &b, &Cancellation::default()).unwrap();
        assert_eq!(manifest.required_features, vec!["scroll-1"]);
        assert_eq!(
            manifest
                .source
                .as_ref()
                .unwrap()
                .scroll
                .unwrap()
                .frames_merged,
            3
        );

        // Ticket 3: reopen scroll-1 .capart in editor.
        assert_eq!(capture_cancel_token_new(s, 3, 0, &mut t), OK);
        assert_eq!(
            capture_editor_load(s, t, 3, path_bytes.as_ptr(), path_bytes.len() as u64),
            OK
        );
        let mut ed_info = CaptureEditorInfo::default();
        assert_eq!(
            capture_editor_render(s, t, 3, size_of::<CaptureEditorInfo>() as u32, &mut ed_info),
            OK
        );
        assert_eq!(ed_info.width, w as u32);
        assert_eq!(ed_info.height, dh as u32);
        assert_eq!(capture_session_end(s, t, 3), OK);
        assert_eq!(capture_cancel_token_release(t), OK);
        assert_eq!(capture_editor_close(s), OK);

        assert_eq!(capture_session_close(s), OK);
        assert_eq!(capture_session_free(s), OK);
    }
    assert_eq!(capture_budget_used(), 0);
}

#[test]
fn scroll_segmentation_reverse_ambiguity_and_cancel_cleanup() {
    let tmp = TempRoot::new("segments");
    let mut s: *mut CaptureSession = ptr::null_mut();
    unsafe {
        assert_eq!(
            capture_session_new(1, 4, size_of::<CaptureInput>() as u32, &mut s),
            OK
        );

        let (w, vh, dh) = (64usize, 48usize, 144usize);
        let doc = synthetic_doc(w, dh);
        let mut t: *const CaptureToken = ptr::null();
        assert_eq!(capture_cancel_token_new(s, 1, 0, &mut t), OK);
        let cfg = CaptureScrollConfig {
            abi_major: 1,
            abi_minor: 4,
            struct_size: size_of::<CaptureScrollConfig>() as u32,
            width: w as u32,
            height: vh as u32,
            color: COLOR_CONVERTED_SRGB,
            min_overlap_rows: 16,
            max_segment_rows: 80,
            min_confidence_bp: 9800,
            reserved: 0,
            generation: 1,
            frame_work_limit: 0,
        };
        assert_eq!(capture_scroll_start(s, t, &cfg), OK);
        let mut info = CaptureScrollInfo::default();
        for (idx, &off) in [0usize, 24, 48, 72].iter().enumerate() {
            let slice = &doc[off * w * 4..(off + vh) * w * 4];
            let f = CaptureScrollFrame {
                abi_major: 1,
                abi_minor: 4,
                struct_size: size_of::<CaptureScrollFrame>() as u32,
                width: w as u32,
                height: vh as u32,
                reserved: 0,
                generation: 1,
                stride: (w * 4) as u64,
                len: slice.len() as u64,
            };
            assert_eq!(
                capture_scroll_feed(
                    s,
                    t,
                    &f,
                    slice.as_ptr(),
                    size_of::<CaptureScrollInfo>() as u32,
                    &mut info
                ),
                OK
            );
            if idx == 2 {
                assert_eq!(info.step_kind, SCROLL_SEGMENT_SPLIT);
                assert_eq!(info.completed_segments, 1);
            }
        }
        assert_eq!(
            capture_scroll_finish(s, t, 1, size_of::<CaptureScrollInfo>() as u32, &mut info),
            OK
        );
        assert_eq!(info.completed_segments, 2);
        assert_eq!(capture_session_end(s, t, 1), OK);
        assert_eq!(capture_cancel_token_release(t), OK);

        // Commit segment 0 PNG, then cancel ticket for segment 1 before commit.
        assert_eq!(capture_cancel_token_new(s, 2, 0, &mut t), OK);
        assert_eq!(
            capture_scroll_pop_segment(s, t, 2, size_of::<CaptureScrollInfo>() as u32, &mut info),
            OK
        );
        assert_eq!(info.completed_segments, 1);
        assert_eq!(capture_prepare_png(s, t, 2), OK);
        let seg0_path = tmp.0.join("seg0.png");
        let seg0_bytes = seg0_path.to_str().unwrap().as_bytes();
        assert_eq!(
            capture_save_png_new(s, t, 2, seg0_bytes.as_ptr(), seg0_bytes.len() as u64),
            OK
        );
        assert_eq!(capture_session_end(s, t, 2), OK);
        assert_eq!(capture_cancel_token_release(t), OK);

        assert_eq!(capture_cancel_token_new(s, 3, 0, &mut t), OK);
        assert_eq!(
            capture_scroll_pop_segment(s, t, 3, size_of::<CaptureScrollInfo>() as u32, &mut info),
            OK
        );
        assert_eq!(info.completed_segments, 0);
        assert_eq!(capture_cancel_token_request(t), OK);
        assert_eq!(capture_prepare_png(s, t, 3), CANCELLED);
        assert_eq!(capture_session_end(s, t, 3), OK);
        assert_eq!(capture_cancel_token_release(t), OK);
        assert!(seg0_path.is_file());

        // Reverse scroll rejects with STITCH_REVERSE and blocks finish().
        assert_eq!(capture_cancel_token_new(s, 4, 0, &mut t), OK);
        let mut rev_cfg = cfg;
        rev_cfg.generation = 4;
        rev_cfg.max_segment_rows = 0;
        assert_eq!(capture_scroll_start(s, t, &rev_cfg), OK);
        let f_hi = CaptureScrollFrame {
            abi_major: 1,
            abi_minor: 4,
            struct_size: size_of::<CaptureScrollFrame>() as u32,
            width: w as u32,
            height: vh as u32,
            reserved: 0,
            generation: 4,
            stride: (w * 4) as u64,
            len: (w * vh * 4) as u64,
        };
        assert_eq!(
            capture_scroll_feed(
                s,
                t,
                &f_hi,
                doc[40 * w * 4..(40 + vh) * w * 4].as_ptr(),
                size_of::<CaptureScrollInfo>() as u32,
                &mut info
            ),
            OK
        );
        assert_eq!(
            capture_scroll_feed(
                s,
                t,
                &f_hi,
                doc[20 * w * 4..(20 + vh) * w * 4].as_ptr(),
                size_of::<CaptureScrollInfo>() as u32,
                &mut info
            ),
            STITCH_REVERSE
        );
        assert_eq!(
            capture_scroll_finish(s, t, 4, size_of::<CaptureScrollInfo>() as u32, &mut info),
            STITCH_REVERSE
        );
        assert_eq!(capture_session_end(s, t, 4), OK);
        assert_eq!(capture_cancel_token_release(t), OK);
        assert_eq!(capture_scroll_close(s), OK);

        assert_eq!(capture_session_close(s), OK);
        assert_eq!(capture_session_free(s), OK);
    }
    assert_eq!(capture_budget_used(), 0);
}
