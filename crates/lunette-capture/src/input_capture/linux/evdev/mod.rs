//! Linux-only: the evdev capture source, which reads the event devices under
//! `/dev/input` and grabs each keyboard and mouse exclusively, so the host
//! compositor receives nothing from a grabbed device.
//!
//! `docs/development/native/host-desktop.md#input-capture` specifies the
//! source. One reading thread waits on every device, on an inotify watch of the
//! directory, and on an eventfd the source wakes it through. The table of open
//! devices is shared with the capture worker under one lock, so the worker
//! grabs and releases synchronously, and a device that arrives while capture is
//! active is grabbed on arrival. Device I/O sits behind the `Platform` and
//! `Device` seams, so device selection, event translation, grabs, and hotplug
//! run against fakes in tests.

mod capabilities;
mod device;
#[cfg(test)]
mod fake;
mod hotplug;
mod reader;
mod selection;
mod source;
mod system;
mod table;
mod translate;
mod unavailable;

pub use crate::input_capture::linux::evdev::{
    source::{EvdevConfig, EvdevSource},
    unavailable::EvdevUnavailable,
};
