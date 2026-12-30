use sightparcel_core::*;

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
