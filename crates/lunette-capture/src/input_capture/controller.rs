//! Decides when capture grabs, releases, and delivers, as a pure function of
//! what the source, the host session, the frame thread, and the clock report.
//!
//! The worker thread runs it and carries out its effects; nothing here touches a
//! device. Every release path in `docs/development/native/host-desktop.md#activation-and-release`
//! is a transition here, so the tests drive them without a device.

use std::time::{Duration, Instant};

use crate::input_capture::{
    event::{CapturedEvent, Held, HeldInputs, TimedEvent},
    source::{Grab, SourceError, SourceReport},
    state::{
        Activation, CaptureChange, CaptureState, Delivery, EndReason, HostReport, Presence,
        Refusal, SourceKind, Toggle,
    },
    tap::{Tap, TapRecogniser},
};

/// How long the Lua frame may go without reporting before capture releases.
///
/// Long enough for a source reload of a large configuration, and short enough
/// that a stalled frame does not hold the user's input for long.
pub const STALL_TIMEOUT: Duration = Duration::from_secs(2);

/// How long a start waits for every key and button to be released before it
/// gives up and names what stayed held.
///
/// Long enough for a user to finish a chord or a drag, and short enough that a
/// key the device reports stuck down does not leave the start waiting unseen.
pub const PENDING_TIMEOUT: Duration = Duration::from_secs(10);

/// Something the controller reacts to.
#[derive(Clone, Debug)]
pub(crate) enum Input {
    Source(SourceReport),
    Host(HostReport),
    /// A request from Lua to start.
    Start,
    /// A request from Lua to stop.
    Stop,
    /// The frame thread ran a frame, with the XR session's presence.
    Frame(Presence),
    /// The worker's periodic wake, for the stall watchdog.
    Tick,
    /// What [`Effect::Grab`] answered.
    Grabbed(Result<Grab, SourceError>),
    /// The frame thread's queue is full, so it stopped reading input.
    Overflow,
    SetToggle(Option<Toggle>),
}

/// Something the worker does on the controller's behalf, in order.
#[derive(Clone, Debug, PartialEq)]
pub(crate) enum Effect {
    /// Call [`crate::input_capture::CaptureSource::grab`] and feed the answer back as [`Input::Grabbed`].
    Grab,
    /// Call [`crate::input_capture::CaptureSource::release`].
    Release,
    /// Inhibit, or stop inhibiting, the host's idle handling.
    Inhibit(bool),
    Deliver(Delivery),
}

/// Which source the controller drives, if any.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct SourceInfo {
    pub kind: SourceKind,
    pub activation: Activation,
}

#[derive(Debug)]
pub(crate) struct Controller {
    source: Option<SourceInfo>,
    state: CaptureState,
    toggle: Option<TapRecogniser>,
    /// What the stream the host also receives shows held.
    observed: HeldInputs,
    /// What capture delivered a press for and not yet a release.
    captured: HeldInputs,
    /// The captured toggle press that may still become a tap, which neither
    /// Lua nor, through mirror passthrough, the host has seen.
    withheld: Option<CapturedEvent>,
    /// When the pending start began.
    pending_since: Instant,
    /// What the source last found held when it would not grab, which the
    /// observed stream may never have shown, such as a key down since before
    /// lunette started.
    source_held: Vec<Held>,
    presence: Presence,
    last_frame: Instant,
    stall: Duration,
}

impl Controller {
    pub(crate) fn new(source: Option<SourceInfo>, toggle: Option<Toggle>, now: Instant) -> Self {
        Self {
            source,
            state: CaptureState::Inactive,
            toggle: toggle.map(TapRecogniser::new),
            observed: HeldInputs::default(),
            captured: HeldInputs::default(),
            withheld: None,
            pending_since: now,
            source_held: Vec::new(),
            presence: Presence::Unknown,
            last_frame: now,
            stall: STALL_TIMEOUT,
        }
    }

    #[cfg(test)]
    pub(crate) const fn state(&self) -> CaptureState {
        self.state
    }

    pub(crate) fn step(&mut self, input: Input, now: Instant) -> Vec<Effect> {
        let mut effects = Vec::new();
        match input {
            Input::Source(report) => self.source_report(report, now, &mut effects),
            Input::Host(report) => self.end(report.reason(), None, &mut effects),
            Input::Start => self.start(now, &mut effects),
            Input::Stop => self.stop(&mut effects),
            Input::Frame(presence) => {
                self.last_frame = now;
                let previous = std::mem::replace(&mut self.presence, presence);
                if hides(previous, presence) {
                    self.end(EndReason::Hidden, None, &mut effects);
                }
            }
            Input::Tick => {
                if now.saturating_duration_since(self.last_frame) >= self.stall {
                    self.end(EndReason::Stall, None, &mut effects);
                } else if self.state == CaptureState::Pending
                    && now.saturating_duration_since(self.pending_since) >= PENDING_TIMEOUT
                {
                    let held = self.held_description();
                    self.end(EndReason::Held, Some(held), &mut effects);
                }
            }
            Input::Grabbed(outcome) => self.grabbed(outcome, &mut effects),
            Input::Overflow => self.end(EndReason::Stall, None, &mut effects),
            Input::SetToggle(toggle) => {
                // A press withheld for the old toggle is no tap of the new one.
                if let Some(press) = self.withheld.take() {
                    self.deliver(press, &mut effects);
                }
                self.toggle = toggle.map(TapRecogniser::new);
            }
        }
        effects
    }

