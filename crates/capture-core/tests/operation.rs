#![forbid(unsafe_code)]

use sightparcel_core::{
    ClipboardFormat::{self, DibV5, Png},
    Delivery, Error, Outcome, Phase, Session,
};
use std::{sync::Barrier, thread};

struct Clipboard {
    original: bool,
    formats: Vec<ClipboardFormat>,
}

impl Clipboard {
    fn publish(&mut self, allowed: &[ClipboardFormat]) -> Delivery {
        self.original = false;
        self.formats.clear();
        for format in [Png, DibV5] {
            if allowed.contains(&format) {
                self.formats.push(format);
            }
        }
        match self.formats.as_slice() {
            [] => Delivery::Failed {
                clipboard_cleared: true,
            },
            &[available] => Delivery::Partial { available },
            _ => Delivery::Success,
        }
    }
}

#[test]
fn cancel_before_clear_preserves_original_contents() {
    let mut s = Session::default();
    let cap = s.acquire().unwrap();
    s.acquired(&cap).unwrap();
    let op = s.prepare(&cap).unwrap();
    let mut clipboard = Clipboard {
        original: true,
        formats: vec![DibV5],
    };
    let token = op.cancellation().clone();
    s.check(&op).unwrap();
    assert!(thread::spawn(move || token.cancel()).join().unwrap());
    assert_eq!(
        s.commit(&op, || (clipboard.publish(&[Png]), ())),
        Err(Error::Cancelled)
    );
    assert_eq!(s.fail_preparation(&op), Err(Error::Cancelled));
    assert_eq!(s.phase(), Phase::Finished(Outcome::Cancelled));
    assert!(clipboard.original);
    assert_eq!(clipboard.formats, [DibV5]);
}

#[test]
fn cancel_after_permit_reports_the_formats_actually_written() {
    for (allowed, expected) in [
        (vec![Png, DibV5], Delivery::Success),
        (vec![Png], Delivery::Partial { available: Png }),
        (vec![DibV5], Delivery::Partial { available: DibV5 }),
        (
            vec![],
            Delivery::Failed {
                clipboard_cleared: true,
            },
        ),
    ] {
        let mut s = Session::default();
        let cap = s.acquire().unwrap();
        s.acquired(&cap).unwrap();
        let op = s.prepare(&cap).unwrap();
        let mut clipboard = Clipboard {
            original: true,
            formats: vec![],
        };
        let entered = Barrier::new(2);
        thread::scope(|scope| {
            let cancel = scope.spawn(|| {
                entered.wait();
                op.cancellation().cancel()
            });
            s.commit(&op, || {
                entered.wait();
                assert!(!cancel.join().unwrap());
                (clipboard.publish(&allowed), ())
            })
            .unwrap();
        });
        assert!(!clipboard.original);
        assert_eq!(clipboard.formats, allowed);
        assert_eq!(s.phase(), Phase::Finished(Outcome::Committed(expected)));
        if expected != Delivery::Success {
            assert!(s.prepare(&cap).unwrap().id() > op.id());
            assert_eq!(s.check(&op), Err(Error::Stale));
        }
    }
}

#[test]
fn simultaneous_cancel_and_commit_have_exactly_one_winner() {
    let mut s = Session::default();
    for _ in 0..32 {
        let cap = s.acquire().unwrap();
        s.acquired(&cap).unwrap();
        let op = s.prepare(&cap).unwrap();
        let start = Barrier::new(2);
        let mut calls = 0;
        thread::scope(|scope| {
            let cancel = scope.spawn(|| {
                start.wait();
                op.cancellation().cancel()
            });
            start.wait();
            let result = s.commit(&op, || {
                calls += 1;
                (Delivery::Success, ())
            });
            if cancel.join().unwrap() {
                assert_eq!((result, calls), (Err(Error::Cancelled), 0));
            } else {
                assert_eq!((result, calls), (Ok(()), 1));
            }
        });
    }
}
