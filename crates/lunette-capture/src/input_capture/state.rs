//! The vocabulary capture reports to the frame thread and to Lua.

use std::{fmt, time::Duration};

use lunette_luau::closed_set;

use crate::input_capture::event::{CapturedEvent, KeyCode};

closed_set! {
    /// Whether capture holds the devices.
    #[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
    pub enum CaptureState {
        #[default]
        Inactive = "inactive",
        /// A start waits until no key or button is held.
        Pending = "pending",
        Active = "active",
    }
}

closed_set! {
    /// Which mechanism takes the devices from the host desktop.
    #[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
    pub enum SourceKind {
        /// The event devices under `/dev/input`, grabbed exclusively.
        Evdev = "evdev",
        /// The xdg-desktop-portal InputCapture interface over libei.
        Portal = "portal",
        /// Raw Input with low-level hooks.
        Windows = "windows",
    }
}

closed_set! {
    /// Why capture ended.
    #[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
    pub enum EndReason {
        /// The native capture toggle.
        Toggle = "toggle",
        /// A request from Lua.
        Request = "request",
        /// The Lua frame stopped running or stopped reading input.
        Stall = "stall",
        /// The XR session stopped being visible.
        Hidden = "hidden",
        /// The host locked its screen.
        Locked = "locked",
        /// A virtual terminal switch or logind made the session inactive.
        Inactive = "inactive",
        /// The host is going to sleep.
        Sleep = "sleep",
        /// The host compositor deactivated portal capture.
        Deactivated = "deactivated",
        /// Windows removed a low-level hook.
        HookRemoved = "hook-removed",
        /// The Windows input desktop switched to the secure desktop.
        SecureDesktop = "secure-desktop",
        /// The source failed to grab or lost its devices.
        Failed = "failed",
        /// A start waited for a key or button that stayed held, and gave up.
        Held = "held",
    }
}

closed_set! {
    /// Why a start was refused.
    #[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
    pub enum Refusal {
        /// The host has no usable capture source.
        Unavailable = "unavailable",
        /// The XR session is not visible.
        Hidden = "hidden",
        /// The portal source starts only when the host pointer crosses its barrier.
        Barrier = "barrier",
    }
}

/// How a source starts capture.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Activation {
    /// The toggle and a request start capture.
    Request,
    /// Only the host pointer crossing a barrier starts capture; the toggle and
    /// a request only end it.
    Barrier,
}

/// What the frame thread reports about the XR session each frame.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Presence {
    /// No frame has reported yet.
    #[default]
    Unknown,
    /// There is no XR session: the desktop simulator, where the visibility
    /// release and the start refusal do not apply.
    Simulator,
    Visible,
    /// The session exists and the runtime does not show it.
    Hidden,
}

/// The native capture toggle: a lone tap of one key.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Toggle {
    pub key: KeyCode,
    /// The longest press that still counts as a tap.
    pub tap: Duration,
}

impl Toggle {
    /// The longest press that counts as a tap of the toggle.
    pub const TAP: Duration = Duration::from_millis(500);

    /// A toggle on `key` with the standard tap duration.
    #[must_use]
    pub const fn new(key: KeyCode) -> Self {
        Self {
            key,
            tap: Self::TAP,
        }
    }
}

/// A capture transition reported to the frame thread.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum CaptureChange {
    /// A start was accepted and waits until no key or button is held.
    Pending {
        source: SourceKind,
    },
    Started {
        source: SourceKind,
    },
    Ended {
        source: SourceKind,
        reason: EndReason,
        /// What failed, for [`EndReason::Failed`], or what stayed held, for
        /// [`EndReason::Held`].
        detail: Option<String>,
    },
    Refused {
        reason: Refusal,
    },
    /// A request found capture already in the state it asks for: a start
    /// while a start waits or capture is active, or a stop while capture is
    /// inactive.
    Unchanged {
        state: CaptureState,
        /// The source, which a host without one cannot name.
        source: Option<SourceKind>,
    },
}

impl CaptureChange {
    /// The state capture is in after this change.
    #[must_use]
    pub const fn state(&self) -> CaptureState {
        match self {
            Self::Pending { .. } => CaptureState::Pending,
            Self::Started { .. } => CaptureState::Active,
            Self::Ended { .. } | Self::Refused { .. } => CaptureState::Inactive,
            Self::Unchanged { state, .. } => *state,
        }
    }
}

/// Something capture hands to the frame thread, in order.
#[derive(Clone, Debug, PartialEq)]
pub enum Delivery {
    Input(CapturedEvent),
    Changed(CaptureChange),
}

/// Why one source cannot capture on this host.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Unavailable {
    pub source: SourceKind,
    pub reason: String,
}

impl fmt::Display for Unavailable {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}: {}", self.source.as_str(), self.reason)
    }
}

/// The source capture uses, and why each source tried before it is unusable.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Availability {
    /// The source in use, or `None` when no source works on this host.
    pub source: Option<(SourceKind, Activation)>,
    pub unavailable: Vec<Unavailable>,
}

/// A host event that releases capture, so the lock screen or the other session
/// receives the input.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum HostReport {
    Locked,
    /// A virtual terminal switch or logind made the session inactive.
    SessionInactive,
    Sleeping,
}

impl HostReport {
    pub(crate) const fn reason(self) -> EndReason {
        match self {
            Self::Locked => EndReason::Locked,
            Self::SessionInactive => EndReason::Inactive,
            Self::Sleeping => EndReason::Sleep,
        }
    }
}
