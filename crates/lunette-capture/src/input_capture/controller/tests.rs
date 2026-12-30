use pretty_assertions::assert_eq;

use super::*;
use crate::input_capture::{
    chord::Chord,
    event::{ButtonCode, KeyCode},
    source::SourceErrorKind,
    state::Unavailable,
};

const EVDEV: SourceInfo = SourceInfo {
    kind: SourceKind::Evdev,
    activation: Activation::Request,
};

const PORTAL: SourceInfo = SourceInfo {
    kind: SourceKind::Portal,
    activation: Activation::Barrier,
};

const GRABBED: Grab = Grab::Grabbed(Locks {
    caps: false,
    num: false,
});

const LOCKED: HostCondition = HostCondition {
    locked: true,
    inactive: false,
};

const INACTIVE: HostCondition = HostCondition {
    locked: false,
    inactive: true,
};

struct Harness {
    controller: Controller,
    now: Instant,
}

impl Harness {
    /// A controller whose frame has reported a presence, with the default
    /// settings, so nothing is open.
    fn new(presence: Presence) -> Self {
        let now = Instant::now();
        let mut harness = Self {
            controller: Controller::new(now),
            now,
        };
        assert_eq!(harness.step(Input::Frame(presence)), []);
        harness
    }

    /// A controller that asked for a source to listen through, with capture
    /// off.
    fn asked_to_listen() -> Self {
        let mut harness = Self::new(Presence::Visible);
        harness.step(Input::Configure(CaptureSettings {
            listen: true,
            ..CaptureSettings::default()
        }));
        assert_eq!(
            harness.step(Input::Frame(Presence::Visible)),
            [Effect::Open(Purpose::Listen)]
        );
        harness
    }

    /// A controller that listens through evdev, with capture off.
    fn listening() -> Self {
        let mut harness = Self::asked_to_listen();
        assert_eq!(harness.open(EVDEV), [listening(true)]);
        harness
    }

    /// A start whose source has opened and waits for held keys.
    fn waiting() -> Self {
        let mut harness = Self::new(Presence::Visible);
        harness.step(Input::Start);
        harness.open(EVDEV);
        harness.step(Input::Grabbed(Ok(Grab::Held(Vec::new()))));
        harness
    }

    /// Capture active through a request and a successful grab.
    fn started() -> Self {
        let mut harness = Self::new(Presence::Visible);
        harness.start();
        harness
    }

    fn start(&mut self) {
        self.step(Input::Start);
        if self.controller.source == Source::Opening {
            self.open(EVDEV);
        }
        self.step(Input::Grabbed(Ok(GRABBED)));
        assert_eq!(self.controller.state(), CaptureState::Active);
    }

    fn step(&mut self, input: Input) -> Vec<Effect> {
        self.controller.step(input, self.now)
    }

    fn open(&mut self, source: SourceInfo) -> Vec<Effect> {
        self.step(Input::Opened(Ok((source, HostCondition::default()))))
    }

    /// Input the host also received.
    fn observed(&mut self, event: CapturedEvent) -> Vec<Effect> {
        self.step(Input::Source(SourceReport::Observed(event)))
    }

    fn captured(&mut self, event: CapturedEvent) -> Vec<Effect> {
        self.step(Input::Source(SourceReport::Captured(event)))
    }

    fn advance(&mut self, by: Duration) {
        self.now += by;
    }
}

fn changed(change: CaptureChange) -> Effect {
    Effect::Deliver(Delivery::Changed(change))
}

fn listening(on: bool) -> Effect {
    Effect::Deliver(Delivery::Listening(on))
}

fn pending(waiting: Waiting) -> Effect {
    changed(CaptureChange::Pending(waiting))
}

fn started(source: SourceKind) -> Effect {
    changed(CaptureChange::Started {
        source,
        locks: Locks::default(),
    })
}

fn ended(reason: EndReason) -> Effect {
    changed(CaptureChange::Ended {
        reason,
        detail: None,
    })
}

fn refused(reason: Refusal) -> Effect {
    changed(CaptureChange::Refused(reason.into()))
}

fn delivered(event: CapturedEvent) -> Effect {
    Effect::Deliver(Delivery::Input(event))
}

