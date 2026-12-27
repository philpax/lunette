// SPDX-License-Identifier: GPL-3.0-only

//! Captures the host's monitors through `wlx-capture`.
//!
//! [`PreferredStreams`] opens a monitor through wlr-screencopy where the host supports it, and
//! through the portal's PipeWire nodes otherwise. [`WlxPortal`] negotiates the portal session.

mod export;
mod frame;
mod portal;
mod screencopy;
mod stream;

pub use wlx_capture::wayland::WlxClient;

pub use crate::capture::{
    export::ExportDevice,
    portal::WlxPortal,
    screencopy::PreferredStreams,
    stream::{CaptureStream, PipewireStreams},
};
