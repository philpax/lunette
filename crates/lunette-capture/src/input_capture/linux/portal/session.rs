//! The portal session's flow: the steps that arm the barrier, the signals that
//! activate and end capture, and the gate that holds captured input until the
//! worker knows capture is active.
//!
//! The compositor sends the first captured events over EIS directly, while the
//! `Activated` signal travels through the portal frontend, so the events
//! usually arrive first. The session holds what a device sends while it
//! emulates, and reports it after `Activated`, so the worker sees the
//! activation before its input. What a device sent after a release and before
//! it stopped emulating is discarded.
//!
//! A release is not done until the compositor shows it: the devices stop
//! emulating, or capture deactivates. A release call that fails, or input that
//! still arrives well after a release succeeded, shows that the compositor
//! still captures, so the session asks again, then disables and enables
//! capture, and closes the session as the last resort, so the host never
//! keeps input that lunette no longer reads.
//!
//! A worker that stops responding cannot hold the user's input either. The
//! thread watches the worker's heartbeat, including while it waits for room in
//! a full inbox, and releases an active capture once the heartbeat is stale.
//! The end of capture, which the worker cannot take while it hangs, stays owed
//! until the worker responds again.

use std::{
    collections::{BTreeSet, VecDeque},
    sync::atomic::{AtomicBool, Ordering},
    thread,
    time::{Duration, Instant},
};

use tracing::{debug, error, info, warn};

use crate::input_capture::{
    event::TimedEvent,
    linux::{
        clock::ClockReference,
        portal::{
            bus::{BusError, Capabilities, PortalBus, PortalSignal, SessionHandle},
            error::{PortalUnavailable, UnavailableKind},
            input::{EiInput, EiStream, translate},
            zones::{Placement, place},
        },
    },
    source::{Reporter, SourceReport, Unsent},
    state::EndReason,
};

/// The capabilities the source asks for. Without the keyboard, the native
/// toggle, which is the emergency release, could not be captured.
const CAPABILITIES: Capabilities = Capabilities::KEYBOARD.union(Capabilities::POINTER);

/// The bound on each portal response while the source opens. `CreateSession`
/// usually shows a permission dialog, and the user may take a while to answer.
pub(crate) const OPEN_TIMEOUT: Duration = Duration::from_secs(60);

/// The bound on each portal response once the source is open. Re-arming the
/// barrier shows no dialog, and the thread reads no captured input meanwhile.
pub(crate) const RUNTIME_TIMEOUT: Duration = Duration::from_secs(5);

/// How many events the session holds before `Activated` arrives. A thousand
/// motion events at a 1000 Hz mouse is a second, far longer than the portal
/// takes to relay the signal.
const PENDING_CAPACITY: usize = 1024;

/// How long after a successful release step input may still arrive without
/// showing that the compositor still captures. Input the compositor sent
/// before it let go arrives within milliseconds; input past this is sent after.
const RELEASE_GRACE: Duration = Duration::from_millis(500);

/// How long the thread waits for room in a full inbox before it checks the
/// worker's heartbeat again.
const SEND_RETRY: Duration = Duration::from_millis(5);

/// What the session says when it takes capture back from a worker that stopped
/// responding.
const TOOK_BACK: &str =
    "the capture worker stopped responding, so the portal source released capture";

/// Where the session sends its reports.
pub(crate) trait Report {
    /// Sends a report. While the inbox is full it waits for room only as long
    /// as the worker responds, and hands the report back as [`Unsent::Full`]
    /// once the worker is stale, so the thread never waits on a hung worker
    /// while the compositor holds the user's input. [`Unsent::Stopped`] means
    /// the worker is gone.
    fn report(&mut self, report: SourceReport) -> Result<(), Unsent>;

    /// Whether the worker has stopped responding.
    fn worker_stale(&self) -> bool;
}