const fn key(key: KeyCode, action: KeyAction) -> CapturedEvent {
    CapturedEvent::Key { key, action }
}

const fn press(code: KeyCode) -> CapturedEvent {
    key(code, KeyAction::Press)
}

const fn release(code: KeyCode) -> CapturedEvent {
    key(code, KeyAction::Release)
}

const A: KeyCode = KeyCode::new(30);
const B: KeyCode = KeyCode::new(48);
const SUPER: KeyCode = KeyCode::LEFT_META;
const SHIFT: KeyCode = KeyCode::LEFT_SHIFT;
const ESCAPE: KeyCode = KeyCode::ESCAPE;
const MOTION: CapturedEvent = CapturedEvent::Motion { dx: 1.0, dy: 0.0 };

#[test]
fn nothing_opens_before_a_start_is_requested() {
    let mut harness = Harness::new(Presence::Visible);
    for _ in 0..10 {
        assert_eq!(harness.step(Input::Frame(Presence::Visible)), []);
        assert_eq!(harness.step(Input::Tick), []);
    }
}

#[test]
fn a_start_opens_the_source_grabs_and_closes_it_once_capture_ends() {
    let mut harness = Harness::new(Presence::Visible);

    assert_eq!(
        harness.step(Input::Start),
        [pending(Waiting::Opening), Effect::Open(Purpose::Start)]
    );
    assert_eq!(harness.open(EVDEV), [pending(Waiting::Held), Effect::Grab]);
    assert_eq!(
        harness.step(Input::Grabbed(Ok(GRABBED))),
        [Effect::Inhibit(true), started(SourceKind::Evdev)]
    );
    assert_eq!(
        harness.step(Input::Stop),
        [
            Effect::ReleaseInjection,
            Effect::Release,
            Effect::Inhibit(false),
            ended(EndReason::Request),
            Effect::Close,
        ]
    );
    // The next start opens a source of its own.
    assert_eq!(
        harness.step(Input::Start),
        [pending(Waiting::Opening), Effect::Open(Purpose::Start)]
    );
}

#[test]
fn a_start_reports_the_lock_keys_that_the_source_found_on() {
    let mut harness = Harness::waiting();
    let locks = Locks {
        caps: true,
        num: false,
    };

    assert_eq!(
        harness
            .step(Input::Grabbed(Ok(Grab::Grabbed(locks))))
            .last(),
        Some(&changed(CaptureChange::Started {
            source: SourceKind::Evdev,
            locks,
        }))
    );
}

#[test]
fn the_chord_releases_at_its_last_press_while_the_mouse_moves() {
    let mut harness = Harness::started();
    for event in [press(SUPER), press(SHIFT)] {
        assert_eq!(harness.captured(event), [delivered(event)]);
        assert_eq!(harness.captured(MOTION), [delivered(MOTION)]);
    }

    // Lua sees no press of the last key, and no release of the others.
    assert_eq!(
        harness.captured(press(ESCAPE)),
        [
            Effect::ReleaseInjection,
            Effect::Release,
            Effect::Inhibit(false),
            ended(EndReason::Chord),
            Effect::Close,
        ]
    );
}

#[test]
fn a_start_after_the_chord_closed_the_source_does_not_wait_for_the_chord_again() {
    let mut harness = Harness::started();
    for key in [SUPER, SHIFT, ESCAPE] {
        harness.captured(press(key));
    }

    // The source that saw the chord has closed, so it reports no release. The
    // next one checks what its devices show held.
    harness.step(Input::Start);
    assert_eq!(harness.open(EVDEV), [pending(Waiting::Held), Effect::Grab]);
}

#[test]
fn the_chord_releases_whatever_else_is_held_or_stuck() {
    let button = CapturedEvent::Button {
        button: ButtonCode::LEFT,
        pressed: true,
    };
    // A key stuck down, a held mouse button, and a chord key whose release
    // the device lost.
    for held in [press(A), button, press(ESCAPE), press(SHIFT)] {
        let mut harness = Harness::started();
        harness.captured(held);
        harness.captured(press(SUPER));
        harness.captured(press(SHIFT));
        harness.captured(press(ESCAPE));
        assert_eq!(
            harness.controller.state(),
            CaptureState::Inactive,
            "{held:?}"
        );
    }
}

