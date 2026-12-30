//! Linux-only: the production [`PortalBus`], the InputCapture portal on the
//! session bus through libdbus's blocking API.
//!
//! A portal call that involves the user returns a `Request` object, and the
//! answer arrives later as that object's `Response` signal. The request's path
//! derives from the connection's unique name and a `handle_token`, so the
//! connection subscribes to it before calling and follows the handle the
//! portal actually returns if an older portal chose another. Every subscription
//! names the portal as the sender, so no other client can answer for it.
//!
//! Signals that arrive while a call waits for its response go into a queue,
//! which [`PortalBus::dispatch`] hands to the session in order.

use std::{
    collections::VecDeque,
    os::{
        fd::{FromRawFd, IntoRawFd, RawFd},
        unix::net::UnixStream,
    },
    sync::Arc,
    time::{Duration, Instant},
};

use dbus::{
    Message, MessageType, Path,
    arg::{OwnedFd as DbusFd, PropMap, RefArg, Variant},
    blocking::{Connection, Proxy, stdintf::org_freedesktop_dbus::Properties},
    channel::{BusType, Channel, Token},
    message::MatchRule,
};
use parking_lot::Mutex;
use tracing::debug;

use crate::{
    crash::{CloseOnCrash, Returns},
    input_capture::linux::portal::{
        bus::{
            BusError, BusErrorKind, Capabilities, Created, Method, PortalBus, PortalSignal,
            Response, SessionHandle, Zones,
        },
        zones::{Barrier, Zone},
    },
};

const DESTINATION: &str = "org.freedesktop.portal.Desktop";
const OBJECT: &str = "/org/freedesktop/portal/desktop";
const INPUT_CAPTURE: &str = "org.freedesktop.portal.InputCapture";
const REQUEST: &str = "org.freedesktop.portal.Request";
const SESSION: &str = "org.freedesktop.portal.Session";

/// The bound on a method call's own reply, which the portal sends at once; a
/// `Response` has its own bound.
const CALL_TIMEOUT: Duration = Duration::from_secs(10);

/// The prefix of every request and session token, which the portal
/// specification recommends to avoid clashes with other libraries' calls.
const TOKEN_PREFIX: &str = "lunette";

/// A request's `Response` signal, copied out of the dispatch that received it.
type Answer = Result<Message, String>;

/// The portal on a private session-bus connection.
pub(crate) struct DbusPortal {
    /// Has a crash end the connection, and the portal closes the session of a
    /// client that has gone. Dropped before the connection closes its socket.
    _crash: CloseOnCrash,
    connection: Connection,
    fd: RawFd,
    /// The unique name as request and session paths spell it.
    sender: String,
    signals: Arc<Mutex<VecDeque<PortalSignal>>>,
    next_token: u32,
    closed_match: Option<Token>,
}

impl DbusPortal {
    /// Connects to the session bus and subscribes to the InputCapture signals.
    pub(crate) fn connect() -> Result<Self, BusError> {
        let mut channel = Channel::get_private(BusType::Session)
            .map_err(|error| failure(Method::Connect, &error))?;
        channel.set_watch_enabled(true);
        // `watch` panics only when libdbus registered no watch, and libdbus
        // registers the socket's watch when the connection opens.
        let fd = channel.watch().fd;
        let connection = Connection::from(channel);
        let sender = connection
            .unique_name()
            .trim_start_matches(':')
            .replace('.', "_");
        let signals = Arc::<Mutex<VecDeque<PortalSignal>>>::default();
        let mut rule = MatchRule::new()
            .with_sender(DESTINATION)
            .with_path(OBJECT)
            .with_interface(INPUT_CAPTURE);
        rule.msg_type = Some(MessageType::Signal);
        let queue = Arc::clone(&signals);
        connection
            .add_match(rule, move |(): (), _: &Connection, message: &Message| {
                match capture_signal(message) {
                    Some(signal) => queue.lock().push_back(signal),
                    None => debug!(
                        ?message,
                        "input capture: ignoring an unreadable portal signal"
                    ),
                }
                true
            })
            .map_err(|error| failure(Method::Connect, &error))?;
        Ok(Self {
            _crash: CloseOnCrash::new(fd, Returns::Capture),
            connection,
            fd,
            sender,
            signals,
            next_token: 0,
            closed_match: None,
        })
    }

    /// The socket to wait on for signals.
    pub(crate) const fn fd(&self) -> RawFd {
        self.fd
    }

    fn token(&mut self) -> String {
        self.next_token = self.next_token.wrapping_add(1);
        format!("{TOKEN_PREFIX}{}", self.next_token)
    }

