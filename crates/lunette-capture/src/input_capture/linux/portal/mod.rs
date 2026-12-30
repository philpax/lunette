//! Linux-only: the capture source over the xdg-desktop-portal InputCapture
//! interface, which delivers captured input over libei.
//!
//! [`open`] creates a portal session, places one pointer barrier on the right
//! edge of the rightmost screen, connects to the compositor's EIS server, and
//! enables the session. The host compositor alone activates capture, when the
//! host pointer crosses the barrier; the source then reports the activation and
//! the captured input to the worker, and ends capture when the compositor
//! deactivates it or the worker releases it.
//!
//! The portal and the EIS server are unmanaged dependencies. The session flow
//! runs against the [`bus::PortalBus`] and [`input::EiStream`] seams, which the
//! tests replace with fakes; [`dbus::DbusPortal`] and [`ei::ReisStream`] are
//! the production implementations, and one thread polls both.

mod bus;
mod dbus;
mod ei;
mod error;
mod input;
mod session;
mod source;
mod wait;
mod zones;

pub use crate::input_capture::linux::portal::{
    error::PortalUnavailable,
    source::{PortalSource, open},
};
