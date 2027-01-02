use sightparcel_core::*;
use std::collections::BTreeMap;

fn mark(id: &str, color: [u8; 4]) -> Annotation {
    Annotation {
        id: id.into(),
        order: 0,
        visible: true,
        stroke_width_16: 16,
        color,
        cap: Cap::Round,
        join: Join::Round,
        fill: Some(color),
        geometry: AnnotationGeometry::Rect(SubPixelRect {
            x_16: 32,
            y_16: 32,
            width_16: 32,
            height_16: 32,
        }),
    }
}
#[test]
fn history_is_reversible_across_layer_moves_replacement_deletion_and_branching() {
    let c = Cancellation::default();
    let b = Budget::default();
    let r = Rect::new(0, 0, 12, 12).unwrap();
    let frame = Pixels::from_rgba(&b, r, 48, &[0; 576], &c).unwrap();
    let crop = Rect::new(2, 2, 6, 6).unwrap();
    let mut ed = Editor::from_selection(frame, crop, &c).unwrap();
    assert_eq!(ed.source().bytes().len(), 144);
    let red = [255, 0, 0, 255];
    let blue = [0, 0, 255, 255];
    let sample = |e: &Editor| {
        e.render(e.version(), crop, &c)
            .unwrap()
            .sample(2, 2)
            .unwrap()
    };
    ed.push(mark("a", red)).unwrap();
    ed.push(mark("b", blue)).unwrap();
    let snapshot = ed.version();
    ed.move_layer(0, 1).unwrap();
    assert_eq!(sample(&ed), red);
    assert_eq!(ed.render(snapshot, crop, &c).unwrap_err(), Error::Stale);
    ed.undo().unwrap();
    assert_eq!(sample(&ed), blue);
    ed.redo().unwrap();
    ed.remove(1).unwrap();
    assert_eq!(sample(&ed), blue);
    ed.undo().unwrap();
    ed.replace(1, mark("a", blue)).unwrap();
    assert_eq!(sample(&ed), blue);
    ed.undo().unwrap();
    assert_eq!(sample(&ed), red);
    assert_eq!(ed.push(mark("a", blue)), Err(Error::InvalidAnnotation));
    ed.redo().unwrap();
    ed.undo().unwrap();
    ed.push(mark("c", blue)).unwrap();
    assert_eq!(ed.redo(), Err(Error::InvalidPhase));
    for i in 0..257 {
        ed.replace(2, mark("c", if i % 2 == 0 { red } else { blue }))
            .unwrap();
    }
    for _ in 0..256 {
        ed.undo().unwrap();
    }
    assert_eq!(ed.undo(), Err(Error::InvalidPhase));
    assert_eq!(ed.source().bytes(), [0; 144]);
    drop(ed);
    assert_eq!(b.used(), 0);
}

#[test]
fn changing_an_edit_invalidates_the_prepared_output() {
    let mut session = Session::default();
    let ticket = session.acquire().unwrap();
    let r = Rect::new(0, 0, 8, 8).unwrap();
    let image =
        Pixels::from_rgba(&Budget::default(), r, 32, &[0; 256], ticket.cancellation()).unwrap();
    session.acquired(&ticket).unwrap();
    let mut editor = Editor::from_selection(image, r, ticket.cancellation()).unwrap();
    session.edit(&ticket).unwrap();
    let op = editor
        .prepare_output(&mut session, &ticket, editor.version())
        .unwrap();
    let output = editor.render(0, r, op.cancellation()).unwrap();
    editor.push(mark("late", [0, 0, 0, 255])).unwrap();
    assert_eq!(
        session.commit::<()>(&op, || panic!("stale commit")),
        Err(Error::Cancelled)
    );
    assert_eq!(output.bytes(), [0; 256]);
}

fn geo(id: &str, geometry: AnnotationGeometry) -> Annotation {
    let mut a = mark(id, [255, 0, 0, 255]);
    a.fill = None;
    a.geometry = geometry;
    a
}
fn box16(x: i64, y: i64, w: u32, h: u32) -> SubPixelRect {
    SubPixelRect {
        x_16: x * 16,
        y_16: y * 16,
        width_16: w * 16,
        height_16: h * 16,
    }
}

