//! Linux-only: the capture sources that read the host's input on Linux.

pub mod portal;

pub use crate::input_capture::linux::portal::{PortalSource, PortalUnavailable};
