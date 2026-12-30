//! Decides when capture opens and closes its source, grabs, releases, and
//! delivers, as a pure function of what the source, the host session, the
//! frame thread, and the clock report.
//!
//! The worker thread runs it and carries out its effects; nothing here touches a
//! device. Every release path in `docs/development/native/host-desktop.md#activation-and-release`
//! is a transition here, so the tests drive them without a device.

use std::time::{Duration, Instant};

use crate::input_capture::{
    event::{CapturedEvent, Held, HeldInputs, KeyAction},
    source::{Grab, Purpose, SourceError, SourceReport},
    state::{
        Activation, CaptureChange, CaptureSettings, CaptureState, Delivery, EndReason,
        HostCondition, HostReport, Locks, Presence, Refusal, Refused, SourceKind, Waiting,
    },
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
    /// What [`Effect::Open`] answered.
    Opened(Result<(SourceInfo, HostCondition), Refused>),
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
    Configure(CaptureSettings),
}

/// Something the worker does on the controller's behalf, in order.
#[derive(Clone, Debug, PartialEq)]
pub(crate) enum Effect {
    /// Open the source and feed the answer back as [`Input::Opened`].
    Open(Purpose),
    /// Close the source, which returns its devices and stops its threads.
    Close,
    /// Call [`crate::input_capture::CaptureSource::grab`] and feed the answer back as [`Input::Grabbed`].
    Grab,
    /// Call [`crate::input_capture::InjectionHold::release`], before the
    /// devices go back.
    ReleaseInjection,
    /// Call [`crate::input_capture::CaptureSource::release`].
    Release,
    /// Inhibit, or stop inhibiting, the host's idle handling.
    Inhibit(bool),
    Deliver(Delivery),
}