#[test]
fn the_chord_releases_from_a_keyboard_that_stayed_with_the_host() {
    let mut harness = Harness::started();
    harness.observed(press(SUPER));
    harness.captured(press(SHIFT));

    let effects = harness.observed(press(ESCAPE));
    assert!(effects.contains(&Effect::Release), "{effects:?}");
    assert!(effects.contains(&ended(EndReason::Chord)), "{effects:?}");
}

#[test]
fn part_of_the_chord_and_its_repeats_release_nothing() {
    let mut harness = Harness::started();
    for event in [
        press(SHIFT),
        press(ESCAPE),
        release(SHIFT),
        press(SUPER),
        key(ESCAPE, KeyAction::Repeat),
    ] {
        assert_eq!(harness.captured(event), [delivered(event)], "{event:?}");
    }
    assert_eq!(harness.controller.state(), CaptureState::Active);
}

#[test]
fn a_configured_chord_replaces_the_default() {
    let mut harness = Harness::started();
    let chord = Chord::new([KeyCode::RIGHT_CTRL, A]).unwrap_or_default();
    harness.step(Input::Configure(CaptureSettings {
        chord,
        listen: false,
    }));

    for event in [press(SUPER), press(SHIFT), press(ESCAPE)] {
        assert_eq!(harness.captured(event), [delivered(event)]);
    }
    harness.captured(press(KeyCode::LEFT_CTRL));
    harness.captured(press(A));
    assert_eq!(harness.controller.state(), CaptureState::Inactive);
}

#[test]
fn a_start_while_the_host_is_locked_or_inactive_is_refused_for_as_long_as_it_holds() {
    for (condition, reason) in [(LOCKED, Refusal::Locked), (INACTIVE, Refusal::Inactive)] {
        let mut harness = Harness::listening();
        harness.step(Input::Host(HostReport::Condition(condition)));
        for _ in 0..2 {
            assert_eq!(harness.step(Input::Start), [refused(reason)]);
            harness.advance(Duration::from_secs(60));
            harness.step(Input::Frame(Presence::Visible));
        }

        harness.step(Input::Host(HostReport::Condition(HostCondition::default())));
        assert_eq!(
            harness.step(Input::Start),
            [pending(Waiting::Held), Effect::Grab]
        );
    }
}

#[test]
fn a_host_that_was_locked_before_the_source_opened_refuses_the_start() {
    for (condition, reason) in [(LOCKED, Refusal::Locked), (INACTIVE, Refusal::Inactive)] {
        let mut harness = Harness::new(Presence::Visible);
        harness.step(Input::Start);

        assert_eq!(
            harness.step(Input::Opened(Ok((EVDEV, condition)))),
            [refused(reason), Effect::Close]
        );
        assert_eq!(harness.controller.state(), CaptureState::Inactive);
    }
}

#[test]
fn the_chord_does_not_start_capture_on_a_locked_host() {
    let mut harness = Harness::listening();
    harness.step(Input::Host(HostReport::Condition(LOCKED)));
    harness.observed(press(SUPER));
    harness.observed(press(SHIFT));

    assert_eq!(harness.observed(press(ESCAPE)), [refused(Refusal::Locked)]);
}

#[test]
fn a_host_lock_session_switch_or_sleep_each_release_with_their_reason() {
    for (report, reason) in [
        (HostReport::Condition(LOCKED), EndReason::Locked),
        (HostReport::Condition(INACTIVE), EndReason::Inactive),
        (HostReport::LockRequested, EndReason::Locked),
        (HostReport::Sleeping, EndReason::Sleep),
    ] {
        assert_eq!(
            Harness::started().step(Input::Host(report)),
            [
                Effect::ReleaseInjection,
                Effect::Release,
                Effect::Inhibit(false),
                ended(reason),
                Effect::Close,
            ],
            "{report:?}"
        );
    }
}

#[test]
fn a_lock_request_does_not_refuse_a_later_start() {
    // The locker that answers the request may never say that it unlocked.
    let mut harness = Harness::listening();
    assert_eq!(harness.step(Input::Host(HostReport::LockRequested)), []);
    assert_eq!(
        harness.step(Input::Start),
        [pending(Waiting::Held), Effect::Grab]
    );
}

