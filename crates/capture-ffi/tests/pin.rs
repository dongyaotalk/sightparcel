use sightparcel_ffi::*;
use std::{fs, ptr, thread};

const INPUT_SIZE: u32 = size_of::<CaptureInput>() as u32;
const INFO_SIZE: u32 = size_of::<CapturePinInfo>() as u32;
const VIEW_SIZE: u32 = size_of::<CapturePinViewOp>() as u32;

fn new_session() -> *mut CaptureSession {
    let mut s = ptr::null_mut();
    // SAFETY: exclusive writable slot on the owner thread.
    assert_eq!(unsafe { capture_session_new(1, 2, INPUT_SIZE, &mut s) }, OK);
    s
}

fn new_token(s: *mut CaptureSession, generation: u64) -> *const CaptureToken {
    let mut t = ptr::null();
    // SAFETY: live owner session and exclusive token slot.
    assert_eq!(
        unsafe { capture_cancel_token_new(s, generation, 0, &mut t) },
        OK
    );
    t
}

fn end_token(s: *mut CaptureSession, t: *const CaptureToken, generation: u64) {
    // SAFETY: active ticket belongs to this owner session.
    unsafe {
        assert_eq!(capture_session_end(s, t, generation), OK);
        assert_eq!(capture_cancel_token_release(t), OK);
    }
}

fn ingest_rgba(
    s: *mut CaptureSession,
    t: *const CaptureToken,
    generation: u64,
    w: u32,
    h: u32,
    rgba: &[u8],
) {
    let d = CaptureInput {
        abi_major: 1,
        abi_minor: 2,
        struct_size: INPUT_SIZE,
        width: w,
        height: h,
        reserved: 0,
        generation,
        stride: u64::from(w) * 4,
        len: rgba.len() as u64,
    };
    // SAFETY: borrowed synchronously for the call.
    assert_eq!(
        unsafe { capture_session_ingest_rgba(s, t, &d, rgba.as_ptr()) },
        OK
    );
}

