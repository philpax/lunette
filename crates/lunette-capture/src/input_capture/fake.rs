//! A capture source, clock, and inhibitor that touch no device, for tests here
//! and in the crates above.

use std::{
    collections::VecDeque,
    sync::Arc,
    time::{Duration, Instant},
};

use parking_lot::Mutex;

use crate::input_capture::{
    source::{CaptureSource, Grab, IdleInhibitor, InhibitError, SourceError},
    state::{Activation, SourceKind},
    worker::Clock,
};

/// What a [`FakeSource`] was asked to do, and what it answers next.
#[derive(Debug, Default)]
pub struct FakeSourceLog {
    /// Grab answers to give, in order. An empty queue answers [`Grab::Grabbed`].
    pub answers: VecDeque<Result<Grab, SourceError>>,
    pub grabs: usize,
    pub releases: usize,
    /// Whether the devices are currently withheld.
    pub grabbed: bool,
}

/// A source that records its calls in a shared log.
#[derive(Debug, Clone)]
pub struct FakeSource {
    kind: SourceKind,
    activation: Activation,
    log: Arc<Mutex<FakeSourceLog>>,
}

impl FakeSource {
    #[must_use]
    pub fn new(kind: SourceKind, activation: Activation) -> Self {
        Self {
            kind,
            activation,
            log: Arc::default(),
        }
    }

    /// The log a test reads after the worker has taken the source.
    #[must_use]
    pub fn log(&self) -> Arc<Mutex<FakeSourceLog>> {
        Arc::clone(&self.log)
    }
}

impl CaptureSource for FakeSource {
    fn kind(&self) -> SourceKind {
        self.kind
    }

    fn activation(&self) -> Activation {
        self.activation
    }

    fn grab(&mut self) -> Result<Grab, SourceError> {
        let mut log = self.log.lock();
        log.grabs += 1;
        let answer = log.answers.pop_front().unwrap_or(Ok(Grab::Grabbed));
        log.grabbed = matches!(answer, Ok(Grab::Grabbed));
        answer
    }

    fn release(&mut self) {
        let mut log = self.log.lock();
        log.releases += 1;
        log.grabbed = false;
    }
}

/// A clock a test moves by hand.
#[derive(Debug, Clone)]
pub struct FakeClock {
    now: Arc<Mutex<Instant>>,
}

impl FakeClock {
    #[must_use]
    pub fn new() -> Self {
        Self {
            now: Arc::new(Mutex::new(Instant::now())),
        }
    }

    pub fn advance(&self, by: Duration) {
        *self.now.lock() += by;
    }
}

impl Default for FakeClock {
    fn default() -> Self {
        Self::new()
    }
}

impl Clock for FakeClock {
    fn now(&self) -> Instant {
        *self.now.lock()
    }
}

/// An inhibitor that records whether it is inhibiting.
#[derive(Debug, Clone, Default)]
pub struct FakeInhibitor {
    inhibiting: Arc<Mutex<bool>>,
}

impl FakeInhibitor {
    #[must_use]
    pub fn inhibiting(&self) -> bool {
        *self.inhibiting.lock()
    }
}

impl IdleInhibitor for FakeInhibitor {
    fn inhibit(&mut self) -> Result<(), InhibitError> {
        *self.inhibiting.lock() = true;
        Ok(())
    }

    fn allow(&mut self) {
        *self.inhibiting.lock() = false;
    }
}
