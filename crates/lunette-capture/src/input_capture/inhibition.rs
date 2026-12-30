//! Runs the idle inhibitor on a thread of its own.
//!
//! Inhibiting the host's idle handling means calls to host services that can
//! answer slowly: a D-Bus connection's registration alone can wait about 25
//! seconds. The capture worker therefore only records whether it wants the
//! inhibition and wakes this thread through a bounded channel, so the toggle,
//! the stall watchdog, and every release keep running while a call waits.
//! One thread makes every call, which a Windows execution state, owned by the
//! thread that sets it, requires.

use std::{
    fmt, io,
    sync::{
        Arc,
        atomic::{AtomicU8, Ordering},
        mpsc::{self, Receiver, RecvTimeoutError, SyncSender, TrySendError},
    },
    thread::{self, JoinHandle},
    time::Duration,
};

use tracing::{debug, warn};

use crate::input_capture::source::IdleInhibitor;

/// How long dropping the thread waits for a call already under way. Past it,
/// the thread finishes on its own, and the process's exit ends any
/// inhibition it still holds.
const JOIN_TIMEOUT: Duration = Duration::from_secs(2);

/// The idle inhibitor's thread, which the worker steers without waiting.
pub(crate) struct InhibitionThread {
    wanted: Arc<AtomicU8>,
    /// Holds at most one wake; a full channel already holds one.
    wake: SyncSender<()>,
    thread: Option<JoinHandle<()>>,
    /// Disconnects when the thread finishes, including by a panic.
    finished: Receiver<()>,
}

impl InhibitionThread {
    /// Starts the thread, which owns `inhibitor` from then on.
    ///
    /// # Errors
    ///
    /// The operating system's error when the thread cannot be created.
    pub(crate) fn spawn(inhibitor: Box<dyn IdleInhibitor>) -> io::Result<Self> {
        let wanted = Arc::new(AtomicU8::new(Wanted::Allow as u8));
        let (wake, woken) = mpsc::sync_channel(1);
        let (finishing, finished) = mpsc::sync_channel::<()>(0);
        let thread = thread::Builder::new()
            .name("lunette-idle-inhibit".to_owned())
            .spawn({
                let wanted = Arc::clone(&wanted);
                move || {
                    run(inhibitor, &wanted, &woken);
                    // Naming the sender moves it into the thread, which
                    // disconnects it on the way out, by a panic too.
                    drop(finishing);
                }
            })?;
        Ok(Self {
            wanted,
            wake,
            thread: Some(thread),
            finished,
        })
    }

    /// Asks the thread to inhibit, or to stop inhibiting, and returns at once.
    pub(crate) fn set(&self, inhibit: bool) {
        let wanted = if inhibit {
            Wanted::Inhibit
        } else {
            Wanted::Allow
        };
        self.wanted.store(wanted as u8, Ordering::Release);
        self.wake();
    }

    fn wake(&self) {
        match self.wake.try_send(()) {
            Ok(()) | Err(TrySendError::Full(())) => {}
            Err(TrySendError::Disconnected(())) => {
                warn!(
                    "idle inhibition: its thread has stopped, so the host's idle handling is not inhibited"
                );
            }
        }
    }
}

impl Drop for InhibitionThread {
    fn drop(&mut self) {
        self.wanted.store(Wanted::Stop as u8, Ordering::Release);
        self.wake();
        let Some(thread) = self.thread.take() else {
            return;
        };
        match self.finished.recv_timeout(JOIN_TIMEOUT) {
            Ok(()) | Err(RecvTimeoutError::Disconnected) => {
                if thread.join().is_err() {
                    warn!("idle inhibition: its thread panicked");
                }
            }
            Err(RecvTimeoutError::Timeout) => debug!(
                "idle inhibition: a call is still under way, so the thread ends the inhibition on its own"
            ),
        }
    }
}

impl fmt::Debug for InhibitionThread {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("InhibitionThread").finish_non_exhaustive()
    }
}

/// What the worker last asked for.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
enum Wanted {
    Allow = 0,
    Inhibit = 1,
    Stop = 2,
}

impl Wanted {
    const fn from_u8(value: u8) -> Self {
        match value {
            1 => Self::Inhibit,
            2 => Self::Stop,
            _ => Self::Allow,
        }
    }
}

/// The thread: brings the inhibition in line with what the worker last asked
/// for each time it is woken, so a burst of requests while a call waits ends
/// in the last one.
fn run(mut inhibitor: Box<dyn IdleInhibitor>, wanted: &AtomicU8, woken: &Receiver<()>) {
    let mut inhibiting = false;
    while woken.recv().is_ok() {
        match Wanted::from_u8(wanted.load(Ordering::Acquire)) {
            Wanted::Stop => break,
            Wanted::Inhibit if !inhibiting => {
                inhibiting = true;
                if let Err(error) = inhibitor.inhibit() {
                    warn!(
                        "{error}; the host may lock or blank its screens while capture is active"
                    );
                }
            }
            Wanted::Allow if inhibiting => {
                inhibiting = false;
                inhibitor.allow();
            }
            Wanted::Inhibit | Wanted::Allow => {}
        }
    }
    inhibitor.allow();
}

#[cfg(test)]
mod tests {
    #![expect(
        clippy::expect_used,
        reason = "a failed expectation is how a test reports a failure; the ban is on production code"
    )]

    use std::{sync::mpsc::Sender, time::Instant};

    use parking_lot::{Condvar, Mutex};

    use super::*;
    use crate::input_capture::{InhibitError, fake::FakeInhibitor};

    #[test]
    fn the_thread_follows_the_last_request_and_allows_when_dropped() {
        let inhibitor = FakeInhibitor::default();
        let thread = InhibitionThread::spawn(Box::new(inhibitor.clone())).expect("the thread");

        thread.set(true);
        inhibitor.wait_until(true);
        thread.set(false);
        inhibitor.wait_until(false);
        thread.set(true);
        inhibitor.wait_until(true);

        drop(thread);
        assert!(!inhibitor.inhibiting());
    }

    /// An inhibitor whose inhibit waits until the test lets it answer, as a
    /// host service that does not answer does.
    struct Blocking {
        entered: Sender<()>,
        open: Arc<(Mutex<bool>, Condvar)>,
    }

    impl IdleInhibitor for Blocking {
        fn inhibit(&mut self) -> Result<(), InhibitError> {
            let _ = self.entered.send(());
            let (open, changed) = &*self.open;
            let mut open = open.lock();
            while !*open {
                changed.wait(&mut open);
            }
            Ok(())
        }

        fn allow(&mut self) {}
    }

    #[test]
    fn a_blocked_call_does_not_hold_up_the_caller() {
        let (entered, inside) = mpsc::channel();
        let open = Arc::new((Mutex::new(false), Condvar::new()));
        let thread = InhibitionThread::spawn(Box::new(Blocking {
            entered,
            open: Arc::clone(&open),
        }))
        .expect("the thread");

        thread.set(true);
        inside
            .recv_timeout(Duration::from_secs(10))
            .expect("the inhibitor was called");
        let started = Instant::now();
        for _ in 0..100 {
            thread.set(false);
            thread.set(true);
        }
        assert!(
            started.elapsed() < Duration::from_secs(1),
            "requests return while a call waits"
        );

        let (lock, changed) = &*open;
        *lock.lock() = true;
        changed.notify_all();
        drop(thread);
    }
}
