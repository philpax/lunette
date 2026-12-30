//! Windows-only: captures the mouse and keyboard with low-level hooks and Raw
//! Input.
//!
//! A hook thread owns a message-only window, the Raw Input registration, the
//! low-level keyboard and mouse hooks, and the watches on the session, power,
//! the input desktop, and the foreground window's integrity level. It copies
//! everything it receives into a bounded queue without waiting. A forwarding
//! thread converts the queue into reports through the platform-neutral
//! [`crate::input_capture::hook_stream`] and sends them to the worker, which
//! can block. `docs/development/native/host-desktop.md#sources` specifies the
//! source.

mod desktop;
mod hooks;
mod inhibitor;
mod raw;
mod source;
mod thread;

pub use crate::input_capture::windows::{
    inhibitor::WindowsInhibitor,
    source::{WindowsSource, WindowsUnavailable},
};
