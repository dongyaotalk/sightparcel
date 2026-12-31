#![forbid(unsafe_code)]

use sightparcel_core::{Delivery, Error, Outcome, Phase, Session};

#[test]
fn one_capture_and_one_output_at_a_time() {
    let mut s = Session::default();
    assert_eq!(s.phase(), Phase::Idle);
    let cap = s.acquire().unwrap();
    assert_eq!(s.phase(), Phase::Acquiring);
    assert_eq!(s.acquire().unwrap_err(), Error::InvalidPhase);
    assert_eq!(s.prepare(&cap).unwrap_err(), Error::InvalidPhase);
    s.acquired(&cap).unwrap();
    assert_eq!(s.phase(), Phase::Selecting);
    s.edit(&cap).unwrap();
    assert_eq!(s.phase(), Phase::Editing);
    let op = s.prepare(&cap).unwrap();
    assert_eq!(s.phase(), Phase::Preparing);
    assert_eq!(s.prepare(&cap).unwrap_err(), Error::InvalidPhase);
    assert!(!cap.cancellation().cancel());
    s.commit(&op, || (Delivery::Success, ())).unwrap();
    assert_eq!(
        s.phase(),
        Phase::Finished(Outcome::Committed(Delivery::Success))
    );
    assert_eq!(s.prepare(&cap).unwrap_err(), Error::InvalidPhase);
    assert_eq!(
        s.commit(&op.clone(), || panic!("replayed")),
        Err::<(), _>(Error::Stale)
    );
}

#[test]
fn cancelled_acquisition_selection_and_edit_reject_late_callbacks() {
    for phase in [Phase::Acquiring, Phase::Selecting, Phase::Editing] {
        let mut s = Session::default();
        let cap = s.acquire().unwrap();
        if phase != Phase::Acquiring {
            s.acquired(&cap).unwrap();
        }
        if phase == Phase::Editing {
            s.edit(&cap).unwrap();
        }
        assert_eq!(s.phase(), phase);
        assert!(cap.cancellation().cancel());
        assert_eq!(s.phase(), Phase::Finished(Outcome::Cancelled));
        assert_eq!(s.acquired(&cap), Err(Error::Cancelled));
        assert!(s.prepare(&cap).is_err());
        let current = s.acquire().unwrap();
        assert!(current.generation() > cap.generation());
        assert_eq!(s.acquired(&cap), Err(Error::Stale));
        s.acquired(&current).unwrap();
    }
}

#[test]
fn topology_permission_and_retry_invalidate_old_work() {
    let mut s = Session::default();
    let cap = s.acquire().unwrap();
    s.acquired(&cap).unwrap();
    let first = s.prepare(&cap).unwrap();
    s.fail_preparation(&first).unwrap();
    assert_eq!(s.phase(), Phase::Finished(Outcome::PreparationFailed));
    let retry = s.prepare(&cap).unwrap();
    assert_eq!(retry.generation(), first.generation());
    assert_eq!(retry.epoch(), first.epoch());
    assert!(retry.id() > first.id());
    assert_eq!(s.check(&first), Err(Error::Stale));
    s.topology_changed().unwrap();
    assert_eq!(retry.cancellation().check(), Err(Error::Cancelled));
    assert_eq!(s.check(&retry), Err(Error::Stale));
    let next = s.acquire().unwrap();
    assert!(next.epoch() > cap.epoch());
    s.acquired(&next).unwrap();
    let job = s.prepare(&next).unwrap();
    assert_eq!(s.check(&retry), Err(Error::Stale));
    s.revoke();
    assert_eq!(s.phase(), Phase::Finished(Outcome::Cancelled));
    assert_eq!(s.prepare(&next).unwrap_err(), Error::Stale);
    assert_eq!(
        s.commit(&job, || panic!("revoked")),
        Err::<(), _>(Error::Stale)
    );
}

#[test]
fn equal_counters_do_not_transfer_authority_between_owners() {
    let mut a = Session::default();
    let mut b = Session::default();
    let ca = a.acquire().unwrap();
    let cb = b.acquire().unwrap();
    assert_eq!(b.acquired(&ca), Err(Error::Stale));
    a.acquired(&ca).unwrap();
    b.acquired(&cb).unwrap();
    let oa = a.prepare(&ca).unwrap();
    let ob = b.prepare(&cb).unwrap();
    assert_eq!(b.check(&oa), Err(Error::Stale));
    drop(a);
    assert_eq!(oa.cancellation().check(), Err(Error::Cancelled));
    assert_eq!(b.check(&ob), Ok(()));
}

#[test]
fn session_counters_and_retry_keep_earlier_commits_independent() {
    let mut s = Session::default();
    assert_eq!(s.generation(), 0);
    assert_eq!(s.epoch(), 0);

    let first = s.acquire().unwrap();
    assert_eq!(s.generation(), 1);
    s.acquired(&first).unwrap();
    let op1 = s.prepare(&first).unwrap();
    s.fail_preparation(&op1).unwrap();
    assert_eq!(s.phase(), Phase::Finished(Outcome::PreparationFailed));

    // After a failed preparation (e.g. pin quota full), the same capture can retry.
    let op2 = s.prepare(&first).unwrap();
    assert_eq!(op2.generation(), 1);
    assert!(op2.id() > op1.id());
    s.commit(&op2, || (Delivery::Success, ())).unwrap();
    assert_eq!(
        s.phase(),
        Phase::Finished(Outcome::Committed(Delivery::Success))
    );

    // Later topology change and cancellation advance epoch/generation without altering old commit.
    s.topology_changed().unwrap();
    assert_eq!(s.epoch(), 1);
    let second = s.acquire().unwrap();
    assert_eq!(s.generation(), 2);
    assert_eq!(second.epoch(), 1);
    s.revoke();
    assert_eq!(s.phase(), Phase::Finished(Outcome::Cancelled));
    assert_eq!(s.check(&op2), Err(Error::Stale));
}
