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
