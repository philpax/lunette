//! Host input capture: takes the physical mouse and keyboard from the host
//! desktop and delivers them to lunette.
//!
//! A [`CaptureSource`] withholds the devices from the host and reports their
//! input. A worker thread runs the controller, which recognises the native
//! toggle and decides every grab, release, and delivery, independently of the
//! Lua frame, so a stalled or failed Lua state cannot hold the user's input.
//! The frame thread holds a [`CaptureHandle`], reports each frame through it,
//! and drains the deliveries. `docs/development/native/host-desktop.md#input-capture`
//! specifies the sources and every release path.

mod controller;
mod event;
#[cfg(any(test, feature = "test-fakes"))]
pub mod fake;
#[cfg(target_os = "linux")]
mod linux;
mod source;
mod state;
mod tap;
mod worker;

#[cfg(target_os = "linux")]
pub use crate::input_capture::linux::{
    DbusInhibitor, HostSessionWatcher, SessionConfig, SessionWatchError,
};
pub use crate::input_capture::{
    controller::STALL_TIMEOUT,
    event::{ButtonCode, CapturedEvent, KeyAction, KeyCode},
    source::{
        CaptureSource, Grab, IdleInhibitor, InhibitError, NoInhibitor, Reporter, SourceError,
        SourceReport,
    },
    state::{
        Activation, Availability, CaptureChange, CaptureState, Delivery, EndReason, HostReport,
        Presence, Refusal, SourceKind, Toggle, Unavailable,
    },
    worker::{CaptureHandle, Clock, Inbox, SystemClock, WorkerConfig, channel},
};
