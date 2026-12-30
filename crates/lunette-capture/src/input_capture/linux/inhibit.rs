//! Linux-only: keeps the host's idle handling from locking or blanking the
//! screens while capture withholds every input the host would otherwise see.
//!
//! No single inhibition reaches every desktop's idle handling, so the
//! inhibitor takes three:
//!
//! - logind's `idle` inhibitor, in `block` mode, which logind's own idle
//!   action and idle daemons that consult logind honour. It lasts until its
//!   file descriptor closes.
//! - `org.freedesktop.ScreenSaver.Inhibit` on the session bus, which KDE
//!   Plasma's idle handling and other desktops that implement the freedesktop
//!   interface read rather than logind's idle inhibitor.
//! - `org.gnome.SessionManager.Inhibit` with the idle flag on the session bus,
//!   which GNOME's idle handling reads rather than logind's idle inhibitor.
//!
//! Inhibition succeeds when any of them is taken, because each desktop honours
//! only some. Beside them the inhibitor takes logind's `sleep` inhibitor in
//! `delay` mode, so that when the host starts to sleep, logind waits for
//! capture to release the devices before it suspends: the release ends every
//! inhibition, the delay last. It does not count towards idle inhibition. Each inhibition opens its own connection when it is taken, so an
//! inhibitor that never inhibits opens none. A session-bus call does not start
//! a service that is not running. A session-bus service ends an inhibition
//! when the connection that took it closes, so releasing closes the
//! connection after the explicit call, and an inhibition ends even when its
//! service does not answer the release.

use std::{error, fmt, time::Duration};

use dbus::{
    Message,
    arg::{AppendAll, OwnedFd, ReadAll},
    blocking::{BlockingSender, Connection},
};
use tracing::{debug, warn};

use crate::input_capture::source::{IdleInhibitor, InhibitError, InhibitErrorKind};

/// The application name each inhibition names.
const APPLICATION: &str = "lunette";

/// The reason each inhibition gives, which a desktop shows in its list of
/// inhibitions.
const REASON: &str = "Host input capture is active";

/// The reason the sleep delay gives.
const SLEEP_REASON: &str = "Host input capture returns the keyboard and mouse before sleep";

/// How long one call may take. The inhibitor's own thread makes the calls, so
/// this bounds how long a service that does not answer delays the next
/// inhibition or release, never capture itself.
const CALL_TIMEOUT: Duration = Duration::from_secs(1);

const LOGIND: &str = "org.freedesktop.login1";
const LOGIND_PATH: &str = "/org/freedesktop/login1";
const LOGIND_MANAGER: &str = "org.freedesktop.login1.Manager";

static SCREEN_SAVER: CookieService = CookieService {
    name: "org.freedesktop.ScreenSaver",
    path: "/org/freedesktop/ScreenSaver",
    uninhibit: "UnInhibit",
};

static GNOME_SESSION: CookieService = CookieService {
    name: "org.gnome.SessionManager",
    path: "/org/gnome/SessionManager",
    uninhibit: "Uninhibit",
};

/// `GSM_INHIBITOR_FLAG_IDLE`: inhibits the session being marked idle.
const GNOME_INHIBIT_IDLE: u32 = 8;
/// The toplevel window the GNOME inhibition is for. lunette has none on the
/// host, and zero names no window.
const GNOME_NO_WINDOW: u32 = 0;

/// Inhibits the host's idle handling through logind, the freedesktop screen
/// saver, and the GNOME session manager.
///
/// Constructing it opens no connection; the first [`IdleInhibitor::inhibit`]
/// does, on the thread the capture worker runs the inhibitor on.
pub struct DbusInhibitor {
    inhibitions: Inhibitions<DbusBuses>,
}

impl DbusInhibitor {
    #[must_use]
    pub fn new() -> Self {
        Self {
            inhibitions: Inhibitions::new(DbusBuses),
        }
    }
}

impl Default for DbusInhibitor {
    fn default() -> Self {
        Self::new()
    }
}

impl fmt::Debug for DbusInhibitor {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("DbusInhibitor")
            .field("held", &self.inhibitions.held())
            .finish()
    }
}

