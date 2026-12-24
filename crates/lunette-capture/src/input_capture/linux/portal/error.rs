//! Why the portal source cannot capture on this host, and how the EIS
//! handshake fails.

use std::{error, fmt, io, time::Duration};

use crate::input_capture::{
    linux::portal::bus::{BusError, BusErrorKind},
    state::{SourceKind, Unavailable},
};

/// Why [`crate::input_capture::portal::open`] could not open the portal source.
#[derive(Debug)]
pub struct PortalUnavailable {
    kind: UnavailableKind,
}

#[derive(Debug)]
pub(crate) enum UnavailableKind {
    /// A portal call was refused or failed.
    Bus(BusError),
    /// `CreateSession` granted a subset of the capabilities that lacks one
    /// capture needs.
    Capability(&'static str),
    /// `GetZones` answered no zone that can carry a barrier.
    NoZones,
    /// `SetPointerBarriers` refused the barrier.
    BarrierRejected,
    Eis(EiError),
    /// The socket that wakes the portal thread could not be created.
    Wake(io::Error),
    Thread(io::Error),
}

impl PortalUnavailable {
    pub(crate) const fn new(kind: UnavailableKind) -> Self {
        Self { kind }
    }

    /// The reason without the subsystem prefix, as the capture API reports it
    /// beside the source's name.
    #[must_use]
    pub fn reason(&self) -> String {
        match &self.kind {
            UnavailableKind::Bus(BusError {
                kind: BusErrorKind::NoInterface,
                ..
            }) => "the desktop portal backend has no InputCapture interface".to_owned(),
            UnavailableKind::Bus(error) => error.to_string(),
            UnavailableKind::Capability(capability) => {
                format!("CreateSession: the portal granted no {capability} capability")
            }
            UnavailableKind::NoZones => {
                "GetZones: the portal reported no screen zone that can carry a barrier".to_owned()
            }
            UnavailableKind::BarrierRejected => {
                "SetPointerBarriers: the portal refused the barrier on the right edge of the \
                 rightmost screen"
                    .to_owned()
            }
            UnavailableKind::Eis(error) => error.to_string(),
            UnavailableKind::Wake(error) => format!("creating the wake socket failed: {error}"),
            UnavailableKind::Thread(error) => {
                format!("starting the portal thread failed: {error}")
            }
        }
    }
}

impl fmt::Display for PortalUnavailable {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "input capture portal: {}", self.reason())
    }
}

impl error::Error for PortalUnavailable {
    fn source(&self) -> Option<&(dyn error::Error + 'static)> {
        match &self.kind {
            UnavailableKind::Bus(error) => Some(error),
            UnavailableKind::Eis(error) => Some(error),
            UnavailableKind::Wake(error) | UnavailableKind::Thread(error) => Some(error),
            UnavailableKind::Capability(_)
            | UnavailableKind::NoZones
            | UnavailableKind::BarrierRejected => None,
        }
    }
}

impl From<BusError> for PortalUnavailable {
    fn from(error: BusError) -> Self {
        Self::new(UnavailableKind::Bus(error))
    }
}

impl From<PortalUnavailable> for Unavailable {
    fn from(error: PortalUnavailable) -> Self {
        Self {
            source: SourceKind::Portal,
            reason: error.reason(),
        }
    }
}

/// Why the libei handshake with the compositor's EIS server failed.
#[derive(Debug)]
pub(crate) enum EiError {
    Io(io::Error),
    /// The server closed the connection.
    Closed,
    /// The server violated the protocol.
    Protocol(String),
    TimedOut(Duration),
}

impl fmt::Display for EiError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "EIS handshake: ")?;
        match self {
            Self::Io(error) => write!(f, "{error}"),
            Self::Closed => write!(f, "the compositor closed the connection"),
            Self::Protocol(detail) => write!(f, "the compositor broke the protocol: {detail}"),
            Self::TimedOut(bound) => {
                write!(
                    f,
                    "the compositor did not answer within {} s",
                    bound.as_secs()
                )
            }
        }
    }
}

impl error::Error for EiError {
    fn source(&self) -> Option<&(dyn error::Error + 'static)> {
        match self {
            Self::Io(error) => Some(error),
            Self::Closed | Self::Protocol(_) | Self::TimedOut(_) => None,
        }
    }
}

#[cfg(test)]
mod tests {
    use pretty_assertions::assert_eq;

    use super::*;
    use crate::input_capture::linux::portal::bus::{Method, Response};

    #[test]
    fn a_backend_without_the_interface_reports_the_bare_reason() {
        let error =
            PortalUnavailable::from(BusError::new(Method::Version, BusErrorKind::NoInterface));
        assert_eq!(
            Unavailable::from(error),
            Unavailable {
                source: SourceKind::Portal,
                reason: "the desktop portal backend has no InputCapture interface".to_owned(),
            }
        );
    }

    #[test]
    fn a_refused_step_names_the_step() {
        let error = PortalUnavailable::from(BusError::new(
            Method::CreateSession,
            BusErrorKind::Refused(Response::Cancelled),
        ));
        assert_eq!(
            error.to_string(),
            "input capture portal: CreateSession: the user refused the request"
        );
    }
}
