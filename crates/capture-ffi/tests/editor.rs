use sightparcel_artifact::{read_canvas, verify_share_directory, ConversionConfidence};
use sightparcel_core::{Budget, Cancellation};
use sightparcel_ffi::*;
use std::{fs, path::Path, ptr, thread};

fn command(command: u32, generation: u64, version: u64) -> CaptureEdit {
    CaptureEdit {
        abi_major: 1,
        abi_minor: 1,
        struct_size: size_of::<CaptureEdit>() as u32,
        command,
        index: u32::MAX,
        rgba: 0xff0011ff,
        width16: 48,
        generation,
        version,
        count: 2,
        reserved: 0,
    }
}

fn path(p: &Path) -> (*const u8, u64) {
    let b = p.to_str().unwrap().as_bytes();
    (b.as_ptr(), b.len() as u64)
}

#[test]
fn edits_are_versioned_bounded_and_non_destructive() {
    let root = std::env::temp_dir().join(format!("sp-mac-edit-{}", std::process::id()));
    fs::create_dir(&root).unwrap();
    let old = root.join("a.capart");
    let new = root.join("b.capart");
    let share = root.join("share.capart");
    let (first, l1) = path(&old);
    let (second, l2) = path(&new);
    let (flat, l3) = path(&share);
    let mut s = ptr::null_mut();
    let mut t = ptr::null();
    let size = size_of::<CaptureEditorInfo>() as u32;
    let mut info = CaptureEditorInfo::default();
    let mut points = [
        CapturePoint { x16: 32, y16: 64 },
        CapturePoint { x16: 400, y16: 200 },
    ];
    let input = vec![255; 512 * 512 * 4];
    let desc = CaptureInput {
        abi_major: 1,
        abi_minor: 1,
        struct_size: 48,
        width: 512,
        height: 512,
        reserved: 0,
        generation: 1,
        stride: 2048,
        len: input.len() as u64,
    };
    // SAFETY: all handles and inputs outlive their calls. Threads join before
    // release. Every output uses distinct writable storage, invalid pointers
    // are null and passed only for documented rejection.
    unsafe {
        assert_eq!(capture_session_new(1, 1, 48, &mut s), OK);
        let end = |ticket, g| {
            assert_eq!(capture_session_end(s, ticket, g), OK);
            assert_eq!(capture_cancel_token_release(ticket), OK);
        };
        assert_eq!(capture_cancel_token_new(s, 1, 0, &mut t), OK);
        for bad in [
            b"/a\0.capart".as_slice(),
            b"/../a.capart",
            b"relative.capart",
            b"/bad\xff.capart",
            b"/foo.png",
        ] {
            assert_eq!(
                capture_editor_load(s, t, 1, bad.as_ptr(), bad.len() as u64),
                INVALID
            );
        }
        assert_eq!(capture_editor_load(s, t, 1, ptr::null(), 0), INVALID);
        assert_eq!(capture_session_ingest_rgba(s, t, &desc, input.as_ptr()), OK);
        assert_eq!(capture_editor_start(s, t, 1, 2), INVALID);
        assert_eq!(capture_editor_start(s, t, 1, 1), OK);
        assert_eq!(capture_editor_close(s), BUSY);
        let addr = s as usize;
        assert_eq!(
            thread::spawn(move || capture_editor_close(addr as *mut _))
                .join()
                .unwrap(),
            THREAD
        );
        let mut d = command(3, 1, 0);
        for (invalid, code) in [
            (
                CaptureEdit {
                    struct_size: 48,
                    ..d
                },
                VERSION,
            ),
            (CaptureEdit { abi_minor: 0, ..d }, VERSION),
            (
                CaptureEdit {
                    count: u64::MAX,
                    ..d
                },
                INVALID,
            ),
            (CaptureEdit { generation: 2, ..d }, STALE),
            (CaptureEdit { version: 1, ..d }, STALE),
            (CaptureEdit { index: 0, ..d }, INVALID),
        ] {
            assert_eq!(capture_editor_apply(s, t, &invalid, points.as_ptr()), code);
        }
        assert_eq!(capture_editor_apply(s, t, &d, ptr::null()), INVALID);
        // A single legal polyline would touch over a billion candidate
        // pixels. No history entry and no slow raster on failure.
        let zigzag: Vec<_> = [
            CapturePoint { x16: 0, y16: 0 },
            CapturePoint {
                x16: 8192,
                y16: 8192,
            },
        ]
        .repeat(4096);
        let heavy = CaptureEdit {
            command: 4,
            count: 8192,
            ..d
        };
        assert_eq!(capture_editor_apply(s, t, &heavy, zigzag.as_ptr()), LIMIT);
        assert_eq!(capture_editor_apply(s, t, &d, points.as_ptr()), OK);
        assert_eq!(capture_editor_render(s, t, 1, 1, &mut info), VERSION);
        assert_eq!(capture_editor_render(s, t, 1, size, &mut info), OK);
        assert_eq!((info.version, info.layers, info.assumed_srgb), (1, 1, 1));
        assert_eq!(capture_editor_save(s, t, 1, 0, 1, flat, l3), STALE);
        assert_eq!(capture_editor_save(s, t, 1, 1, 0, first, l1), OK);
        end(t, 1);
        assert_eq!(capture_editor_close(s), OK);
        let bytes = fs::read(old.join("manifest.json")).unwrap();
        assert_eq!(capture_cancel_token_new(s, 2, 0, &mut t), OK);
        assert_eq!(capture_editor_load(s, t, 2, first, l1), OK);
        points[1].x16 = 699;
        d.generation = 2;
        d.index = 0;
        assert_eq!(capture_editor_apply(s, t, &d, points.as_ptr()), OK);
        assert_eq!(capture_editor_render(s, t, 2, size, &mut info), OK);
        assert_eq!(capture_editor_apply(s, t, &d, points.as_ptr()), STALE);
        let nested = old.join("resources/nested.capart");
        let (p, n) = path(&nested);
        assert_eq!(capture_editor_save(s, t, 2, 1, 1, p, n), INVALID);
        assert!(!nested.exists());
        assert_eq!(capture_editor_save(s, t, 2, 1, 0, second, l2), OK);
        end(t, 2);
        let budget = Budget::default();
        let c = Cancellation::default();
        let (a, original) = read_canvas(&old, &budget, &c).unwrap();
        let (b, copy) = read_canvas(&new, &budget, &c).unwrap();
        assert_eq!(a.artifact_id, b.artifact_id);
        assert_ne!(a.revision_id, b.revision_id);
        assert_eq!((a.revision, b.revision), (1, 2));
        assert_eq!(original.bytes(), copy.bytes());
        assert_eq!(
            b.source.as_ref().unwrap().conversion_confidence,
            ConversionConfidence::AssumedSrgb
        );
        assert_eq!(a.annotations[0].id, b.annotations[0].id);
        assert_ne!(a.annotations[0].geometry, b.annotations[0].geometry);
        for g in 3..=5 {
            assert_eq!(capture_cancel_token_new(s, g, 0, &mut t), OK);
            assert_eq!(capture_editor_render(s, t, g, size, &mut info), OK);
            match g {
                3 => {
                    assert_eq!(capture_cancel_token_request(t), OK);
                    assert_eq!(capture_editor_save(s, t, g, 1, 1, flat, l3), CANCELLED);
                    assert!(!share.exists());
                }
                4 => assert_eq!(capture_editor_save(s, t, g, 1, 1, flat, l3), OK),
                _ => assert_eq!(capture_editor_save(s, t, g, 1, 0, first, l1), EXISTS),
            }
            end(t, g);
        }
        let (_, expected) = sightparcel_artifact::render_directory(&new, &budget, &c).unwrap();
        let m = verify_share_directory(
            &share,
            &expected,
            &[
                a.artifact_id.as_str(),
                a.revision_id.as_str(),
                b.revision_id.as_str(),
            ],
            &budget,
            &c,
        )
        .unwrap();
        assert_eq!(m.revision, 1);
        assert_eq!(bytes, fs::read(old.join("manifest.json")).unwrap());
        // The opened path now points at another valid revision. Do not
        // silently rebase the pending edit onto the changed document.
        fs::rename(&old, root.join("moved.capart")).unwrap();
        fs::rename(&new, &old).unwrap();
        assert_eq!(capture_cancel_token_new(s, 6, 0, &mut t), OK);
        assert_eq!(capture_editor_render(s, t, 6, size, &mut info), OK);
        assert_eq!(capture_editor_save(s, t, 6, 1, 0, second, l2), STALE);
        assert!(!new.exists());
        end(t, 6);
        assert_eq!(capture_cancel_token_new(s, 7, 0, &mut t), OK);
        assert_eq!(capture_editor_render(s, t, 7, size, &mut info), OK);
        assert_eq!(capture_prepare_png(s, t, 7), OK);
        let nested = old.join("resources/nested.png");
        let (p, n) = path(&nested);
        assert_eq!(capture_save_png_new(s, t, 7, p, n), INVALID);
        assert!(!nested.exists());
        end(t, 7);
        assert_eq!(capture_editor_close(s), OK);
        assert_eq!(capture_session_close(s), OK);
        assert_eq!(capture_session_free(s), OK);
        assert_eq!(capture_budget_used(), 0);
    }
    fs::remove_dir_all(root).unwrap();
}