impl Report for Reporter {
    fn report(&mut self, mut report: SourceReport) -> Result<(), Unsent> {
        loop {
            match self.try_source(report) {
                Ok(()) => return Ok(()),
                Err(Unsent::Full(unsent)) if !Reporter::worker_stale(self) => {
                    report = unsent;
                    thread::sleep(SEND_RETRY);
                }
                Err(unsent) => return Err(unsent),
            }
        }
    }

    fn worker_stale(&self) -> bool {
        Reporter::worker_stale(self)
    }
}

/// Whether the portal thread keeps running.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Flow {
    Continue,
    Stop,
}

/// What the worker thread asks of the portal thread.
#[derive(Debug, Default)]
pub(crate) struct Control {
    release: AtomicBool,
    stop: AtomicBool,
}

impl Control {
    pub(crate) fn request_release(&self) {
        self.release.store(true, Ordering::Release);
    }

    pub(crate) fn request_stop(&self) {
        self.stop.store(true, Ordering::Release);
    }

    pub(crate) fn take_release(&self) -> bool {
        self.release.swap(false, Ordering::AcqRel)
    }

    pub(crate) fn stopping(&self) -> bool {
        self.stop.load(Ordering::Acquire)
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Capture {
    Idle,
    Active {
        activation_id: Option<u32>,
    },
    /// The worker released capture, and the compositor has yet to show that
    /// it let go. `since` is when the last step succeeded.
    Releasing {
        activation_id: Option<u32>,
        step: Step,
        since: Instant,
    },
}

/// How firmly the session has asked the compositor to let go.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Step {
    Release,
    ReleaseAgain,
    /// Disable capture, which ends any activation, and enable it again.
    Disable,
    /// Close the session, which ends capture for good.
    Close,
}

impl Step {
    const fn next(self) -> Self {
        match self {
            Self::Release => Self::ReleaseAgain,
            Self::ReleaseAgain => Self::Disable,
            Self::Disable | Self::Close => Self::Close,
        }
    }
}

/// What the end of capture reports when the session had to close.
const KEPT_CAPTURING: &str = "the host compositor kept capturing after lunette released it, so the portal source closed its session";

/// An open portal session. Dropping it disables and closes the session.
pub(crate) struct Session<B: PortalBus> {
    bus: B,
    handle: SessionHandle,
    zone_set: u32,
    /// The armed barrier and its zone, or `None` while no barrier is armed.
    placement: Option<Placement>,
    capture: Capture,
    /// The EI devices that are emulating.
    emulating: BTreeSet<u64>,
    /// Input that arrived before the worker was told about the activation.
    pending: VecDeque<TimedEvent>,
    /// The end of capture that a stale worker could not take, which the
    /// session sends once the worker responds.
    owed: Option<SourceReport>,
    /// False once the portal closed the session.
    open: bool,
}

impl<B: PortalBus> Session<B> {
    /// Creates the session, arms the barrier, and connects to EIS, without
    /// enabling capture yet.
    pub(crate) fn establish(mut bus: B) -> Result<(Self, B::Eis), PortalUnavailable> {
        let version = bus.version()?;
        debug!(
            version,
            "input capture: the desktop portal implements InputCapture"
        );
        let created = bus.create_session(CAPABILITIES, OPEN_TIMEOUT)?;
        let mut session = Self {
            bus,
            handle: created.session,
            zone_set: 0,
            placement: None,
            capture: Capture::Idle,
            emulating: BTreeSet::new(),
            pending: VecDeque::new(),
            owed: None,
            open: true,
        };
        for (capability, name) in [
            (Capabilities::POINTER, "pointer"),
            (Capabilities::KEYBOARD, "keyboard"),
        ] {
            if !created.capabilities.contains(capability) {
                return Err(PortalUnavailable::new(UnavailableKind::Capability(name)));
            }
        }
        let zones = session.bus.get_zones(&session.handle, OPEN_TIMEOUT)?;
        let placement =
            place(&zones.zones).ok_or(PortalUnavailable::new(UnavailableKind::NoZones))?;
        let refused = session.bus.set_pointer_barriers(
            &session.handle,
            &[placement.barrier],
            zones.zone_set,
            OPEN_TIMEOUT,
        )?;
        if refused.contains(&placement.barrier.id) {
            return Err(PortalUnavailable::new(UnavailableKind::BarrierRejected));
        }
        session.zone_set = zones.zone_set;
        session.placement = Some(placement);
        let eis = session.bus.connect_to_eis(&session.handle)?;
        Ok((session, eis))
    }

