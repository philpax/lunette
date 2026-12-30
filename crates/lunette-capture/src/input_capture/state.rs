//! The vocabulary capture reports to the frame thread and to Lua.

use std::fmt;

use lunette_luau::closed_set;

use crate::input_capture::{chord::Chord, event::CapturedEvent};

closed_set! {
    /// Whether capture holds the devices.
    #[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
    pub enum CaptureState {
        #[default]
        Inactive = "inactive",
        /// A start waits, as [`Waiting`] says for what.
        Pending = "pending",
        Active = "active",
    }
}

closed_set! {
    /// What an accepted start waits for.
    #[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
    pub enum Waiting {
        /// The source to open, which can show a permission dialog.
        Opening = "opening",
        /// Every key and button to be released.
        Held = "held",
        /// The host pointer to cross the portal's barrier.
        Barrier = "barrier",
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
    /// Why capture, or a start that waited, ended.
    #[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
    pub enum EndReason {
        /// The native capture chord.
        Chord = "chord",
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
        /// The host's screen is locked.
        Locked = "locked",
        /// The host session is not the active one.
        Inactive = "inactive",
    }
}

/// How a source starts capture.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Activation {
    /// The source grabs the devices when asked.
    Request,
    /// The host pointer crossing a barrier starts capture once the source is
    /// open.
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

/// What `conf.luau` sets for capture.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct CaptureSettings {
    /// The keys that end capture, and start it while the source is open.
    pub chord: Chord,
    /// Keeps a source that reads the keyboard open while capture is off, so
    /// the chord also starts capture. Off by default, when nothing opens before
    /// a start is requested, so a configuration that says nothing or fails to
    /// load never makes lunette read the host's keyboard.
    pub listen: bool,
}

/// The lock keys that were on when capture started.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Locks {
    pub caps: bool,
    pub num: bool,
}

/// Why a start was refused.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Refused {
    pub reason: Refusal,
    /// Why each source cannot capture, for [`Refusal::Unavailable`].
    pub unavailable: Vec<Unavailable>,
}

impl Refused {
    /// A refusal because no source works on this host.
    #[must_use]
    pub const fn unavailable(unavailable: Vec<Unavailable>) -> Self {
        Self {
            reason: Refusal::Unavailable,
            unavailable,
        }
    }
}

impl From<Refusal> for Refused {
    fn from(reason: Refusal) -> Self {
        Self {
            reason,
            unavailable: Vec::new(),
        }
    }
}

/// A capture transition reported to the frame thread.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum CaptureChange {
    /// A start was accepted and waits. A start that then waits for something
    /// else reports again.
    Pending(Waiting),
    Started {
        source: SourceKind,
        locks: Locks,
    },
    Ended {
        reason: EndReason,
        /// What failed, for [`EndReason::Failed`], or what stayed held, for
        /// [`EndReason::Held`].
        detail: Option<String>,
    },
    Refused(Refused),
    /// A request found capture already in the state it asks for: a start
    /// while a start waits or capture is active, or a stop while capture is
    /// inactive.
    Unchanged(CaptureState),
}

impl CaptureChange {
    /// The state capture is in after this change.
    #[must_use]
    pub const fn state(&self) -> CaptureState {
        match self {
            Self::Pending(_) => CaptureState::Pending,
            Self::Started { .. } => CaptureState::Active,
            Self::Ended { .. } | Self::Refused(_) => CaptureState::Inactive,
            Self::Unchanged(state) => *state,
        }
    }
}

/// Something capture hands to the frame thread, in order.
#[derive(Clone, Debug, PartialEq)]
pub enum Delivery {
    Input(CapturedEvent),
    Changed(CaptureChange),
    /// Whether a source that the settings keep open reads the keyboard now, so
    /// that the chord starts capture.
    Listening(bool),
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

/// Whether the host session can spare its input: the levels that refuse a
/// start for as long as they hold.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct HostCondition {
    pub locked: bool,
    /// Another virtual terminal or user session is in front.
    pub inactive: bool,
}

impl HostCondition {
    /// Why the condition refuses a start, if it does.
    #[must_use]
    pub const fn refusal(self) -> Option<Refusal> {
        if self.inactive {
            Some(Refusal::Inactive)
        } else if self.locked {
            Some(Refusal::Locked)
        } else {
            None
        }
    }
}

/// A host event that releases capture, so the lock screen or the other session
/// receives the input.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum HostReport {
    /// The host session's levels changed.
    Condition(HostCondition),
    /// Something asked the host to lock. A locker that does not say when it
    /// has locked and unlocked leaves the level alone.
    LockRequested,
    Sleeping,
}

impl HostReport {
    /// Why the report ends capture, if it does.
    pub(crate) const fn end(self) -> Option<EndReason> {
        match self {
            Self::Condition(condition) => match condition.refusal() {
                Some(Refusal::Inactive) => Some(EndReason::Inactive),
                Some(_) => Some(EndReason::Locked),
                None => None,
            },
            Self::LockRequested => Some(EndReason::Locked),
            Self::Sleeping => Some(EndReason::Sleep),
        }
    }
}
