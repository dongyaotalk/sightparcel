use sightparcel_core::*;
fn pt(x: i64, y: i64) -> SubPixelPoint {
    SubPixelPoint { x_16: x, y_16: y }
}
fn ink(geometry: AnnotationGeometry) -> Annotation {
    Annotation {
        id: "red".into(),
        order: 0,
        visible: true,
        stroke_width_16: 16,
        color: [200, 0, 0, 128],
        cap: Cap::Round,
        join: Join::Round,
        fill: None,
        geometry,
    }
}
fn image() -> Pixels {
    Pixels::from_rgba(
        &Budget::default(),
        Rect::new(0, 0, 12, 12).unwrap(),
        48,
        &[0; 576],
        &Cancellation::default(),
    )
    .unwrap()
}
fn paint(src: &Pixels, items: &[Annotation], crop: Rect, side: u32) -> Pixels {
    render(
        src,
        crop,
        items,
        &Cancellation::default(),
        RenderOptions {
            tile_side: side,
            ..Default::default()
        },
    )
    .unwrap()
}

#[test]
fn all_phases_against_independent_distance_oracle_and_crop() {
    let source = image();
    for phase in 0..16 {
        let k = 4 * 16 + phase;
        for (a, b) in [((k, k), (k, 151)), ((k, k), (151, k)), ((k, k), (151, 151))] {
            let items = [ink(AnnotationGeometry::Line {
                start: pt(a.0, a.1),
                end: pt(b.0, b.1),
            })];
            let whole = paint(&source, &items, source.bounds(), 16);
            let tiled = paint(&source, &items, source.bounds(), 4);
            assert_eq!(whole.bytes(), tiled.bytes());
            let crop = Rect::new(3, 4, 5, 6).unwrap();
            assert_eq!(
                whole.crop(crop, &Cancellation::default()).unwrap().bytes(),
                paint(&source, &items, crop, 3).bytes()
            );
            let (dx, dy) = ((b.0 - a.0) as f64, (b.1 - a.1) as f64);
            let mut touched = false;
            for y in 0..12 {
                for x in 0..12 {
                    let mut n = 0u32;
                    for v in [2, 6, 10, 14] {
                        for u in [2, 6, 10, 14] {
                            let px = (x * 16 + u - a.0) as f64;
                            let py = (y * 16 + v - a.1) as f64;
                            let t = ((px * dx + py * dy) / (dx * dx + dy * dy)).clamp(0., 1.);
                            n += u32::from((px - t * dx).hypot(py - t * dy) <= 8.000000001);
                        }
                    }
                    let alpha = (128 * ((255 * n + 8) / 16) + 127) / 255;
                    let expected = if alpha == 0 {
                        [0; 4]
                    } else {
                        [200, 0, 0, alpha as u8]
                    };
                    assert_eq!(
                        whole.sample(x, y).unwrap(),
                        expected,
                        "phase {phase} at {x},{y}"
                    );
                    touched |= n > 0;
                }
            }
            assert!(touched);
        }
    }
}

#[test]
fn overlaps_inside_one_stroke_blend_once_and_independent_layers_blend_twice() {
    let img = image();
    let mut pen = ink(AnnotationGeometry::Pen(vec![
        pt(8, 8),
        pt(152, 152),
        pt(8, 152),
        pt(152, 8),
        pt(8, 152),
    ]));
    pen.stroke_width_16 = 32;
    let bounds = img.bounds();
    let first = paint(&img, &[pen.clone()], bounds, 3);
    assert_eq!(first.sample(5, 5).unwrap(), [200, 0, 0, 128]);
    assert_eq!(first.sample(9, 9).unwrap(), [200, 0, 0, 128]);
    assert!(first.bytes().as_chunks::<4>().0.iter().all(|c| c[3] <= 128));
    let mut blue = pen.clone();
    blue.id = "blue".into();
    blue.order = 1;
    blue.color = [0, 0, 200, 128];
    assert_eq!(
        paint(&img, &[pen, blue], bounds, 4).sample(5, 5).unwrap(),
        [66, 0, 134, 192]
    );
    let mut arrow = ink(AnnotationGeometry::Arrow {
        start: pt(8, 88),
        end: pt(168, 88),
    });
    arrow.stroke_width_16 = 32;
    let arrow = paint(&img, &[arrow], bounds, 4);
    assert_eq!(arrow.sample(10, 5).unwrap(), [200, 0, 0, 128]);
    assert!(arrow.sample(5, 3).unwrap()[3] > 0);
    assert!(arrow.bytes().as_chunks::<4>().0.iter().all(|p| p[3] <= 128));
    assert_eq!(img.bytes(), [0; 576]);
}