    /// Enables capture, so the compositor activates it at the barrier.
    pub(crate) fn enable(&mut self) -> Result<(), PortalUnavailable> {
        self.bus.enable(&self.handle)?;
        Ok(())
    }

    pub(crate) const fn bus(&self) -> &B {
        &self.bus
    }

    pub(crate) const fn placement(&self) -> Option<Placement> {
        self.placement
    }

    pub(crate) fn signal(&mut self, signal: PortalSignal, out: &mut impl Report) -> Flow {
        if *signal.session() != self.handle {
            return Flow::Continue;
        }
        match signal {
            PortalSignal::Activated { activation_id, .. } => self.activated(activation_id, out),
            PortalSignal::Deactivated { activation_id, .. } => self.deactivated(activation_id, out),
            PortalSignal::Disabled { .. } => self.disabled(out),
            PortalSignal::ZonesChanged { zone_set, .. } => self.zones_changed(zone_set, out),
            PortalSignal::Closed { .. } => {
                self.open = false;
                warn!(
                    "input capture: the desktop portal closed the session, so the portal source stops"
                );
                self.end(
                    EndReason::Failed,
                    Some("the desktop portal closed the input capture session".to_owned()),
                    out,
                );
                Flow::Stop
            }
        }
    }

    /// Handles what the EIS connection reported, stamping input by `clock`.
    pub(crate) fn ei(
        &mut self,
        input: EiInput,
        clock: &ClockReference,
        out: &mut impl Report,
    ) -> Flow {
        match input {
            EiInput::StartEmulating { device } => {
                self.emulating.insert(device);
            }
            EiInput::StopEmulating { device } | EiInput::DeviceRemoved { device } => {
                self.emulating.remove(&device);
                if self.emulating.is_empty() {
                    match self.capture {
                        Capture::Idle => self.pending.clear(),
                        // The compositor let go.
                        Capture::Releasing { .. } => self.capture = Capture::Idle,
                        Capture::Active { .. } => {}
                    }
                }
            }
            EiInput::Input { raw, time } => {
                let Some(event) = translate(raw) else {
                    return Flow::Continue;
                };
                let event = TimedEvent::new(event, clock.instant_of(time));
                match self.capture {
                    Capture::Active { .. } => match out.report(SourceReport::Captured(event)) {
                        Ok(()) => {}
                        Err(Unsent::Stopped) => return Flow::Stop,
                        // The pump takes capture back from the stale worker.
                        Err(Unsent::Full(_)) => {}
                    },
                    // Nothing reads it, and it must not reach the next
                    // activation.
                    Capture::Releasing {
                        activation_id,
                        step,
                        since,
                    } => {
                        if clock.instant().saturating_duration_since(since) >= RELEASE_GRACE {
                            warn!(
                                "input capture: the host compositor still sends input after lunette released capture, so lunette asks more firmly"
                            );
                            return self.let_go(activation_id, step.next(), clock.instant(), out);
                        }
                    }
                    Capture::Idle if !self.emulating.is_empty() => {
                        if self.pending.len() >= PENDING_CAPACITY {
                            // Releases whose presses go with the rest reach the
                            // worker alone, and it drops them.
                            debug!("input capture: discarding input that preceded an activation");
                            self.pending.clear();
                        }
                        self.pending.push_back(event);
                    }
                    Capture::Idle => {}
                }
            }
            EiInput::Disconnected { detail } => {
                warn!(
                    detail,
                    "input capture: the EIS connection ended, so the portal source stops"
                );
                self.end(
                    EndReason::Failed,
                    Some(format!("the compositor's EIS connection ended: {detail}")),
                    out,
                );
                return Flow::Stop;
            }
        }
        Flow::Continue
    }