#[test]
fn ux04_geometry_validation_and_step_derivation() {
    let r = Rect::new(0, 0, 16, 16).unwrap();
    let ok_box = box16(0, 0, 4, 4);
    assert!(MarkerGeometryCheck(&ok_box).valid());
    let mut ellipse = geo("e", AnnotationGeometry::Ellipse(ok_box));
    ellipse.fill = Some([0, 0, 255, 128]);
    assert!(validate_annotations(&[ellipse.clone()], r).is_ok());
    // Mosaic cannot carry a fill (its pixels come from the sampled source).
    let mut bad = geo(
        "m",
        AnnotationGeometry::Mosaic {
            rect: ok_box,
            block_size_px: 8,
        },
    );
    bad.fill = Some([255, 0, 0, 255]);
    assert!(validate_annotations(&[bad], r).is_err());
    // Step must be square and within 1..=999.
    let step = geo(
        "s1",
        AnnotationGeometry::Step {
            rect: ok_box,
            number: 1,
        },
    );
    assert!(validate_annotations(std::slice::from_ref(&step), r).is_ok());
    assert!(validate_annotations(
        &[geo(
            "s0",
            AnnotationGeometry::Step {
                rect: ok_box,
                number: 0
            }
        )],
        r
    )
    .is_err());
    assert!(validate_annotations(
        &[geo(
            "s1000",
            AnnotationGeometry::Step {
                rect: ok_box,
                number: 1000
            }
        )],
        r
    )
    .is_err());
    assert!(validate_annotations(
        &[geo(
            "rectstep",
            AnnotationGeometry::Step {
                rect: box16(0, 0, 5, 4),
                number: 1
            }
        )],
        r
    )
    .is_err());
    assert_eq!(next_step_number(&[]), Some(1));
    assert_eq!(next_step_number(std::slice::from_ref(&step)), Some(2));
    assert_eq!(
        next_step_number(&[
            step.clone(),
            geo(
                "s2",
                AnnotationGeometry::Step {
                    rect: ok_box,
                    number: 2
                }
            )
        ]),
        Some(3)
    );
    assert_eq!(
        next_step_number(&[geo(
            "s999",
            AnnotationGeometry::Step {
                rect: ok_box,
                number: 999
            }
        )]),
        None
    );
    // Text constraints: pixel-aligned box, bounded content/font, mask accepted.
    let text_box = box16(0, 0, 2, 2);
    let mut text = geo(
        "t",
        AnnotationGeometry::Text {
            rect: text_box,
            text: "你好 A".into(),
            font_size_16: 320,
            mask_resource_id: "mask-1".into(),
        },
    );
    text.fill = None;
    assert!(validate_annotations(&[text.clone()], r).is_ok());
    assert!(validate_annotations(
        &[geo(
            "badalign",
            AnnotationGeometry::Text {
                rect: SubPixelRect {
                    x_16: 0,
                    y_16: 0,
                    width_16: 31,
                    height_16: 32
                },
                text: "a".into(),
                font_size_16: 320,
                mask_resource_id: "mask-1".into()
            }
        )],
        r
    )
    .is_err());
    assert!(validate_annotations(
        &[geo(
            "badctl",
            AnnotationGeometry::Text {
                rect: text_box,
                text: "a\nb".into(),
                font_size_16: 320,
                mask_resource_id: "mask-1".into()
            }
        )],
        r
    )
    .is_err());
    assert!(validate_annotations(
        &[geo(
            "bigfont",
            AnnotationGeometry::Text {
                rect: text_box,
                text: "a".into(),
                font_size_16: 8193,
                mask_resource_id: "mask-1".into()
            }
        )],
        r
    )
    .is_err());
    let c = Cancellation::default();
    let b = Budget::default();
    let src = Pixels::from_rgba(&b, Rect::new(0, 0, 8, 8).unwrap(), 32, &[10; 1024], &c).unwrap();
    assert!(render_with_masks(
        &src,
        src.bounds(),
        &[text],
        &BTreeMap::new(),
        &c,
        RenderOptions::default()
    )
    .is_err());
}

struct MarkerGeometryCheck<'a>(&'a SubPixelRect);
impl MarkerGeometryCheck<'_> {
    fn valid(&self) -> bool {
        geo(
            "ok",
            AnnotationGeometry::Rect(SubPixelRect {
                x_16: self.0.x_16,
                y_16: self.0.y_16,
                width_16: self.0.width_16,
                height_16: self.0.height_16,
            }),
        )
        .supported()
    }
}

