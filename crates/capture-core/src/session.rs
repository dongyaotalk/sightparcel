use crate::{Cancellation, Delivery, Error, Operation, Outcome};

#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub enum Phase {
    #[default]
    Idle,
    Acquiring,
    Selecting,
    Editing,
    Preparing,
    Committing,
    Finished(Outcome),
}

/// Identity for callbacks arriving from the permission dialog, frame provider or UI.
#[derive(Clone, Debug)]
pub struct Capture {
    generation: u64,
    epoch: u64,
    token: Cancellation,
}

impl Capture {
    pub fn generation(&self) -> u64 {
        self.generation
    }
    pub fn epoch(&self) -> u64 {
        self.epoch
    }
    pub fn cancellation(&self) -> &Cancellation {
        &self.token
    }
}

/// One serialized owner manages the session. UI cancellation needs only a token,
/// never the session lock or a place on the owner's work queue.
#[derive(Debug, Default)]
pub struct Session {
    phase: Phase,
    generation: u64,
    epoch: u64,
    sequence: u64,
    capture: Option<Capture>,
    output: Option<Operation>,
}

fn next(value: u64) -> Result<u64, Error> {
    value.checked_add(1).ok_or(Error::Overflow)
}

impl Session {
    pub fn generation(&self) -> u64 {
        self.generation
    }

    pub fn epoch(&self) -> u64 {
        self.epoch
    }

    pub fn phase(&self) -> Phase {
        let token = match self.phase {
            Phase::Acquiring | Phase::Selecting | Phase::Editing => {
                self.capture.as_ref().map(Capture::cancellation)
            }
            Phase::Preparing => self.output.as_ref().map(Operation::cancellation),
            _ => None,
        };
        if token.is_some_and(|token| token.check() == Err(Error::Cancelled)) {
            Phase::Finished(Outcome::Cancelled)
        } else {
            self.phase
        }
    }

    pub fn acquire(&mut self) -> Result<Capture, Error> {
        if !matches!(self.phase(), Phase::Idle | Phase::Finished(_)) {
            return Err(Error::InvalidPhase);
        }
        self.generation = next(self.generation)?;
        let capture = Capture {
            generation: self.generation,
            epoch: self.epoch,
            token: Cancellation::default(),
        };
        self.output = None;
        self.capture = Some(capture.clone());
        self.phase = Phase::Acquiring;
        Ok(capture)
    }

    pub(crate) fn validate(&self, capture: &Capture) -> Result<(), Error> {
        if capture.generation != self.generation
            || capture.epoch != self.epoch
            || !self
                .capture
                .as_ref()
                .is_some_and(|c| c.token.same(&capture.token))
        {
            return Err(Error::Stale);
        }
        Ok(())
    }

    /// The host calls this only after authorization and acquisition of a valid frame.
    pub fn acquired(&mut self, capture: &Capture) -> Result<(), Error> {
        self.validate(capture)?;
        capture.token.check()?;
        if self.phase != Phase::Acquiring {
            return Err(Error::InvalidPhase);
        }
        self.phase = Phase::Selecting;
        Ok(())
    }

    pub fn edit(&mut self, capture: &Capture) -> Result<(), Error> {
        self.validate(capture)?;
        capture.token.check()?;
        if self.phase != Phase::Selecting {
            return Err(Error::InvalidPhase);
        }
        self.phase = Phase::Editing;
        Ok(())
    }

    /// Call after making an independent selection and freezing the edit snapshot.
    /// A failed or partial delivery may be retried only under a new operation ID.
    pub fn prepare(&mut self, capture: &Capture) -> Result<Operation, Error> {
        self.validate(capture)?;
        let id = next(self.sequence)?;
        match self.phase {
            Phase::Selecting | Phase::Editing => capture.token.seal()?,
            Phase::Finished(
                Outcome::PreparationFailed
                | Outcome::Committed(Delivery::Failed { .. } | Delivery::Partial { .. }),
            ) => {}
            _ => return Err(Error::InvalidPhase),
        }
        self.sequence = id;
        let op = Operation {
            generation: self.generation,
            id,
            epoch: self.epoch,
            token: Cancellation::default(),
        };
        self.output = Some(op.clone());
        self.phase = Phase::Preparing;
        Ok(op)
    }

    /// Invalidate any outstanding acquisition, output or retry on loss of permission.
    pub fn revoke(&mut self) {
        if let Some(capture) = self.capture.take() {
            capture.token.cancel();
        }
        if let Some(op) = self.output.take() {
            op.token.cancel();
        }
        if !matches!(
            self.phase,
            Phase::Idle | Phase::Committing | Phase::Finished(_)
        ) {
            self.phase = Phase::Finished(Outcome::Cancelled);
        }
    }

    pub fn topology_changed(&mut self) -> Result<(), Error> {
        self.revoke();
        self.epoch = next(self.epoch)?;
        Ok(())
    }

    pub fn check(&self, op: &Operation) -> Result<(), Error> {
        if self.phase != Phase::Preparing
            || op.generation != self.generation
            || op.id != self.sequence
            || op.epoch != self.epoch
            || !self
                .output
                .as_ref()
                .is_some_and(|o| o.token.same(&op.token))
        {
            return Err(Error::Stale);
        }
        op.token.check()
    }

    pub fn fail_preparation(&mut self, op: &Operation) -> Result<(), Error> {
        self.check(op)?;
        op.token.seal()?;
        self.phase = Phase::Finished(Outcome::PreparationFailed);
        Ok(())
    }

    /// Enter commit and synchronously perform the prepared action, exactly once.
    /// The host must hold clipboard access and prepare all formats before calling.
    /// The callback cannot return a cancellation or defer the commit permit.
    pub fn commit<T>(
        &mut self,
        op: &Operation,
        publish: impl FnOnce() -> (Delivery, T),
    ) -> Result<T, Error> {
        self.check(op)?;
        op.token.seal()?;
        self.phase = Phase::Committing;
        let (delivery, result) = publish();
        self.phase = Phase::Finished(Outcome::Committed(delivery));
        Ok(result)
    }
}

impl Drop for Session {
    fn drop(&mut self) {
        self.revoke();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn counters_never_wrap() {
        let mut session = Session::default();
        session.generation = u64::MAX;
        assert_eq!(session.acquire().unwrap_err(), Error::Overflow);
        session.generation = 0;
        session.epoch = u64::MAX;
        let capture = session.acquire().unwrap();
        session.acquired(&capture).unwrap();
        session.sequence = u64::MAX;
        assert_eq!(session.prepare(&capture).unwrap_err(), Error::Overflow);
        assert_eq!(session.topology_changed(), Err(Error::Overflow));
        assert_eq!(capture.token.check(), Err(Error::Cancelled));
    }
}