    /// Releases the active capture, with the cursor at the centre of the zone
    /// that carries the barrier. Does nothing while capture is idle or
    /// already releasing.
    pub(crate) fn release(&mut self, now: Instant, out: &mut impl Report) -> Flow {
        let Capture::Active { activation_id } = self.capture else {
            return Flow::Continue;
        };
        self.pending.clear();
        self.let_go(activation_id, Step::Release, now, out)
    }

    /// Takes an active capture back from a worker that stopped responding: asks
    /// the compositor to let go, and reports the end, or owes it while the
    /// worker cannot take it. Does nothing while capture is idle or releasing.
    pub(crate) fn take_back(&mut self, now: Instant, out: &mut impl Report) -> Flow {
        let Capture::Active { activation_id } = self.capture else {
            return Flow::Continue;
        };
        warn!("input capture: {TOOK_BACK}");
        self.pending.clear();
        // A session that had to close has already reported its end.
        if self.let_go(activation_id, Step::Release, now, out) == Flow::Stop {
            return Flow::Stop;
        }
        self.report_ended(EndReason::Failed, Some(TOOK_BACK.to_owned()), out)
    }

    /// Sends the end of capture that an earlier stale worker could not take.
    /// While the worker is still stale and its inbox full, it stays owed.
    pub(crate) fn deliver_owed(&mut self, out: &mut impl Report) -> Flow {
        let Some(report) = self.owed.take() else {
            return Flow::Continue;
        };
        match out.report(report) {
            Ok(()) => Flow::Continue,
            Err(Unsent::Stopped) => Flow::Stop,
            Err(Unsent::Full(report)) => {
                self.owed = Some(report);
                Flow::Continue
            }
        }
    }

    /// Asks the compositor to let go, starting at `step` and moving on to the
    /// next while a step fails.
    fn let_go(
        &mut self,
        activation_id: Option<u32>,
        mut step: Step,
        now: Instant,
        out: &mut impl Report,
    ) -> Flow {
        loop {
            let outcome = match step {
                Step::Release | Step::ReleaseAgain => {
                    let cursor = self.placement.map(|placement| placement.zone.centre());
                    self.bus.release(&self.handle, activation_id, cursor)
                }
                Step::Disable => self.bus.disable(&self.handle).map(|()| {
                    if let Err(error) = self.bus.enable(&self.handle) {
                        warn!("input capture: {error}; the barrier stays inactive");
                    }
                }),
                Step::Close => return self.close(out),
            };
            match outcome {
                Ok(()) => {
                    self.capture = Capture::Releasing {
                        activation_id,
                        step,
                        since: now,
                    };
                    return Flow::Continue;
                }
                Err(error) => {
                    warn!(
                        "input capture: {error}; the host compositor may keep the input, so lunette asks more firmly"
                    );
                    step = step.next();
                }
            }
        }
    }

    /// Closes the session because the compositor would not let go.
    fn close(&mut self, out: &mut impl Report) -> Flow {
        error!("input capture: {KEPT_CAPTURING}");
        if let Err(error) = self.bus.close(&self.handle) {
            warn!("input capture: {error}");
        }
        self.open = false;
        self.pending.clear();
        self.capture = Capture::Idle;
        // The worker already ended capture; this tells it why the source
        // stops, should it read the end.
        self.report_ended(EndReason::Failed, Some(KEPT_CAPTURING.to_owned()), out);
        Flow::Stop
    }

    /// Ends capture because the session bus failed.
    pub(crate) fn lost(&mut self, error: &BusError, out: &mut impl Report) -> Flow {
        warn!("input capture: {error}; the portal source stops");
        self.end(EndReason::Failed, Some(error.to_string()), out);
        Flow::Stop
    }

