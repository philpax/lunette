//! Linux-only: the portal [`CaptureSource`] and the thread that runs its
//! session.
//!
//! One thread owns the session-bus connection and the EIS connection and waits
//! on both sockets, so the portal's signals and the captured input reach the
//! session in one order. The worker thread asks it to release or stop through
//! flags and a wake socket, and waits for it only boundedly when the source is
//! dropped.
//!
//! The worker drops the source before its inbox, so a portal thread blocked
//! on a full inbox finishes only after the drop returns. The drop therefore
//! waits a bounded time for the thread and leaves it to finish on its own past
//! that; it then disables and closes the session once its report fails.

use std::{
    io::{self, Read, Write},
    os::{fd::AsRawFd, unix::net::UnixStream},
    sync::{
        Arc,
        mpsc::{self, Receiver, RecvTimeoutError},
    },
    thread::{self, JoinHandle},
    time::{Duration, Instant},
};

use tracing::{info, warn};

use crate::input_capture::{
    linux::portal::{
        dbus::DbusPortal,
        ei::{self, Handshaken, ReisStream},
        error::{PortalUnavailable, UnavailableKind},
        session::{Control, Flow, Session, pump},
        wait,
    },
    source::{CaptureSource, Grab, Reporter, SourceError, SourceErrorKind},
    state::{Activation, SourceKind},
};

/// The bound on the libei handshake with the compositor's EIS server.
const HANDSHAKE_TIMEOUT: Duration = Duration::from_secs(10);

/// How long the portal thread waits before checking its flags again when no
/// socket wakes it. Every request also writes to the wake socket, so this only
/// bounds the cost of a lost wake.
const WAKE_INTERVAL: Duration = Duration::from_secs(1);

/// How long dropping the source waits for its thread to finish, which includes
/// a portal call already under way.
const JOIN_TIMEOUT: Duration = Duration::from_secs(2);

/// Opens the InputCapture portal source.
///
/// Creates a portal session, which may show the user a permission dialog;
/// arms a barrier on the right edge of the rightmost screen; connects to the
/// compositor's EIS server; and enables capture. Each portal response is
/// awaited for at most 60 s, so a start cannot wait forever on an unanswered
/// dialog.
///
/// # Errors
///
/// [`PortalUnavailable`] when there is no portal, its backend lacks
/// InputCapture, or any step is refused or fails. Its reason names the step.
pub fn open(reporter: Reporter) -> Result<PortalSource, PortalUnavailable> {
    let (wake, woken) = UnixStream::pair()
        .and_then(|(wake, woken)| {
            wake.set_nonblocking(true)?;
            woken.set_nonblocking(true)?;
            Ok((wake, woken))
        })
        .map_err(|error| PortalUnavailable::new(UnavailableKind::Wake(error)))?;
    let (mut session, socket) = Session::establish(DbusPortal::connect()?)?;
    let handshaken = ei::handshake(socket, HANDSHAKE_TIMEOUT)
        .map_err(|error| PortalUnavailable::new(UnavailableKind::Eis(error)))?;
    session.enable()?;
    if let Some(placement) = session.placement() {
        info!(
            x = placement.barrier.x1,
            top = placement.barrier.y1,
            bottom = placement.barrier.y2,
            "input capture: the portal source starts capture when the host pointer crosses the \
             right edge of the rightmost screen"
        );
    }
    let control = Arc::new(Control::default());
    let thread_control = Arc::clone(&control);
    let (finishing, finished) = mpsc::sync_channel(0);
    let thread = thread::Builder::new()
        .name("lunette-input-portal".to_owned())
        .spawn(move || {
            run(session, handshaken, &thread_control, &woken, reporter);
            // Naming the sender moves it into the thread, which disconnects it
            // on the way out, by a panic too.
            drop(finishing);
        })
        .map_err(|error| PortalUnavailable::new(UnavailableKind::Thread(error)))?;
    Ok(PortalSource {
        control,
        wake,
        thread: Some(thread),
        finished,
    })
}

/// The InputCapture portal as a [`CaptureSource`].
///
/// Only the host pointer crossing the barrier starts capture. Dropping the
/// source stops its thread, which disables and closes the portal session.
pub struct PortalSource {
    control: Arc<Control>,
    wake: UnixStream,
    thread: Option<JoinHandle<()>>,
    /// Disconnects when the thread finishes, including by a panic.
    finished: Receiver<()>,
}

