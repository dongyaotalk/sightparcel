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