    fn activated(&mut self, activation_id: Option<u32>, out: &mut impl Report) -> Flow {
        if matches!(self.capture, Capture::Releasing { .. }) {
            // The previous activation's input is not this one's.
            self.pending.clear();
        }
        self.capture = Capture::Active { activation_id };
        match out.report(SourceReport::Activated) {
            Ok(()) => {}
            Err(Unsent::Stopped) => return Flow::Stop,
            // The pump takes capture back from the stale worker, which would
            // end it anyway.
            Err(Unsent::Full(_)) => return Flow::Continue,
        }
        while let Some(event) = self.pending.pop_front() {
            match out.report(SourceReport::Captured(event)) {
                Ok(()) => {}
                Err(Unsent::Stopped) => return Flow::Stop,
                Err(Unsent::Full(_)) => break,
            }
        }
        Flow::Continue
    }

    fn deactivated(&mut self, activation_id: Option<u32>, out: &mut impl Report) -> Flow {
        if let Capture::Active {
            activation_id: Some(current),
        } = self.capture
            && let Some(ended) = activation_id
            && ended != current
        {
            debug!(
                ended,
                current, "input capture: ignoring the end of an earlier activation"
            );
            return Flow::Continue;
        }
        self.end(EndReason::Deactivated, None, out)
    }

    fn disabled(&mut self, out: &mut impl Report) -> Flow {
        info!(
            "input capture: the host compositor disabled portal capture, so lunette enables it again"
        );
        let flow = self.end(EndReason::Deactivated, None, out);
        if let Err(error) = self.bus.enable(&self.handle) {
            warn!("input capture: {error}; the barrier stays inactive");
        }
        flow
    }

    fn zones_changed(&mut self, invalidated: Option<u32>, out: &mut impl Report) -> Flow {
        if let Some(invalidated) = invalidated
            && supersedes(self.zone_set, invalidated)
        {
            debug!(
                invalidated,
                current = self.zone_set,
                "input capture: ignoring a change to an earlier zone set"
            );
            return Flow::Continue;
        }
        // Setting barriers suspends the session, so an active capture ends
        // first and the host takes the input back.
        let flow = match self.capture {
            Capture::Idle => Flow::Continue,
            Capture::Releasing { .. } => {
                self.capture = Capture::Idle;
                Flow::Continue
            }
            Capture::Active { activation_id } => {
                self.capture = Capture::Idle;
                self.pending.clear();
                let cursor = self.placement.map(|placement| placement.zone.centre());
                if let Err(error) = self.bus.release(&self.handle, activation_id, cursor) {
                    warn!(
                        "input capture: {error}; setting the barriers again suspends capture anyway"
                    );
                }
                self.report_ended(
                    EndReason::Deactivated,
                    Some("the host's screens changed".to_owned()),
                    out,
                )
            }
        };
        self.arm();
        flow
    }

    /// Places the barrier on the current zones and enables capture again.
    fn arm(&mut self) {
        self.placement = None;
        let zones = match self.bus.get_zones(&self.handle, RUNTIME_TIMEOUT) {
            Ok(zones) => zones,
            Err(error) => {
                warn!("input capture: {error}; the barrier stays inactive");
                return;
            }
        };
        self.zone_set = zones.zone_set;
        let placement = place(&zones.zones);
        let barriers: Vec<_> = placement
            .iter()
            .map(|placement| placement.barrier)
            .collect();
        match self.bus.set_pointer_barriers(
            &self.handle,
            &barriers,
            zones.zone_set,
            RUNTIME_TIMEOUT,
        ) {
            Ok(refused) => match placement {
                Some(placement) if !refused.contains(&placement.barrier.id) => {
                    info!(
                        x = placement.barrier.x1,
                        top = placement.barrier.y1,
                        bottom = placement.barrier.y2,
                        "input capture: the portal barrier moved with the host's screens"
                    );
                    self.placement = Some(placement);
                }
                Some(_) => {
                    warn!("input capture: the portal refused the barrier on the changed screens")
                }
                None => warn!("input capture: the host's screens offer no zone for the barrier"),
            },
            Err(error) => warn!("input capture: {error}; the barrier stays inactive"),
        }
        if let Err(error) = self.bus.enable(&self.handle) {
            warn!("input capture: {error}; the barrier stays inactive");
        }
    }