    fn source_report(&mut self, report: SourceReport, now: Instant, effects: &mut Vec<Effect>) {
        match report {
            SourceReport::Observed(event) => self.observed_event(event, now, effects),
            SourceReport::Captured(event) => self.captured_event(event, effects),
            SourceReport::Activated => self.activated(effects),
            SourceReport::Ended { reason, detail } => {
                if self.state == CaptureState::Active {
                    self.end(reason, detail, effects);
                }
            }
        }
    }

    /// Input the host also received. It moves only the observed held set and
    /// the toggle; while capture is active, the captured stream carries the toggle.
    fn observed_event(&mut self, timed: TimedEvent, now: Instant, effects: &mut Vec<Effect>) {
        let event = timed.event;
        let tapped = self.state != CaptureState::Active
            && self.tap(&timed, Stream::Observed) == Some(Tap::Complete);
        self.observed.apply(&event);
        if tapped {
            self.toggled(now, effects);
        } else if self.state == CaptureState::Pending && event.is_release() {
            self.try_grab(effects);
        }
    }

    fn captured_event(&mut self, timed: TimedEvent, effects: &mut Vec<Effect>) {
        let event = timed.event;
        // A source can report input it read just before a release. The
        // releases capture synthesised already account for it in Lua, but the
        // user let go of the key, which the stream the host receives never
        // shows, so a later start would wait for that release forever.
        if self.state != CaptureState::Active {
            if event.is_release() {
                self.observed.apply(&event);
                if self.state == CaptureState::Pending {
                    self.try_grab(effects);
                }
            }
            return;
        }
        match self.tap(&timed, Stream::Captured) {
            None | Some(Tap::Pass) => self.deliver(event, effects),
            Some(Tap::Withhold) => {
                // A repeat leaves the press withheld; it goes no further.
                self.withheld.get_or_insert(event);
            }
            Some(Tap::Cancel) => {
                if let Some(press) = self.withheld.take() {
                    self.deliver(press, effects);
                }
                self.deliver(event, effects);
            }
            Some(Tap::Complete) => {
                // Neither the press nor its release reaches Lua.
                self.withheld = None;
                self.end(EndReason::Toggle, None, effects);
            }
        }
    }

    /// Delivers a captured event to Lua. A release or repeat of something
    /// capture never delivered a press for would reach Lua without its press,
    /// so it goes no further.
    fn deliver(&mut self, event: CapturedEvent, effects: &mut Vec<Effect>) {
        if self.captured.apply(&event) {
            effects.push(Effect::Deliver(Delivery::Input(event)));
        }
    }

    fn tap(&mut self, timed: &TimedEvent, stream: Stream) -> Option<Tap> {
        let held = match stream {
            Stream::Observed => &self.observed,
            Stream::Captured => &self.captured,
        };
        self.toggle
            .as_mut()
            .map(|toggle| toggle.observe(&timed.event, held, timed.at))
    }

    fn toggled(&mut self, now: Instant, effects: &mut Vec<Effect>) {
        match self.state {
            CaptureState::Inactive => self.start(now, effects),
            CaptureState::Pending | CaptureState::Active => {
                self.end(EndReason::Toggle, None, effects);
            }
        }
    }

    /// Starts capture, or answers why it does not. Every answer is a
    /// delivered change, because Lua waits for one.
    fn start(&mut self, now: Instant, effects: &mut Vec<Effect>) {
        if self.state != CaptureState::Inactive {
            return self.unchanged(effects);
        }
        let Some(source) = self.source else {
            return refuse(Refusal::Unavailable, effects);
        };
        if source.activation == Activation::Barrier {
            return refuse(Refusal::Barrier, effects);
        }
        if self.refuses_presence() {
            return refuse(Refusal::Hidden, effects);
        }
        self.state = CaptureState::Pending;
        self.pending_since = now;
        self.source_held.clear();
        effects.push(Effect::Deliver(Delivery::Changed(CaptureChange::Pending {
            source: source.kind,
        })));
        self.try_grab(effects);
    }

