//! Linux-only: the watcher's connections, to logind on the system bus and to
//! the screen savers on the session bus.
//!
//! Each failure degrades what is watched rather than ending the watcher: an
//! unreachable bus, an unresolved session, and a refused subscription are each
//! logged with what goes unwatched, and the rest stays watched.

use std::{error, fmt, process, time::Duration};

use dbus::{
    Message, Path,
    blocking::{Connection, Proxy},
    channel::default_reply,
};
use tracing::{debug, warn};

use crate::input_capture::linux::session::{
    signal::{
        BUS, FOLLOWED, LOGIND, LOGIND_MANAGER, LOGIND_PATH, Owners, Subscription,
        session_bus_subscriptions, system_subscriptions,
    },
    watcher::{SessionConfig, SignalBus, Watched, describe},
};

/// How long a call to logind or the bus driver may take while the watcher
/// starts.
const CALL_TIMEOUT: Duration = Duration::from_secs(2);

/// The session id with which logind answers the caller's session or, when the
/// caller is in none, such as a user service, the user's display session.
const AUTO_SESSION: &str = "auto";

/// The system bus, and the logind session the watcher follows on it.
pub(crate) struct System {
    pub(crate) watched: Watched,
    pub(crate) session: Option<Path<'static>>,
}

/// Connects to the system bus, resolves the session, and subscribes to
/// logind's signals. `None` when nothing on the system bus can be watched.
pub(crate) fn system(config: &SessionConfig) -> Option<System> {
    let connection = match Connection::new_system() {
        Ok(connection) => connection,
        Err(error) => {
            warn!(
                "host session watcher: the system bus is unreachable ({}), so logind's sleep, lock, and session activity signals are not watched",
                describe(&error),
            );
            return None;
        }
    };
    let lookup = LogindLookup {
        connection: &connection,
    };
    let session = match resolve_session(&lookup, config.session_id.as_deref(), process::id()) {
        Ok(session) => {
            debug!(
                session = &*session,
                "host session watcher: following the logind session"
            );
            Some(session)
        }
        Err(error) => {
            warn!(
                "host session watcher: {error}, so its lock and activity signals are not watched"
            );
            None
        }
    };
    if subscribe(&connection, system_subscriptions(session.as_ref())) == 0 {
        return None;
    }
    Some(System {
        watched: Watched {
            bus: Box::new(DbusSignals { connection }),
            owners: Owners::default(),
            covers: "logind's sleep, lock, and session activity",
        },
        session,
    })
}

/// Connects to the session bus and subscribes to the screen savers. `None`
/// when nothing on the session bus can be watched.
pub(crate) fn session_bus() -> Option<Watched> {
    let connection = match Connection::new_session() {
        Ok(connection) => connection,
        Err(error) => {
            warn!(
                "host session watcher: the session bus is unreachable ({}), so the screen savers' activation is not watched",
                describe(&error),
            );
            return None;
        }
    };
    if subscribe(&connection, session_bus_subscriptions()) == 0 {
        return None;
    }
    // After subscribing, so an owner change after this lookup arrives as a
    // signal, which the watcher reads after the lookup's answer.
    let mut owners = Owners::default();
    for name in FOLLOWED {
        owners.set(name, name_owner(&connection, name));
    }
    Some(Watched {
        bus: Box::new(DbusSignals { connection }),
        owners,
        covers: "the screen savers' activation",
    })
}

/// The unique name that owns `name` now, or `None` when nothing does.
fn name_owner(connection: &Connection, name: &str) -> Option<String> {
    let answer: Result<(String,), dbus::Error> = connection
        .with_proxy(BUS, "/org/freedesktop/DBus", CALL_TIMEOUT)
        .method_call(BUS, "GetNameOwner", (name,));
    match answer {
        Ok((owner,)) => Some(owner),
        Err(error) => {
            debug!(
                name,
                "host session watcher: the name has no owner yet ({})",
                describe(&error)
            );
            None
        }
    }
}

/// Adds each subscription's match rule and answers how many the bus accepted.
fn subscribe(connection: &Connection, subscriptions: Vec<Subscription>) -> usize {
    let mut accepted = 0;
    for subscription in subscriptions {
        match connection.add_match_no_cb(&subscription.match_str()) {
            Ok(()) => accepted += 1,
            Err(error) => warn!(
                "host session watcher: the bus refused the subscription ({}), so {} is not watched",
                describe(&error),
                subscription.covers,
            ),
        }
    }
    accepted
}

