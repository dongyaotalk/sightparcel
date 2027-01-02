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

        // Ticket 5: a newer minor is rejected while earlier minors stay accepted.
        let mut t5 = ptr::null();
        assert_eq!(capture_cancel_token_new(s, 5, 0, &mut t5), OK);
        d.command = 6;
        d.version = 6;
        d.generation = 5;
        assert_eq!(
            capture_editor_apply(s, t5, &CaptureEdit { abi_minor: 7, ..d }, pts.as_ptr()),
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

fn edit_v2(command: u32, generation: u64, version: u64) -> CaptureEditV2 {
    CaptureEditV2 {
        abi_major: 1,
        abi_minor: 6,
        struct_size: size_of::<CaptureEditV2>() as u32,
        command,
        index: u32::MAX,
        rgba: 0xff8000ff,
        fill_rgba: 0,
        width16: 48,
        flags: 0,
        aux: 0,
        reserved: 0,
        reserved2: 0,
        generation,
        version,
        count: 2,
        text_len: 0,
        mask_len: 0,
        mask_width: 0,
        mask_height: 0,
        reserved3: 0,
        reserved4: 0,
    }
}

#[test]
fn ux04_v2_annotations_text_masks_undo_save_and_reopen() {
    let root = std::env::temp_dir().join(format!("sp-mac-ux04-ffi-{}", std::process::id()));
    fs::create_dir(&root).unwrap();
    let editable = root.join("tools.capart");
    let (ed_path, ed_len) = path(&editable);
    let pixels = vec![[20u8, 40, 60, 255]; 64 * 64].concat();
    let desc = CaptureInput {
        abi_major: 1,
        abi_minor: 6,
        struct_size: 48,
        width: 64,
        height: 64,
        reserved: 0,
        generation: 1,
        stride: 64 * 4,
        len: pixels.len() as u64,
    };
    let mask_bytes = vec![255u8; 16];
    let text_bytes = b"abc";
    let mut s = ptr::null_mut();
    let mut t = ptr::null();
    unsafe {
        assert_eq!(capture_session_new(1, 6, 48, &mut s), OK);
        let mut gen = 1u64;
        assert_eq!(capture_cancel_token_new(s, 1, 0, &mut t), OK);
        assert_eq!(
            capture_session_ingest_rgba(s, t, &desc, pixels.as_ptr()),
            OK
        );
        assert_eq!(capture_editor_start(s, t, 1, 1), OK);
        let mut version = 0u64;
        let mut apply = |command: u32,
                         index: u32,
                         pts: &[CapturePoint],
                         rgba: u32,
                         fill: u32,
                         aux: u32,
                         text: &[u8],
                         mask: &[u8],
                         mw: u32,
                         mh: u32| {
            let mut d = edit_v2(command, gen, version);
            d.index = index;
            d.rgba = rgba;
            d.flags = if fill != 0 { 1 } else { 0 };
            d.fill_rgba = fill;
            d.aux = aux;
            d.count = pts.len() as u64;
            d.text_len = text.len() as u64;
            d.mask_len = mask.len() as u64;
            d.mask_width = mw;
            d.mask_height = mh;
            let tp = if text.is_empty() {
                ptr::null()
            } else {
                text.as_ptr()
            };
            let mp = if mask.is_empty() {
                ptr::null()
            } else {
                mask.as_ptr()
            };
            assert_eq!(capture_editor_apply_v2(s, t, &d, pts.as_ptr(), tp, mp), OK);
            version += 1;
        };
        // Ellipse, highlight, steps 1/2, mosaic, and text with mask.
        apply(
            8,
            u32::MAX,
            &[
                CapturePoint { x16: 32, y16: 32 },
                CapturePoint { x16: 128, y16: 128 },
            ],
            0xff0000ff,
            0x0000ffff,
            0,
            &[],
            &[],
            0,
            0,
        );
        apply(
            9,
            u32::MAX,
            &[
                CapturePoint { x16: 192, y16: 32 },
                CapturePoint { x16: 320, y16: 160 },
            ],
            0xffff00b3,
            0xffff0066,
            0,
            &[],
            &[],
            0,
            0,
        );
        apply(
            11,
            u32::MAX,
            &[
                CapturePoint { x16: 384, y16: 32 },
                CapturePoint { x16: 448, y16: 96 },
            ],
            0xff8000ff,
            0,
            1,
            &[],
            &[],
            0,
            0,
        );
        apply(
            11,
            u32::MAX,
            &[
                CapturePoint { x16: 480, y16: 32 },
                CapturePoint { x16: 544, y16: 96 },
            ],
            0xff8000ff,
            0,
            2,
            &[],
            &[],
            0,
            0,
        );
        apply(
            10,
            u32::MAX,
            &[
                CapturePoint { x16: 32, y16: 192 },
                CapturePoint { x16: 160, y16: 320 },
            ],
            0xff0000ff,
            0,
            4,
            &[],
            &[],
            0,
            0,
        );
        apply(
            12,
            u32::MAX,
            &[
                CapturePoint { x16: 800, y16: 800 },
                CapturePoint { x16: 832, y16: 832 },
            ],
            0x00ff00ff,
            0,
            320,
            text_bytes,
            &mask_bytes,
            2,
            2,
        );

        // Geometry v2 requires a rendered preview of this exact version.
        let mut info = CaptureEditorInfo::default();
        let isz = size_of::<CaptureEditorInfo>() as u32;
        assert_eq!(capture_editor_render(s, t, gen, isz, &mut info), OK);
        // Geometry v2 reports all six layers, masks and UTF-8 text.
        let mut g = CaptureGeometryInfoV2::default();
        let gs = size_of::<CaptureGeometryInfoV2>() as u32;
        assert_eq!(capture_editor_geometry_info_v2(s, t, gen, gs, &mut g), OK);
        assert_eq!(
            (g.version, g.items, g.points, g.text_bytes),
            (version, 6, 0, 3)
        );
        assert_eq!((g.width, g.height, g.assumed_srgb), (64, 64, 1));
        let mut records = vec![CaptureAnnotationV2::default(); g.items as usize];
        let mut text_out = vec![0u8; g.text_bytes as usize];
        let mut got_items = 0u64;
        let mut got_points = 0u64;
        let mut got_text = 0u64;
        assert_eq!(
            capture_editor_geometry_copy_v2(
                s,
                t,
                gen,
                records.as_mut_ptr(),
                g.items,
                ptr::null_mut(),
                0,
                text_out.as_mut_ptr(),
                g.text_bytes,
                &mut got_items,
                &mut got_points,
                &mut got_text
            ),
            OK
        );
        assert_eq!((got_items, got_points, got_text), (6, 0, 3));
        assert_eq!(
            records.iter().map(|r| r.kind).collect::<Vec<_>>(),
            vec![8, 9, 11, 11, 10, 12]
        );
        assert!(records[0].flags & 1 != 0 && records[0].fill_rgba == 0x0000ffff);
        assert_eq!(records[2].aux, 1);
        assert_eq!(records[3].aux, 2);
        assert_eq!(records[4].aux, 4);
        assert_eq!(
            (
                records[5].aux,
                records[5].mask_width,
                records[5].mask_height
            ),
            (320, 2, 2)
        );
        assert_eq!(&text_out, text_bytes);
        // Mask copy capacity probe and exact bytes.
        let mut mask_out = 0u64;
        assert_eq!(
            capture_editor_mask_copy(s, t, gen, 5, ptr::null_mut(), 0, &mut mask_out),
            CAPACITY
        );
        assert_eq!(mask_out, 16);
        let mut mask_copy = vec![0u8; 16];
        assert_eq!(
            capture_editor_mask_copy(s, t, gen, 5, mask_copy.as_mut_ptr(), 16, &mut mask_out),
            OK
        );
        assert_eq!(mask_copy, mask_bytes);
        assert_eq!(
            capture_editor_mask_copy(s, t, gen, 0, mask_copy.as_mut_ptr(), 16, &mut mask_out),
            INVALID
        );

        // Inspect rendered pixel effects + raw copy from the render above.
        assert_eq!((info.version, info.layers), (version, 6));
        let mut raw = vec![0u8; 64 * 64 * 4];
        let mut n = 0u64;
        assert_eq!(
            capture_result_copy_rgba(s, t, gen, raw.as_mut_ptr(), raw.len() as u64, &mut n),
            OK
        );
        assert_eq!(n as usize, raw.len());
        let px = |buf: &[u8], x: usize, y: usize| -> [u8; 4] {
            let i = (y * 64 + x) * 4;
            buf[i..i + 4].try_into().unwrap()
        };
        assert_eq!(px(&raw, 50, 50), [0, 255, 0, 255]);
        assert_eq!(px(&raw, 0, 0), [20, 40, 60, 255]);
        let after_text = raw.clone();
        // Rotate the ticket (as the worker does per command) before mutating again.
        assert_eq!(capture_session_end(s, t, gen), OK);
        assert_eq!(capture_cancel_token_release(t), OK);
        gen += 1;
        assert_eq!(capture_cancel_token_new(s, gen, 0, &mut t), OK);

        // Invalid v2 requests do not mutate history: step >999, non-square step,
        // mosaic block out of range, fill on mosaic, text missing/wrong mask.
        let mut bad = edit_v2(11, gen, version);
        bad.aux = 1000;
        let sq = [
            CapturePoint { x16: 0, y16: 0 },
            CapturePoint { x16: 64, y16: 64 },
        ];
        assert_eq!(
            capture_editor_apply_v2(s, t, &bad, sq.as_ptr(), ptr::null(), ptr::null()),
            INVALID
        );
        bad.aux = 1;
        bad.count = 2;
        let nonsq = [
            CapturePoint { x16: 0, y16: 0 },
            CapturePoint { x16: 64, y16: 80 },
        ];
        assert_eq!(
            capture_editor_apply_v2(s, t, &bad, nonsq.as_ptr(), ptr::null(), ptr::null()),
            INVALID
        );
        let mut bad = edit_v2(10, gen, version);
        bad.aux = 1;
        assert_eq!(
            capture_editor_apply_v2(s, t, &bad, sq.as_ptr(), ptr::null(), ptr::null()),
            INVALID
        );
        bad.aux = 4;
        bad.flags = 1;
        bad.fill_rgba = 0xff00ffff;
        assert_eq!(
            capture_editor_apply_v2(s, t, &bad, sq.as_ptr(), ptr::null(), ptr::null()),
            INVALID
        );
        let mut bad = edit_v2(12, gen, version);
        bad.aux = 320;
        bad.text_len = 3;
        bad.mask_len = 0;
        bad.count = 2;
        let tbox = [
            CapturePoint { x16: 0, y16: 0 },
            CapturePoint { x16: 32, y16: 32 },
        ];
        assert_eq!(
            capture_editor_apply_v2(s, t, &bad, tbox.as_ptr(), text_bytes.as_ptr(), ptr::null()),
            INVALID
        );
        bad.mask_len = 16;
        bad.mask_width = 2;
        bad.mask_height = 3;
        assert_eq!(
            capture_editor_apply_v2(
                s,
                t,
                &bad,
                tbox.as_ptr(),
                text_bytes.as_ptr(),
                mask_bytes.as_ptr()
            ),
            INVALID
        );
        // Undo removes the text, redo restores it with the same mask resource.
        let mut d = edit_v2(5, gen, version);
        d.count = 0;
        d.text_len = 0;
        d.mask_len = 0;
        assert_eq!(
            capture_editor_apply_v2(s, t, &d, ptr::null(), ptr::null(), ptr::null()),
            OK
        );
        version += 1;
        assert_eq!(capture_editor_render(s, t, gen, isz, &mut info), OK);
        let mut raw2 = vec![0u8; raw.len()];
        assert_eq!(
            capture_result_copy_rgba(s, t, gen, raw2.as_mut_ptr(), raw2.len() as u64, &mut n),
            OK
        );
        let i50 = (50 * 64 + 50) * 4;
        assert_eq!(&raw2[i50..i50 + 4], &[20, 40, 60, 255]);
        assert_eq!(capture_session_end(s, t, gen), OK);
        assert_eq!(capture_cancel_token_release(t), OK);
        gen += 1;
        assert_eq!(capture_cancel_token_new(s, gen, 0, &mut t), OK);
        let mut d = edit_v2(6, gen, version);
        d.count = 0;
        d.text_len = 0;
        d.mask_len = 0;
        assert_eq!(
            capture_editor_apply_v2(s, t, &d, ptr::null(), ptr::null(), ptr::null()),
            OK
        );
        version += 1;
        assert_eq!(capture_editor_render(s, t, gen, isz, &mut info), OK);
        assert_eq!(
            capture_result_copy_rgba(s, t, gen, raw2.as_mut_ptr(), raw2.len() as u64, &mut n),
            OK
        );
        assert_eq!(raw2, after_text);

        assert_eq!(capture_session_end(s, t, gen), OK);
        assert_eq!(capture_cancel_token_release(t), OK);
        gen += 1;
        assert_eq!(capture_cancel_token_new(s, gen, 0, &mut t), OK);
        // Move text with mask_len == 0: same mask resource reused, pixels move.
        let mut moved = edit_v2(12, gen, version);
        moved.index = 5;
        moved.rgba = 0x00ff00ff;
        moved.aux = 320;
        moved.text_len = 3;
        let moved_box = [
            CapturePoint { x16: 864, y16: 864 },
            CapturePoint { x16: 896, y16: 896 },
        ];
        assert_eq!(
            capture_editor_apply_v2(
                s,
                t,
                &moved,
                moved_box.as_ptr(),
                text_bytes.as_ptr(),
                ptr::null()
            ),
            OK
        );
        version += 1;
        assert_eq!(capture_editor_render(s, t, gen, isz, &mut info), OK);
        assert_eq!(
            capture_result_copy_rgba(s, t, gen, raw.as_mut_ptr(), raw.len() as u64, &mut n),
            OK
        );
        assert_eq!(px(&raw, 54, 54), [0, 255, 0, 255]);
        assert_eq!(px(&raw, 50, 50), [20, 40, 60, 255]);
        let moved_pixels = raw.clone();
        let mut g2 = CaptureGeometryInfoV2::default();
        assert_eq!(capture_editor_geometry_info_v2(s, t, gen, gs, &mut g2), OK);
        let mut r2 = vec![CaptureAnnotationV2::default(); g2.items as usize];
        let mut t2 = vec![0u8; g2.text_bytes as usize];
        assert_eq!(
            capture_editor_geometry_copy_v2(
                s,
                t,
                gen,
                r2.as_mut_ptr(),
                g2.items,
                ptr::null_mut(),
                0,
                t2.as_mut_ptr(),
                g2.text_bytes,
                &mut got_items,
                &mut got_points,
                &mut got_text
            ),
            OK
        );
        assert_eq!(r2[5].mask_width, 2);
        let mut mc2 = vec![0u8; 16];
        assert_eq!(
            capture_editor_mask_copy(s, t, gen, 5, mc2.as_mut_ptr(), 16, &mut mask_out),
            OK
        );
        assert_eq!(mc2, mask_bytes);

        // Save editable, reopen, and verify geometry/mask/rendered pixels match.
        assert_eq!(
            capture_editor_save(s, t, gen, version, 0, ed_path, ed_len),
            OK
        );
        assert_eq!(capture_session_end(s, t, gen), OK);
        assert_eq!(capture_cancel_token_release(t), OK);
        assert_eq!(capture_editor_close(s), OK);
        gen += 1;
        assert_eq!(capture_cancel_token_new(s, gen, 0, &mut t), OK);
        assert_eq!(capture_editor_load(s, t, gen, ed_path, ed_len), OK);
        assert_eq!(capture_editor_render(s, t, gen, isz, &mut info), OK);
        let mut reopened = vec![0u8; moved_pixels.len()];
        assert_eq!(
            capture_result_copy_rgba(
                s,
                t,
                gen,
                reopened.as_mut_ptr(),
                reopened.len() as u64,
                &mut n
            ),
            OK
        );
        assert_eq!(reopened, moved_pixels, "reopen renders identical pixels");
        assert_eq!(capture_editor_geometry_info_v2(s, t, gen, gs, &mut g2), OK);
        assert_eq!(g2.items, 6);
        let mut reopened_mask = vec![0u8; 16];
        assert_eq!(
            capture_editor_mask_copy(s, t, gen, 5, reopened_mask.as_mut_ptr(), 16, &mut mask_out),
            OK
        );
        assert_eq!(reopened_mask, mask_bytes);
        assert_eq!(
            capture_editor_mask_copy(s, t, gen, 5, ptr::null_mut(), 0, &mut mask_out),
            CAPACITY
        );
        assert_eq!(capture_session_end(s, t, gen), OK);
        assert_eq!(capture_cancel_token_release(t), OK);
        assert_eq!(capture_editor_close(s), OK);
        let budget = Budget::default();
        let (manifest, _, masks) = sightparcel_artifact::read_canvas_with_masks(
            &editable,
            &budget,
            &Cancellation::default(),
        )
        .unwrap();
        assert!(manifest
            .required_features
            .contains(&"annotations-2".to_string()));
        assert_eq!(masks.len(), 1);
        assert_eq!(masks.values().next().unwrap().bytes(), &mask_bytes[..]);
        drop((raw, raw2, reopened, moved_pixels, manifest, masks));
        assert_eq!(capture_session_close(s), OK);
        assert_eq!(capture_session_free(s), OK);
        assert_eq!(capture_budget_used(), 0);
    }
    fs::remove_dir_all(root).unwrap();
}

#[test]
fn ux042_ffi_mask_lifecycle_cancel_invalid_and_editable_current_only() {
    let root = std::env::temp_dir().join(format!("sp-mac-ux042-ffi-{}", std::process::id()));
    fs::create_dir(&root).unwrap();
    let editable = root.join("final.capart");
    let (ed_path, ed_len) = path(&editable);
    let side = 64u32;
    let pixels = vec![[40u8, 80, 120, 255]; (side * side) as usize].concat();
    let desc = CaptureInput {
        abi_major: 1,
        abi_minor: 6,
        struct_size: 48,
        width: side,
        height: side,
        reserved: 0,
        generation: 1,
        stride: u64::from(side * 4),
        len: pixels.len() as u64,
    };
    let good_mask = vec![255u8; (side * side * 4) as usize];
    let mut bad_mask = vec![0u8; (side * side * 4) as usize];
    bad_mask[0..4].copy_from_slice(&[34, 56, 78, 180]);
    let text = b"x";
    let pts = [
        CapturePoint { x16: 0, y16: 0 },
        CapturePoint {
            x16: i64::from(side) * 16,
            y16: i64::from(side) * 16,
        },
    ];
    let mut s = ptr::null_mut();
    let mut t = ptr::null();
    unsafe {
        assert_eq!(capture_session_new(1, 6, 48, &mut s), OK);
        assert_eq!(capture_cancel_token_new(s, 1, 0, &mut t), OK);
        assert_eq!(
            capture_session_ingest_rgba(s, t, &desc, pixels.as_ptr()),
            OK
        );
        assert_eq!(capture_editor_start(s, t, 1, 1), OK);
        let mut version = 0u64;
        let apply_text = |version: &mut u64, index: u32, mask: &[u8]| -> i32 {
            let mut d = edit_v2(12, 1, *version);
            d.index = index;
            d.rgba = 0xff8000ff;
            d.aux = 320;
            d.count = 2;
            d.text_len = text.len() as u64;
            d.mask_len = mask.len() as u64;
            d.mask_width = side;
            d.mask_height = side;
            let code =
                capture_editor_apply_v2(s, t, &d, pts.as_ptr(), text.as_ptr(), mask.as_ptr());
            if code == OK {
                *version += 1;
            }
            code
        };
        assert_eq!(apply_text(&mut version, u32::MAX, &good_mask), OK);
        for _ in 0..299 {
            assert_eq!(apply_text(&mut version, 0, &good_mask), OK);
        }
        let budget_300 = capture_budget_used();
        for _ in 0..10 {
            assert_eq!(apply_text(&mut version, 0, &good_mask), OK);
        }
        let budget_310 = capture_budget_used();
        assert!(
            budget_310 <= budget_300,
            "evicting history keeps the mask ledger bounded: {budget_300} -> {budget_310}"
        );
        for _ in 0..256 {
            let mut d = edit_v2(5, 1, version);
            d.count = 0;
            assert_eq!(
                capture_editor_apply_v2(s, t, &d, ptr::null(), ptr::null(), ptr::null()),
                OK
            );
            version += 1;
        }
        let budget_undo = capture_budget_used();
        assert_eq!(
            budget_undo, budget_300,
            "undo/redo-reachable masks stay live"
        );
        // New branch: the entire redo tail becomes unreachable and its masks are released.
        assert_eq!(apply_text(&mut version, 0, &good_mask), OK);
        let budget_branch = capture_budget_used();
        assert!(
            budget_branch + 3_000_000 < budget_300,
            "branching releases history-only masks: {budget_300} -> {budget_branch}"
        );
        // Invalid non-canonical mask pixels are rejected transactionally without budget growth.
        let before_bad = capture_budget_used();
        assert_eq!(apply_text(&mut version, 0, &bad_mask), INVALID);
        assert_eq!(capture_budget_used(), before_bad);
        let info_size = size_of::<CaptureEditorInfo>() as u32;
        let mut info = CaptureEditorInfo::default();
        assert_eq!(capture_editor_render(s, t, 1, info_size, &mut info), OK);
        let mut raw = vec![0u8; (side * side * 4) as usize];
        let mut copied = 0u64;
        assert_eq!(
            capture_result_copy_rgba(s, t, 1, raw.as_mut_ptr(), raw.len() as u64, &mut copied),
            OK
        );
        assert_eq!(copied as usize, raw.len());
        assert_eq!(&raw[0..4], &[255, 128, 0, 255]);
        assert_eq!(
            capture_editor_save(s, t, 1, version, 0, ed_path, ed_len),
            OK
        );
        assert_eq!(capture_session_end(s, t, 1), OK);
        assert_eq!(capture_cancel_token_release(t), OK);
        assert_eq!(capture_editor_close(s), OK);

        // Cancelled request before applying never installs a mask or changes the ledger.
        let mut t2 = ptr::null();
        assert_eq!(capture_cancel_token_new(s, 2, 0, &mut t2), OK);
        let mut ingest = desc;
        ingest.generation = 2;
        assert_eq!(
            capture_session_ingest_rgba(s, t2, &ingest, pixels.as_ptr()),
            OK
        );
        assert_eq!(capture_editor_start(s, t2, 2, 1), OK);
        let before_cancel = capture_budget_used();
        assert_eq!(capture_cancel_token_request(t2), OK);
        let mut d = edit_v2(12, 2, 0);
        d.rgba = 0xff8000ff;
        d.aux = 320;
        d.text_len = text.len() as u64;
        d.mask_len = good_mask.len() as u64;
        d.mask_width = side;
        d.mask_height = side;
        assert_eq!(
            capture_editor_apply_v2(s, t2, &d, pts.as_ptr(), text.as_ptr(), good_mask.as_ptr()),
            CANCELLED
        );
        assert_eq!(capture_budget_used(), before_cancel);
        assert_eq!(capture_session_end(s, t2, 2), OK);
        assert_eq!(capture_cancel_token_release(t2), OK);
        assert_eq!(capture_editor_close(s), OK);

        assert_eq!(capture_session_close(s), OK);
        assert_eq!(capture_session_free(s), OK);
        assert_eq!(capture_budget_used(), 0);
    }
    let budget = Budget::default();
    let (manifest, _, masks) =
        sightparcel_artifact::read_canvas_with_masks(&editable, &budget, &Cancellation::default())
            .unwrap();
    assert_eq!(manifest.annotations.len(), 1);
    assert_eq!(
        manifest
            .resources
            .iter()
            .filter(|r| r.role == sightparcel_artifact::ResourceRole::Mask)
            .count(),
        1
    );
    assert_eq!(masks.len(), 1);
    assert_eq!(masks.values().next().unwrap().bytes(), &good_mask[..]);
    fs::remove_dir_all(root).unwrap();
}
