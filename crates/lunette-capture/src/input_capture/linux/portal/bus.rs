//! The InputCapture portal as the session uses it: the calls it makes, the
//! signals it receives, and how a call fails, all as plain data.
//!
//! Calls that the portal answers through a `Request` take a bound on the wait
//! for its `Response`, because the user may have to answer a dialog first.

use std::{error, fmt, time::Duration};

use crate::input_capture::linux::portal::zones::{Barrier, Zone};

/// The portal's session, through the D-Bus calls the session makes.
pub(crate) trait PortalBus {
    /// What `ConnectToEIS` hands back: the socket in production.
    type Eis;

    /// Reads the interface's `version` property, which tells whether the
    /// portal backend implements InputCapture at all.
    fn version(&mut self) -> Result<u32, BusError>;

    fn create_session(
        &mut self,
        capabilities: Capabilities,
        timeout: Duration,
    ) -> Result<Created, BusError>;

    fn get_zones(&mut self, session: &SessionHandle, timeout: Duration) -> Result<Zones, BusError>;

    /// Replaces the session's barriers, and answers the ids the portal refused.
    fn set_pointer_barriers(
        &mut self,
        session: &SessionHandle,
        barriers: &[Barrier],
        zone_set: u32,
        timeout: Duration,
    ) -> Result<Vec<u32>, BusError>;

    fn connect_to_eis(&mut self, session: &SessionHandle) -> Result<Self::Eis, BusError>;

    fn enable(&mut self, session: &SessionHandle) -> Result<(), BusError>;

    fn disable(&mut self, session: &SessionHandle) -> Result<(), BusError>;

    fn release(
        &mut self,
        session: &SessionHandle,
        activation_id: Option<u32>,
        cursor: Option<(f64, f64)>,
    ) -> Result<(), BusError>;

    fn close(&mut self, session: &SessionHandle) -> Result<(), BusError>;

    /// Every signal that arrived since the last call, including those that
    /// arrived while a call waited for its response, without blocking.
    fn dispatch(&mut self) -> Result<Vec<PortalSignal>, BusError>;
}

/// The object path of a portal session.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct SessionHandle(String);

impl SessionHandle {
    pub(crate) const fn new(path: String) -> Self {
        Self(path)
    }

    pub(crate) fn as_str(&self) -> &str {
        &self.0
    }
}

/// The InputCapture capability bitmask.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct Capabilities(u32);

impl Capabilities {
    pub(crate) const KEYBOARD: Self = Self(1);
    pub(crate) const POINTER: Self = Self(2);

    pub(crate) const fn from_bits(bits: u32) -> Self {
        Self(bits)
    }

    pub(crate) const fn bits(self) -> u32 {
        self.0
    }

    pub(crate) const fn union(self, other: Self) -> Self {
        Self(self.0 | other.0)
    }

    pub(crate) const fn contains(self, other: Self) -> bool {
        self.0 & other.0 == other.0
    }
}

/// What `CreateSession` granted.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct Created {
    pub session: SessionHandle,
    pub capabilities: Capabilities,
}

/// What `GetZones` answered.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct Zones {
    pub zones: Vec<Zone>,
    pub zone_set: u32,
}

/// A signal on the InputCapture interface or on a portal session.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) enum PortalSignal {
    /// The host pointer crossed a barrier, and the compositor sends input over
    /// EIS until it deactivates or the session releases.
    Activated {
        session: SessionHandle,
        activation_id: Option<u32>,
    },
    Deactivated {
        session: SessionHandle,
        activation_id: Option<u32>,
    },
    /// The session no longer captures until it is enabled again.
    Disabled { session: SessionHandle },
    /// The zones changed; `zone_set` is the set that became invalid.
    ZonesChanged {
        session: SessionHandle,
        zone_set: Option<u32>,
    },
    /// The portal closed the session.
    Closed { session: SessionHandle },
}

impl PortalSignal {
    pub(crate) const fn session(&self) -> &SessionHandle {
        match self {
            Self::Activated { session, .. }
            | Self::Deactivated { session, .. }
            | Self::Disabled { session }
            | Self::ZonesChanged { session, .. }
            | Self::Closed { session } => session,
        }
    }
}

/// The portal call or bus operation that failed.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Method {
    Connect,
    Version,
    CreateSession,
    GetZones,
    SetPointerBarriers,
    ConnectToEis,
    Enable,
    Disable,
    Release,
    Close,
    Dispatch,
}

impl Method {
    const fn name(self) -> &'static str {
        match self {
            Self::Connect => "connecting to the session bus",
            Self::Version => "reading the InputCapture version",
            Self::CreateSession => "CreateSession",
            Self::GetZones => "GetZones",
            Self::SetPointerBarriers => "SetPointerBarriers",
            Self::ConnectToEis => "ConnectToEIS",
            Self::Enable => "Enable",
            Self::Disable => "Disable",
            Self::Release => "Release",
            Self::Close => "Close",
            Self::Dispatch => "receiving portal signals",
        }
    }
}

/// How a portal call failed.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) enum BusErrorKind {
    /// Nothing owns the portal's name on the session bus.
    NoPortal(String),
    /// The portal backend does not implement InputCapture.
    NoInterface,
    /// The request's `Response` reported something other than success.
    Refused(Response),
    /// The request's `Response` did not arrive within the bound.
    TimedOut(Duration),
    /// The answer lacks a field the call needs, or carries it with the wrong type.
    Malformed(&'static str),
    /// The bus or the portal answered with an error.
    Call(String),
}

/// A `Response` code other than success.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Response {
    /// The user cancelled the interaction.
    Cancelled,
    /// The interaction ended in some other way.
    Ended,
    Other(u32),
}

impl Response {
    /// The failure a nonzero response code stands for.
    pub(crate) const fn from_code(code: u32) -> Self {
        match code {
            1 => Self::Cancelled,
            2 => Self::Ended,
            other => Self::Other(other),
        }
    }
}

/// A failed portal call, named by its method.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct BusError {
    pub method: Method,
    pub kind: BusErrorKind,
}

impl BusError {
    pub(crate) const fn new(method: Method, kind: BusErrorKind) -> Self {
        Self { method, kind }
    }
}

impl fmt::Display for BusError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}: ", self.method.name())?;
        match &self.kind {
            BusErrorKind::NoPortal(detail) => {
                write!(f, "no desktop portal answers on the session bus ({detail})")
            }
            BusErrorKind::NoInterface => {
                write!(
                    f,
                    "the desktop portal backend has no InputCapture interface"
                )
            }
            BusErrorKind::Refused(Response::Cancelled) => {
                write!(f, "the user refused the request")
            }
            BusErrorKind::Refused(Response::Ended) => write!(f, "the portal ended the request"),
            BusErrorKind::Refused(Response::Other(code)) => {
                write!(f, "the portal answered with response code {code}")
            }
            BusErrorKind::TimedOut(bound) => {
                write!(f, "the portal did not answer within {} s", bound.as_secs())
            }
            BusErrorKind::Malformed(what) => write!(f, "the portal's answer has no valid {what}"),
            BusErrorKind::Call(detail) => write!(f, "{detail}"),
        }
    }
}

impl error::Error for BusError {}
