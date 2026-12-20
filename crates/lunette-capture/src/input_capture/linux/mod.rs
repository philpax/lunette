//! Linux-only: the host input capture sources and their host integration.

mod evdev;
pub mod portal;

pub use crate::input_capture::linux::{
    evdev::{EvdevConfig, EvdevSource, EvdevUnavailable},
    portal::{PortalSource, PortalUnavailable},
};