impl PortalSource {
    fn wake(&self) {
        match (&self.wake).write(&[1]) {
            // A full socket already holds a wake.
            Ok(_) => {}
            Err(error) if error.kind() == io::ErrorKind::WouldBlock => {}
            Err(error) => warn!("input capture: waking the portal thread failed: {error}"),
        }
    }
}

impl CaptureSource for PortalSource {
    fn kind(&self) -> SourceKind {
        SourceKind::Portal
    }

    fn activation(&self) -> Activation {
        Activation::Barrier
    }

    fn grab(&mut self) -> Result<Grab, SourceError> {
        Err(SourceError::new(SourceErrorKind::Barrier))
    }

    /// Asks the portal thread to release the active capture, with the cursor
    /// at the centre of the barrier's zone. The thread does nothing when
    /// capture is not active, so a second release is harmless.
    fn release(&mut self) {
        self.control.request_release();
        self.wake();
    }
}

impl Drop for PortalSource {
    fn drop(&mut self) {
        self.control.request_stop();
        self.wake();
        let Some(thread) = self.thread.take() else {
            return;
        };
        match self.finished.recv_timeout(JOIN_TIMEOUT) {
            Ok(()) | Err(RecvTimeoutError::Disconnected) => {
                if thread.join().is_err() {
                    warn!("input capture: the portal thread panicked");
                }
            }
            Err(RecvTimeoutError::Timeout) => warn!(
                "input capture: the portal thread is still busy, so it closes the portal session \
                 on its own"
            ),
        }
    }
}

/// The portal thread: handles whatever is ready, then waits on the bus, the
/// EIS connection, and the wake socket. Dropping the session on the way out
/// disables and closes it.
fn run(
    mut session: Session<DbusPortal>,
    handshaken: Handshaken,
    control: &Control,
    woken: &UnixStream,
    mut reporter: Reporter,
) {
    let mut ei = ReisStream::new(handshaken);
    while pump(&mut session, &mut ei, control, &mut reporter, Instant::now) == Flow::Continue {
        let fds = [session.bus().fd(), ei.fd(), woken.as_raw_fd()];
        if let Err(error) = wait::readable(fds, WAKE_INTERVAL) {
            warn!(
                "input capture: waiting for the portal failed, so the portal source stops: {error}"
            );
            session.stop(
                format!("waiting for the portal failed: {error}"),
                &mut reporter,
            );
            break;
        }
        if !drain(woken) {
            break;
        }
    }
}

/// Empties the wake socket. False when the source is gone.
fn drain(mut woken: &UnixStream) -> bool {
    let mut buffer = [0; 64];
    loop {
        match woken.read(&mut buffer) {
            Ok(0) => return false,
            Ok(_) => {}
            Err(error) if error.kind() == io::ErrorKind::WouldBlock => return true,
            Err(error) if error.kind() == io::ErrorKind::Interrupted => {}
            Err(error) => {
                warn!("input capture: reading the portal thread's wake socket failed: {error}");
                return false;
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn source() -> (PortalSource, UnixStream) {
        let Ok((wake, woken)) = UnixStream::pair() else {
            panic!("a socket pair opens");
        };
        assert!(wake.set_nonblocking(true).is_ok());
        assert!(woken.set_nonblocking(true).is_ok());
        let (_, finished) = mpsc::sync_channel(0);
        let source = PortalSource {
            control: Arc::new(Control::default()),
            wake,
            thread: None,
            finished,
        };
        (source, woken)
    }

    #[test]
    fn the_portal_source_starts_only_at_the_barrier() {
        let (mut source, _woken) = source();
        assert_eq!(source.kind(), SourceKind::Portal);
        assert_eq!(source.activation(), Activation::Barrier);
        let Err(error) = source.grab() else {
            panic!("the portal source cannot grab");
        };
        assert_eq!(error.kind(), &SourceErrorKind::Barrier);
    }

    #[test]
    fn a_release_asks_the_portal_thread_and_wakes_it() {
        let (mut source, mut woken) = source();
        let mut buffer = [0; 8];
        assert!(
            woken.read(&mut buffer).is_err(),
            "nothing wakes the thread yet"
        );
        source.release();
        source.release();
        assert!(source.control.take_release());
        assert!(!source.control.take_release(), "the request is taken once");
        assert!(matches!(woken.read(&mut buffer), Ok(count) if count > 0));
        assert!(drain(&woken), "the source is still there");
    }

    #[test]
    fn dropping_the_source_asks_the_portal_thread_to_stop() {
        let (source, woken) = source();
        let control = Arc::clone(&source.control);
        drop(source);
        assert!(control.stopping());
        assert!(!drain(&woken), "the closed wake socket stops the thread");
    }
}