#[test]
fn ux04_masks_survive_edit_history_and_text_renders() {
    let c = Cancellation::default();
    let b = Budget::default();
    let frame = Rect::new(0, 0, 8, 8).unwrap();
    let src = Pixels::from_rgba(&b, frame, 32, &[10, 20, 200, 255].repeat(64), &c).unwrap();
    let crop = frame;
    let mask_rgba = vec![
        255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 255, 128, 0, 0, 0, 0,
    ];
    let mask = Pixels::from_rgba(&b, Rect::new(0, 0, 2, 2).unwrap(), 8, &mask_rgba, &c).unwrap();
    let mut masks = BTreeMap::new();
    masks.insert("mask-text".to_string(), mask);
    let mut text = geo(
        "t",
        AnnotationGeometry::Text {
            rect: box16(2, 2, 2, 2),
            text: "Hi".into(),
            font_size_16: 320,
            mask_resource_id: "mask-text".into(),
        },
    );
    text.color = [255, 0, 0, 255];
    text.fill = None;
    let mut ed = Editor::open(src, vec![]).unwrap();
    ed.insert_mask(
        "mask-text".into(),
        Pixels::from_rgba(&b, Rect::new(0, 0, 2, 2).unwrap(), 8, &mask_rgba, &c).unwrap(),
    )
    .unwrap();
    ed.insert_mask(
        "mask-extra".into(),
        Pixels::from_rgba(
            &b,
            Rect::new(0, 0, 1, 1).unwrap(),
            4,
            &[255, 255, 255, 255],
            &c,
        )
        .unwrap(),
    )
    .unwrap();
    assert!(ed
        .insert_mask(
            "mask-extra".into(),
            Pixels::from_rgba(
                &b,
                Rect::new(0, 0, 1, 1).unwrap(),
                4,
                &[255, 255, 255, 255],
                &c
            )
            .unwrap()
        )
        .is_err());
    ed.push(text.clone()).unwrap();
    let v1 = ed.version();
    let painted = ed.render(v1, crop, &c).unwrap();
    let p = painted.sample(2, 2).unwrap();
    assert_eq!(p, [255, 0, 0, 255]);
    assert_eq!(
        painted.sample(3, 3).unwrap(),
        [10, 20, 200, 255],
        "partial coverage blends over source"
    );
    assert_eq!(painted.sample(0, 0).unwrap(), [10, 20, 200, 255]);
    // Moving the text keeps the same mask resource; undo/redo must still find it.
    text.geometry = AnnotationGeometry::Text {
        rect: box16(4, 4, 2, 2),
        text: "Hi".into(),
        font_size_16: 320,
        mask_resource_id: "mask-text".into(),
    };
    ed.replace(0, text).unwrap();
    let v2 = ed.version();
    let moved = ed.render(v2, crop, &c).unwrap();
    assert_eq!(moved.sample(4, 4).unwrap(), [255, 0, 0, 255]);
    assert_eq!(moved.sample(2, 2).unwrap(), [10, 20, 200, 255]);
    ed.undo().unwrap();
    assert_eq!(
        ed.render(ed.version(), crop, &c).unwrap().bytes(),
        painted.bytes()
    );
    ed.redo().unwrap();
    assert_eq!(
        ed.render(ed.version(), crop, &c).unwrap().bytes(),
        moved.bytes()
    );
    ed.remove(0).unwrap();
    assert!(
        ed.mask("mask-text").is_some(),
        "removing an annotation never drops masks needed by undo"
    );
    assert_eq!(
        ed.render(ed.version(), crop, &c).unwrap().bytes(),
        [10, 20, 200, 255].repeat(64)
    );
    ed.undo().unwrap();
    assert_eq!(
        ed.render(ed.version(), crop, &c).unwrap().bytes(),
        moved.bytes()
    );
    assert_eq!(ed.mask("mask-text").unwrap().bytes(), &mask_rgba[..]);
    // Mask dimensions must match the text box and text references must exist.
    let bad = geo(
        "bad",
        AnnotationGeometry::Text {
            rect: box16(0, 0, 3, 2),
            text: "Hi".into(),
            font_size_16: 320,
            mask_resource_id: "mask-text".into(),
        },
    );
    let mut ed2 = Editor::open(
        Pixels::from_rgba(&b, frame, 32, &[10; 1024], &c).unwrap(),
        vec![],
    )
    .unwrap();
    ed2.insert_mask(
        "mask-text".into(),
        Pixels::from_rgba(&b, Rect::new(0, 0, 2, 2).unwrap(), 8, &mask_rgba, &c).unwrap(),
    )
    .unwrap();
    assert!(ed2.push(bad).is_err());
}