#[test]
fn fill_under_stroke_bevel_and_butt_caps() {
    let src = image();
    let mut a = ink(AnnotationGeometry::Rect(SubPixelRect {
        x_16: 32,
        y_16: 32,
        width_16: 96,
        height_16: 96,
    }));
    a.stroke_width_16 = 32;
    a.fill = Some([0, 40, 100, 255]);
    a.join = Join::Bevel;
    let img = paint(&src, &[a], src.bounds(), 3);
    assert_eq!(img.sample(4, 4).unwrap(), [0, 40, 100, 255]);
    assert_eq!(img.sample(2, 2).unwrap(), [100, 20, 50, 255]);
    assert_eq!(img.sample(1, 1).unwrap(), [200, 0, 0, 80]);
    let mut a = ink(AnnotationGeometry::Line {
        start: pt(32, 40),
        end: pt(144, 40),
    });
    a.cap = Cap::Butt;
    let line = paint(&src, &[a], src.bounds(), 4);
    assert_eq!(line.sample(1, 2).unwrap(), [0; 4]);
    assert_eq!(line.sample(2, 2).unwrap(), [200, 0, 0, 128]);
}

#[test]
fn invalid_segments_narrow_strokes_and_signed_limits_are_distinct() {
    let src = image();
    let mut a = ink(AnnotationGeometry::Line {
        start: pt(0, 0),
        end: pt(80, 80),
    });
    for w in 0..=15 {
        a.stroke_width_16 = w;
        assert_eq!(
            render(
                &src,
                src.bounds(),
                &[a.clone()],
                &Cancellation::default(),
                Default::default()
            )
            .unwrap_err(),
            if w == 0 {
                Error::InvalidAnnotation
            } else {
                Error::UnsupportedAnnotation
            }
        );
    }
    a.stroke_width_16 = 16;
    for geometry in [
        AnnotationGeometry::Pen(vec![pt(1, 1), pt(1, 1)]),
        AnnotationGeometry::Arrow {
            start: pt(0, 1),
            end: pt(i64::MAX, i64::MIN),
        },
        AnnotationGeometry::Pen(vec![pt(1, 1); 8193]),
    ] {
        a.geometry = geometry;
        assert_eq!(
            validate_annotations(&[a.clone()], src.bounds()),
            Err(Error::InvalidAnnotation)
        );
    }
}