#[test]
fn pin_abi_layout_shared_views_export_reedit_and_replace() {
    assert_eq!((INFO_SIZE, align_of::<CapturePinInfo>()), (88, 8));
    assert_eq!((VIEW_SIZE, align_of::<CapturePinViewOp>()), (48, 8));
    assert!(capture_api_version() >= (1 << 16) | 2);

    let s = new_session();
    let mut info = CapturePinInfo::default();
    let mut pins = 0u32;
    let mut sources = 0u32;
    let mut pinned_bytes = 0u64;

    let raw: Vec<u8> = (0..(16 * 12))
        .flat_map(|i| [(i & 255) as u8, 80, 160, 255])
        .collect();
    let root = std::env::temp_dir().join(format!("sp-ffi-pin-{}", std::process::id()));
    fs::create_dir(&root).unwrap();
    let exported = root.join("pin.png");
    let exp_bytes = exported.to_str().unwrap().as_bytes();

    // SAFETY: all handles and buffers remain live and disjoint across synchronous calls.
    unsafe {
        // Wrong-thread enforcement on pin close.
        let addr = s as usize;
        assert_eq!(
            thread::spawn(move || capture_pin_close_all(addr as *mut CaptureSession))
                .join()
                .unwrap(),
            THREAD
        );

        // 1. Ingest and create pin #1.
        let t1 = new_token(s, 1);
        ingest_rgba(s, t1, 1, 16, 12, &raw);
        assert_eq!(
            capture_pin_from_ingest(s, t1, 1, 100, 200, 0, 1, INFO_SIZE - 1, &mut info),
            VERSION
        );
        assert_eq!(
            capture_pin_from_ingest(s, t1, 1, 100, 200, 0, 2, INFO_SIZE, &mut info),
            INVALID
        );
        assert_eq!(
            capture_pin_from_ingest(s, t1, 1, 100, 200, 0, 1, INFO_SIZE, &mut info),
            OK
        );
        let p1 = info.pin_id;
        let s1 = info.source_id;
        assert_eq!(
            (info.width, info.height, info.origin_x, info.origin_y),
            (16, 12, 100, 200)
        );
        assert_eq!(
            (info.zoom_bp, info.opacity, info.visible, info.assumed_srgb),
            (10_000, 255, 1, 1)
        );
        assert_eq!(info.rgba_len, raw.len() as u64);
        end_token(s, t1, 1);

        // 2. Duplicate pin #1 -> shared source, zero additional bytes.
        let mut info2 = CapturePinInfo::default();
        assert_eq!(
            capture_pin_duplicate(s, p1, 300, 400, INFO_SIZE, &mut info2),
            OK
        );
        let p2 = info2.pin_id;
        assert_ne!(p1, p2);
        assert_eq!(info2.source_id, s1);
        assert_eq!((info2.origin_x, info2.origin_y), (300, 400));
        assert_eq!(
            capture_pin_counts(s, &mut pins, &mut sources, &mut pinned_bytes),
            OK
        );
        assert_eq!((pins, sources, pinned_bytes), (2, 1, raw.len() as u64));
        assert_eq!(capture_budget_used(), raw.len() as u64);

        // 3. Apply view commands (zoom, opacity, hide/show, viewport/pan, resize, reset) at zero extra bytes.
        let bad_ver = CapturePinViewOp {
            abi_major: 1,
            abi_minor: 1,
            struct_size: VIEW_SIZE,
            command: PIN_RESET,
            pin_id: p1,
            ..Default::default()
        };
        assert_eq!(capture_pin_view(s, &bad_ver, INFO_SIZE, &mut info), VERSION);
        let mut vop = CapturePinViewOp {
            abi_major: 1,
            abi_minor: 2,
            struct_size: VIEW_SIZE,
            command: PIN_SET_ZOOM,
            u0: 20_000,
            pin_id: p1,
            ..Default::default()
        };
        assert_eq!(capture_pin_view(s, &vop, INFO_SIZE, &mut info), OK);
        assert_eq!(
            (info.zoom_bp, info.viewport_w, info.viewport_h),
            (20_000, 32, 24)
        );
        vop.command = PIN_OPACITY;
        vop.u0 = 0;
        assert_eq!(capture_pin_view(s, &vop, INFO_SIZE, &mut info), INVALID);
        vop.u0 = 180;
        assert_eq!(capture_pin_view(s, &vop, INFO_SIZE, &mut info), OK);
        assert_eq!(info.opacity, 180);
        vop.command = PIN_VISIBLE;
        vop.u0 = 0;
        assert_eq!(capture_pin_view(s, &vop, INFO_SIZE, &mut info), OK);
        assert_eq!(info.visible, 0);
        vop.u0 = 1;
        assert_eq!(capture_pin_view(s, &vop, INFO_SIZE, &mut info), OK);
        assert_eq!(info.visible, 1);
        assert_eq!(capture_budget_used(), raw.len() as u64);

        // 4. Copy RGBA and export PNG from zoomed pin preserves original 16x12 pixels.
        let mut copy = vec![0u8; raw.len()];
        let mut copied = 0u64;
        assert_eq!(
            capture_pin_copy_rgba(
                s,
                p1,
                copy.as_mut_ptr(),
                (raw.len() - 1) as u64,
                &mut copied
            ),
            CAPACITY
        );
        assert_eq!(copied, raw.len() as u64);
        assert_eq!(
            capture_pin_copy_rgba(s, p1, copy.as_mut_ptr(), raw.len() as u64, &mut copied),
            OK
        );
        assert_eq!(copy, raw);

        let t2 = new_token(s, 2);
        assert_eq!(capture_pin_prepare_png(s, t2, 2, p1), OK);
        assert_eq!(
            capture_save_png_new(s, t2, 2, exp_bytes.as_ptr(), exp_bytes.len() as u64),
            OK
        );
        end_token(s, t2, 2);
        assert!(exported.is_file());

        // 5. Fill to 12/12 pins by duplicating p1, then re-edit p1 and replace in place at 12/12!
        let mut extra = Vec::new();
        for _ in 0..10 {
            let mut di = CapturePinInfo::default();
            assert_eq!(capture_pin_duplicate(s, p1, 50, 60, INFO_SIZE, &mut di), OK);
            extra.push(di.pin_id);
        }
        assert_eq!(
            capture_pin_counts(s, &mut pins, &mut sources, &mut pinned_bytes),
            OK
        );
        assert_eq!((pins, sources), (12, 1));
        assert_eq!(
            capture_pin_duplicate(s, p1, 50, 60, INFO_SIZE, &mut info2),
            LIMIT
        );

        let t3 = new_token(s, 3);
        assert_eq!(capture_pin_reedit(s, t3, 3, p1, 0), OK);
        let pts = [
            CapturePoint { x16: 16, y16: 16 },
            CapturePoint { x16: 192, y16: 128 },
        ];
        let edit = CaptureEdit {
            abi_major: 1,
            abi_minor: 2,
            struct_size: size_of::<CaptureEdit>() as u32,
            command: 3, // SP_ARROW
            index: u32::MAX,
            rgba: 0xff0000ff,
            width16: 32,
            reserved: 0,
            generation: 3,
            version: 0,
            count: 2,
        };
        assert_eq!(capture_editor_apply(s, t3, &edit, pts.as_ptr()), OK);
        let mut einfo = CaptureEditorInfo::default();
        assert_eq!(
            capture_editor_render(s, t3, 3, size_of::<CaptureEditorInfo>() as u32, &mut einfo),
            OK
        );
        assert_eq!((einfo.version, einfo.layers, einfo.assumed_srgb), (1, 1, 1));
        let mut replaced = CapturePinInfo::default();
        assert_eq!(
            capture_pin_from_editor(s, t3, 3, 1, p1, 0, 0, 0, INFO_SIZE, &mut replaced),
            OK
        );
        assert_eq!(replaced.pin_id, p1);
        assert_ne!(replaced.source_id, s1);
        assert_eq!(
            (replaced.origin_x, replaced.origin_y, replaced.opacity),
            (100, 200, 180)
        );
        end_token(s, t3, 3);
        assert_eq!(capture_editor_close(s), OK);

        // Close all pins and session; verify budget returns to 0.
        assert_eq!(capture_pin_close(s, p2), OK);
        assert_eq!(capture_pin_close(s, p2), STALE);
        assert_eq!(capture_session_close(s), OK);
        assert_eq!(capture_session_free(s), OK);
        assert_eq!(capture_budget_used(), 0);
    }
    fs::remove_dir_all(root).unwrap();
}

