//! A capture source, clock, and inhibitor that touch no device, for tests here
//! and in the crates above.

use std::{
    collections::VecDeque,
    sync::Arc,
    time::{Duration, Instant},
};

use parking_lot::{Condvar, Mutex};

use crate::input_capture::{
    source::{
        CaptureSource, Grab, IdleInhibitor, InhibitError, InjectionHold, Opened, Opener, Reporter,
        SourceError,
    },
    state::{Activation, HostCondition, Locks, Refused, SourceKind},
    worker::Clock,
};

/// What a [`FakeSource`] was asked to do, and what it answers next.
#[derive(Debug, Default)]
pub struct FakeSourceLog {
    /// Grab answers to give, in order. An empty queue answers
    /// [`Grab::Grabbed`] with no lock key on.
    pub answers: VecDeque<Result<Grab, SourceError>>,
    pub grabs: usize,
    pub releases: usize,
    /// Whether the devices are currently withheld.
    pub grabbed: bool,
    /// How many times the source opened.
    pub opens: usize,
    pub open: bool,
    /// Why the next opening is refused.
    pub refused: Option<Refused>,
    /// The host session as the source opens.
    pub host: HostCondition,
    /// Where the open source sends its input.
    pub reporter: Option<Reporter>,
    /// Whether the devices were still withheld at each release of what
    /// [`FakeSource::injection`] holds.
    pub injection_released: Vec<bool>,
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

    /// The log a test shares with the source.
    #[must_use]
    pub fn log(&self) -> Arc<Mutex<FakeSourceLog>> {
        Arc::clone(&self.log)
    }

    /// Injection whose releases the log records.
    #[must_use]
    pub fn injection(&self) -> Arc<dyn InjectionHold> {
        Arc::new(FakeInjection(self.log()))
    }

    /// Opens the source for the worker.
    #[must_use]
    pub fn opener(&self) -> Opener {
        let source = self.clone();
        Arc::new(move |reporter, _purpose| {
            let mut log = source.log.lock();
            log.opens += 1;
            if let Some(refused) = log.refused.take() {
                return Err(refused);
            }
            log.open = true;
            log.reporter = Some(reporter);
            Ok(Opened {
                source: Box::new(OpenFake(source.clone())),
                host: log.host,
                guards: Vec::new(),
            })
        })
    }
}

/// See [`FakeSource::injection`].
#[derive(Debug)]
struct FakeInjection(Arc<Mutex<FakeSourceLog>>);

impl InjectionHold for FakeInjection {
    fn release(&self) {
        let mut log = self.0.lock();
        let withheld = log.grabbed;
        log.injection_released.push(withheld);
    }
}

/// A [`FakeSource`] the worker holds open, which closes when it drops.
struct OpenFake(FakeSource);

impl Drop for OpenFake {
    fn drop(&mut self) {
        let mut log = self.0.log.lock();
        log.open = false;
        log.grabbed = false;
    }
}

impl CaptureSource for OpenFake {
    fn kind(&self) -> SourceKind {
        self.0.kind
    }

    fn activation(&self) -> Activation {
        self.0.activation
    }

    fn grab(&mut self) -> Result<Grab, SourceError> {
        let mut log = self.0.log.lock();
        log.grabs += 1;
        let answer = log
            .answers
            .pop_front()
            .unwrap_or(Ok(Grab::Grabbed(Locks::default())));
        log.grabbed = matches!(answer, Ok(Grab::Grabbed(_)));
        answer
    }

    fn release(&mut self) {
        let mut log = self.0.log.lock();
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
///
/// The worker calls it from a thread of its own, so a test waits for the
/// state it expects.
#[derive(Debug, Clone, Default)]
pub struct FakeInhibitor {
    inhibiting: Arc<(Mutex<bool>, Condvar)>,
}

impl FakeInhibitor {
    /// How long [`FakeInhibitor::wait_until`] waits before it fails.
    const PATIENCE: Duration = Duration::from_secs(10);

    #[must_use]
    pub fn inhibiting(&self) -> bool {
        *self.inhibiting.0.lock()
    }

    /// Waits until the inhibitor is or is not inhibiting.
    ///
    /// # Panics
    ///
    /// When it does not get there within ten seconds, which fails the test.
    pub fn wait_until(&self, inhibiting: bool) {
        let (state, changed) = &*self.inhibiting;
        let deadline = Instant::now() + Self::PATIENCE;
        let mut state = state.lock();
        while *state != inhibiting {
            assert!(
                !changed.wait_until(&mut state, deadline).timed_out(),
                "the inhibitor never became {}",
                if inhibiting { "inhibiting" } else { "allowing" }
            );
        }
    }

    fn set(&self, inhibiting: bool) {
        let (state, changed) = &*self.inhibiting;
        *state.lock() = inhibiting;
        changed.notify_all();
    }
}

impl IdleInhibitor for FakeInhibitor {
    fn inhibit(&mut self) -> Result<(), InhibitError> {
        self.set(true);
        Ok(())
    }

    fn allow(&mut self) {
        self.set(false);
    }
}
