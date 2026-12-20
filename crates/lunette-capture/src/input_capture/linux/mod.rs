//! Linux-only: the host input capture sources and their host integration.

mod evdev;

pub use crate::input_capture::linux::evdev::{EvdevConfig, EvdevSource, EvdevUnavailable};