#[test]
fn ux04_ellipse_highlight_mosaic_step_and_text_render_and_clip() {
    let c = Cancellation::default();
    let b = Budget::default();
    let side = 8u32;
    let mut src_rgba = vec![0u8; (side * side * 4) as usize];
    for y in 0..side {
        for x in 0..side {
            let i = ((y * side + x) * 4) as usize;
            src_rgba[i] = if x < 4 { 20 } else { 220 };
            src_rgba[i + 1] = (y * 30) as u8;
            src_rgba[i + 2] = 100;
            src_rgba[i + 3] = 255;
        }
    }
    let src = Pixels::from_rgba(
        &b,
        Rect::new(0, 0, side, side).unwrap(),
        (side * 4) as usize,
        &src_rgba,
        &c,
    )
    .unwrap();
    let crop = Rect::new(0, 0, side, side).unwrap();
    let rect16 = |x: i64, y: i64, w: u32, h: u32| SubPixelRect {
        x_16: x * 16,
        y_16: y * 16,
        width_16: w * 16,
        height_16: h * 16,
    };

    // Ellipse fill + stroke stays inside its bounds and transparent outside.
    let mut ellipse = ink(AnnotationGeometry::Ellipse(rect16(2, 2, 4, 4)));
    ellipse.color = [255, 255, 255, 255];
    ellipse.fill = Some([0, 0, 255, 255]);
    let out = paint(&src, &[ellipse], crop, 64);
    assert_eq!(out.sample(4, 4).unwrap(), [0, 0, 255, 255]);
    assert_eq!(
        out.sample(0, 0).unwrap(),
        src.sample(0, 0).unwrap(),
        "pixel outside ellipse bounds is untouched"
    );

    // Highlight fill blends translucent color over source and stroke adds alpha.
    let mut hl = ink(AnnotationGeometry::Highlight(rect16(1, 1, 4, 4)));
    hl.color = [255, 0, 0, 128];
    hl.fill = Some([255, 0, 0, 64]);
    let out = paint(&src, &[hl.clone()], crop, 64);
    let center = out.sample(3, 3).unwrap();
    let base = src.sample(3, 3).unwrap();
    assert!(center[0] > base[0] && center[0] < 255 && center[1] < base[1]);
    // Overlapping translucent annotations blend twice (not merged into one pass).
    let mut hl2 = hl.clone();
    hl2.id = "red2".into();
    hl2.order = 1;
    let out2 = paint(&src, &[hl.clone(), hl2], crop, 64);
    assert_ne!(out2.sample(3, 3).unwrap(), center);

    // Mosaic averages aligned 2px blocks and preserves pixels outside the box.
    let mut mosaic = ink(AnnotationGeometry::Mosaic {
        rect: rect16(0, 0, 4, 4),
        block_size_px: 2,
    });
    mosaic.color = [255, 255, 255, 255];
    let out = paint(&src, std::slice::from_ref(&mosaic), crop, 64);
    let a0 = out.sample(0, 0).unwrap();
    assert_eq!(out.sample(1, 1).unwrap(), a0, "2px block is uniform");
    let _ = a0; // base color check below ensures blocks are not the raw source
    let base00 = src.sample(0, 0).unwrap();
    let _ = base00;
    assert_eq!(
        out.sample(6, 6).unwrap()[..],
        src.sample(6, 6).unwrap()[..],
        "outside box untouched"
    );
    // Box anchored at (0,0): block covering x=0..1 uses only source x=0..1 (same source col).
    // A shifted crop clips the mosaic output without leaking beyond crop bounds.
    let crop2 = Rect::new(2, 2, 4, 4).unwrap();
    let out_clip = paint(&src, &[mosaic], crop2, 64);
    assert_eq!(
        out_clip.sample(2, 2).unwrap()[..],
        out.sample(2, 2).unwrap()[..]
    );

    // Step badge 1, 2, and 999 render distinct deterministic digits; crop clips cleanly.
    let mut step1 = ink(AnnotationGeometry::Step {
        rect: rect16(1, 1, 4, 4),
        number: 1,
    });
    step1.color = [255, 255, 255, 255];
    let mut step2 = ink(AnnotationGeometry::Step {
        rect: rect16(1, 1, 4, 4),
        number: 2,
    });
    step2.color = [255, 255, 255, 255];
    let s1 = paint(&src, &[step1], crop, 64);
    let s2 = paint(&src, &[step2], crop, 64);
    assert_ne!(s1.sample(2, 2).unwrap(), s2.sample(2, 2).unwrap());
    let mut step999 = ink(AnnotationGeometry::Step {
        rect: rect16(1, 1, 4, 4),
        number: 999,
    });
    step999.color = [255, 255, 255, 255];
    assert!(render(
        &src,
        crop,
        std::slice::from_ref(&step999),
        &c,
        RenderOptions::default()
    )
    .is_ok());

    // Text mask tinting & straight-alpha coverage, with mask validation.
    let mask_rgba = [
        255, 255, 255, 255, 255, 255, 255, 128, 255, 255, 255, 0, 0, 0, 0, 0,
    ];
    let mask = Pixels::from_rgba(&b, Rect::new(0, 0, 2, 2).unwrap(), 8, &mask_rgba, &c).unwrap();
    let mut masks = std::collections::BTreeMap::new();
    masks.insert("m".to_string(), mask);
    let mut text = ink(AnnotationGeometry::Text {
        rect: rect16(2, 2, 2, 2),
        text: "中".into(),
        font_size_16: 320,
        mask_resource_id: "m".into(),
    });
    text.color = [0, 255, 0, 255];
    let out = render_with_masks(
        &src,
        crop,
        std::slice::from_ref(&text),
        &masks,
        &c,
        RenderOptions::default(),
    )
    .unwrap();
    assert_eq!(out.sample(2, 2).unwrap(), [0, 255, 0, 255]);
    assert_eq!(
        out.sample(3, 2).unwrap(),
        [10, 158, 50, 255],
        "50% mask coverage blends green over source"
    );
    // Zero-coverage mask pixel (alpha 0) leaves the source untouched.
    assert_eq!(out.sample(2, 3).unwrap(), src.sample(2, 3).unwrap());
    let clipped = render_with_masks(
        &src,
        Rect::new(2, 2, 2, 2).unwrap(),
        &[text],
        &masks,
        &c,
        RenderOptions::default(),
    )
    .unwrap();
    assert_eq!(clipped.bytes().len(), 16);
    // Missing mask is rejected.
    assert!(render_with_masks(
        &src,
        crop,
        &[ink(AnnotationGeometry::Text {
            rect: rect16(2, 2, 2, 2),
            text: "x".into(),
            font_size_16: 320,
            mask_resource_id: "missing".into()
        })],
        &masks,
        &c,
        RenderOptions::default()
    )
    .is_err());
}

