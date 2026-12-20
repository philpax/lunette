//! Linux-only: the platform pieces of host input capture on Linux.

mod session;

pub use crate::input_capture::linux::session::{
    HostSessionWatcher, SessionConfig, SessionWatchError,
};
