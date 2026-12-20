//! Linux-only: the host input capture sources and their host integration.

mod clock;
mod evdev;
mod inhibit;
pub mod portal;
mod session;

pub use crate::input_capture::linux::{
    evdev::{EvdevConfig, EvdevSource, EvdevUnavailable},
    inhibit::DbusInhibitor,
    portal::{PortalSource, PortalUnavailable},
    session::{HostSessionWatcher, SessionConfig, SessionWatchError},
};