/// The open source, as the controller needs to know it.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct SourceInfo {
    pub kind: SourceKind,
    pub activation: Activation,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Source {
    Closed,
    /// The worker opens it. An answer that nothing waits for any more closes
    /// it again.
    Opening,
    Open(SourceInfo),
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Phase {
    Inactive,
    Opening,
    Held { since: Instant },
    Barrier,
    Active,
}

#[derive(Debug)]
pub(crate) struct Controller {
    settings: CaptureSettings,
    /// Whether the source was opened for these settings' `listen`, which is
    /// tried once: a source that fails opens again only for a start.
    listened: bool,
    /// What the frame thread was last told of [`Self::listening`], or `None`
    /// when it is to be told again.
    told_listening: Option<bool>,
    source: Source,
    phase: Phase,
    host: HostCondition,
    /// What the stream the host also receives shows held.
    observed: HeldInputs,
    /// What capture delivered a press for and not yet a release.
    captured: HeldInputs,
    /// What the source last found held when it would not grab, which the
    /// observed stream may never have shown, such as a key down since before
    /// the source opened.
    source_held: Vec<Held>,
    presence: Presence,
    last_frame: Instant,
}

impl Controller {
    pub(crate) fn new(now: Instant) -> Self {
        Self {
            settings: CaptureSettings::default(),
            listened: false,
            told_listening: Some(false),
            source: Source::Closed,
            phase: Phase::Inactive,
            host: HostCondition::default(),
            observed: HeldInputs::default(),
            captured: HeldInputs::default(),
            source_held: Vec::new(),
            presence: Presence::Unknown,
            last_frame: now,
        }
    }

    pub(crate) const fn state(&self) -> CaptureState {
        match self.phase {
            Phase::Inactive => CaptureState::Inactive,
            Phase::Opening | Phase::Held { .. } | Phase::Barrier => CaptureState::Pending,
            Phase::Active => CaptureState::Active,
        }
    }

    pub(crate) fn step(&mut self, input: Input, now: Instant) -> Vec<Effect> {
        let mut effects = Vec::new();
        match input {
            Input::Source(report) => self.source_report(report, now, &mut effects),
            Input::Host(report) => {
                if let HostReport::Condition(condition) = report {
                    self.host = condition;
                }
                if let Some(reason) = report.end() {
                    self.end(reason, None, &mut effects);
                }
            }
            Input::Opened(answer) => self.opened(answer, now, &mut effects),
            Input::Start => self.start(now, &mut effects),
            Input::Stop if self.phase == Phase::Inactive => self.unchanged(&mut effects),
            Input::Stop => self.end(EndReason::Request, None, &mut effects),
            Input::Frame(presence) => self.frame(presence, now, &mut effects),
            Input::Tick => self.tick(now, &mut effects),
            Input::Grabbed(outcome) => self.grabbed(outcome, &mut effects),
            Input::Overflow => self.end(EndReason::Stall, None, &mut effects),
            Input::Configure(settings) => {
                self.settings = settings;
                self.listened = false;
                // A new Lua state configures capture and knows nothing yet.
                self.told_listening = None;
                if self.phase == Phase::Inactive {
                    self.settle(false, &mut effects);
                }
            }
        }
        let listening = self.listening();
        if self.told_listening != Some(listening) {
            self.told_listening = Some(listening);
            effects.push(Effect::Deliver(Delivery::Listening(listening)));
        }
        effects
    }

    /// Whether the settings keep the open source open while capture is off,
    /// where it reads the keyboard for the chord. A source that a barrier
    /// activates reads no keys then, and its armed barrier would start capture
    /// whenever the pointer crossed it.
    const fn listening(&self) -> bool {
        self.settings.listen
            && matches!(
                self.source,
                Source::Open(SourceInfo {
                    activation: Activation::Request,
                    ..
                })
            )
    }

    fn frame(&mut self, presence: Presence, now: Instant, effects: &mut Vec<Effect>) {
        self.last_frame = now;
        let previous = std::mem::replace(&mut self.presence, presence);
        if hides(previous, presence) {
            self.end(EndReason::Hidden, None, effects);
        }
        if self.settings.listen && !std::mem::replace(&mut self.listened, true) {
            self.open(Purpose::Listen, effects);
        }
    }

    fn tick(&mut self, now: Instant, effects: &mut Vec<Effect>) {
        if now.saturating_duration_since(self.last_frame) >= STALL_TIMEOUT {
            self.end(EndReason::Stall, None, effects);
        } else if let Phase::Held { since } = self.phase
            && now.saturating_duration_since(since) >= PENDING_TIMEOUT
        {
            let held = self.held_description();
            self.end(EndReason::Held, Some(held), effects);
        }
    }

    fn source_report(&mut self, report: SourceReport, now: Instant, effects: &mut Vec<Effect>) {
        match report {
            SourceReport::Observed(event) => self.observed_event(event, now, effects),
            SourceReport::Captured(event) => self.captured_event(event, effects),
            SourceReport::Activated => self.activated(effects),
            SourceReport::Ended { reason, detail } => {
                // A source that failed starts nothing any more, so a start
                // that waits for it ends too, and the next one opens another.
                let failed = reason == EndReason::Failed;
                if failed || self.phase == Phase::Active {
                    self.end(reason, detail, effects);
                    self.settle(failed, effects);
                }
            }
        }
    }

    /// Input the host also received. It moves only the observed held set and
    /// the chord, which a keyboard that stayed with the host also completes
    /// while capture is active.
    fn observed_event(&mut self, event: CapturedEvent, now: Instant, effects: &mut Vec<Effect>) {
        let chord = self.completes_chord(&event);
        self.observed.apply(&event);
        if chord {
            match self.phase {
                Phase::Inactive => self.start(now, effects),
                _ => self.end(EndReason::Chord, None, effects),
            }
        } else if event.is_release() {
            self.try_grab(effects);
        }
    }

    fn captured_event(&mut self, event: CapturedEvent, effects: &mut Vec<Effect>) {
        // A source can report input it read just before a release. The end of
        // capture already accounts for it in Lua, but the user let go of the
        // key, which the stream the host receives never shows, so a later
        // start would wait for that release forever.
        if self.phase != Phase::Active {
            if event.is_release() {
                self.observed.apply(&event);
                self.try_grab(effects);
            }
            return;
        }
        if self.completes_chord(&event) {
            // Lua sees neither the press nor a release of it, but a start
            // waits until the user lets go, unless the source closes, which
            // forgets what it showed held.
            self.observed.apply(&event);
            self.end(EndReason::Chord, None, effects);
        } else if self.captured.apply(&event) {
            // A release or repeat of something capture never delivered a
            // press for would reach Lua without its press, so it goes no
            // further.
            effects.push(Effect::Deliver(Delivery::Input(event)));
        }
    }

    fn completes_chord(&self, event: &CapturedEvent) -> bool {
        matches!(event, CapturedEvent::Key { key, action: KeyAction::Press }
            if self.settings.chord.completed_by(*key, [&self.observed, &self.captured]))
    }

    /// Starts capture, or answers why it does not. Every answer is a
    /// delivered change, because Lua waits for one.
    fn start(&mut self, now: Instant, effects: &mut Vec<Effect>) {
        if self.phase != Phase::Inactive {
            return self.unchanged(effects);
        }
        if let Some(reason) = self.refusal() {
            return self.refuse(reason.into(), effects);
        }
        match self.source {
            Source::Open(source) => self.begin(source, now, effects),
            Source::Opening | Source::Closed => {
                self.wait(Phase::Opening, Waiting::Opening, effects);
                self.open(Purpose::Start, effects);
            }
        }
    }

    /// Asks the worker for the source, unless it is open or on its way.
    fn open(&mut self, purpose: Purpose, effects: &mut Vec<Effect>) {
        if self.source == Source::Closed {
            self.source = Source::Opening;
            effects.push(Effect::Open(purpose));
        }
    }

    fn opened(
        &mut self,
        answer: Result<(SourceInfo, HostCondition), Refused>,
        now: Instant,
        effects: &mut Vec<Effect>,
    ) {
        let waited = self.phase == Phase::Opening;
        match answer {
            Ok((source, host)) => {
                self.source = Source::Open(source);
                self.host = host;
                match self.refusal() {
                    Some(reason) if waited => self.refuse(reason.into(), effects),
                    None if waited => self.begin(source, now, effects),
                    // The start gave up while the source opened, unless it
                    // opened to listen.
                    _ => self.settle(false, effects),
                }
            }
            Err(refused) => {
                self.source = Source::Closed;
                if waited {
                    self.refuse(refused, effects);
                }
            }
        }
    }

    /// Goes on with a start whose source is open.
    fn begin(&mut self, source: SourceInfo, now: Instant, effects: &mut Vec<Effect>) {
        self.source_held.clear();
        match source.activation {
            Activation::Request => {
                self.wait(Phase::Held { since: now }, Waiting::Held, effects);
                self.try_grab(effects);
            }
            Activation::Barrier => self.wait(Phase::Barrier, Waiting::Barrier, effects),
        }
    }

    fn wait(&mut self, phase: Phase, waiting: Waiting, effects: &mut Vec<Effect>) {
        self.phase = phase;
        deliver(CaptureChange::Pending(waiting), effects);
    }

    fn unchanged(&self, effects: &mut Vec<Effect>) {
        deliver(CaptureChange::Unchanged(self.state()), effects);
    }

    fn refuse(&mut self, refused: Refused, effects: &mut Vec<Effect>) {
        self.phase = Phase::Inactive;
        deliver(CaptureChange::Refused(refused), effects);
        self.settle(false, effects);
    }

    /// Grabs for a start that waits for held keys, once the observed stream
    /// shows none.
    fn try_grab(&self, effects: &mut Vec<Effect>) {
        if matches!(self.phase, Phase::Held { .. }) && self.observed.is_empty() {
            effects.push(Effect::Grab);
        }
    }

    fn grabbed(&mut self, outcome: Result<Grab, SourceError>, effects: &mut Vec<Effect>) {
        if !matches!(self.phase, Phase::Held { .. }) {
            // A stop arrived between the grab and its answer.
            if matches!(outcome, Ok(Grab::Grabbed(_))) {
                effects.push(Effect::Release);
            }
            return;
        }
        match outcome {
            Ok(Grab::Grabbed(locks)) => self.activate(locks, effects),
            // Something the observed stream never saw go down is held; the
            // next observed release retries.
            Ok(Grab::Held(held)) => self.source_held = held,
            Err(error) => self.end(EndReason::Failed, Some(error.reason()), effects),
        }
    }

    /// The portal activated capture at its barrier.
    fn activated(&mut self, effects: &mut Vec<Effect>) {
        if self.phase == Phase::Active {
            return;
        }
        if let Some(reason) = self.refusal() {
            effects.push(Effect::Release);
            return self.refuse(reason.into(), effects);
        }
        // The portal does not tell which lock keys are on.
        self.activate(Locks::default(), effects);
    }

    fn activate(&mut self, locks: Locks, effects: &mut Vec<Effect>) {
        let Source::Open(source) = self.source else {
            return;
        };
        self.phase = Phase::Active;
        self.captured.clear();
        effects.push(Effect::Inhibit(true));
        deliver(
            CaptureChange::Started {
                source: source.kind,
                locks,
            },
            effects,
        );
    }

    /// Ends a waiting start or active capture: injection lets go of the host's
    /// keys first, then the devices go back, then the change goes out, and then
    /// the source closes.
    ///
    /// Nothing delivers a release of what the user still holds, because a
    /// release acts: it taps a modifier, or activates a pressed button. The
    /// change alone tells Lua to let go.
    fn end(&mut self, reason: EndReason, detail: Option<String>, effects: &mut Vec<Effect>) {
        match std::mem::replace(&mut self.phase, Phase::Inactive) {
            Phase::Inactive => return,
            Phase::Opening | Phase::Held { .. } | Phase::Barrier => {}
            Phase::Active => {
                effects.push(Effect::ReleaseInjection);
                effects.push(Effect::Release);
                // The user still holds what capture took, and the host sees
                // only its release, so a later start waits for it beside what
                // a device that stayed with the host shows held.
                self.observed.merge(std::mem::take(&mut self.captured));
                effects.push(Effect::Inhibit(false));
            }
        }
        deliver(CaptureChange::Ended { reason, detail }, effects);
        self.settle(reason == EndReason::Failed, effects);
    }

    /// Closes the source once capture is off, unless it listens. A source that
    /// failed closes either way, so the next start opens a fresh one.
    fn settle(&mut self, failed: bool, effects: &mut Vec<Effect>) {
        if matches!(self.source, Source::Open(_)) && (failed || !self.listening()) {
            self.source = Source::Closed;
            self.host = HostCondition::default();
            self.observed.clear();
            effects.push(Effect::Close);
        }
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

    /// Why a start is refused now, if it is. The desktop simulator has no XR
    /// session, so its presence refuses nothing.
    const fn refusal(&self) -> Option<Refusal> {
        match self.presence {
            Presence::Unknown | Presence::Hidden => Some(Refusal::Hidden),
            Presence::Simulator | Presence::Visible => self.host.refusal(),
        }
    }
}

fn deliver(change: CaptureChange, effects: &mut Vec<Effect>) {
    effects.push(Effect::Deliver(Delivery::Changed(change)));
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