#[test]
fn a_start_is_refused_unless_the_xr_session_is_visible_or_absent() {
    for presence in [Presence::Unknown, Presence::Hidden] {
        assert_eq!(
            Harness::new(presence).step(Input::Start),
            [refused(Refusal::Hidden)]
        );
    }
    assert_eq!(
        Harness::new(Presence::Simulator).step(Input::Start).last(),
        Some(&Effect::Open(Purpose::Start))
    );
}

#[test]
fn a_host_without_a_source_refuses_with_each_reason_and_tries_again() {
    let mut harness = Harness::new(Presence::Visible);
    harness.step(Input::Start);
    let refusal = Refused::unavailable(vec![Unavailable {
        source: SourceKind::Evdev,
        reason: "no read access".to_owned(),
    }]);

    assert_eq!(
        harness.step(Input::Opened(Err(refusal.clone()))),
        [changed(CaptureChange::Refused(refusal))]
    );
    assert_eq!(
        harness.step(Input::Start).last(),
        Some(&Effect::Open(Purpose::Start))
    );
}

#[test]
fn a_stop_while_the_source_opens_closes_it_once_it_has() {
    let mut harness = Harness::new(Presence::Visible);
    harness.step(Input::Start);
    assert_eq!(harness.step(Input::Stop), [ended(EndReason::Request)]);
    assert_eq!(harness.open(EVDEV), [Effect::Close]);

    // A start that arrives first takes the source on.
    harness.step(Input::Start);
    harness.step(Input::Stop);
    assert_eq!(harness.step(Input::Start), [pending(Waiting::Opening)]);
    assert_eq!(harness.open(EVDEV), [pending(Waiting::Held), Effect::Grab]);
}

#[test]
fn a_request_for_the_state_capture_is_in_is_answered_unchanged() {
    let unchanged = |state| [changed(CaptureChange::Unchanged(state))];
    assert_eq!(
        Harness::new(Presence::Visible).step(Input::Stop),
        unchanged(CaptureState::Inactive)
    );
    assert_eq!(
        Harness::waiting().step(Input::Start),
        unchanged(CaptureState::Pending)
    );
    assert_eq!(
        Harness::started().step(Input::Start),
        unchanged(CaptureState::Active)
    );
}

#[test]
fn listening_keeps_the_source_open_and_the_chord_starts_and_ends_capture() {
    let mut harness = Harness::listening();
    harness.observed(press(SUPER));
    harness.observed(press(SHIFT));
    assert_eq!(harness.observed(press(ESCAPE)), [pending(Waiting::Held)]);

    // The host saw the presses, so it sees the releases too.
    harness.observed(release(ESCAPE));
    harness.observed(release(SHIFT));
    assert_eq!(harness.observed(release(SUPER)), [Effect::Grab]);
    harness.step(Input::Grabbed(Ok(GRABBED)));

    harness.captured(press(SUPER));
    harness.captured(press(SHIFT));
    let effects = harness.captured(press(ESCAPE));
    assert_eq!(effects.last(), Some(&ended(EndReason::Chord)));

    // The user still holds the whole chord, the key that Lua never saw
    // included, so a start waits for all of it.
    harness.step(Input::Start);
    harness.observed(release(SUPER));
    assert_eq!(harness.observed(release(SHIFT)), []);
    assert_eq!(harness.observed(release(ESCAPE)), [Effect::Grab]);
}

#[test]
fn listening_is_tried_once_and_ends_with_the_setting() {
    let mut harness = Harness::listening();
    assert_eq!(harness.step(Input::Frame(Presence::Visible)), []);
    assert_eq!(
        harness.step(Input::Configure(CaptureSettings::default())),
        [Effect::Close, listening(false)]
    );
    assert_eq!(harness.step(Input::Frame(Presence::Visible)), []);
}

#[test]
fn a_source_that_failed_closes_even_while_listening() {
    let mut harness = Harness::listening();
    harness.step(Input::Start);

    assert_eq!(
        harness.step(Input::Grabbed(Err(SourceError::new(
            SourceErrorKind::NoDevice
        )))),
        [
            changed(CaptureChange::Ended {
                reason: EndReason::Failed,
                detail: Some("no keyboard or mouse is connected".to_owned()),
            }),
            Effect::Close,
            listening(false),
        ]
    );
}