    /// Ends capture on a request, or answers that it is not running.
    fn stop(&mut self, effects: &mut Vec<Effect>) {
        if self.state == CaptureState::Inactive {
            return self.unchanged(effects);
        }
        self.end(EndReason::Request, None, effects);
    }

    fn unchanged(&self, effects: &mut Vec<Effect>) {
        effects.push(Effect::Deliver(Delivery::Changed(
            CaptureChange::Unchanged {
                state: self.state,
                source: self.source.map(|source| source.kind),
            },
        )));
    }

    fn try_grab(&self, effects: &mut Vec<Effect>) {
        if self.observed.is_empty() {
            effects.push(Effect::Grab);
        }
    }

    fn grabbed(&mut self, outcome: Result<Grab, SourceError>, effects: &mut Vec<Effect>) {
        if self.state != CaptureState::Pending {
            // A stop arrived between the grab and its answer.
            if matches!(outcome, Ok(Grab::Grabbed)) {
                effects.push(Effect::Release);
            }
            return;
        }
        match outcome {
            Ok(Grab::Grabbed) => self.activate(effects),
            // Something the observed stream never saw go down is held; the
            // next observed release retries.
            Ok(Grab::Held(held)) => self.source_held = held,
            Err(error) => self.end(EndReason::Failed, Some(error.reason()), effects),
        }
    }

    /// The portal activated capture at its barrier.
    fn activated(&mut self, effects: &mut Vec<Effect>) {
        if self.state == CaptureState::Active {
            return;
        }
        if self.refuses_presence() {
            effects.push(Effect::Release);
            return refuse(Refusal::Hidden, effects);
        }
        self.activate(effects);
    }

    fn activate(&mut self, effects: &mut Vec<Effect>) {
        let Some(source) = self.source else {
            return;
        };
        self.state = CaptureState::Active;
        self.captured.clear();
        self.withheld = None;
        if let Some(toggle) = &mut self.toggle {
            toggle.reset();
        }
        effects.push(Effect::Inhibit(true));
        effects.push(Effect::Deliver(Delivery::Changed(CaptureChange::Started {
            source: source.kind,
        })));
    }

    /// Ends a pending or active capture: the devices go back first, then the
    /// releases of everything capture delivered as held, then the change.
    fn end(&mut self, reason: EndReason, detail: Option<String>, effects: &mut Vec<Effect>) {
        let Some(source) = self.source else {
            return;
        };
        let was = std::mem::replace(&mut self.state, CaptureState::Inactive);
        match was {
            CaptureState::Inactive => return,
            CaptureState::Pending => {}
            CaptureState::Active => {
                effects.push(Effect::Release);
                effects.extend(
                    self.captured
                        .releases()
                        .into_iter()
                        .map(|event| Effect::Deliver(Delivery::Input(event))),
                );
                // The user still holds what capture took, and the host sees
                // only its release, so a later start waits for it beside what
                // a device that stayed with the host shows held. That includes
                // a withheld toggle press, which Lua never saw.
                self.observed.merge(std::mem::take(&mut self.captured));
                if let Some(press) = self.withheld.take() {
                    self.observed.apply(&press);
                }
                effects.push(Effect::Inhibit(false));
            }
        }
        if let Some(toggle) = &mut self.toggle {
            toggle.reset();
        }
        effects.push(Effect::Deliver(Delivery::Changed(CaptureChange::Ended {
            source: source.kind,
            reason,
            detail,
        })));
    }

    /// Names what a pending start waits for: what the observed stream shows
    /// held, and what the source last found held.
    fn held_description(&self) -> String {
        let mut held = self.observed.clone();
        held.extend(self.source_held.iter().copied());
        let names: Vec<String> = held.iter().map(|held| held.to_string()).collect();
        if names.is_empty() {
            return "a key or button that lunette cannot name stayed held".to_owned();
        }
        format!(
            "{} stayed held for {} s",
            names.join(", "),
            PENDING_TIMEOUT.as_secs()
        )
    }

    /// Whether the XR session's presence refuses a start. The desktop
    /// simulator has no XR session, so nothing there refuses.
    const fn refuses_presence(&self) -> bool {
        matches!(self.presence, Presence::Unknown | Presence::Hidden)
    }
}

#[derive(Clone, Copy)]
enum Stream {
    Observed,
    Captured,
}

fn refuse(reason: Refusal, effects: &mut Vec<Effect>) {
    effects.push(Effect::Deliver(Delivery::Changed(CaptureChange::Refused {
        reason,
    })));
}

/// Whether a presence change means the XR session stopped being visible. A
/// session that ends leaves no session, which is not the simulator it started as.
const fn hides(previous: Presence, next: Presence) -> bool {
    match next {
        Presence::Hidden => true,
        Presence::Simulator => matches!(previous, Presence::Visible | Presence::Hidden),
        Presence::Unknown | Presence::Visible => false,
    }
}

#[cfg(test)]
mod tests;