#[test]
fn six_4k_pins_enforce_192mib_sub_budget_and_recover_after_close() {
    let s = new_session();
    let w = 3840u32;
    let h = 2160u32;
    let one_4k = (w as usize) * (h as usize) * 4;
    let mut raw = vec![0u8; one_4k];
    // SAFETY: live owner session and disjoint buffers.
    unsafe {
        let mut ids = Vec::new();
        let mut gen = 1u64;
        for i in 0..6u8 {
            raw[0] = i;
            let t = new_token(s, gen);
            ingest_rgba(s, t, gen, w, h, &raw);
            let mut info = CapturePinInfo::default();
            assert_eq!(
                capture_pin_from_ingest(s, t, gen, 0, 0, 0, 0, INFO_SIZE, &mut info),
                OK
            );
            ids.push(info.pin_id);
            end_token(s, t, gen);
            gen += 1;
        }
        let (mut pins, mut sources, mut bytes) = (0, 0, 0);
        assert_eq!(
            capture_pin_counts(s, &mut pins, &mut sources, &mut bytes),
            OK
        );
        assert_eq!((pins, sources, bytes), (6, 6, (6 * one_4k) as u64));

        // 7th independent 4K pin exceeds 192 MiB pin sub-budget while preserving all 6 existing pins.
        let t7 = new_token(s, gen);
        ingest_rgba(s, t7, gen, w, h, &raw);
        let mut info7 = CapturePinInfo::default();
        assert_eq!(
            capture_pin_from_ingest(s, t7, gen, 0, 0, 0, 0, INFO_SIZE, &mut info7),
            LIMIT
        );
        end_token(s, t7, gen);
        gen += 1;
        assert_eq!(
            capture_pin_counts(s, &mut pins, &mut sources, &mut bytes),
            OK
        );
        assert_eq!((pins, sources, bytes), (6, 6, (6 * one_4k) as u64));

        // A shared duplicate view of pin #1 succeeds at zero additional bytes.
        let mut dup = CapturePinInfo::default();
        assert_eq!(
            capture_pin_duplicate(s, ids[0], 10, 10, INFO_SIZE, &mut dup),
            OK
        );
        assert_eq!(
            capture_pin_counts(s, &mut pins, &mut sources, &mut bytes),
            OK
        );
        assert_eq!((pins, sources, bytes), (7, 6, (6 * one_4k) as u64));

        // A fresh 4K capture still fits inside the remaining 384 MiB global headroom.
        let t_cap = new_token(s, gen);
        ingest_rgba(s, t_cap, gen, w, h, &raw);
        end_token(s, t_cap, gen);
        gen += 1;

        // Close both views of pin #1; 7th independent 4K pin now recovers and succeeds.
        assert_eq!(capture_pin_close(s, dup.pin_id), OK);
        assert_eq!(capture_pin_close(s, ids[0]), OK);
        let t_rec = new_token(s, gen);
        ingest_rgba(s, t_rec, gen, w, h, &raw);
        assert_eq!(
            capture_pin_from_ingest(s, t_rec, gen, 0, 0, 0, 0, INFO_SIZE, &mut info7),
            OK
        );
        end_token(s, t_rec, gen);

        assert_eq!(capture_session_close(s), OK);
        assert_eq!(capture_session_free(s), OK);
        assert_eq!(capture_budget_used(), 0);
    }
}