#[test]
fn a_new_configuration_is_told_again_whether_capture_listens() {
    let mut harness = Harness::listening();
    let settings = harness.controller.settings.clone();
    assert_eq!(harness.step(Input::Configure(settings)), [listening(true)]);
    assert_eq!(
        harness.step(Input::Host(HostReport::Condition(HostCondition::default()))),
        []
    );
}

#[test]
fn a_start_that_opens_a_source_listens_through_it_afterwards() {
    let mut harness = Harness::asked_to_listen();
    // Nothing could listen at first, such as before a keyboard was connected.
    assert_eq!(
        harness.step(Input::Opened(Err(Refused::unavailable(Vec::new())))),
        []
    );
    harness.step(Input::Start);
    assert_eq!(harness.open(EVDEV).last(), Some(&listening(true)));
    harness.step(Input::Grabbed(Ok(GRABBED)));
    assert_eq!(
        harness.step(Input::Stop).last(),
        Some(&ended(EndReason::Request))
    );
}

#[test]
fn a_start_waits_until_no_key_or_button_is_held() {
    let left = |pressed| CapturedEvent::Button {
        button: ButtonCode::LEFT,
        pressed,
    };
    let mut harness = Harness::listening();
    harness.observed(press(A));
    harness.observed(left(true));

    assert_eq!(harness.step(Input::Start), [pending(Waiting::Held)]);
    assert_eq!(harness.observed(release(A)), []);
    assert_eq!(harness.observed(left(false)), [Effect::Grab]);
}

#[test]
fn a_grab_that_finds_a_key_held_retries_on_the_next_release() {
    // A key bound on the host starts capture while it is still held, which
    // the source that opened afterwards never saw go down.
    let mut harness = Harness::waiting();
    assert_eq!(harness.controller.state(), CaptureState::Pending);
    assert_eq!(harness.observed(key(ESCAPE, KeyAction::Repeat)), []);
    assert_eq!(harness.observed(release(ESCAPE)), [Effect::Grab]);
}

#[test]
fn the_chord_cancels_a_waiting_start() {
    let mut harness = Harness::waiting();
    harness.observed(press(SUPER));
    harness.observed(press(SHIFT));

    assert_eq!(
        harness.observed(press(ESCAPE)),
        [ended(EndReason::Chord), Effect::Close]
    );
}

/// Keeps the frame watchdog quiet while time passes in one-second steps, and
/// answers what the last tick did.
fn wait_with_frames(harness: &mut Harness, wait: Duration) -> Vec<Effect> {
    let mut effects = Vec::new();
    for _ in 0..wait.as_secs() {
        harness.advance(Duration::from_secs(1));
        harness.step(Input::Frame(Presence::Visible));
        effects = harness.step(Input::Tick);
    }
    effects
}

#[test]
fn a_start_that_waits_too_long_ends_naming_what_stayed_held() {
    for (found, detail) in [
        (vec![Held::Key(A)], "A (evdev 30) stayed held for 10 s"),
        (
            vec![Held::Button(ButtonCode::LEFT)],
            "the Left (evdev 0x110) button stayed held for 10 s",
        ),
        (
            Vec::new(),
            "a key or button that lunette cannot name stayed held",
        ),
    ] {
        let mut harness = Harness::waiting();
        harness.step(Input::Grabbed(Ok(Grab::Held(found))));
        let almost = PENDING_TIMEOUT - Duration::from_secs(1);
        assert_eq!(wait_with_frames(&mut harness, almost), []);
        assert_eq!(
            wait_with_frames(&mut harness, Duration::from_secs(1)),
            [
                changed(CaptureChange::Ended {
                    reason: EndReason::Held,
                    detail: Some(detail.to_owned()),
                }),
                Effect::Close,
            ]
        );
    }
}