    fn portal(&self) -> Proxy<'_, &Connection> {
        self.connection
            .with_proxy(DESTINATION, OBJECT, CALL_TIMEOUT)
    }

    /// Makes a call the portal answers through a `Request`, and waits up to
    /// `timeout` for its `Response`.
    fn request(
        &mut self,
        method: Method,
        timeout: Duration,
        call: impl FnOnce(&Proxy<'_, &Connection>, PropMap) -> Result<(Path<'static>,), dbus::Error>,
    ) -> Result<PropMap, BusError> {
        let token = self.token();
        let expected = format!("{OBJECT}/request/{}/{token}", self.sender);
        let answer = Arc::<Mutex<Option<Answer>>>::default();
        let mut subscriptions = vec![self.subscribe_response(method, &expected, &answer)?];
        let mut options = PropMap::new();
        options.insert("handle_token".to_owned(), Variant(Box::new(token)));
        let called = call(&self.portal(), options);
        let outcome = match called {
            Ok((handle,)) => {
                if &*handle != expected.as_str() {
                    match self.subscribe_response(method, &handle, &answer) {
                        Ok(subscription) => subscriptions.push(subscription),
                        Err(error) => {
                            self.unsubscribe(subscriptions);
                            return Err(error);
                        }
                    }
                }
                self.await_response(method, timeout, &answer, &handle)
            }
            Err(error) => Err(failure(method, &error)),
        };
        self.unsubscribe(subscriptions);
        outcome
    }

    fn subscribe_response(
        &self,
        method: Method,
        path: &str,
        answer: &Arc<Mutex<Option<Answer>>>,
    ) -> Result<Token, BusError> {
        let path = object_path(method, path)?;
        let rule = MatchRule::new_signal(REQUEST, "Response")
            .with_sender(DESTINATION)
            .with_path(path);
        let slot = Arc::clone(answer);
        self.connection
            .add_match(rule, move |(): (), _: &Connection, message: &Message| {
                *slot.lock() = Some(message.duplicate());
                true
            })
            .map_err(|error| failure(method, &error))
    }

    fn unsubscribe(&self, subscriptions: Vec<Token>) {
        for subscription in subscriptions {
            if let Err(error) = self.connection.remove_match(subscription) {
                debug!("input capture: removing a portal subscription failed: {error}");
            }
        }
    }

    fn await_response(
        &self,
        method: Method,
        timeout: Duration,
        answer: &Arc<Mutex<Option<Answer>>>,
        handle: &Path<'static>,
    ) -> Result<PropMap, BusError> {
        let deadline = Instant::now() + timeout;
        loop {
            if let Some(message) = answer.lock().take() {
                let message = message
                    .map_err(|_| BusError::new(method, BusErrorKind::Malformed("response")))?;
                return response(method, &message);
            }
            let remaining = deadline.saturating_duration_since(Instant::now());
            if remaining.is_zero() {
                // Ends the dialog the request may still be showing.
                let closed: Result<(), _> = self
                    .connection
                    .with_proxy(DESTINATION, handle.clone(), CALL_TIMEOUT)
                    .method_call(REQUEST, "Close", ());
                if let Err(error) = closed {
                    debug!("input capture: closing a timed-out portal request failed: {error}");
                }
                return Err(BusError::new(method, BusErrorKind::TimedOut(timeout)));
            }
            self.connection
                .process(remaining)
                .map_err(|error| failure(method, &error))?;
        }
    }

    fn session_call(
        &self,
        method: Method,
        member: &str,
        session: &SessionHandle,
        options: PropMap,
    ) -> Result<(), BusError> {
        let session = object_path(method, session.as_str())?;
        self.portal()
            .method_call(INPUT_CAPTURE, member, (session, options))
            .map_err(|error| failure(method, &error))
    }

    /// Follows the portal's `Closed` signal for a session path.
    fn watch_closed(&mut self, path: &str) -> Result<(), BusError> {
        if let Some(previous) = self.closed_match.take()
            && let Err(error) = self.connection.remove_match(previous)
        {
            debug!("input capture: removing a portal subscription failed: {error}");
        }
        let rule = MatchRule::new_signal(SESSION, "Closed")
            .with_sender(DESTINATION)
            .with_path(object_path(Method::CreateSession, path)?);
        let queue = Arc::clone(&self.signals);
        let session = SessionHandle::new(path.to_owned());
        let token = self
            .connection
            .add_match(rule, move |(): (), _: &Connection, _: &Message| {
                queue.lock().push_back(PortalSignal::Closed {
                    session: session.clone(),
                });
                true
            })
            .map_err(|error| failure(Method::CreateSession, &error))?;
        self.closed_match = Some(token);
        Ok(())
    }
}

impl PortalBus for DbusPortal {
    type Eis = UnixStream;

    fn version(&mut self) -> Result<u32, BusError> {
        self.portal()
            .get::<u32>(INPUT_CAPTURE, "version")
            .map_err(|error| version_failure(&error))
    }

