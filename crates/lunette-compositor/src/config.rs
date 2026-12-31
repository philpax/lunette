// SPDX-License-Identifier: GPL-3.0-only

//! The compositor's start-up configuration.

pub(crate) use lunette_protocol::{DEFAULT_OUTPUT, DEFAULT_SEAT, DmabufSupport};
use lunette_protocol::{
    KeymapDefaults, OutputMode, OutputScale, PixelSize, RefreshRate, selection::HostSelectionSource,
};

use crate::{listener::WaylandEnv, satellite::XwaylandSatellite, spawn::ApplicationEnvironment};

/// The default seat's name, which clients see on `wl_seat.name`.
pub(crate) const SEAT_NAME: &str = "lunette";

/// Configuration for the virtual monitor, buffer support, host selection, X11
/// bridge, and default keymap.
///
/// The output size is configurable, so this value provides defaults.
#[derive(Debug)]
pub struct CompositorConfig {
    pub output: OutputMode,
    /// The largest size that a window is asked for, where its output is smaller.
    pub window_limit: PixelSize,
    pub dmabuf: DmabufSupport,
    /// How the host desktop's clipboard is reached. Absent keeps selections
    /// inside lunette.
    pub host_selection: Option<Box<dyn HostSelectionSource>>,
    /// The display lunette uses. Absent when no socket is bound.
    pub display: Option<WaylandEnv>,
    /// Where to find xwayland-satellite. When absent, X11 clients are disabled.
    pub satellite: Option<XwaylandSatellite>,
    /// The environment that applications start from. Absent lets them inherit
    /// lunette's own.
    pub application_environment: Option<ApplicationEnvironment>,
    /// The desktop's own keyboard layout, which a seat that names none inherits.
    /// The binary reads it from the environment; nothing in this crate does.
    pub keymap_defaults: KeymapDefaults,
}

impl Default for CompositorConfig {
    fn default() -> Self {
        Self {
            output: OutputMode {
                size: PixelSize::new(2560, 1440),
                scale: OutputScale::new(1.0).unwrap_or_else(|| unreachable!("one is positive")),
                refresh: RefreshRate::from_millihertz(60_000),
            },
            window_limit: PixelSize::new(8192, 8192),
            dmabuf: DmabufSupport::default(),
            host_selection: None,
            display: None,
            satellite: None,
            application_environment: None,
            keymap_defaults: KeymapDefaults::default(),
        }
    }
}
