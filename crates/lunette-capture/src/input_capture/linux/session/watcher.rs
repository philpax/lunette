//! Linux-only: the thread that watches the host session and reports each lock,
//! session switch, and sleep to the capture worker.
//!
//! The thread reads the system bus and the session bus in turn, each for a
//! bounded slice, and checks its stop flag between them. A bus that is
//! unreachable or lost stops being read, with a warning that names what goes
//! unwatched, and the other bus is still read.

use std::{
    error, fmt, io,
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
    thread::{self, JoinHandle},
    time::Duration,
};

use dbus::{Message, Path};
use tracing::{debug, warn};

use crate::input_capture::{
    linux::session::{
        bus,
        signal::{Owners, classify},
    },
    source::Reporter,
};

/// How long the thread waits on one bus before it turns to the next. Bounds
/// both the delay before a signal on the other bus is read and the time a drop
/// waits for the thread.
const SLICE: Duration = Duration::from_millis(50);

/// How many queued messages one bus hands over before the thread turns to the
/// next, so a busy bus cannot starve the other.
const DRAIN: usize = 32;

/// What the watcher follows.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct SessionConfig {
    /// The logind session id, which the entry point reads from
    /// `XDG_SESSION_ID`. When it is absent or unknown to logind, the watcher
    /// follows the session of its own process, and then the user's display
    /// session.
    pub session_id: Option<String>,
}

/// Watches logind and the screen savers on a thread of its own and reports
/// what releases capture.
///
/// Dropping it stops and joins the thread.
#[derive(Debug)]
pub struct HostSessionWatcher {
    stop: Arc<AtomicBool>,
    thread: Option<JoinHandle<()>>,
}

impl HostSessionWatcher {
    /// Starts the thread, which connects to both buses itself, so an
    /// unreachable bus is a warning from the thread rather than an error here.
    ///
    /// # Errors
    ///
    /// [`SessionWatchError::Thread`] when the thread cannot be created.
    pub fn spawn(reporter: Reporter, config: SessionConfig) -> Result<Self, SessionWatchError> {
        let stop = Arc::new(AtomicBool::new(false));
        let thread = thread::Builder::new()
            .name("lunette-host-session".to_owned())
            .spawn({
                let stop = Arc::clone(&stop);
                move || run(&reporter, &config, &stop)
            })
            .map_err(SessionWatchError::Thread)?;
        Ok(Self {
            stop,
            thread: Some(thread),
        })
    }
}

impl Drop for HostSessionWatcher {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::Release);
        if let Some(thread) = self.thread.take()
            && thread.join().is_err()
        {
            warn!("host session watcher: the thread panicked");
        }
    }
}

/// Why the host-session watcher could not start.
#[derive(Debug)]
pub enum SessionWatchError {
    /// The operating system refused to create the thread.
    Thread(io::Error),
}

impl fmt::Display for SessionWatchError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Thread(error) => {
                write!(
                    f,
                    "host session watcher: could not start its thread: {error}"
                )
            }
        }
    }
}

impl error::Error for SessionWatchError {
    fn source(&self) -> Option<&(dyn error::Error + 'static)> {
        match self {
            Self::Thread(error) => Some(error),
        }
    }
}

/// The thread: connects to both buses and reads them.
fn run(reporter: &Reporter, config: &SessionConfig, stop: &AtomicBool) {
    let mut buses = Vec::new();
    let mut session = None;
    if let Some(system) = bus::system(config) {
        session = system.session;
        buses.push(system.watched);
    }
    if let Some(watched) = bus::session_bus() {
        buses.push(watched);
    }
    if buses.is_empty() {
        warn!(
            "host session watcher: neither bus can be watched, so no host lock, session switch, or sleep releases capture"
        );
        return;
    }
    watch(buses, session.as_ref(), reporter, stop);
}

/// A bus the watcher reads signals from.
pub(crate) trait SignalBus {
    /// The next message, waiting at most `timeout` for one.
    ///
    /// # Errors
    ///
    /// The bus's error once the connection is lost.
    fn next(&mut self, timeout: Duration) -> Result<Option<Message>, dbus::Error>;
}

