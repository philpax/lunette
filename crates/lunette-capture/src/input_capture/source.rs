//! The seams between the capture worker and the platform: the source that grabs
//! the devices, the reports that reach the worker, and the idle inhibitor.

use std::{
    error, fmt,
    sync::{Arc, mpsc::SyncSender},
};

use crate::input_capture::{
    event::{Held, TimedEvent},
    state::{Activation, EndReason, HostReport, SourceKind},
    worker::Message,
};

/// A mechanism that withholds the physical mouse and keyboard from the host.
///
/// The worker thread owns the source and calls it; the source reports input
/// through the [`Reporter`] it was opened with, from threads of its own.
pub trait CaptureSource: Send {
    fn kind(&self) -> SourceKind;

    fn activation(&self) -> Activation;

    /// Withholds the devices from the host.
    ///
    /// The worker calls this only when the observed stream shows no key or
    /// button held. A source that finds one held anyway, such as a key held
    /// since before lunette started, answers [`Grab::Held`] with what it
    /// found, so the host never sees a press without its release. A source
    /// checks before it grabs, so that a retry withholds nothing while a key
    /// stays held, and again after, letting go if a press raced the grab.
    ///
    /// # Errors
    ///
    /// [`SourceError`] when no device could be withheld.
    fn grab(&mut self) -> Result<Grab, SourceError>;

    /// Returns the devices to the host. Idempotent, because a source that ended
    /// capture on its own is released again by the worker.
    fn release(&mut self);
}

/// The outcome of [`CaptureSource::grab`].
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Grab {
    Grabbed,
    /// A key or button is held, so the source withholds nothing. Lists what
    /// the source found held that it can name.
    Held(Vec<Held>),
}

/// Why a source could not grab its devices.
///
/// Cloneable, because a source that stopped answers every later grab with the
/// same cause.
#[derive(Clone, Debug)]
pub struct SourceError {
    kind: SourceErrorKind,
    source: Option<Arc<dyn error::Error + Send + Sync>>,
}

/// What kind of failure a [`SourceError`] is.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum SourceErrorKind {
    /// No capture source is open.
    NoSource,
    /// The source starts capture only when the host pointer crosses its
    /// barrier, so it cannot grab on request.
    Barrier,
    /// No keyboard or mouse is connected.
    NoDevice,
    /// Another process grabs every keyboard and mouse.
    Busy,
    /// No keyboard or mouse could be grabbed. `device` names the first that
    /// failed, and the error's source is its failure.
    Device { device: String },
    /// The thread that reads the devices has stopped, so nothing would read a
    /// grabbed device.
    Stopped,
    /// The thread that reads the devices failed; the error's source says how.
    ReaderFailed,
    /// Windows no longer runs the low-level hooks; the error's source says why.
    Hooks,
}

impl SourceError {
    #[must_use]
    pub const fn new(kind: SourceErrorKind) -> Self {
        Self { kind, source: None }
    }

    /// An error caused by `source`, which [`error::Error::source`] answers.
    #[must_use]
    pub fn with_source(kind: SourceErrorKind, source: Arc<dyn error::Error + Send + Sync>) -> Self {
        Self {
            kind,
            source: Some(source),
        }
    }

    #[must_use]
    pub const fn kind(&self) -> &SourceErrorKind {
        &self.kind
    }

    /// The failure without the subsystem prefix, as a capture change reports
    /// it to Lua.
    #[must_use]
    pub fn reason(&self) -> String {
        let summary = match &self.kind {
            SourceErrorKind::NoSource => "no capture source is open".to_owned(),
            SourceErrorKind::Barrier => {
                "the portal source starts capture only when the host pointer crosses its barrier"
                    .to_owned()
            }
            SourceErrorKind::NoDevice => "no keyboard or mouse is connected".to_owned(),
            SourceErrorKind::Busy => "another process grabs every keyboard and mouse".to_owned(),
            SourceErrorKind::Device { device } => {
                format!("no keyboard or mouse could be grabbed: {device}")
            }
            SourceErrorKind::Stopped => "the evdev reading thread has stopped".to_owned(),
            SourceErrorKind::ReaderFailed => "the evdev reading thread failed".to_owned(),
            SourceErrorKind::Hooks => "Windows no longer runs the low-level hooks".to_owned(),
        };
        match &self.source {
            Some(source) => format!("{summary}: {source}"),
            None => summary,
        }
    }
}