    /// Ends an active capture and reports why. Held input goes with it. A
    /// release in progress ends quietly, because the worker ended capture
    /// itself.
    fn end(&mut self, reason: EndReason, detail: Option<String>, out: &mut impl Report) -> Flow {
        self.pending.clear();
        match std::mem::replace(&mut self.capture, Capture::Idle) {
            Capture::Idle | Capture::Releasing { .. } => Flow::Continue,
            Capture::Active { .. } => self.report_ended(reason, detail, out),
        }
    }

    fn report_ended(
        &mut self,
        reason: EndReason,
        detail: Option<String>,
        out: &mut impl Report,
    ) -> Flow {
        match out.report(SourceReport::Ended { reason, detail }) {
            Ok(()) => Flow::Continue,
            Err(Unsent::Stopped) => Flow::Stop,
            // Only the first end is owed: the worker ends capture once.
            Err(Unsent::Full(report)) => {
                self.owed.get_or_insert(report);
                Flow::Continue
            }
        }
    }
}

impl<B: PortalBus> Drop for Session<B> {
    fn drop(&mut self) {
        if !self.open {
            return;
        }
        if let Err(error) = self.bus.disable(&self.handle) {
            debug!("input capture: {error}");
        }
        if let Err(error) = self.bus.close(&self.handle) {
            debug!("input capture: {error}");
        }
    }
}

/// Handles everything that is ready without blocking: an end that a stale
/// worker could not take, a stale worker's capture, a release the worker asked
/// for, the portal's signals, and the captured input, until a pass finds
/// nothing. Signals come before input in each pass, so an activation that
/// arrived with its input is reported first.
///
/// The bus is dispatched last before returning, so no signal waits in its
/// buffer while the caller waits for the descriptors.
///
/// `clock` reads the clocks that stamp the input, once per read of the EIS
/// connection.
pub(crate) fn pump<B: PortalBus>(
    session: &mut Session<B>,
    ei: &mut impl EiStream,
    control: &Control,
    out: &mut impl Report,
    clock: impl Fn() -> ClockReference,
) -> Flow {
    loop {
        let mut progressed = false;
        if session.deliver_owed(out) == Flow::Stop {
            return Flow::Stop;
        }
        if out.worker_stale() && session.take_back(clock().instant(), out) == Flow::Stop {
            return Flow::Stop;
        }
        if control.take_release() {
            if session.release(clock().instant(), out) == Flow::Stop {
                return Flow::Stop;
            }
            progressed = true;
        }
        if control.stopping() {
            return Flow::Stop;
        }
        let signals = match session.bus.dispatch() {
            Ok(signals) => signals,
            Err(error) => return session.lost(&error, out),
        };
        for signal in signals {
            progressed = true;
            if session.signal(signal, out) == Flow::Stop {
                return Flow::Stop;
            }
        }
        let inputs = ei.read();
        let clock = clock();
        for input in inputs {
            progressed = true;
            if session.ei(input, &clock, out) == Flow::Stop {
                return Flow::Stop;
            }
        }
        if !progressed {
            return Flow::Continue;
        }
    }
}

/// Whether the zone set the session holds is newer than `other`, counting
/// across the wrap of the portal's 32-bit serial.
fn supersedes(current: u32, other: u32) -> bool {
    current != other && current.wrapping_sub(other) < 1 << 31
}

#[cfg(test)]
mod tests;