impl IdleInhibitor for DbusInhibitor {
    fn inhibit(&mut self) -> Result<(), InhibitError> {
        self.inhibitions.inhibit()
    }

    fn allow(&mut self) {
        self.inhibitions.allow();
    }
}

/// One inhibition the inhibitor takes.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Mechanism {
    Logind,
    ScreenSaver,
    GnomeSession,
    /// logind's sleep delay, which holds off suspend until capture releases.
    SleepDelay,
}

impl Mechanism {
    /// Every inhibition, in the order they are taken; the sleep delay last.
    const ALL: [Self; 4] = [
        Self::Logind,
        Self::ScreenSaver,
        Self::GnomeSession,
        Self::SleepDelay,
    ];

    /// Whether the mechanism inhibits idle handling, which the inhibitor's
    /// success depends on.
    const fn idle(self) -> bool {
        !matches!(self, Self::SleepDelay)
    }

    const fn describe(self) -> &'static str {
        match self {
            Self::Logind => "logind's idle inhibitor",
            Self::ScreenSaver => "the freedesktop screen saver",
            Self::GnomeSession => "the GNOME session manager",
            Self::SleepDelay => "logind's sleep delay",
        }
    }
}

/// The bus calls behind the inhibitor, so which inhibitions are taken and
/// released is tested without D-Bus.
trait InhibitBus {
    /// A taken inhibition. Dropping it ends the inhibition too, less politely
    /// than [`InhibitBus::release`].
    type Hold;

    /// # Errors
    ///
    /// The bus's error when the mechanism's service is absent or refuses.
    fn take(&mut self, mechanism: Mechanism) -> Result<Self::Hold, dbus::Error>;

    /// Ends an inhibition. The hold is consumed whatever the answer, because
    /// the inhibition ends when the hold is dropped in any case.
    ///
    /// # Errors
    ///
    /// The bus's error when the service did not acknowledge the release.
    fn release(&mut self, hold: Self::Hold) -> Result<(), dbus::Error>;
}

/// The inhibitions held over a bus.
struct Inhibitions<B: InhibitBus> {
    bus: B,
    held: Vec<(Mechanism, B::Hold)>,
}

impl<B: InhibitBus> Inhibitions<B> {
    const fn new(bus: B) -> Self {
        Self {
            bus,
            held: Vec::new(),
        }
    }

    fn held(&self) -> Vec<Mechanism> {
        self.held.iter().map(|(mechanism, _)| *mechanism).collect()
    }

    /// Takes every mechanism not already held. Succeeds when any idle
    /// mechanism is held afterwards, and otherwise names every idle failure.
    /// A missing sleep delay is a warning and not a failure, because idle
    /// inhibition works without it.
    fn inhibit(&mut self) -> Result<(), InhibitError> {
        let mut failures = Vec::new();
        for mechanism in Mechanism::ALL {
            if self.held.iter().any(|(held, _)| *held == mechanism) {
                continue;
            }
            match self.bus.take(mechanism) {
                Ok(hold) => self.held.push((mechanism, hold)),
                Err(error) if !mechanism.idle() => warn!(
                    "idle inhibition: {} could not be taken ({}), so the host may sleep before capture returns the keyboard and mouse",
                    mechanism.describe(),
                    describe(&error),
                ),
                Err(error) => failures.push((mechanism, describe(&error))),
            }
        }
        if !self.held.iter().any(|(mechanism, _)| mechanism.idle()) {
            return Err(InhibitError::with_source(
                InhibitErrorKind::NoMechanism,
                Failures(failures),
            ));
        }
        // Each desktop implements only some of the mechanisms, so an absent
        // one is expected.
        for (mechanism, failure) in failures {
            debug!(
                "idle inhibition: {} is not inhibited: {failure}",
                mechanism.describe()
            );
        }
        Ok(())
    }

    /// Releases every held inhibition, in the order they were taken, so the
    /// sleep delay ends last. Idempotent.
    fn allow(&mut self) {
        for (mechanism, hold) in std::mem::take(&mut self.held) {
            if let Err(error) = self.bus.release(hold) {
                warn!(
                    "idle inhibition: {} did not acknowledge the release ({}), and the inhibition ends with its connection",
                    mechanism.describe(),
                    describe(&error),
                );
            }
        }
    }
}