impl fmt::Display for SourceError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "capture source: {}", self.reason())
    }
}

impl error::Error for SourceError {
    fn source(&self) -> Option<&(dyn error::Error + 'static)> {
        self.source
            .as_deref()
            .map(|source| source as &(dyn error::Error + 'static))
    }
}

/// What a source tells the worker.
#[derive(Clone, Debug, PartialEq)]
pub enum SourceReport {
    /// Input the host also receives, which the worker watches for the toggle
    /// and for held keys.
    Observed(TimedEvent),
    /// Input withheld from the host.
    Captured(TimedEvent),
    /// The portal activated capture because the host pointer crossed the
    /// barrier.
    Activated,
    /// The source ended capture on its own.
    Ended {
        reason: EndReason,
        detail: Option<String>,
    },
}

/// Where a source and the host-session watcher send their reports.
///
/// Cloneable, so each reading thread holds its own. The channel is bounded: a
/// reading thread blocks while the worker catches up, and the kernel or the
/// operating system queues the input meanwhile.
#[derive(Clone, Debug)]
pub struct Reporter {
    inbox: SyncSender<Message>,
}

impl Reporter {
    pub(crate) const fn new(inbox: SyncSender<Message>) -> Self {
        Self { inbox }
    }

    /// Sends a source report. Answers false once the worker has stopped, which
    /// tells a reading thread to stop as well.
    pub fn source(&self, report: SourceReport) -> bool {
        self.inbox.send(Message::Source(report)).is_ok()
    }

    /// Sends a host-session report. Answers false once the worker has stopped.
    pub fn host(&self, report: HostReport) -> bool {
        self.inbox.send(Message::Host(report)).is_ok()
    }
}

/// Keeps the host from treating the user as idle while capture withholds every
/// input it would otherwise see.
///
/// The worker runs the inhibitor on a thread of its own, which makes every
/// call, so a call may wait on a host service without holding up capture, and
/// a Windows implementation's per-thread execution state stays on one thread.
pub trait IdleInhibitor: Send {
    /// # Errors
    ///
    /// [`InhibitError`] when the host refused or no inhibition mechanism
    /// answered. Capture continues without it.
    fn inhibit(&mut self) -> Result<(), InhibitError>;

    /// Ends the inhibition. Idempotent.
    fn allow(&mut self);
}

/// Why the host's idle handling could not be inhibited.
#[derive(Debug)]
pub struct InhibitError {
    kind: InhibitErrorKind,
    source: Option<Box<dyn error::Error + Send + Sync>>,
}

/// What kind of failure an [`InhibitError`] is.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum InhibitErrorKind {
    /// No inhibition mechanism answered; the error's source names each
    /// mechanism's failure.
    NoMechanism,
    /// The host refused the inhibition.
    Refused,
}

impl InhibitError {
    #[must_use]
    pub const fn new(kind: InhibitErrorKind) -> Self {
        Self { kind, source: None }
    }

    /// An error caused by `source`, which [`error::Error::source`] answers.
    #[must_use]
    pub fn with_source(
        kind: InhibitErrorKind,
        source: impl Into<Box<dyn error::Error + Send + Sync>>,
    ) -> Self {
        Self {
            kind,
            source: Some(source.into()),
        }
    }

    #[must_use]
    pub const fn kind(&self) -> InhibitErrorKind {
        self.kind
    }
}

impl fmt::Display for InhibitError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self.kind {
            InhibitErrorKind::NoMechanism => "idle inhibition: no inhibition mechanism answered",
            InhibitErrorKind::Refused => "idle inhibition: the host refused the inhibition",
        })?;
        match &self.source {
            Some(source) => write!(f, ": {source}"),
            None => Ok(()),
        }
    }
}

impl error::Error for InhibitError {
    fn source(&self) -> Option<&(dyn error::Error + 'static)> {
        self.source
            .as_deref()
            .map(|source| source as &(dyn error::Error + 'static))
    }
}

/// An inhibitor for a host with no idle handling to inhibit.
#[derive(Clone, Copy, Debug, Default)]
pub struct NoInhibitor;

impl IdleInhibitor for NoInhibitor {
    fn inhibit(&mut self) -> Result<(), InhibitError> {
        Ok(())
    }

    fn allow(&mut self) {}
}
