//! The seams between the capture worker and the platform: the source that grabs
//! the devices, the reports that reach the worker, and the idle inhibitor.

use std::{error, fmt, sync::mpsc::SyncSender};

use crate::input_capture::{
    event::CapturedEvent,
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
    /// since before lunette started, lets go again and answers
    /// [`Grab::Held`], so the host never sees a press without its release.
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
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Grab {
    Grabbed,
    /// A key or button is held, so the source let go again.
    Held,
}

/// Why a source could not grab its devices.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SourceError {
    pub message: String,
}

impl SourceError {
    #[must_use]
    pub fn new(message: impl Into<String>) -> Self {
        Self {
            message: message.into(),
        }
    }
}

impl fmt::Display for SourceError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "input capture: {}", self.message)
    }
}

impl error::Error for SourceError {}

/// What a source tells the worker.
#[derive(Clone, Debug, PartialEq)]
pub enum SourceReport {
    /// Input the host also receives, which the worker watches for the toggle
    /// and for held keys.
    Observed(CapturedEvent),
    /// Input withheld from the host.
    Captured(CapturedEvent),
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
/// The worker thread calls both methods, so a Windows implementation's
/// per-thread execution state stays on one thread.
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
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct InhibitError {
    pub message: String,
}

impl fmt::Display for InhibitError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "idle inhibition: {}", self.message)
    }
}

impl error::Error for InhibitError {}

/// An inhibitor for a host with no idle handling to inhibit.
#[derive(Clone, Copy, Debug, Default)]
pub struct NoInhibitor;

impl IdleInhibitor for NoInhibitor {
    fn inhibit(&mut self) -> Result<(), InhibitError> {
        Ok(())
    }

    fn allow(&mut self) {}
}
