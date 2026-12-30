//! Linux-only: the host-session watcher, which reports each lock, session
//! switch, and sleep of the host so that capture releases.
//!
//! logind on the system bus reports sleep, its lock request, and the session's
//! activity and lock hint. The freedesktop and GNOME screen savers on the
//! session bus report a locked or blanked screen on desktops whose locker does
//! not set logind's lock hint. The watcher reads both, and an unreachable bus
//! narrows what it watches rather than stopping it.

mod bus;
mod signal;
mod watcher;

pub use crate::input_capture::linux::session::watcher::{
    HostSessionWatcher, SessionConfig, SessionWatchError,
};