#[test]
fn an_end_delivers_no_release_of_what_the_user_still_holds() {
    let mut harness = Harness::started();
    harness.captured(press(A));
    harness.captured(CapturedEvent::Button {
        button: ButtonCode::RIGHT,
        pressed: true,
    });

    assert_eq!(
        harness.step(Input::Stop),
        [
            Effect::ReleaseInjection,
            Effect::Release,
            Effect::Inhibit(false),
            ended(EndReason::Request),
            Effect::Close,
        ]
    );
}

#[test]
fn a_captured_release_or_repeat_without_a_delivered_press_goes_no_further() {
    let mut harness = Harness::started();
    assert_eq!(harness.captured(release(A)), []);
    assert_eq!(harness.captured(key(A, KeyAction::Repeat)), []);
}

#[test]
fn captured_input_after_a_release_is_not_delivered_and_its_releases_count() {
    let mut harness = Harness::listening();
    harness.start();
    harness.captured(press(A));
    harness.step(Input::Stop);
    assert_eq!(harness.captured(MOTION), []);
    assert_eq!(harness.step(Input::Start), [pending(Waiting::Held)]);

    // The source read the release while the device was still grabbed, and the
    // worker handled it after the release.
    assert_eq!(harness.captured(release(A)), [Effect::Grab]);
}

#[test]
fn a_key_held_on_a_device_left_to_the_host_still_delays_the_next_start() {
    let mut harness = Harness::listening();
    harness.start();
    harness.observed(press(B));
    harness.captured(press(A));
    harness.step(Input::Stop);
    harness.step(Input::Start);

    assert_eq!(harness.observed(release(A)), []);
    assert_eq!(harness.observed(release(B)), [Effect::Grab]);
}

#[test]
fn a_stalled_frame_ends_capture_and_a_waiting_start_after_the_timeout() {
    for mut harness in [Harness::started(), Harness::waiting()] {
        harness.advance(STALL_TIMEOUT - Duration::from_millis(1));
        assert_eq!(harness.step(Input::Tick), []);

        harness.advance(Duration::from_millis(1));
        let effects = harness.step(Input::Tick);
        assert!(effects.contains(&ended(EndReason::Stall)), "{effects:?}");
    }
}

#[test]
fn frames_keep_the_watchdog_from_releasing() {
    let mut harness = Harness::started();
    for _ in 0..10 {
        harness.advance(STALL_TIMEOUT / 2);
        assert_eq!(harness.step(Input::Frame(Presence::Visible)), []);
        assert_eq!(harness.step(Input::Tick), []);
    }
}

#[test]
fn an_xr_session_that_hides_or_ends_releases_capture() {
    for presence in [Presence::Hidden, Presence::Simulator] {
        let effects = Harness::started().step(Input::Frame(presence));
        assert!(effects.contains(&ended(EndReason::Hidden)), "{presence:?}");
    }

    let mut simulator = Harness::new(Presence::Simulator);
    simulator.start();
    assert_eq!(simulator.step(Input::Frame(Presence::Simulator)), []);
}

#[test]
fn a_full_delivery_queue_releases_as_a_stall() {
    let effects = Harness::started().step(Input::Overflow);
    assert!(effects.contains(&ended(EndReason::Stall)), "{effects:?}");
}

#[test]
fn a_portal_start_arms_the_barrier_and_the_crossing_starts_capture() {
    let mut harness = Harness::new(Presence::Visible);
    harness.step(Input::Start);
    assert_eq!(harness.open(PORTAL), [pending(Waiting::Barrier)]);
    // The barrier waits for the user as long as it takes.
    assert_eq!(wait_with_frames(&mut harness, 3 * PENDING_TIMEOUT), []);

    assert_eq!(
        harness.step(Input::Source(SourceReport::Activated)),
        [Effect::Inhibit(true), started(SourceKind::Portal)]
    );
    assert_eq!(
        harness.step(Input::Source(SourceReport::Ended {
            reason: EndReason::Deactivated,
            detail: None,
        })),
        [
            Effect::ReleaseInjection,
            Effect::Release,
            Effect::Inhibit(false),
            ended(EndReason::Deactivated),
            Effect::Close,
        ]
    );
}