#[test]
fn ux042_unreachable_masks_are_reclaimed_and_cache_remains_reachable() {
    let c = Cancellation::default();
    let b = Budget::default();
    let frame = Rect::new(0, 0, 4, 4).unwrap();
    let src = Pixels::from_rgba(&b, frame, 16, &[20; 4 * 4 * 4], &c).unwrap();
    let mut ed = Editor::open(src, vec![]).unwrap();
    let mut text = geo(
        "t",
        AnnotationGeometry::Text {
            rect: box16(0, 0, 1, 1),
            text: "a".into(),
            font_size_16: 320,
            mask_resource_id: "m0".into(),
        },
    );
    text.color = [255, 0, 0, 255];
    for i in 0..300 {
        let id = format!("m{i}");
        ed.insert_mask(
            id.clone(),
            Pixels::from_rgba(
                &b,
                Rect::new(0, 0, 1, 1).unwrap(),
                4,
                &[255, 255, 255, 255],
                &c,
            )
            .unwrap(),
        )
        .unwrap();
        text.geometry = AnnotationGeometry::Text {
            rect: box16(0, 0, 1, 1),
            text: "a".into(),
            font_size_16: 320,
            mask_resource_id: id,
        };
        if i == 0 {
            ed.push(text.clone()).unwrap();
        } else {
            ed.replace(0, text.clone()).unwrap();
        }
    }
    // Current snapshot plus 256 journal states (including redo) remain reachable.
    assert!(
        ed.masks().len() <= 257,
        "history is bounded by 256 edits plus current"
    );
    assert_eq!(ed.masks().len(), 257);
    let before_undo = ed.masks().len();
    for _ in 0..256 {
        ed.undo().unwrap();
    }
    assert_eq!(
        ed.masks().len(),
        before_undo,
        "undo/redo still reachable masks are retained"
    );
    assert!(matches!(
        &ed.annotations()[0].geometry,
        AnnotationGeometry::Text { mask_resource_id, .. } if mask_resource_id == "m43"
    ));
    assert_eq!(
        ed.render(ed.version(), frame, &c)
            .unwrap()
            .sample(0, 0)
            .unwrap(),
        [255, 0, 0, 255]
    );
    // New branch after undo drops the redo tail and releases all history-only masks.
    text.geometry = AnnotationGeometry::Text {
        rect: box16(0, 0, 1, 1),
        text: "a".into(),
        font_size_16: 320,
        mask_resource_id: "m300".into(),
    };
    ed.insert_mask(
        "m300".into(),
        Pixels::from_rgba(
            &b,
            Rect::new(0, 0, 1, 1).unwrap(),
            4,
            &[255, 255, 255, 255],
            &c,
        )
        .unwrap(),
    )
    .unwrap();
    ed.replace(0, text.clone()).unwrap();
    assert_eq!(
        ed.masks().len(),
        2,
        "only the pre-branch snapshot and current mask survive"
    );
    assert!(ed.mask("m43").is_some() && ed.mask("m300").is_some());
    assert!(ed.mask("m0").is_none() && ed.mask("m44").is_none());
    assert_eq!(
        ed.render(ed.version(), frame, &c)
            .unwrap()
            .sample(0, 0)
            .unwrap(),
        [255, 0, 0, 255]
    );
    ed.undo().unwrap();
    assert!(matches!(
        &ed.annotations()[0].geometry,
        AnnotationGeometry::Text { mask_resource_id, .. } if mask_resource_id == "m43"
    ));
    ed.redo().unwrap();
    assert!(matches!(
        &ed.annotations()[0].geometry,
        AnnotationGeometry::Text { mask_resource_id, .. } if mask_resource_id == "m300"
    ));
    // A failed replacement must not change masks, cursor or version.
    let v = ed.version();
    let mut bad = text.clone();
    bad.geometry = AnnotationGeometry::Text {
        rect: box16(0, 0, 2, 2),
        text: "a".into(),
        font_size_16: 320,
        mask_resource_id: "m300".into(),
    };
    assert!(ed.replace(0, bad).is_err());
    assert_eq!(ed.version(), v);
    assert_eq!(ed.masks().len(), 2);
    // An orphan inserted mask is released when explicitly pruned (and by FFI failure paths).
    ed.insert_mask(
        "orphan".into(),
        Pixels::from_rgba(
            &b,
            Rect::new(0, 0, 1, 1).unwrap(),
            4,
            &[255, 255, 255, 255],
            &c,
        )
        .unwrap(),
    )
    .unwrap();
    ed.prune_masks();
    assert!(ed.mask("orphan").is_none());
    assert_eq!(ed.masks().len(), 2);
    drop(ed);
    assert_eq!(
        b.used(),
        0,
        "closing the editor releases all mask and source reservations"
    );
}

