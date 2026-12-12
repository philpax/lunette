//! Explains why an XR backend did not connect, by finding and opening its runtime library.
//!
//! The native loaders discard the dynamic linker's explanation: LÖVR silences the OpenXR loader, and
//! OpenVR reduces every load failure to one error code.

#[cfg(target_os = "linux")]
mod openvr;
#[cfg(target_os = "linux")]
mod system;

use std::{fmt, path::PathBuf};

#[cfg(target_os = "linux")]
pub(crate) use crate::runtime_probe::{openvr::OpenVrConfig, system::SystemRuntimeProbe};

/// A native backend that LÖVR connects through a runtime library.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(crate) enum Backend {
    OpenXr,
    OpenVr,
}

impl fmt::Display for Backend {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(match self {
            Self::OpenXr => "openxr",
            Self::OpenVr => "openvr",
        })
    }
}

/// What a backend's loader finds when it looks for its runtime library.
#[cfg_attr(
    all(not(target_os = "linux"), not(test)),
    expect(dead_code, reason = "only the Linux probe produces findings")
)]
#[derive(Clone, Debug, Eq, PartialEq)]
pub(crate) enum Finding {
    /// No runtime is registered for this backend.
    Unregistered,
    /// The registration exists but does not name a library.
    Unresolved { reason: String },
    /// The dynamic linker rejects the library.
    Unloadable { library: PathBuf, reason: String },
    /// The library opens, so the connection failed for another reason.
    Loads { library: PathBuf },
}

impl fmt::Display for Finding {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Unregistered => formatter.write_str("no active runtime is registered"),
            Self::Unresolved { reason } => {
                write!(formatter, "the runtime library cannot be found: {reason}")
            }
            Self::Unloadable { library, reason } => write!(
                formatter,
                "the runtime library {} cannot be loaded: {reason}",
                library.display()
            ),
            Self::Loads { library } => {
                write!(formatter, "the runtime library {} loads", library.display())
            }
        }
    }
}

/// Repeats a backend's library lookup after its connection has failed.
pub(crate) trait RuntimeProbe {
    fn probe(&self, backend: Backend) -> Finding;
}