impl<B: InhibitBus> Drop for Inhibitions<B> {
    fn drop(&mut self) {
        self.allow();
    }
}

/// Each mechanism that failed, with its D-Bus error as its name and message.
#[derive(Debug)]
struct Failures(Vec<(Mechanism, String)>);

impl fmt::Display for Failures {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        for (index, (mechanism, failure)) in self.0.iter().enumerate() {
            let separator = if index == 0 { "" } else { "; " };
            write!(f, "{separator}{}: {failure}", mechanism.describe())?;
        }
        Ok(())
    }
}

impl error::Error for Failures {}

/// A D-Bus error as its name and message.
fn describe(error: &dbus::Error) -> String {
    match (error.name(), error.message()) {
        (Some(name), Some(message)) => format!("{name}: {message}"),
        (Some(text), None) | (None, Some(text)) => text.to_owned(),
        (None, None) => "an unnamed D-Bus error".to_owned(),
    }
}

/// The system and session buses.
struct DbusBuses;

/// An inhibition taken over D-Bus.
enum DbusHold {
    /// logind ends the inhibition when the descriptor closes.
    Logind(OwnedFd),
    Cookie(Cookie),
}

/// A session-bus service that hands out inhibition cookies. Its bus name is
/// also its interface, and its inhibiting method is `Inhibit`.
struct CookieService {
    name: &'static str,
    path: &'static str,
    uninhibit: &'static str,
}

/// A session-bus inhibition: the service's cookie, and the connection that
/// took it, whose closing ends the inhibition.
struct Cookie {
    service: &'static CookieService,
    connection: Connection,
    cookie: u32,
}

impl InhibitBus for DbusBuses {
    type Hold = DbusHold;

    fn take(&mut self, mechanism: Mechanism) -> Result<DbusHold, dbus::Error> {
        match mechanism {
            Mechanism::Logind => take_logind(("idle", APPLICATION, REASON, "block")),
            Mechanism::SleepDelay => take_logind(("sleep", APPLICATION, SLEEP_REASON, "delay")),
            Mechanism::ScreenSaver => take_cookie(&SCREEN_SAVER, (APPLICATION, REASON)),
            Mechanism::GnomeSession => take_cookie(
                &GNOME_SESSION,
                (APPLICATION, GNOME_NO_WINDOW, REASON, GNOME_INHIBIT_IDLE),
            ),
        }
    }

    fn release(&mut self, hold: DbusHold) -> Result<(), dbus::Error> {
        match hold {
            DbusHold::Logind(descriptor) => {
                drop(descriptor);
                Ok(())
            }
            DbusHold::Cookie(Cookie {
                service,
                connection,
                cookie,
            }) => call_running(&connection, service, service.uninhibit, (cookie,)),
        }
    }
}

/// Takes a logind inhibitor. The descriptor outlives the connection that
/// received it, and the inhibition lasts until the descriptor closes.
fn take_logind(arguments: (&str, &str, &str, &str)) -> Result<DbusHold, dbus::Error> {
    let connection = Connection::new_system()?;
    let (descriptor,): (OwnedFd,) = connection
        .with_proxy(LOGIND, LOGIND_PATH, CALL_TIMEOUT)
        .method_call(LOGIND_MANAGER, "Inhibit", arguments)?;
    Ok(DbusHold::Logind(descriptor))
}

/// Opens a session-bus connection and calls the service's `Inhibit` on it.
fn take_cookie(
    service: &'static CookieService,
    arguments: impl AppendAll,
) -> Result<DbusHold, dbus::Error> {
    let connection = Connection::new_session()?;
    let (cookie,): (u32,) = call_running(&connection, service, "Inhibit", arguments)?;
    Ok(DbusHold::Cookie(Cookie {
        service,
        connection,
        cookie,
    }))
}