#[test]
fn ux042_shared_masks_render_and_orphan_or_invalid_masks_are_rejected() {
    let c = Cancellation::default();
    let b = Budget::default();
    let frame = Rect::new(0, 0, 4, 4).unwrap();
    let src = Pixels::from_rgba(&b, frame, 16, &[20, 30, 40, 255].repeat(16), &c).unwrap();
    let mask = Pixels::from_rgba(
        &b,
        Rect::new(0, 0, 1, 1).unwrap(),
        4,
        &[255, 255, 255, 255],
        &c,
    )
    .unwrap();
    let mut masks = BTreeMap::new();
    masks.insert("shared".into(), mask);
    let mut t1 = geo(
        "t1",
        AnnotationGeometry::Text {
            rect: box16(0, 0, 1, 1),
            text: "A".into(),
            font_size_16: 320,
            mask_resource_id: "shared".into(),
        },
    );
    t1.color = [255, 0, 0, 255];
    let mut t2 = t1.clone();
    t2.id = "t2".into();
    t2.order = 1;
    t2.geometry = AnnotationGeometry::Text {
        rect: box16(1, 0, 1, 1),
        text: "B".into(),
        font_size_16: 320,
        mask_resource_id: "shared".into(),
    };
    t2.color = [0, 255, 0, 255];
    let mut ed = Editor::open_with_masks(
        Pixels::from_rgba(&b, frame, 16, &[20, 30, 40, 255].repeat(16), &c).unwrap(),
        vec![t1, t2],
        masks,
    )
    .unwrap();
    let rendered = ed.render(ed.version(), frame, &c).unwrap();
    assert_eq!(rendered.sample(0, 0).unwrap(), [255, 0, 0, 255]);
    assert_eq!(rendered.sample(1, 0).unwrap(), [0, 255, 0, 255]);
    // Deleting one referencing layer keeps the shared mask for the remaining layer and undo.
    ed.remove(0).unwrap();
    assert!(ed.mask("shared").is_some());
    let after_delete = ed.render(ed.version(), frame, &c).unwrap();
    assert_eq!(after_delete.sample(0, 0).unwrap(), [20, 30, 40, 255]);
    assert_eq!(after_delete.sample(1, 0).unwrap(), [0, 255, 0, 255]);
    ed.undo().unwrap();
    assert_eq!(
        ed.render(ed.version(), frame, &c).unwrap().bytes(),
        rendered.bytes()
    );
    // Orphan masks passed at open are rejected.
    let orphan = Pixels::from_rgba(
        &b,
        Rect::new(0, 0, 1, 1).unwrap(),
        4,
        &[255, 255, 255, 255],
        &c,
    )
    .unwrap();
    let mut orphans = BTreeMap::new();
    orphans.insert("orphan".into(), orphan);
    assert!(Editor::open_with_masks(
        Pixels::from_rgba(&b, frame, 16, &[10; 64], &c).unwrap(),
        vec![],
        orphans
    )
    .is_err());
    // Invalid nonzero-alpha RGB masks are rejected by insertion and rendering.
    let mut bad_editor = Editor::open(
        Pixels::from_rgba(&b, frame, 16, &[10; 64], &c).unwrap(),
        vec![],
    )
    .unwrap();
    assert!(bad_editor
        .insert_mask(
            "bad".into(),
            Pixels::from_rgba(
                &b,
                Rect::new(0, 0, 1, 1).unwrap(),
                4,
                &[34, 56, 78, 180],
                &c
            )
            .unwrap()
        )
        .is_err());
    let mut bad_masks = BTreeMap::new();
    bad_masks.insert(
        "bad".into(),
        Pixels::from_rgba(
            &b,
            Rect::new(0, 0, 1, 1).unwrap(),
            4,
            &[34, 56, 78, 180],
            &c,
        )
        .unwrap(),
    );
    let bad_text = geo(
        "bad-text",
        AnnotationGeometry::Text {
            rect: box16(0, 0, 1, 1),
            text: "x".into(),
            font_size_16: 320,
            mask_resource_id: "bad".into(),
        },
    );
    assert!(render_with_masks(
        &src,
        frame,
        &[bad_text],
        &bad_masks,
        &c,
        RenderOptions::default()
    )
    .is_err());
    drop((ed, bad_editor, src, bad_masks, rendered, after_delete));
    assert_eq!(b.used(), 0);
}
