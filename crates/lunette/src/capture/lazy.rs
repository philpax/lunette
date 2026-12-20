//! Opens the capture sources once the session presents its first frame, on a
//! thread of its own.
//!
//! A headless run, such as the bindings reference or a test of the binary's
//! exit status, presents nothing and never opens a device or the portal. The
//! portal can wait for a permission answer, so the frame thread never waits
//! for the sources to open: until they have, capture reports no source and
//! refuses a start.

use std::{
    cell::RefCell,
    fmt, io,
    sync::mpsc::{self, Receiver, TryRecvError},
    thread,
};

use lunette_capture::input_capture::{
    Availability, CaptureChange, CaptureHandle, CaptureState, Delivery, Presence, Refusal, Toggle,
};
use tracing::warn;

use crate::capture::CaptureControl;

/// What opening capture produced: the worker, and whatever must live as long
/// as it, such as the host-session watcher.
pub struct OpenedCapture {
    pub handle: CaptureHandle,
    /// Dropped after the handle, so the worker releases the devices first.
    pub guards: Vec<Box<dyn Send>>,
}

/// Opens the platform's sources with the toggle the configuration set, or
/// reports why the worker thread could not start.
pub type CaptureOpener = Box<dyn FnOnce(Option<Toggle>) -> io::Result<OpenedCapture> + Send>;

/// Capture that opens on the first frame with a presence.
pub struct LazyCapture {
    state: RefCell<State>,
    /// The answers to requests made while nothing is open.
    answers: RefCell<Vec<Delivery>>,
}

enum State {
    Closed {
        opener: CaptureOpener,
        toggle: Option<Toggle>,
    },
    Opening {
        receiver: Receiver<io::Result<OpenedCapture>>,
        toggle: Option<Toggle>,
    },
    Open(OpenedCapture),
    /// The opening thread could not start or ended without an answer.
    Failed,
}

impl LazyCapture {
    /// Capture that `opener` opens, with the toggle it starts with until the
    /// configuration sets one.
    #[must_use]
    pub fn new(opener: CaptureOpener, toggle: Option<Toggle>) -> Self {
        Self {
            state: RefCell::new(State::Closed { opener, toggle }),
            answers: RefCell::default(),
        }
    }

    /// Starts opening, or installs what the opening thread produced.
    fn advance(&self) {
        let mut state = self.state.borrow_mut();
        let next = match std::mem::replace(&mut *state, State::Failed) {
            State::Closed { opener, toggle } => {
                let (sender, receiver) = mpsc::sync_channel(1);
                let spawned = thread::Builder::new()
                    .name("lunette-capture-open".to_owned())
                    .spawn(move || {
                        // A session that ended while the sources opened drops them here.
                        let _ = sender.send(opener(toggle));
                    });
                match spawned {
                    Ok(_) => State::Opening { receiver, toggle },
                    Err(error) => {
                        warn!(%error, "input capture: the thread that opens capture could not start");
                        State::Failed
                    }
                }
            }
            State::Opening { receiver, toggle } => match receiver.try_recv() {
                Ok(Ok(opened)) => {
                    // The configuration may have set the toggle while capture opened.
                    opened.handle.set_toggle(toggle);
                    State::Open(opened)
                }
                Ok(Err(error)) => {
                    warn!(%error, "input capture: the capture worker could not start");
                    State::Failed
                }
                Err(TryRecvError::Empty) => State::Opening { receiver, toggle },
                Err(TryRecvError::Disconnected) => {
                    warn!("input capture: opening capture ended without an answer");
                    State::Failed
                }
            },
            other => other,
        };
        *state = next;
    }

    fn refuse(&self) {
        self.answers
            .borrow_mut()
            .push(Delivery::Changed(CaptureChange::Refused {
                reason: Refusal::Unavailable,
            }));
    }
}

impl fmt::Debug for LazyCapture {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let state = match &*self.state.borrow() {
            State::Closed { .. } => "closed",
            State::Opening { .. } => "opening",
            State::Open(_) => "open",
            State::Failed => "failed",
        };
        f.debug_struct("LazyCapture")
            .field("state", &state)
            .finish_non_exhaustive()
    }
}

impl CaptureControl for LazyCapture {
    fn availability(&self) -> Availability {
        match &*self.state.borrow() {
            State::Open(opened) => opened.handle.availability().clone(),
            State::Closed { .. } | State::Opening { .. } | State::Failed => Availability::default(),
        }
    }

    fn request_start(&self) {
        match &*self.state.borrow() {
            State::Open(opened) => opened.handle.request_start(),
            State::Closed { .. } | State::Opening { .. } | State::Failed => self.refuse(),
        }
    }

    /// Asks the worker to stop, or answers that nothing is capturing while
    /// no worker runs.
    fn request_stop(&self) {
        match &*self.state.borrow() {
            State::Open(opened) => opened.handle.request_stop(),
            State::Closed { .. } | State::Opening { .. } | State::Failed => {
                self.answers
                    .borrow_mut()
                    .push(Delivery::Changed(CaptureChange::Unchanged {
                        state: CaptureState::Inactive,
                        source: None,
                    }));
            }
        }
    }

    fn set_toggle(&self, toggle: Option<Toggle>) {
        match &mut *self.state.borrow_mut() {
            State::Open(opened) => opened.handle.set_toggle(toggle),
            State::Closed {
                toggle: pending, ..
            }
            | State::Opening {
                toggle: pending, ..
            } => *pending = toggle,
            State::Failed => {}
        }
    }

    fn frame(&self, presence: Presence) {
        self.advance();
        if let State::Open(opened) = &*self.state.borrow() {
            opened.handle.frame(presence);
        }
    }

    fn drain(&self) -> Vec<Delivery> {
        let mut deliveries = std::mem::take(&mut *self.answers.borrow_mut());
        if let State::Open(opened) = &*self.state.borrow() {
            deliveries.extend(opened.handle.drain());
        }
        deliveries
    }
}

#[cfg(test)]
mod tests;
