//! Linux-only: the platform pieces of host input capture on Linux.

mod inhibit;
mod session;

pub use crate::input_capture::linux::{
    inhibit::DbusInhibitor,
    session::{HostSessionWatcher, SessionConfig, SessionWatchError},
};
