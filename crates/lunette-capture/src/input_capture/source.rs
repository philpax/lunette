//! The seams between the capture worker and the platform: the source that grabs
//! the devices, the reports that reach the worker, and the idle inhibitor.

use std::{
    error, fmt,
    sync::{
        Arc,
        mpsc::{SyncSender, TrySendError},
    },
    time::{Duration, Instant},
};

use crate::input_capture::{
    event::{CapturedEvent, Held},
    heartbeat::Heartbeat,
    state::{Activation, EndReason, HostCondition, HostReport, Locks, Refused, SourceKind},
    worker::Message,
};

/// Opens the platform's source, on a thread of its own because the portal can
/// wait for a permission answer. The worker calls it only for a start request
/// or for `listen`, and drops what it answers once nothing wants it open.
pub type Opener = Arc<dyn Fn(Reporter, Purpose) -> Result<Opened, Refused> + Send + Sync>;

/// Why the worker opens a source.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Purpose {
    /// A start waits for the source, so a host that would refuse the start
    /// refuses before any device opens.
    Start,
    /// The configuration keeps a source open while capture is off, to read the
    /// chord. A source that a barrier activates reads no keys then, and its
    /// barrier would start capture whenever the pointer crossed it, so it does
    /// not listen.
    Listen,
}

/// An open source, and what lives as long as it.
pub struct Opened {
    pub source: Box<dyn CaptureSource>,
    /// The host session as the source opened, which later reports change.
    pub host: HostCondition,
    /// Dropped after the source, such as the host-session watcher.
    pub guards: Vec<Box<dyn Send>>,
}

impl fmt::Debug for Opened {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Opened")
            .field("source", &self.source.kind())
            .field("host", &self.host)
            .finish_non_exhaustive()
    }
}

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
    /// The source withholds the devices, whose lock keys show `Locks`.
    Grabbed(Locks),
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

/// What host injection holds down on the host desktop, for the capture worker
/// to release as capture ends.
///
/// The frame thread injects and can stall, so the release comes from the
/// worker, before the devices go back: a key that injection still held would
/// combine with what the user types on them.
pub trait InjectionHold: fmt::Debug + Send + Sync {
    /// Releases every key and button that injection holds, and injects nothing
    /// more until the frame thread has applied the end of capture. Idempotent.
    ///
    /// Waits at most [`INJECTION_PATIENCE`] for the frame thread to let go of
    /// injection, because the devices go back only after this answers.
    fn release(&self);
}

/// How long [`InjectionHold::release`] waits for the frame thread. It holds
/// injection only for the length of one call into the host, so a longer hold
/// means that the host does not answer, and neither would it take a release.
pub const INJECTION_PATIENCE: Duration = Duration::from_millis(100);

/// Injection that holds nothing, for a session that never injects.
#[derive(Clone, Copy, Debug, Default)]
pub struct NoInjection;

impl InjectionHold for NoInjection {
    fn release(&self) {}
}

/// What a source tells the worker.
#[derive(Clone, Debug, PartialEq)]
pub enum SourceReport {
    /// Input the host also receives, which the worker watches for the chord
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

/// What a source or the host-session watcher tells the worker.
#[derive(Clone, Debug, PartialEq)]
pub(crate) enum Report {
    Source(SourceReport),
    Host(HostReport),
}

/// Where a source and the host-session watcher send their reports, and how
/// they tell that the worker stopped responding.
///
/// Each opening has its own reporter, so the worker tells what a source that
/// is closing still sends from what the next one does.
///
/// Cloneable, so each reading thread holds its own. The channel is bounded: a
/// reading thread blocks while the worker catches up, and the kernel or the
/// operating system queues the input meanwhile.
#[derive(Clone, Debug)]
pub struct Reporter {
    inbox: SyncSender<Message>,
    heartbeat: Heartbeat,
    injection: Arc<dyn InjectionHold>,
    opening: u64,
}

impl Reporter {
    pub(crate) fn new(
        inbox: SyncSender<Message>,
        heartbeat: Heartbeat,
        injection: Arc<dyn InjectionHold>,
        opening: u64,
    ) -> Self {
        Self {
            inbox,
            heartbeat,
            injection,
            opening,
        }
    }

    /// Releases what host injection holds, for a source that returns the
    /// devices on its own because the worker does not.
    #[cfg_attr(
        not(any(target_os = "linux", windows)),
        expect(dead_code, reason = "only a platform source returns devices")
    )]
    pub(crate) fn release_injection(&self) {
        self.injection.release();
    }

    const fn message(&self, report: Report) -> Message {
        Message::Report {
            opening: self.opening,
            report,
        }
    }

    /// Answers the worker's request to open the source.
    pub(crate) fn opened(&self, result: Result<Opened, Refused>) {
        // A worker that has stopped drops the source with the message.
        let _ = self.inbox.send(Message::Opened(result));
    }

    /// Sends a source report. Answers false once the worker has stopped, which
    /// tells a reading thread to stop as well.
    pub fn source(&self, report: SourceReport) -> bool {
        self.inbox
            .send(self.message(Report::Source(report)))
            .is_ok()
    }

    /// Sends a source report if the inbox has room, and otherwise hands it
    /// back, so a reading thread can watch the worker's heartbeat while it
    /// waits.
    #[cfg_attr(
        not(target_os = "linux"),
        expect(dead_code, reason = "only the evdev source sends without waiting")
    )]
    pub(crate) fn try_source(&self, report: SourceReport) -> Result<(), Unsent> {
        match self.inbox.try_send(self.message(Report::Source(report))) {
            Ok(()) => Ok(()),
            Err(TrySendError::Full(Message::Report {
                report: Report::Source(report),
                ..
            })) => Err(Unsent::Full(report)),
            Err(TrySendError::Full(_) | TrySendError::Disconnected(_)) => Err(Unsent::Stopped),
        }
    }

    /// The worker's heartbeat, for a source thread that checks it without a
    /// reporter at hand.
    #[cfg_attr(
        not(windows),
        expect(
            dead_code,
            reason = "only the Windows hooks check the heartbeat themselves"
        )
    )]
    pub(crate) fn heartbeat(&self) -> Heartbeat {
        self.heartbeat.clone()
    }

    /// Whether the worker has stopped responding: it is alive, or its inbox
    /// would be closed, but it has not taken a message or woken for its
    /// watchdog within [`crate::input_capture::WORKER_TIMEOUT`].
    #[must_use]
    pub fn worker_stale(&self) -> bool {
        self.heartbeat.stale(Instant::now())
    }

    /// Sends a host-session report. Answers false once the worker has stopped.
    pub fn host(&self, report: HostReport) -> bool {
        self.inbox.send(self.message(Report::Host(report))).is_ok()
    }
}

/// Why [`Reporter::try_source`] did not send a report.
#[derive(Debug)]
#[cfg_attr(
    not(target_os = "linux"),
    expect(dead_code, reason = "only the evdev source sends without waiting")
)]
pub(crate) enum Unsent {
    /// The inbox is full; the report is handed back.
    Full(SourceReport),
    /// The worker has stopped.
    Stopped,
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