/// A bus being read, the owners of the names whose signals it follows, and
/// what goes unwatched if it is lost.
pub(crate) struct Watched {
    pub(crate) bus: Box<dyn SignalBus>,
    pub(crate) owners: Owners,
    pub(crate) covers: &'static str,
}

/// Reads the buses until the stop flag is set, the worker stops, or every bus
/// is lost.
///
/// `session` is the path of the logind session whose signals count.
pub(crate) fn watch(
    mut buses: Vec<Watched>,
    session: Option<&Path<'_>>,
    reporter: &Reporter,
    stop: &AtomicBool,
) {
    while !buses.is_empty() {
        let mut index = 0;
        while index < buses.len() {
            if stop.load(Ordering::Acquire) {
                return;
            }
            match turn(&mut buses[index], session, reporter) {
                Turn::Continue => index += 1,
                Turn::WorkerStopped => {
                    debug!("host session watcher: the capture worker has stopped");
                    return;
                }
                Turn::Lost(error) => {
                    let lost = buses.remove(index);
                    warn!(
                        "host session watcher: a bus connection was lost ({}), so {} is no longer watched",
                        describe(&error),
                        lost.covers,
                    );
                }
            }
        }
    }
}

/// The outcome of reading one bus for one slice.
enum Turn {
    Continue,
    WorkerStopped,
    Lost(dbus::Error),
}

/// Waits up to a slice for the bus's first message, then takes whatever else is
/// already queued, up to the drain limit.
fn turn(watched: &mut Watched, session: Option<&Path<'_>>, reporter: &Reporter) -> Turn {
    let mut timeout = SLICE;
    for _ in 0..DRAIN {
        match watched.bus.next(timeout) {
            Ok(Some(message)) => {
                watched.owners.follow(&message);
                if let Some(report) = classify(&message, session, &watched.owners)
                    && !reporter.host(report)
                {
                    return Turn::WorkerStopped;
                }
                timeout = Duration::ZERO;
            }
            Ok(None) => break,
            Err(error) => return Turn::Lost(error),
        }
    }
    Turn::Continue
}

/// A D-Bus error as its name and message.
pub(crate) fn describe(error: &dbus::Error) -> String {
    match (error.name(), error.message()) {
        (Some(name), Some(message)) => format!("{name}: {message}"),
        (Some(text), None) | (None, Some(text)) => text.to_owned(),
        (None, None) => "an unnamed D-Bus error".to_owned(),
    }
}

#[cfg(test)]
#[expect(
    clippy::expect_used,
    reason = "tests may use expect, and every message here is built from valid names"
)]
mod tests {
    use std::{
        cell::{Cell, RefCell},
        collections::VecDeque,
        rc::Rc,
        sync::mpsc::{self, Receiver},
    };

    use pretty_assertions::assert_eq;

    use super::*;
    use crate::input_capture::{
        heartbeat::{Heartbeat, WORKER_TIMEOUT},
        linux::session::signal::FOLLOWED,
        state::HostReport,
        worker::Message as WorkerMessage,
    };

    const SESSION: &str = "/org/freedesktop/login1/session/_32";

    type Answer = Result<Option<Message>, dbus::Error>;

    /// How many reads the scripted buses answer in all before they stop the
    /// watcher, so a script that never ends the run fails its test rather
    /// than hanging it.
    const READ_BUDGET: usize = 10_000;

    /// Buses that answer from scripts, and stop the watcher once every script
    /// is spent and a bus is read again.
    struct Fixture {
        stop: Arc<AtomicBool>,
        remaining: Rc<Cell<usize>>,
        reads: Rc<Cell<usize>>,
    }

    impl Fixture {
        fn new() -> Self {
            Self {
                stop: Arc::new(AtomicBool::new(false)),
                remaining: Rc::new(Cell::new(0)),
                reads: Rc::new(Cell::new(0)),
            }
        }

        fn overran(&self) -> bool {
            self.reads.get() >= READ_BUDGET
        }

        fn bus(&self, answers: Vec<Answer>) -> (Watched, Script) {
            self.remaining.set(self.remaining.get() + answers.len());
            let script = Script {
                answers: Rc::new(RefCell::new(answers.into())),
                reads: Rc::new(Cell::new(0)),
            };
            let bus = ScriptedBus {
                script: script.clone(),
                remaining: Rc::clone(&self.remaining),
                reads: Rc::clone(&self.reads),
                stop: Arc::clone(&self.stop),
            };
            let mut owners = Owners::default();
            for name in FOLLOWED {
                owners.set(name, Some(SCREEN_SAVER.to_owned()));
            }
            (
                Watched {
                    bus: Box::new(bus),
                    owners,
                    covers: "a scripted bus",
                },
                script,
            )
        }
    }

