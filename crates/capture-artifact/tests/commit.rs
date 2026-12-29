#![forbid(unsafe_code)]

use sightparcel_artifact::{encode_png, save_new, EncodedPng, Error};
use sightparcel_core::{
    Budget, Delivery, Error as CoreError, Operation, Outcome, Phase, Pixels, Rect, Session,
};
use std::{
    fs,
    hash::{BuildHasher, RandomState},
    io,
    path::Path,
    sync::Barrier,
    thread,
};

fn in_directory(test: impl FnOnce(&Path)) {
    let suffix = RandomState::new().hash_one(std::process::id());
    let dir = std::env::temp_dir().join(format!("sightparcel-{suffix:016x}"));
    fs::create_dir(&dir).unwrap();
    test(&dir.join("selection.png"));
    fs::remove_dir(dir).expect("no staging files should remain");
}

fn prepared(red: u8) -> (Session, Operation, EncodedPng) {
    let mut session = Session::default();
    let cap = session.acquire().unwrap();
    let px = Pixels::from_rgba(
        &Budget::default(),
        Rect::new(-1, 0, 1, 1).unwrap(),
        4,
        &[red, 20, 30, 255],
        cap.cancellation(),
    )
    .unwrap();
    session.acquired(&cap).unwrap();
    let op = session.prepare(&cap).unwrap();
    let png = encode_png(&mut session, &op, &px).unwrap();
    (session, op, png)
}

#[test]
fn new_file_matches_memory_and_permission_cannot_replay() {
    in_directory(|target| {
        let (mut s, op, png) = prepared(87);
        save_new(&mut s, &png, target).unwrap();
        assert!(!op.cancellation().cancel());
        assert_eq!(
            s.phase(),
            Phase::Finished(Outcome::Committed(Delivery::Success))
        );
        assert_eq!(fs::read(target).unwrap(), png.bytes());
        assert!(matches!(
            save_new(&mut s, &png, &target.with_file_name("second.png")),
            Err(Error::Core(CoreError::Stale))
        ));
        fs::remove_file(target).unwrap();
    });
}

#[test]
fn cancellation_and_old_generations_create_nothing() {
    in_directory(|target| {
        let (mut s, op, png) = prepared(1);
        assert!(op.cancellation().cancel());
        assert!(matches!(
            save_new(&mut s, &png, target),
            Err(Error::Core(CoreError::Cancelled))
        ));
        s.acquire().unwrap();
        assert!(matches!(
            save_new(&mut s, &png, target),
            Err(Error::Core(CoreError::Stale))
        ));
        let (mut other, _, _) = prepared(2);
        assert!(matches!(
            save_new(&mut other, &png, target),
            Err(Error::Core(CoreError::Stale))
        ));
    });
}

#[test]
fn existing_destination_and_missing_parent_are_untouched() {
    in_directory(|target| {
        let (mut s, _, png) = prepared(2);
        fs::write(target, b"keep").unwrap();
        assert!(
            matches!(save_new(&mut s,&png,target),Err(Error::Io(e)) if e.kind()==io::ErrorKind::AlreadyExists)
        );
        assert_eq!(
            s.phase(),
            Phase::Finished(Outcome::Committed(Delivery::Failed {
                clipboard_cleared: false
            }))
        );
        assert_eq!(fs::read(target).unwrap(), b"keep");
        fs::remove_file(target).unwrap();
        let (mut s, _, png) = prepared(3);
        assert!(matches!(
            save_new(&mut s, &png, &target.join("new.png")),
            Err(Error::Io(_))
        ));
        assert_eq!(s.phase(), Phase::Finished(Outcome::PreparationFailed));
    });
}

#[test]
fn concurrent_saves_publish_exactly_one_complete_image() {
    in_directory(|target| {
        let barrier = Barrier::new(2);
        let save = |red| {
            let (mut s, _, png) = prepared(red);
            barrier.wait();
            match save_new(&mut s, &png, target) {
                Ok(()) => Some(png),
                Err(Error::Io(e)) if e.kind() == io::ErrorKind::AlreadyExists => None,
                Err(e) => panic!("unexpected error {e}"),
            }
        };
        let (a, b) = thread::scope(|scope| {
            let first = scope.spawn(|| save(10));
            let second = save(20);
            (first.join().unwrap(), second)
        });
        let winner = a.xor(b).expect("exactly one winner");
        assert_eq!(fs::read(target).unwrap(), winner.bytes());
        fs::remove_file(target).unwrap();
    });
}

#[cfg(unix)]
#[test]
fn symlink_destination_and_linked_parent_cannot_redirect_output() {
    use std::os::unix::fs::symlink;
    in_directory(|target| {
        let external = target.with_file_name("external");
        fs::write(&external, b"untouched").unwrap();
        symlink(&external, target).unwrap();
        let (mut s, _, png) = prepared(4);
        assert!(save_new(&mut s, &png, target).is_err());
        assert!(fs::symlink_metadata(target).unwrap().is_symlink());
        assert_eq!(fs::read(&external).unwrap(), b"untouched");
        fs::remove_file(&external).unwrap();
        fs::remove_file(target).unwrap();
        symlink(target.parent().unwrap(), target).unwrap();
        let (mut s, _, png) = prepared(5);
        assert!(matches!(
            save_new(&mut s, &png, &target.join("other.png")),
            Err(Error::InvalidDestination)
        ));
        fs::remove_file(target).unwrap();
    });
}