    fn create_session(
        &mut self,
        capabilities: Capabilities,
        timeout: Duration,
    ) -> Result<Created, BusError> {
        let session_token = self.token();
        let expected = format!("{OBJECT}/session/{}/{session_token}", self.sender);
        // Subscribed before the call, so a session the portal closes at once
        // is still noticed.
        self.watch_closed(&expected)?;
        let results = self.request(Method::CreateSession, timeout, |portal, mut options| {
            options.insert(
                "session_handle_token".to_owned(),
                Variant(Box::new(session_token)),
            );
            options.insert(
                "capabilities".to_owned(),
                Variant(Box::new(capabilities.bits())),
            );
            portal.method_call(INPUT_CAPTURE, "CreateSession", ("", options))
        })?;
        let session = results
            .get("session_handle")
            .and_then(|value| value.0.as_str())
            .ok_or(BusError::new(
                Method::CreateSession,
                BusErrorKind::Malformed("session_handle"),
            ))?
            .to_owned();
        if session != expected {
            self.watch_closed(&session)?;
        }
        let granted = match results
            .get("capabilities")
            .and_then(|value| value.0.as_u64())
        {
            Some(granted) => Capabilities::from_bits(u32::try_from(granted).map_err(|_| {
                BusError::new(
                    Method::CreateSession,
                    BusErrorKind::Malformed("capabilities"),
                )
            })?),
            None => {
                debug!("input capture: the portal did not state the granted capabilities");
                capabilities
            }
        };
        Ok(Created {
            session: SessionHandle::new(session),
            capabilities: granted,
        })
    }

    fn get_zones(&mut self, session: &SessionHandle, timeout: Duration) -> Result<Zones, BusError> {
        let path = object_path(Method::GetZones, session.as_str())?;
        let results = self.request(Method::GetZones, timeout, |portal, options| {
            portal.method_call(INPUT_CAPTURE, "GetZones", (path, options))
        })?;
        let malformed = |what| BusError::new(Method::GetZones, BusErrorKind::Malformed(what));
        let zone_set = results
            .get("zone_set")
            .and_then(|value| value.0.as_u64())
            .and_then(|value| u32::try_from(value).ok())
            .ok_or(malformed("zone_set"))?;
        let zones = results
            .get("zones")
            .and_then(|value| value.0.as_iter())
            .ok_or(malformed("zones"))?
            .map(zone)
            .collect::<Option<Vec<_>>>()
            .ok_or(malformed("zones"))?;
        Ok(Zones { zones, zone_set })
    }

    fn set_pointer_barriers(
        &mut self,
        session: &SessionHandle,
        barriers: &[Barrier],
        zone_set: u32,
        timeout: Duration,
    ) -> Result<Vec<u32>, BusError> {
        let path = object_path(Method::SetPointerBarriers, session.as_str())?;
        let barriers: Vec<PropMap> = barriers
            .iter()
            .map(|barrier| {
                let mut entry = PropMap::new();
                entry.insert("barrier_id".to_owned(), Variant(Box::new(barrier.id)));
                entry.insert(
                    "position".to_owned(),
                    Variant(Box::new((barrier.x1, barrier.y1, barrier.x2, barrier.y2))),
                );
                entry
            })
            .collect();
        let results = self.request(Method::SetPointerBarriers, timeout, |portal, options| {
            portal.method_call(
                INPUT_CAPTURE,
                "SetPointerBarriers",
                (path, options, barriers, zone_set),
            )
        })?;
        let Some(failed) = results.get("failed_barriers") else {
            return Ok(Vec::new());
        };
        failed
            .0
            .as_iter()
            .and_then(|ids| {
                ids.map(|id| id.as_u64().and_then(|id| u32::try_from(id).ok()))
                    .collect::<Option<Vec<_>>>()
            })
            .ok_or(BusError::new(
                Method::SetPointerBarriers,
                BusErrorKind::Malformed("failed_barriers"),
            ))
    }

    fn connect_to_eis(&mut self, session: &SessionHandle) -> Result<UnixStream, BusError> {
        let path = object_path(Method::ConnectToEis, session.as_str())?;
        let (fd,): (DbusFd,) = self
            .portal()
            .method_call(INPUT_CAPTURE, "ConnectToEIS", (path, PropMap::new()))
            .map_err(|error| failure(Method::ConnectToEis, &error))?;
        // SAFETY: `into_raw_fd` hands over the descriptor the reply carried,
        // which nothing else owns or closes, and the portal states that it is
        // a connected socket to the EIS server.
        Ok(unsafe { UnixStream::from_raw_fd(fd.into_raw_fd()) })
    }

    fn enable(&mut self, session: &SessionHandle) -> Result<(), BusError> {
        self.session_call(Method::Enable, "Enable", session, PropMap::new())
    }