/// Calls a method of a service that is already running.
///
/// The call does not start the service: an idle handler that is not running
/// has nothing to inhibit, and starting one would hold up the capture worker
/// while it starts.
fn call_running<R: ReadAll>(
    connection: &Connection,
    service: &CookieService,
    method: &str,
    arguments: impl AppendAll,
) -> Result<R, dbus::Error> {
    let mut message = Message::new_method_call(service.name, service.path, service.name, method)
        .map_err(|error| dbus::Error::new_failed(&error))?;
    message.set_auto_start(false);
    message.append_all(arguments);
    connection
        .send_with_reply_and_block(message, CALL_TIMEOUT)?
        .read_all()
}

#[cfg(test)]
mod tests {
    use std::{cell::RefCell, rc::Rc};

    use pretty_assertions::assert_eq;

    use super::*;

    /// What the fake bus was asked, and which mechanisms it refuses.
    #[derive(Debug, Default)]
    struct Log {
        refuse: Vec<Mechanism>,
        refuse_release: Vec<Mechanism>,
        taken: Vec<Mechanism>,
        released: Vec<Mechanism>,
    }

    struct FakeBus {
        log: Rc<RefCell<Log>>,
    }

    impl InhibitBus for FakeBus {
        type Hold = Mechanism;

        fn take(&mut self, mechanism: Mechanism) -> Result<Mechanism, dbus::Error> {
            let mut log = self.log.borrow_mut();
            if log.refuse.contains(&mechanism) {
                return Err(dbus::Error::new_custom(
                    "org.freedesktop.DBus.Error.ServiceUnknown",
                    &format!("{mechanism:?} is not provided"),
                ));
            }
            log.taken.push(mechanism);
            Ok(mechanism)
        }

        fn release(&mut self, hold: Mechanism) -> Result<(), dbus::Error> {
            let mut log = self.log.borrow_mut();
            log.released.push(hold);
            if log.refuse_release.contains(&hold) {
                return Err(dbus::Error::new_custom(
                    "org.freedesktop.DBus.Error.NoReply",
                    "Did not receive a reply",
                ));
            }
            Ok(())
        }
    }

    fn inhibitions(refuse: &[Mechanism]) -> (Inhibitions<FakeBus>, Rc<RefCell<Log>>) {
        let log = Rc::new(RefCell::new(Log {
            refuse: refuse.to_vec(),
            ..Log::default()
        }));
        (
            Inhibitions::new(FakeBus {
                log: Rc::clone(&log),
            }),
            log,
        )
    }

    #[test]
    fn takes_every_mechanism() {
        let (mut inhibitions, log) = inhibitions(&[]);

        assert!(inhibitions.inhibit().is_ok());

        assert_eq!(log.borrow().taken, Mechanism::ALL);
        assert_eq!(inhibitions.held(), Mechanism::ALL);
    }

    #[test]
    fn succeeds_when_any_idle_mechanism_is_taken() {
        for taken in Mechanism::ALL
            .into_iter()
            .filter(|mechanism| mechanism.idle())
        {
            let refused = Mechanism::ALL
                .into_iter()
                .filter(|mechanism| *mechanism != taken && mechanism.idle())
                .collect::<Vec<_>>();
            let (mut inhibitions, log) = inhibitions(&refused);

            assert!(inhibitions.inhibit().is_ok(), "{taken:?}");

            assert_eq!(log.borrow().taken, [taken, Mechanism::SleepDelay]);
            assert_eq!(inhibitions.held(), [taken, Mechanism::SleepDelay]);
        }
    }

    #[test]
    fn the_sleep_delay_alone_is_no_idle_inhibition_and_is_still_released() {
        let idle: Vec<Mechanism> = Mechanism::ALL
            .into_iter()
            .filter(|mechanism| mechanism.idle())
            .collect();
        let (mut inhibitions, log) = inhibitions(&idle);

        assert!(inhibitions.inhibit().is_err());
        assert_eq!(inhibitions.held(), [Mechanism::SleepDelay]);

        inhibitions.allow();
        assert_eq!(log.borrow().released, [Mechanism::SleepDelay]);
    }