/// A connection whose subscribed signals the watcher reads.
struct DbusSignals {
    connection: Connection,
}

impl SignalBus for DbusSignals {
    fn next(&mut self, timeout: Duration) -> Result<Option<Message>, dbus::Error> {
        let channel = self.connection.channel();
        let message = channel.blocking_pop_message(timeout)?;
        // A peer that calls this connection gets the standard answer rather
        // than waiting for its call to time out.
        if let Some(call) = &message
            && let Some(reply) = default_reply(call)
            && channel.send(reply).is_err()
        {
            debug!("host session watcher: could not answer a method call");
        }
        Ok(message)
    }
}

/// The logind calls that find a session's object path.
pub(crate) trait SessionLookup {
    /// `GetSession(id)`.
    ///
    /// # Errors
    ///
    /// logind's error, such as an unknown session.
    fn by_id(&self, id: &str) -> Result<Path<'static>, dbus::Error>;

    /// `GetSessionByPID(pid)`.
    ///
    /// # Errors
    ///
    /// logind's error, such as a process in no session.
    fn by_pid(&self, pid: u32) -> Result<Path<'static>, dbus::Error>;
}

/// Finds the session to follow: the configured session, then the session of
/// `pid`, then the session logind chooses for the caller.
///
/// # Errors
///
/// [`Unresolved`], naming every lookup and its failure.
pub(crate) fn resolve_session(
    lookup: &dyn SessionLookup,
    session_id: Option<&str>,
    pid: u32,
) -> Result<Path<'static>, Unresolved> {
    let mut failures = Vec::new();
    if let Some(id) = session_id {
        match lookup.by_id(id) {
            Ok(path) => return Ok(path),
            Err(error) => failures.push((Lookup::Id(id.to_owned()), describe(&error))),
        }
    }
    match lookup.by_pid(pid) {
        Ok(path) => return Ok(path),
        Err(error) => failures.push((Lookup::Pid(pid), describe(&error))),
    }
    match lookup.by_id(AUTO_SESSION) {
        Ok(path) => Ok(path),
        Err(error) => {
            failures.push((Lookup::Id(AUTO_SESSION.to_owned()), describe(&error)));
            Err(Unresolved { failures })
        }
    }
}

/// One way of asking logind for a session.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) enum Lookup {
    Id(String),
    Pid(u32),
}

impl fmt::Display for Lookup {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Id(id) => write!(f, "GetSession({id:?})"),
            Self::Pid(pid) => write!(f, "GetSessionByPID({pid})"),
        }
    }
}

/// No lookup found the logind session.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct Unresolved {
    /// Each lookup tried, in order, with its failure.
    pub(crate) failures: Vec<(Lookup, String)>,
}

impl fmt::Display for Unresolved {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "logind session: no lookup found it")?;
        for (index, (lookup, failure)) in self.failures.iter().enumerate() {
            let separator = if index == 0 { ": " } else { "; " };
            write!(f, "{separator}{lookup} failed with {failure}")?;
        }
        Ok(())
    }
}

impl error::Error for Unresolved {}

/// The lookups over a system-bus connection.
struct LogindLookup<'a> {
    connection: &'a Connection,
}

impl LogindLookup<'_> {
    fn manager(&self) -> Proxy<'_, &Connection> {
        self.connection
            .with_proxy(LOGIND, LOGIND_PATH, CALL_TIMEOUT)
    }
}

impl SessionLookup for LogindLookup<'_> {
    fn by_id(&self, id: &str) -> Result<Path<'static>, dbus::Error> {
        let (path,): (Path<'static>,) =
            self.manager()
                .method_call(LOGIND_MANAGER, "GetSession", (id,))?;
        Ok(path)
    }

    fn by_pid(&self, pid: u32) -> Result<Path<'static>, dbus::Error> {
        let (path,): (Path<'static>,) =
            self.manager()
                .method_call(LOGIND_MANAGER, "GetSessionByPID", (pid,))?;
        Ok(path)
    }
}

#[cfg(test)]
mod tests {
    use std::cell::RefCell;

    use pretty_assertions::assert_eq;

    use super::*;

    const PID: u32 = 4242;