    #[derive(Clone)]
    struct Script {
        answers: Rc<RefCell<VecDeque<Answer>>>,
        reads: Rc<Cell<usize>>,
    }

    impl Script {
        fn unread(&self) -> usize {
            self.answers.borrow().len()
        }
    }

    struct ScriptedBus {
        script: Script,
        remaining: Rc<Cell<usize>>,
        reads: Rc<Cell<usize>>,
        stop: Arc<AtomicBool>,
    }

    impl SignalBus for ScriptedBus {
        fn next(&mut self, _timeout: Duration) -> Answer {
            self.script.reads.set(self.script.reads.get() + 1);
            self.reads.set(self.reads.get() + 1);
            if self.reads.get() >= READ_BUDGET {
                self.stop.store(true, Ordering::Release);
            }
            match self.script.answers.borrow_mut().pop_front() {
                Some(answer) => {
                    self.remaining.set(self.remaining.get() - 1);
                    answer
                }
                None => {
                    if self.remaining.get() == 0 {
                        self.stop.store(true, Ordering::Release);
                    }
                    Ok(None)
                }
            }
        }
    }

    fn reporter() -> (Reporter, Receiver<WorkerMessage>) {
        let (sender, receiver) = mpsc::sync_channel(4 * DRAIN);
        (
            Reporter::new(
                sender,
                Heartbeat::new(std::time::Instant::now(), WORKER_TIMEOUT),
            ),
            receiver,
        )
    }

    fn reports(receiver: &Receiver<WorkerMessage>) -> Vec<HostReport> {
        receiver
            .try_iter()
            .filter_map(|message| match message {
                WorkerMessage::Host(report) => Some(report),
                _ => None,
            })
            .collect()
    }

    fn signal(path: &str, interface: &str, member: &str) -> Message {
        Message::new_signal(path, interface, member).expect("a valid signal")
    }

    fn sleep() -> Answer {
        Ok(Some(
            signal(
                "/org/freedesktop/login1",
                "org.freedesktop.login1.Manager",
                "PrepareForSleep",
            )
            .append1(true),
        ))
    }

    fn lock() -> Answer {
        Ok(Some(signal(
            SESSION,
            "org.freedesktop.login1.Session",
            "Lock",
        )))
    }

    /// The unique name of the process that owns the screen savers' names.
    const SCREEN_SAVER: &str = ":1.7";

    fn screen_saver(active: bool) -> Answer {
        let mut message = signal(
            "/org/gnome/ScreenSaver",
            "org.gnome.ScreenSaver",
            "ActiveChanged",
        )
        .append1(active);
        message.set_sender(Some(SCREEN_SAVER.into()));
        Ok(Some(message))
    }

    fn owner_changed(new: &str) -> Answer {
        let mut message = signal(
            "/org/freedesktop/DBus",
            "org.freedesktop.DBus",
            "NameOwnerChanged",
        )
        .append3("org.gnome.ScreenSaver", SCREEN_SAVER, new);
        message.set_sender(Some("org.freedesktop.DBus".into()));
        Ok(Some(message))
    }

    fn lost() -> Answer {
        Err(dbus::Error::new_failed(
            "Failed to read/write data, disconnected from D-Bus?",
        ))
    }

    #[test]
    fn reports_each_signal_from_every_bus_in_order() {
        let fixture = Fixture::new();
        let (system, _) = fixture.bus(vec![sleep(), Ok(None), lock()]);
        let (session_bus, _) = fixture.bus(vec![screen_saver(false), screen_saver(true)]);
        let (reporter, receiver) = reporter();

        watch(
            vec![system, session_bus],
            Some(&Path::from(SESSION)),
            &reporter,
            &fixture.stop,
        );

        assert!(!fixture.overran());
        assert_eq!(
            reports(&receiver),
            [HostReport::Sleeping, HostReport::Locked, HostReport::Locked]
        );
    }