    #[test]
    fn idle_inhibition_succeeds_without_the_sleep_delay() {
        let (mut inhibitions, _log) = inhibitions(&[Mechanism::SleepDelay]);

        assert!(inhibitions.inhibit().is_ok());
        assert_eq!(
            inhibitions.held(),
            [
                Mechanism::Logind,
                Mechanism::ScreenSaver,
                Mechanism::GnomeSession
            ]
        );
    }

    #[test]
    fn the_sleep_delay_is_released_last() {
        let (mut inhibitions, log) = inhibitions(&[]);
        assert!(inhibitions.inhibit().is_ok());

        inhibitions.allow();

        assert_eq!(log.borrow().released.last(), Some(&Mechanism::SleepDelay));
    }

    #[test]
    fn names_every_failure_when_no_mechanism_is_taken() {
        let (mut inhibitions, _log) = inhibitions(&Mechanism::ALL);

        let error = inhibitions.inhibit().err();

        assert_eq!(
            error.map(|error| error.to_string()).as_deref(),
            Some(
                "idle inhibition: no inhibition mechanism answered: \
                 logind's idle inhibitor: org.freedesktop.DBus.Error.ServiceUnknown: Logind is not provided; \
                 the freedesktop screen saver: org.freedesktop.DBus.Error.ServiceUnknown: ScreenSaver is not provided; \
                 the GNOME session manager: org.freedesktop.DBus.Error.ServiceUnknown: GnomeSession is not provided"
            )
        );
        assert_eq!(inhibitions.held(), []);
    }

    #[test]
    fn allow_releases_every_held_mechanism_once() {
        let (mut inhibitions, log) = inhibitions(&[Mechanism::GnomeSession]);
        assert!(inhibitions.inhibit().is_ok());

        inhibitions.allow();
        inhibitions.allow();

        assert_eq!(
            log.borrow().released,
            [
                Mechanism::Logind,
                Mechanism::ScreenSaver,
                Mechanism::SleepDelay
            ]
        );
        assert_eq!(inhibitions.held(), []);
    }

    #[test]
    fn allow_without_inhibiting_releases_nothing() {
        let (mut inhibitions, log) = inhibitions(&Mechanism::ALL);
        assert!(inhibitions.inhibit().is_err());

        inhibitions.allow();

        assert_eq!(log.borrow().released, []);
    }

    #[test]
    fn inhibiting_again_takes_only_what_is_not_held() {
        let (mut inhibitions, log) = inhibitions(&[Mechanism::ScreenSaver]);
        assert!(inhibitions.inhibit().is_ok());
        log.borrow_mut().refuse.clear();

        assert!(inhibitions.inhibit().is_ok());

        assert_eq!(
            log.borrow().taken,
            [
                Mechanism::Logind,
                Mechanism::GnomeSession,
                Mechanism::SleepDelay,
                Mechanism::ScreenSaver
            ]
        );
        assert_eq!(inhibitions.held().len(), Mechanism::ALL.len());
    }

    #[test]
    fn an_unacknowledged_release_still_forgets_the_hold() {
        let (mut inhibitions, log) = inhibitions(&[]);
        log.borrow_mut().refuse_release = vec![Mechanism::ScreenSaver];
        assert!(inhibitions.inhibit().is_ok());

        inhibitions.allow();
        inhibitions.allow();

        assert_eq!(log.borrow().released, Mechanism::ALL);
        assert_eq!(inhibitions.held(), []);
    }

    #[test]
    fn inhibits_again_after_allowing() {
        let (mut inhibitions, log) = inhibitions(&[]);
        assert!(inhibitions.inhibit().is_ok());
        inhibitions.allow();

        assert!(inhibitions.inhibit().is_ok());

        assert_eq!(log.borrow().taken.len(), 2 * Mechanism::ALL.len());
        assert_eq!(inhibitions.held(), Mechanism::ALL);
    }

    #[test]
    fn dropping_releases_what_is_held() {
        let (mut inhibitions, log) = inhibitions(&[]);
        assert!(inhibitions.inhibit().is_ok());

        drop(inhibitions);

        assert_eq!(log.borrow().released, Mechanism::ALL);
    }

    #[test]
    fn the_inhibitor_moves_to_the_worker_thread() {
        fn assert_send<T: Send>() {}
        assert_send::<DbusInhibitor>();
    }
}