    fn disable(&mut self, session: &SessionHandle) -> Result<(), BusError> {
        self.session_call(Method::Disable, "Disable", session, PropMap::new())
    }

    fn release(
        &mut self,
        session: &SessionHandle,
        activation_id: Option<u32>,
        cursor: Option<(f64, f64)>,
    ) -> Result<(), BusError> {
        let mut options = PropMap::new();
        if let Some(activation_id) = activation_id {
            options.insert("activation_id".to_owned(), Variant(Box::new(activation_id)));
        }
        if let Some(cursor) = cursor {
            options.insert("cursor_position".to_owned(), Variant(Box::new(cursor)));
        }
        self.session_call(Method::Release, "Release", session, options)
    }

    fn close(&mut self, session: &SessionHandle) -> Result<(), BusError> {
        let path = object_path(Method::Close, session.as_str())?;
        self.connection
            .with_proxy(DESTINATION, path, CALL_TIMEOUT)
            .method_call(SESSION, "Close", ())
            .map_err(|error| failure(Method::Close, &error))
    }

    fn dispatch(&mut self) -> Result<Vec<PortalSignal>, BusError> {
        while self
            .connection
            .process(Duration::ZERO)
            .map_err(|error| failure(Method::Dispatch, &error))?
        {}
        Ok(self.signals.lock().drain(..).collect())
    }
}

/// Reads an InputCapture signal: its session and the options it carries.
fn capture_signal(message: &Message) -> Option<PortalSignal> {
    let (session, options): (Path<'_>, PropMap) = message.read2().ok()?;
    let session = SessionHandle::new(session.to_string());
    let number = |key: &str| {
        options
            .get(key)
            .and_then(|value| value.0.as_u64())
            .and_then(|value| u32::try_from(value).ok())
    };
    Some(match &*message.member()? {
        "Activated" => PortalSignal::Activated {
            session,
            activation_id: number("activation_id"),
        },
        "Deactivated" => PortalSignal::Deactivated {
            session,
            activation_id: number("activation_id"),
        },
        "Disabled" => PortalSignal::Disabled { session },
        "ZonesChanged" => PortalSignal::ZonesChanged {
            session,
            zone_set: number("zone_set"),
        },
        _ => return None,
    })
}

/// Reads a `Response` signal: its code, and the results when it succeeded.
fn response(method: Method, message: &Message) -> Result<PropMap, BusError> {
    let (code, results): (u32, PropMap) = message
        .read2()
        .map_err(|_| BusError::new(method, BusErrorKind::Malformed("response")))?;
    if code == 0 {
        Ok(results)
    } else {
        Err(BusError::new(
            method,
            BusErrorKind::Refused(Response::from_code(code)),
        ))
    }
}

/// Reads one `(uuii)` zone: width, height, and the x and y offsets.
fn zone(value: &dyn RefArg) -> Option<Zone> {
    let mut fields = value.as_iter()?;
    let width = u32::try_from(fields.next()?.as_u64()?).ok()?;
    let height = u32::try_from(fields.next()?.as_u64()?).ok()?;
    let x = i32::try_from(fields.next()?.as_i64()?).ok()?;
    let y = i32::try_from(fields.next()?.as_i64()?).ok()?;
    Some(Zone {
        width,
        height,
        x,
        y,
    })
}

fn object_path(method: Method, path: &str) -> Result<Path<'static>, BusError> {
    Path::new(path.to_owned())
        .map_err(|_| BusError::new(method, BusErrorKind::Malformed("object path")))
}

fn failure(method: Method, error: &dbus::Error) -> BusError {
    BusError::new(method, BusErrorKind::Call(describe(error)))
}

/// Tells a backend without InputCapture apart from a missing portal and from
/// other failures. The portal frontend exports the interface only when a
/// backend implements it, so reading its property fails.
fn version_failure(error: &dbus::Error) -> BusError {
    let kind = match error.name() {
        Some(
            "org.freedesktop.DBus.Error.InvalidArgs"
            | "org.freedesktop.DBus.Error.UnknownInterface"
            | "org.freedesktop.DBus.Error.UnknownProperty",
        ) => BusErrorKind::NoInterface,
        Some(
            "org.freedesktop.DBus.Error.ServiceUnknown"
            | "org.freedesktop.DBus.Error.NameHasNoOwner",
        ) => BusErrorKind::NoPortal(describe(error)),
        _ => BusErrorKind::Call(describe(error)),
    };
    BusError::new(Method::Version, kind)
}

fn describe(error: &dbus::Error) -> String {
    match (error.name(), error.message()) {
        (Some(name), Some(message)) => format!("{name}: {message}"),
        (Some(text), None) | (None, Some(text)) => text.to_owned(),
        (None, None) => "an unnamed D-Bus error".to_owned(),
    }
}