#[test]
fn inline_geometry_is_local_bounded_and_versioned() {
    assert_eq!(size_of::<CaptureGeometryInfo>(), 40);
    assert_eq!(size_of::<CaptureAnnotation>(), 72);
    let mut s = ptr::null_mut();
    let (w, h) = (100usize, 60usize);
    let input = vec![255u8; w * h * 4];
    let desc = CaptureInput {
        abi_major: 1,
        abi_minor: 5,
        struct_size: size_of::<CaptureInput>() as u32,
        width: w as u32,
        height: h as u32,
        reserved: 0,
        generation: 1,
        stride: (w * 4) as u64,
        len: input.len() as u64,
    };
    let info_size = size_of::<CaptureEditorInfo>() as u32;
    let geom_size = size_of::<CaptureGeometryInfo>() as u32;
    let mut info = CaptureEditorInfo::default();
    let mut g = CaptureGeometryInfo::default();
    let mut items = [CaptureAnnotation::default(); 4];
    let mut pts = [CapturePoint { x16: 0, y16: 0 }; 3];
    let mut got_items = 0u64;
    let mut got_points = 0u64;
    let mut d = CaptureEdit {
        abi_major: 1,
        abi_minor: 5,
        struct_size: size_of::<CaptureEdit>() as u32,
        command: 1,
        index: u32::MAX,
        rgba: 0x112233ff,
        width16: 48,
        generation: 2,
        version: 0,
        count: 2,
        reserved: 0,
    };
    // SAFETY: live owner handles and independent test storage throughout; each
    // ticket is ended before the next one begins, as required by the ABI.
    unsafe {
        assert_eq!(
            capture_session_new(1, 5, size_of::<CaptureInput>() as u32, &mut s),
            OK
        );

        // Ticket 1: transfer the selection into the editor and render the empty document.
        let mut t1 = ptr::null();
        assert_eq!(capture_cancel_token_new(s, 1, 0, &mut t1), OK);
        assert_eq!(
            capture_session_ingest_rgba(s, t1, &desc, input.as_ptr()),
            OK
        );
        assert_eq!(capture_editor_start(s, t1, 1, 0), OK);
        assert_eq!(
            capture_editor_geometry_info(s, t1, 1, geom_size, &mut g),
            STALE
        );
        assert_eq!(capture_editor_render(s, t1, 1, info_size, &mut info), OK);
        assert_eq!(
            capture_editor_geometry_info(s, t1, 1, geom_size - 1, &mut g),
            VERSION
        );
        assert_eq!(
            capture_editor_geometry_info(s, t1, 1, geom_size, &mut g),
            OK
        );
        assert_eq!(
            (
                g.version,
                g.items,
                g.points,
                g.width,
                g.height,
                g.assumed_srgb
            ),
            (0, 0, 0, 100, 60, 0)
        );
        assert_eq!(
            capture_editor_geometry_copy(
                s,
                t1,
                1,
                std::ptr::null_mut(),
                0,
                std::ptr::null_mut(),
                0,
                &mut got_items,
                &mut got_points,
            ),
            OK
        );
        assert_eq!((got_items, got_points), (0, 0));
        assert_eq!(capture_session_end(s, t1, 1), OK);
        assert_eq!(capture_cancel_token_release(t1), OK);

        // Ticket 2: append rect, line, arrow and a three-point pen before rendering.
        let mut t2 = ptr::null();
        assert_eq!(capture_cancel_token_new(s, 2, 0, &mut t2), OK);
        let rect = [
            CapturePoint { x16: 16, y16: 32 },
            CapturePoint { x16: 320, y16: 256 },
        ];
        assert_eq!(capture_editor_apply(s, t2, &d, rect.as_ptr()), OK);
        let line = [
            CapturePoint { x16: 100, y16: 200 },
            CapturePoint { x16: 600, y16: 200 },
        ];
        d.command = 2;
        d.version = 1;
        assert_eq!(capture_editor_apply(s, t2, &d, line.as_ptr()), OK);
        let arrow = [
            CapturePoint { x16: 200, y16: 300 },
            CapturePoint { x16: 700, y16: 420 },
        ];
        d.command = 3;
        d.version = 2;
        assert_eq!(capture_editor_apply(s, t2, &d, arrow.as_ptr()), OK);
        let pen = [
            CapturePoint { x16: 10, y16: 10 },
            CapturePoint { x16: 20, y16: 30 },
            CapturePoint { x16: 40, y16: 50 },
        ];
        d.command = 4;
        d.version = 3;
        d.count = 3;
        d.rgba = 0x00ff00ff;
        d.width16 = 96;
        assert_eq!(capture_editor_apply(s, t2, &d, pen.as_ptr()), OK);
        // Geometry stays stale until this ticket renders the new version.
        assert_eq!(
            capture_editor_geometry_info(s, t2, 2, geom_size, &mut g),
            STALE
        );
        assert_eq!(capture_editor_render(s, t2, 2, info_size, &mut info), OK);
        assert_eq!(
            capture_editor_geometry_info(s, t2, 2, geom_size, &mut g),
            OK
        );
        assert_eq!((g.version, g.items, g.points), (4, 4, 3));

        // Insufficient capacity reports the required lengths before writing.
        assert_eq!(
            capture_editor_geometry_copy(
                s,
                t2,
                2,
                items.as_mut_ptr(),
                3,
                pts.as_mut_ptr(),
                2,
                &mut got_items,
                &mut got_points,
            ),
            CAPACITY
        );
        assert_eq!((got_items, got_points), (4, 3));
        assert_eq!(
            capture_editor_geometry_copy(
                s,
                t2,
                2,
                std::ptr::null_mut(),
                4,
                pts.as_mut_ptr(),
                3,
                &mut got_items,
                &mut got_points,
            ),
            INVALID
        );
        assert_eq!(
            capture_editor_geometry_copy(
                s,
                t2,
                2,
                items.as_mut_ptr(),
                4,
                std::ptr::null_mut(),
                3,
                &mut got_items,
                &mut got_points,
            ),
            INVALID
        );
        assert_eq!(
            capture_editor_geometry_copy(
                s,
                t2,
                2,
                items.as_mut_ptr(),
                4,
                pts.as_mut_ptr(),
                3,
                &mut got_items,
                &mut got_points,
            ),
            OK
        );
        assert_eq!((got_items, got_points), (4, 3));
        assert_eq!(
            (
                items[0].kind,
                items[0].index,
                items[0].stroke_width16,
                items[0].rgba,
                items[0].x0_16,
                items[0].y0_16,
                items[0].x1_16,
                items[0].y1_16,
            ),
            (1, 0, 48, 0x112233ff, 16, 32, 320, 256)
        );
        assert_eq!(
            (
                items[1].kind,
                items[1].x0_16,
                items[1].y0_16,
                items[1].x1_16,
                items[1].y1_16
            ),
            (2, 100, 200, 600, 200)
        );
        assert_eq!(
            (
                items[2].kind,
                items[2].x0_16,
                items[2].y0_16,
                items[2].x1_16,
                items[2].y1_16
            ),
            (3, 200, 300, 700, 420)
        );
        assert_eq!(
            (
                items[3].kind,
                items[3].point_offset,
                items[3].point_count,
                items[3].rgba,
                items[3].stroke_width16,
                items[3].x0_16,
                items[3].y1_16,
            ),
            (4, 0, 3, 0x00ff00ff, 96, 10, 50)
        );
        assert_eq!(
            (pts[0].x16, pts[0].y16, pts[2].x16, pts[2].y16),
            (10, 10, 40, 50)
        );
        assert_eq!(capture_session_end(s, t2, 2), OK);
        assert_eq!(capture_cancel_token_release(t2), OK);

        // Ticket 3: replace the arrow at index 2 and undo back on ticket 4.
        let mut t3 = ptr::null();
        assert_eq!(capture_cancel_token_new(s, 3, 0, &mut t3), OK);
        let moved = [
            CapturePoint { x16: 220, y16: 310 },
            CapturePoint { x16: 780, y16: 480 },
        ];
        d.command = 3;
        d.version = 4;
        d.index = 2;
        d.generation = 3;
        d.count = 2;
        assert_eq!(capture_editor_apply(s, t3, &d, moved.as_ptr()), OK);
        assert_eq!(capture_editor_render(s, t3, 3, info_size, &mut info), OK);
        assert_eq!(
            capture_editor_geometry_copy(
                s,
                t3,
                3,
                items.as_mut_ptr(),
                4,
                pts.as_mut_ptr(),
                3,
                &mut got_items,
                &mut got_points,
            ),
            OK
        );
        assert_eq!(
            (
                items[2].x0_16,
                items[2].y0_16,
                items[2].x1_16,
                items[2].y1_16
            ),
            (220, 310, 780, 480)
        );
        assert_eq!(capture_session_end(s, t3, 3), OK);
        assert_eq!(capture_cancel_token_release(t3), OK);

        let mut t4 = ptr::null();
        assert_eq!(capture_cancel_token_new(s, 4, 0, &mut t4), OK);
        d.command = 5;
        d.version = 5;
        d.index = u32::MAX;
        d.generation = 4;
        d.count = 0;
        assert_eq!(capture_editor_apply(s, t4, &d, std::ptr::null()), OK);
        assert_eq!(capture_editor_render(s, t4, 4, info_size, &mut info), OK);
        assert_eq!(
            capture_editor_geometry_copy(
                s,
                t4,
                4,
                items.as_mut_ptr(),
                4,
                pts.as_mut_ptr(),
                3,
                &mut got_items,
                &mut got_points,
            ),
            OK
        );
        assert_eq!(
            (
                items[2].x0_16,
                items[2].y0_16,
                items[2].x1_16,
                items[2].y1_16
            ),
            (200, 300, 700, 420)
        );
        assert_eq!(capture_session_end(s, t4, 4), OK);
        assert_eq!(capture_cancel_token_release(t4), OK);

        // Ticket 5: a newer minor is rejected while ABI 1.5 is accepted.
        let mut t5 = ptr::null();
        assert_eq!(capture_cancel_token_new(s, 5, 0, &mut t5), OK);
        d.command = 6;
        d.version = 6;
        d.generation = 5;
        assert_eq!(
            capture_editor_apply(s, t5, &CaptureEdit { abi_minor: 6, ..d }, pts.as_ptr()),
            VERSION
        );
        assert_eq!(capture_editor_apply(s, t5, &d, std::ptr::null()), OK);
        assert_eq!(capture_session_end(s, t5, 5), OK);
        assert_eq!(capture_cancel_token_release(t5), OK);

        assert_eq!(capture_editor_close(s), OK);
        assert_eq!(capture_session_close(s), OK);
        assert_eq!(capture_session_free(s), OK);
    }
}
