//! The vocabulary of host input: keys, buttons, desktop coordinates, the mapping
//! from a mirrored panel to its monitor, and the choice between input providers.
//!
//! Nothing here reaches the host. The Linux providers that do are in
//! `lunette-host-backends`, and the Windows backend is in the `windows` module.

#[cfg(target_os = "linux")]
pub mod evdev;
pub mod key;
pub mod mapping;
pub mod pointer;
#[cfg(target_os = "linux")]
pub mod selection;

#[cfg(target_os = "linux")]
pub use crate::hid::selection::{
    NoHostInput, PROVIDER_ORDER, ProviderError, ProviderFailure, ProviderKind, Selected, select,
};
pub use crate::hid::{
    key::{KeyModifiers, PointerButton, VirtualKey, XkbKeymap},
    mapping::{DesktopLayout, MappingError, MonitorMapping, PanelPoint},
    pointer::{DesktopExtent, DesktopPoint, WheelDelta},
};