    #[test]
    fn a_screen_saver_that_loses_its_name_no_longer_locks() {
        let fixture = Fixture::new();
        let (session_bus, _) = fixture.bus(vec![
            screen_saver(true),
            owner_changed(""),
            screen_saver(true),
        ]);
        let (reporter, receiver) = reporter();

        watch(vec![session_bus], None, &reporter, &fixture.stop);

        assert!(!fixture.overran());
        assert_eq!(reports(&receiver), [HostReport::Locked]);
    }

    #[test]
    fn ignores_signals_of_a_session_it_does_not_follow() {
        let fixture = Fixture::new();
        let (system, _) = fixture.bus(vec![lock(), sleep()]);
        let (reporter, receiver) = reporter();

        watch(vec![system], None, &reporter, &fixture.stop);

        assert!(!fixture.overran());
        assert_eq!(reports(&receiver), [HostReport::Sleeping]);
    }

    #[test]
    fn stops_once_the_worker_has_stopped() {
        let fixture = Fixture::new();
        let (system, script) = fixture.bus(vec![sleep(), lock()]);
        let (reporter, receiver) = reporter();
        drop(receiver);

        watch(
            vec![system],
            Some(&Path::from(SESSION)),
            &reporter,
            &fixture.stop,
        );

        assert_eq!(script.unread(), 1);
    }

    #[test]
    fn keeps_reading_the_other_bus_when_one_is_lost() {
        let fixture = Fixture::new();
        let (system, system_script) = fixture.bus(vec![lost()]);
        let (session_bus, _) = fixture.bus(vec![Ok(None), screen_saver(true)]);
        let (reporter, receiver) = reporter();

        watch(
            vec![system, session_bus],
            Some(&Path::from(SESSION)),
            &reporter,
            &fixture.stop,
        );

        assert!(!fixture.overran());
        assert_eq!(reports(&receiver), [HostReport::Locked]);
        assert_eq!(system_script.reads.get(), 1);
    }

    #[test]
    fn ends_when_every_bus_is_lost() {
        let fixture = Fixture::new();
        let (system, _) = fixture.bus(vec![lost()]);
        let (session_bus, _) = fixture.bus(vec![lost()]);
        let (reporter, receiver) = reporter();

        watch(vec![system, session_bus], None, &reporter, &fixture.stop);

        assert!(!fixture.stop.load(Ordering::Acquire));
        assert_eq!(reports(&receiver), []);
    }

    #[test]
    fn reads_nothing_once_stopped() {
        let fixture = Fixture::new();
        let (system, script) = fixture.bus(vec![sleep()]);
        let (reporter, receiver) = reporter();
        fixture.stop.store(true, Ordering::Release);

        watch(vec![system], None, &reporter, &fixture.stop);

        assert_eq!(script.reads.get(), 0);
        assert_eq!(reports(&receiver), []);
    }

    #[test]
    fn hands_over_at_most_the_drain_limit_per_turn() {
        let fixture = Fixture::new();
        let (system, script) = fixture.bus((0..=DRAIN).map(|_| sleep()).collect());
        let (reporter, receiver) = reporter();
        let stopper = Watched {
            bus: Box::new(StopOnRead {
                stop: Arc::clone(&fixture.stop),
            }),
            owners: Owners::default(),
            covers: "a bus that stops the run",
        };

        watch(vec![system, stopper], None, &reporter, &fixture.stop);

        assert_eq!(reports(&receiver).len(), DRAIN);
        assert_eq!(script.unread(), 1);
    }

    /// A bus that sets the stop flag when it is read, which happens only after
    /// every bus before it has had its turn.
    struct StopOnRead {
        stop: Arc<AtomicBool>,
    }

    impl SignalBus for StopOnRead {
        fn next(&mut self, _timeout: Duration) -> Answer {
            self.stop.store(true, Ordering::Release);
            Ok(None)
        }
    }

    #[test]
    fn describes_a_bus_error_by_name_and_message() {
        let error = dbus::Error::new_custom(
            "org.freedesktop.login1.NoSuchSession",
            "No session '7' known",
        );
        assert_eq!(
            describe(&error),
            "org.freedesktop.login1.NoSuchSession: No session '7' known"
        );
    }
}
