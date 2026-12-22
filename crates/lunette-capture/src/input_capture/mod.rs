//! Host input capture: takes the physical mouse and keyboard from the host
//! desktop and delivers them to lunette.
//!
//! A [`CaptureSource`] withholds the devices from the host and reports their
//! input. No source opens until a start is requested, unless the configuration
//! asks capture to listen. A worker thread runs the controller, which recognises
//! the native chord and decides every grab, release, and delivery, independently of the
//! Lua frame, so a stalled or failed Lua state cannot hold the user's input.
//! The frame thread holds a [`CaptureHandle`], reports each frame through it,
//! and drains the deliveries. `docs/development/native/host-desktop.md#input-capture`
//! specifies the sources and every release path.

mod chord;
mod controller;
mod event;
#[cfg(any(test, feature = "test-fakes"))]
pub mod fake;
mod heartbeat;
#[cfg(target_os = "linux")]
mod linux;
// The Windows source's pure core compiles everywhere, so its tests run on
// every platform.
#[cfg_attr(
    not(any(windows, test)),
    expect(dead_code, reason = "only the Windows source reads hook reports")
)]
mod hook_stream;
#[cfg_attr(
    not(any(windows, test)),
    expect(dead_code, reason = "only the Windows source watches its hooks")
)]
mod hook_watch;
mod inhibition;
mod source;
mod state;
#[cfg(windows)]
mod windows;
mod worker;

#[cfg(target_os = "linux")]
pub use crate::input_capture::linux::{
    DbusInhibitor, EvdevConfig, EvdevSource, EvdevUnavailable, HostSessionWatcher, PortalSource,
    PortalUnavailable, SessionConfig, SessionWatchError, portal,
};
#[cfg(windows)]
pub use crate::input_capture::windows::{WindowsInhibitor, WindowsSource, WindowsUnavailable};
pub use crate::input_capture::{
    chord::Chord,
    controller::{PENDING_TIMEOUT, STALL_TIMEOUT},
    event::{ButtonCode, CapturedEvent, Held, KeyAction, KeyCode},
    heartbeat::WORKER_TIMEOUT,
    source::{
        CaptureSource, Grab, INJECTION_PATIENCE, IdleInhibitor, InhibitError, InhibitErrorKind,
        InjectionHold, NoInhibitor, NoInjection, Opened, Opener, Purpose, Reporter, SourceError,
        SourceErrorKind, SourceReport,
    },
    state::{
        Activation, CaptureChange, CaptureSettings, CaptureState, Delivery, EndReason,
        HostCondition, HostReport, Locks, Presence, Refusal, Refused, SourceKind, Unavailable,
        Waiting,
    },
    worker::{CaptureHandle, Clock, SystemClock, WorkerConfig},
};