#[test]
fn the_chord_releases_portal_capture_and_disarms_the_barrier() {
    let mut harness = Harness::new(Presence::Visible);
    harness.step(Input::Start);
    harness.open(PORTAL);
    harness.step(Input::Source(SourceReport::Activated));
    harness.captured(press(SUPER));
    harness.captured(MOTION);
    harness.captured(press(SHIFT));

    let effects = harness.captured(press(ESCAPE));
    assert_eq!(effects[..2], [Effect::ReleaseInjection, Effect::Release]);
    assert_eq!(
        effects[effects.len() - 2..],
        [ended(EndReason::Chord), Effect::Close]
    );
}

#[test]
fn a_stop_disarms_a_barrier_that_nothing_crossed() {
    let mut harness = Harness::new(Presence::Visible);
    harness.step(Input::Start);
    harness.open(PORTAL);
    assert_eq!(
        harness.step(Input::Stop),
        [ended(EndReason::Request), Effect::Close]
    );
}

#[test]
fn the_portal_never_listens_and_its_barrier_is_disarmed_when_capture_ends() {
    let mut harness = Harness::asked_to_listen();
    assert_eq!(
        harness.step(Input::Opened(Err(Refused::unavailable(Vec::new())))),
        []
    );
    for _ in 0..2 {
        assert_eq!(
            harness.step(Input::Start),
            [pending(Waiting::Opening), Effect::Open(Purpose::Start)]
        );
        assert_eq!(harness.open(PORTAL), [pending(Waiting::Barrier)]);
        assert_eq!(
            harness.step(Input::Source(SourceReport::Activated)),
            [Effect::Inhibit(true), started(SourceKind::Portal)]
        );
        assert_eq!(harness.step(Input::Stop).last(), Some(&Effect::Close));
    }

    // Nor does one that answers a request to listen stay open.
    assert_eq!(Harness::asked_to_listen().open(PORTAL), [Effect::Close]);
}

#[test]
fn a_session_that_hides_or_locks_disarms_the_barrier() {
    for (input, reason) in [
        (Input::Frame(Presence::Hidden), EndReason::Hidden),
        (
            Input::Host(HostReport::Condition(LOCKED)),
            EndReason::Locked,
        ),
    ] {
        let mut harness = Harness::new(Presence::Visible);
        harness.step(Input::Start);
        harness.open(PORTAL);
        assert_eq!(harness.step(input), [ended(reason), Effect::Close]);
    }
}

#[test]
fn a_portal_activation_while_hidden_is_released_and_refused() {
    let mut harness = Harness::new(Presence::Visible);
    harness.step(Input::Start);
    harness.open(PORTAL);
    harness.step(Input::Frame(Presence::Hidden));
    assert_eq!(
        harness.step(Input::Source(SourceReport::Activated)),
        [Effect::Release, refused(Refusal::Hidden)]
    );
}

#[test]
fn a_source_that_fails_ends_a_waiting_start_and_makes_way_for_another() {
    let failure = || {
        Input::Source(SourceReport::Ended {
            reason: EndReason::Failed,
            detail: Some("the portal closed the session".to_owned()),
        })
    };
    let mut at_the_barrier = Harness::new(Presence::Visible);
    at_the_barrier.step(Input::Start);
    at_the_barrier.open(PORTAL);
    for mut harness in [at_the_barrier, Harness::waiting()] {
        assert_eq!(
            harness.step(failure()),
            [
                changed(CaptureChange::Ended {
                    reason: EndReason::Failed,
                    detail: Some("the portal closed the session".to_owned()),
                }),
                Effect::Close,
            ]
        );
    }

    // Nothing waits, so nothing is reported, but the dead source goes.
    let mut idle = Harness::listening();
    assert_eq!(idle.step(failure()), [Effect::Close, listening(false)]);
    assert_eq!(
        idle.step(Input::Start).last(),
        Some(&Effect::Open(Purpose::Start))
    );
}

#[test]
fn a_source_ending_while_capture_is_off_is_ignored() {
    assert_eq!(
        Harness::listening().step(Input::Source(SourceReport::Ended {
            reason: EndReason::HookRemoved,
            detail: None,
        })),
        []
    );
}

#[test]
fn a_grab_answered_after_its_start_ended_is_released() {
    let mut harness = Harness::waiting();
    harness.step(Input::Stop);
    assert_eq!(harness.step(Input::Grabbed(Ok(GRABBED))), [Effect::Release]);
}