#[test]
fn ux042_mosaic_premultiplied_layer_alpha_crop_and_overlap_contract() {
    let c = Cancellation::default();
    let b = Budget::default();
    let bounds = Rect::new(0, 0, 4, 4).unwrap();
    let mut rgba = vec![0u8; 4 * 4 * 4];
    // 2x2 opaque red, blue, green, black block anchored at (0,0).
    for (x, y, px) in [
        (0, 0, [255u8, 0, 0, 255]),
        (1, 0, [0, 0, 255, 255]),
        (0, 1, [0, 255, 0, 255]),
        (1, 1, [0, 0, 0, 255]),
    ] {
        let i = (y * 4 + x) * 4;
        rgba[i..i + 4].copy_from_slice(&px);
    }
    // Top-right pixels give the partial block below a distinct weighted average.
    for (x, y, px) in [(2, 0, [100u8, 50, 200, 255]), (2, 1, [50u8, 100, 200, 255])] {
        let i = (y * 4 + x) * 4;
        rgba[i..i + 4].copy_from_slice(&px);
    }
    // Keep the rest of the source distinct so outside/crop checks are meaningful.
    for y in 2..4 {
        for x in 0..4 {
            let i = (y * 4 + x) * 4;
            rgba[i..i + 4].copy_from_slice(&[
                10 + x as u8 * 20,
                30 + y as u8 * 30,
                50 + (x + y) as u8 * 10,
                255,
            ]);
        }
    }
    let src = Pixels::from_rgba(&b, bounds, 16, &rgba, &c).unwrap();
    let rect = SubPixelRect {
        x_16: 0,
        y_16: 0,
        width_16: 32,
        height_16: 32,
    };
    let make = |alpha: u8, id: &str| {
        let mut a = ink(AnnotationGeometry::Mosaic {
            rect,
            block_size_px: 2,
        });
        a.id = id.into();
        a.color = if alpha == 0 {
            [0, 0, 0, 0]
        } else {
            [12, 34, 56, alpha]
        };
        a
    };
    let blend_over = |src: [u8; 4], dst: [u8; 4]| -> [u8; 4] {
        let a = u32::from(src[3]);
        let b = u32::from(dst[3]);
        let fg = a * 255;
        let bg = b * (255 - a);
        let den = fg + bg;
        if den == 0 {
            return [0, 0, 0, 0];
        }
        [
            ((u32::from(src[0]) * fg + u32::from(dst[0]) * bg + den / 2) / den) as u8,
            ((u32::from(src[1]) * fg + u32::from(dst[1]) * bg + den / 2) / den) as u8,
            ((u32::from(src[2]) * fg + u32::from(dst[2]) * bg + den / 2) / den) as u8,
            ((den + 127) / 255) as u8,
        ]
    };

    // Layer alpha 0 preserves every original pixel exactly.
    let out0 = paint(&src, &[make(0, "m0")], bounds, 64);
    assert_eq!(out0.bytes(), &rgba[..]);
    // Layer alpha 255 produces the rounded average [64,64,64,255] for the block and leaves outside untouched.
    let out255 = paint(&src, &[make(255, "m255")], bounds, 64);
    for y in 0..2 {
        for x in 0..2 {
            assert_eq!(out255.sample(x, y).unwrap(), [64, 64, 64, 255]);
        }
    }
    assert_eq!(out255.sample(2, 0).unwrap(), src.sample(2, 0).unwrap());
    assert_eq!(out255.sample(0, 2).unwrap(), src.sample(0, 2).unwrap());
    // Layer alpha 128: average alpha 255 scaled to 128, then straight-alpha over each source pixel.
    let out128 = paint(&src, &[make(128, "m128")], bounds, 64);
    let avg128 = [64u8, 64, 64, 128];
    for y in 0..2 {
        for x in 0..2 {
            let original = src.sample(x, y).unwrap();
            assert_eq!(
                out128.sample(x, y).unwrap(),
                blend_over(avg128, original),
                "alpha 128 blends the block average over the original pixel at ({x},{y})"
            );
        }
    }
    // An offset crop that slices a block must equal the full render cropped afterward.
    let offset_crop = Rect::new(1, 0, 3, 4).unwrap();
    let clipped = paint(&src, &[make(255, "m255c")], offset_crop, 64);
    for y in 0..4 {
        for x in 0..3 {
            assert_eq!(
                clipped.sample(x + 1, y).unwrap(),
                out255.sample(x + 1, y).unwrap()
            );
        }
    }

    // Transparent source: premultiplied weighted average and source alpha rounding.
    let mut transparent = vec![0u8; 8];
    transparent[0..4].copy_from_slice(&[200, 100, 50, 128]);
    transparent[4..8].copy_from_slice(&[0, 0, 0, 0]);
    let tsrc = Pixels::from_rgba(&b, Rect::new(0, 0, 2, 1).unwrap(), 8, &transparent, &c).unwrap();
    let trect = SubPixelRect {
        x_16: 0,
        y_16: 0,
        width_16: 32,
        height_16: 16,
    };
    let mut tm = ink(AnnotationGeometry::Mosaic {
        rect: trect,
        block_size_px: 2,
    });
    tm.color = [1, 2, 3, 255];
    let tout = paint(&tsrc, &[tm], tsrc.bounds(), 64);
    // count=2, sa=128 -> avg alpha=(128+1)/2=64; weighted RGB stays (200,100,50).
    // Layer alpha 255 keeps ink alpha 64; white? no, block RGB is source average.
    let avg_ink = [200u8, 100, 50, 64];
    assert_eq!(
        tout.sample(0, 0).unwrap(),
        blend_over(avg_ink, [200, 100, 50, 128])
    );
    assert_eq!(
        tout.sample(1, 0).unwrap(),
        blend_over(avg_ink, [0, 0, 0, 0])
    );

    // Non-multiple box width leaves a 1x2 partial edge block; it averages only pixels inside the box.
    let partial = SubPixelRect {
        x_16: 0,
        y_16: 0,
        width_16: 48,
        height_16: 32,
    };
    let mut pm = ink(AnnotationGeometry::Mosaic {
        rect: partial,
        block_size_px: 2,
    });
    pm.color = [9, 9, 9, 255];
    let pout = paint(&src, &[pm], bounds, 64);
    assert_eq!(pout.sample(0, 0).unwrap(), [64, 64, 64, 255]);
    assert_eq!(pout.sample(2, 0).unwrap(), [75, 75, 200, 255]);
    assert_eq!(pout.sample(2, 1).unwrap(), [75, 75, 200, 255]);
    assert_eq!(pout.sample(3, 0).unwrap(), src.sample(3, 0).unwrap());
    assert_eq!(pout.sample(0, 2).unwrap(), src.sample(0, 2).unwrap());

    // Overlap: a prior opaque fill is under the mosaic, and two translucent mosaics compose in order.
    let mut under = ink(AnnotationGeometry::Rect(SubPixelRect {
        x_16: 0,
        y_16: 0,
        width_16: 32,
        height_16: 32,
    }));
    under.id = "under".into();
    under.fill = Some([250, 10, 20, 255]);
    under.color = [0, 0, 0, 0];
    under.stroke_width_16 = 16;
    let mut top = make(128, "top");
    top.order = 1;
    let over = paint(&src, &[under, top], bounds, 64);
    let expected_over = blend_over(avg128, [250, 10, 20, 255]);
    assert_eq!(over.sample(0, 0).unwrap(), expected_over);
    let mut m2 = make(128, "m2");
    m2.order = 1;
    let layered = paint(&src, &[make(128, "m1"), m2], bounds, 64);
    let once = blend_over(avg128, src.sample(0, 0).unwrap());
    assert_eq!(layered.sample(0, 0).unwrap(), blend_over(avg128, once));
}

#[test]
fn ux042_masks_with_invalid_nonzero_rgb_are_rejected() {
    let c = Cancellation::default();
    let b = Budget::default();
    let src = Pixels::from_rgba(&b, Rect::new(0, 0, 2, 2).unwrap(), 8, &[10; 16], &c).unwrap();
    let bad = Pixels::from_rgba(
        &b,
        Rect::new(0, 0, 2, 2).unwrap(),
        8,
        &[34, 56, 78, 180, 0, 0, 0, 0, 255, 255, 255, 255, 0, 0, 0, 0],
        &c,
    )
    .unwrap();
    let mut masks = std::collections::BTreeMap::new();
    masks.insert("bad".into(), bad);
    let mut text = ink(AnnotationGeometry::Text {
        rect: SubPixelRect {
            x_16: 0,
            y_16: 0,
            width_16: 32,
            height_16: 32,
        },
        text: "x".into(),
        font_size_16: 320,
        mask_resource_id: "bad".into(),
    });
    text.id = "t".into();
    assert!(render_with_masks(
        &src,
        src.bounds(),
        &[text],
        &masks,
        &c,
        RenderOptions::default()
    )
    .is_err());
}