    /// logind with a fixed set of sessions, recording each lookup.
    #[derive(Default)]
    struct FakeLogind {
        by_id: Vec<(&'static str, &'static str)>,
        by_pid: Vec<(u32, &'static str)>,
        asked: RefCell<Vec<Lookup>>,
    }

    impl SessionLookup for FakeLogind {
        fn by_id(&self, id: &str) -> Result<Path<'static>, dbus::Error> {
            self.asked.borrow_mut().push(Lookup::Id(id.to_owned()));
            self.by_id
                .iter()
                .find(|(known, _)| *known == id)
                .map(|(_, path)| Path::from(*path))
                .ok_or_else(|| {
                    dbus::Error::new_custom(
                        "org.freedesktop.login1.NoSuchSession",
                        &format!("No session '{id}' known"),
                    )
                })
        }

        fn by_pid(&self, pid: u32) -> Result<Path<'static>, dbus::Error> {
            self.asked.borrow_mut().push(Lookup::Pid(pid));
            self.by_pid
                .iter()
                .find(|(known, _)| *known == pid)
                .map(|(_, path)| Path::from(*path))
                .ok_or_else(|| {
                    dbus::Error::new_custom(
                        "org.freedesktop.login1.NoSessionForPID",
                        &format!("PID {pid} does not belong to any known session"),
                    )
                })
        }
    }

    const CONFIGURED: &str = "/org/freedesktop/login1/session/_32";
    const OWN: &str = "/org/freedesktop/login1/session/_33";
    const DISPLAY: &str = "/org/freedesktop/login1/session/_34";

    #[test]
    fn the_configured_session_comes_first() {
        let logind = FakeLogind {
            by_id: vec![("2", CONFIGURED), (AUTO_SESSION, DISPLAY)],
            by_pid: vec![(PID, OWN)],
            ..FakeLogind::default()
        };

        let resolved = resolve_session(&logind, Some("2"), PID);

        assert_eq!(resolved, Ok(Path::from(CONFIGURED)));
        assert_eq!(*logind.asked.borrow(), [Lookup::Id("2".to_owned())]);
    }

    #[test]
    fn an_unknown_configured_session_falls_back_to_the_own_session() {
        let logind = FakeLogind {
            by_pid: vec![(PID, OWN)],
            ..FakeLogind::default()
        };

        let resolved = resolve_session(&logind, Some("9"), PID);

        assert_eq!(resolved, Ok(Path::from(OWN)));
        assert_eq!(
            *logind.asked.borrow(),
            [Lookup::Id("9".to_owned()), Lookup::Pid(PID)]
        );
    }

    #[test]
    fn without_a_configured_session_the_own_session_comes_first() {
        let logind = FakeLogind {
            by_id: vec![(AUTO_SESSION, DISPLAY)],
            by_pid: vec![(PID, OWN)],
            ..FakeLogind::default()
        };

        let resolved = resolve_session(&logind, None, PID);

        assert_eq!(resolved, Ok(Path::from(OWN)));
        assert_eq!(*logind.asked.borrow(), [Lookup::Pid(PID)]);
    }

    #[test]
    fn a_process_in_no_session_follows_the_display_session() {
        let logind = FakeLogind {
            by_id: vec![(AUTO_SESSION, DISPLAY)],
            ..FakeLogind::default()
        };

        let resolved = resolve_session(&logind, None, PID);

        assert_eq!(resolved, Ok(Path::from(DISPLAY)));
        assert_eq!(
            *logind.asked.borrow(),
            [Lookup::Pid(PID), Lookup::Id(AUTO_SESSION.to_owned())]
        );
    }

    #[test]
    fn an_unresolved_session_names_every_lookup() {
        let logind = FakeLogind::default();

        let error = resolve_session(&logind, Some("9"), PID).err();

        assert_eq!(
            error.map(|error| error.to_string()).as_deref(),
            Some(
                "logind session: no lookup found it: \
                 GetSession(\"9\") failed with org.freedesktop.login1.NoSuchSession: No session '9' known; \
                 GetSessionByPID(4242) failed with org.freedesktop.login1.NoSessionForPID: PID 4242 does not belong to any known session; \
                 GetSession(\"auto\") failed with org.freedesktop.login1.NoSuchSession: No session 'auto' known"
            )
        );
    }
}
