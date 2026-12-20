use std::time::{Duration, Instant};

use pretty_assertions::assert_eq;

use super::*;
use crate::input_capture::{
    event::{ButtonCode, Held, KeyAction, KeyCode, TimedEvent},
    source::SourceErrorKind,
};

const EVDEV: SourceInfo = SourceInfo {
    kind: SourceKind::Evdev,
    activation: Activation::Request,
};

const PORTAL: SourceInfo = SourceInfo {
    kind: SourceKind::Portal,
    activation: Activation::Barrier,
};

const TOGGLE: Toggle = Toggle::new(KeyCode::RIGHT_CTRL);

struct Harness {
    controller: Controller,
    now: Instant,
}

impl Harness {
    fn new(source: Option<SourceInfo>) -> Self {
        let now = Instant::now();
        Self {
            controller: Controller::new(source, Some(TOGGLE), now),
            now,
        }
    }

    /// A controller whose frame has reported a presence.
    fn presenting(source: Option<SourceInfo>, presence: Presence) -> Self {
        let mut harness = Self::new(source);
        harness.step(Input::Frame(presence));
        harness
    }

    fn step(&mut self, input: Input) -> Vec<Effect> {
        self.controller.step(input, self.now)
    }

    /// Input the host also received, stamped now.
    fn observed(&mut self, event: CapturedEvent) -> Vec<Effect> {
        let timed = TimedEvent::new(event, self.now);
        self.step(Input::Source(SourceReport::Observed(timed)))
    }

    /// Captured input, stamped now.
    fn captured(&mut self, event: CapturedEvent) -> Vec<Effect> {
        let timed = TimedEvent::new(event, self.now);
        self.step(Input::Source(SourceReport::Captured(timed)))
    }

    fn advance(&mut self, by: Duration) {
        self.now += by;
    }

    /// Starts capture through a request and a successful grab.
    fn started(source: SourceInfo) -> Self {
        let mut harness = Self::presenting(Some(source), Presence::Visible);
        harness.step(Input::Start);
        harness.step(Input::Grabbed(Ok(Grab::Grabbed)));
        assert_eq!(harness.controller.state(), CaptureState::Active);
        harness
    }
}

fn changed(change: CaptureChange) -> Effect {
    Effect::Deliver(Delivery::Changed(change))
}

fn delivered(event: CapturedEvent) -> Effect {
    Effect::Deliver(Delivery::Input(event))
}

fn ended(reason: EndReason) -> Effect {
    changed(CaptureChange::Ended {
        source: SourceKind::Evdev,
        reason,
        detail: None,
    })
}

fn key(code: u16, action: KeyAction) -> CapturedEvent {
    CapturedEvent::Key {
        key: KeyCode::new(code),
        action,
    }
}

fn toggle(action: KeyAction) -> CapturedEvent {
    CapturedEvent::Key {
        key: KeyCode::RIGHT_CTRL,
        action,
    }
}

const A: u16 = 30;

#[test]
fn a_request_with_nothing_held_grabs_and_starts() {
    let mut harness = Harness::presenting(Some(EVDEV), Presence::Visible);

    assert_eq!(
        harness.step(Input::Start),
        [
            changed(CaptureChange::Pending {
                source: SourceKind::Evdev
            }),
            Effect::Grab,
        ]
    );
    assert_eq!(
        harness.step(Input::Grabbed(Ok(Grab::Grabbed))),
        [
            Effect::Inhibit(true),
            changed(CaptureChange::Started {
                source: SourceKind::Evdev
            }),
        ]
    );
}

#[test]
fn a_start_while_the_xr_session_is_hidden_is_refused() {
    let mut harness = Harness::presenting(Some(EVDEV), Presence::Hidden);

    assert_eq!(
        harness.step(Input::Start),
        [changed(CaptureChange::Refused {
            reason: Refusal::Hidden
        })]
    );
    assert_eq!(harness.controller.state(), CaptureState::Inactive);
}

#[test]
fn a_start_before_any_frame_reports_is_refused() {
    let mut harness = Harness::new(Some(EVDEV));

    assert_eq!(
        harness.step(Input::Start),
        [changed(CaptureChange::Refused {
            reason: Refusal::Hidden
        })]
    );
}

#[test]
fn the_simulator_starts_capture_without_an_xr_session() {
    let mut harness = Harness::presenting(Some(EVDEV), Presence::Simulator);

    assert_eq!(harness.step(Input::Start).last(), Some(&Effect::Grab));
}

#[test]
fn a_host_without_a_source_refuses_as_unavailable() {
    let mut harness = Harness::presenting(None, Presence::Visible);

    assert_eq!(
        harness.step(Input::Start),
        [changed(CaptureChange::Refused {
            reason: Refusal::Unavailable
        })]
    );
}

#[test]
fn the_portal_source_refuses_a_request_because_only_its_barrier_starts_capture() {
    let mut harness = Harness::presenting(Some(PORTAL), Presence::Visible);

    assert_eq!(
        harness.step(Input::Start),
        [changed(CaptureChange::Refused {
            reason: Refusal::Barrier
        })]
    );
}

#[test]
fn a_start_while_pending_or_active_is_answered_unchanged() {
    let mut harness = Harness::presenting(Some(EVDEV), Presence::Visible);
    harness.observed(key(A, KeyAction::Press));
    harness.step(Input::Start);
    assert_eq!(
        harness.step(Input::Start),
        [changed(CaptureChange::Unchanged {
            state: CaptureState::Pending,
            source: Some(SourceKind::Evdev),
        })]
    );

    let mut harness = Harness::started(EVDEV);
    assert_eq!(
        harness.step(Input::Start),
        [changed(CaptureChange::Unchanged {
            state: CaptureState::Active,
            source: Some(SourceKind::Evdev),
        })]
    );
    assert_eq!(harness.controller.state(), CaptureState::Active);
}

#[test]
fn a_stop_while_inactive_is_answered_unchanged() {
    let mut harness = Harness::presenting(Some(EVDEV), Presence::Visible);
    assert_eq!(
        harness.step(Input::Stop),
        [changed(CaptureChange::Unchanged {
            state: CaptureState::Inactive,
            source: Some(SourceKind::Evdev),
        })]
    );

    let mut harness = Harness::presenting(None, Presence::Visible);
    assert_eq!(
        harness.step(Input::Stop),
        [changed(CaptureChange::Unchanged {
            state: CaptureState::Inactive,
            source: None,
        })]
    );
}

#[test]
fn a_start_waits_until_no_key_or_button_is_held() {
    let mut harness = Harness::presenting(Some(EVDEV), Presence::Visible);
    harness.observed(key(A, KeyAction::Press));
    harness.observed(CapturedEvent::Button {
        button: ButtonCode::LEFT,
        pressed: true,
    });

    assert_eq!(
        harness.step(Input::Start),
        [changed(CaptureChange::Pending {
            source: SourceKind::Evdev
        })]
    );
    assert_eq!(harness.observed(key(A, KeyAction::Release)), []);
    assert_eq!(
        harness.observed(CapturedEvent::Button {
            button: ButtonCode::LEFT,
            pressed: false,
        }),
        [Effect::Grab]
    );
}

#[test]
fn a_grab_that_finds_a_key_held_stays_pending_and_retries_on_the_next_release() {
    let mut harness = Harness::presenting(Some(EVDEV), Presence::Visible);
    harness.step(Input::Start);

    assert_eq!(harness.step(Input::Grabbed(Ok(Grab::Held(Vec::new())))), []);
    assert_eq!(harness.controller.state(), CaptureState::Pending);
    assert_eq!(harness.observed(key(A, KeyAction::Release)), [Effect::Grab]);
}

/// Keeps the frame watchdog quiet while time passes in one-second steps, and
/// answers what the last tick did.
fn wait_with_frames(harness: &mut Harness, seconds: u64) -> Vec<Effect> {
    let mut effects = Vec::new();
    for _ in 0..seconds {
        harness.advance(Duration::from_secs(1));
        harness.step(Input::Frame(Presence::Visible));
        effects = harness.step(Input::Tick);
    }
    effects
}

#[test]
fn a_start_that_waits_too_long_ends_naming_what_stayed_held() {
    let mut harness = Harness::presenting(Some(EVDEV), Presence::Visible);
    harness.observed(key(A, KeyAction::Press));
    harness.step(Input::Start);

    assert_eq!(
        wait_with_frames(&mut harness, PENDING_TIMEOUT.as_secs() - 1),
        []
    );
    assert_eq!(
        wait_with_frames(&mut harness, 1),
        [changed(CaptureChange::Ended {
            source: SourceKind::Evdev,
            reason: EndReason::Held,
            detail: Some("A (evdev 30) stayed held for 10 s".to_owned()),
        })]
    );
    assert_eq!(harness.controller.state(), CaptureState::Inactive);
}

#[test]
fn what_the_source_finds_held_is_named_when_a_start_gives_up() {
    let mut harness = Harness::presenting(Some(EVDEV), Presence::Visible);
    harness.step(Input::Start);
    harness.step(Input::Grabbed(Ok(Grab::Held(vec![Held::Button(
        ButtonCode::LEFT,
    )]))));

    assert_eq!(
        wait_with_frames(&mut harness, PENDING_TIMEOUT.as_secs()),
        [changed(CaptureChange::Ended {
            source: SourceKind::Evdev,
            reason: EndReason::Held,
            detail: Some("the Left (evdev 0x110) button stayed held for 10 s".to_owned()),
        })]
    );
}

#[test]
fn a_held_input_the_source_cannot_name_is_still_reported() {
    let mut harness = Harness::presenting(Some(EVDEV), Presence::Visible);
    harness.step(Input::Start);
    harness.step(Input::Grabbed(Ok(Grab::Held(Vec::new()))));

    assert_eq!(
        wait_with_frames(&mut harness, PENDING_TIMEOUT.as_secs()),
        [changed(CaptureChange::Ended {
            source: SourceKind::Evdev,
            reason: EndReason::Held,
            detail: Some("a key or button that lunette cannot name stayed held".to_owned()),
        })]
    );
}

#[test]
fn a_failed_grab_ends_with_its_message() {
    let mut harness = Harness::presenting(Some(EVDEV), Presence::Visible);
    harness.step(Input::Start);

    assert_eq!(
        harness.step(Input::Grabbed(Err(SourceError::new(
            SourceErrorKind::NoDevice
        )))),
        [changed(CaptureChange::Ended {
            source: SourceKind::Evdev,
            reason: EndReason::Failed,
            detail: Some("no keyboard or mouse is connected".to_owned()),
        })]
    );
}

#[test]
fn an_observed_toggle_tap_starts_and_a_captured_one_ends() {
    let mut harness = Harness::presenting(Some(EVDEV), Presence::Visible);
    harness.observed(toggle(KeyAction::Press));

    assert_eq!(
        harness.observed(toggle(KeyAction::Release)),
        [
            changed(CaptureChange::Pending {
                source: SourceKind::Evdev
            }),
            Effect::Grab,
        ]
    );
    harness.step(Input::Grabbed(Ok(Grab::Grabbed)));

    // Neither half of the tap reaches Lua, and so neither reaches the host
    // through mirror passthrough.
    assert_eq!(harness.captured(toggle(KeyAction::Press)), []);
    assert_eq!(
        harness.captured(toggle(KeyAction::Release)),
        [
            Effect::Release,
            Effect::Inhibit(false),
            ended(EndReason::Toggle),
        ]
    );
}

#[test]
fn a_chord_on_the_toggle_key_delivers_the_withheld_press_first() {
    const C: u16 = 46;
    let mut harness = Harness::started(EVDEV);
    assert_eq!(harness.captured(toggle(KeyAction::Press)), []);
    assert_eq!(harness.captured(toggle(KeyAction::Repeat)), []);

    assert_eq!(
        harness.captured(key(C, KeyAction::Press)),
        [
            delivered(toggle(KeyAction::Press)),
            delivered(key(C, KeyAction::Press)),
        ]
    );
    assert_eq!(
        harness.captured(key(C, KeyAction::Release)),
        [delivered(key(C, KeyAction::Release))]
    );
    assert_eq!(
        harness.captured(toggle(KeyAction::Release)),
        [delivered(toggle(KeyAction::Release))]
    );
    assert_eq!(harness.controller.state(), CaptureState::Active);
}

#[test]
fn a_wheel_turn_during_a_toggle_press_is_a_chord_and_not_a_tap() {
    let mut harness = Harness::started(EVDEV);
    harness.captured(toggle(KeyAction::Press));
    let zoom = CapturedEvent::Wheel { dx: 0.0, dy: 1.0 };

    assert_eq!(
        harness.captured(zoom),
        [delivered(toggle(KeyAction::Press)), delivered(zoom)]
    );
    harness.advance(Duration::from_millis(100));
    assert_eq!(
        harness.captured(toggle(KeyAction::Release)),
        [delivered(toggle(KeyAction::Release))]
    );
    assert_eq!(harness.controller.state(), CaptureState::Active);
}

#[test]
fn a_toggle_held_past_the_tap_duration_is_delivered_by_its_next_event() {
    let mut harness = Harness::started(EVDEV);
    harness.captured(toggle(KeyAction::Press));
    harness.advance(TOGGLE.tap + Duration::from_millis(1));

    assert_eq!(
        harness.captured(toggle(KeyAction::Repeat)),
        [
            delivered(toggle(KeyAction::Press)),
            delivered(toggle(KeyAction::Repeat)),
        ]
    );
    assert_eq!(
        harness.captured(toggle(KeyAction::Release)),
        [delivered(toggle(KeyAction::Release))]
    );
    assert_eq!(harness.controller.state(), CaptureState::Active);
}

#[test]
fn a_long_hold_that_the_worker_handles_late_is_not_a_tap() {
    let mut harness = Harness::started(EVDEV);
    let pressed = harness.now;
    harness.advance(Duration::from_secs(3));
    // Both reports reach the controller now, but the events' own times are
    // two seconds apart.
    harness.step(Input::Source(SourceReport::Captured(TimedEvent::new(
        toggle(KeyAction::Press),
        pressed,
    ))));
    assert_eq!(
        harness.step(Input::Source(SourceReport::Captured(TimedEvent::new(
            toggle(KeyAction::Release),
            pressed + Duration::from_secs(2),
        )))),
        [
            delivered(toggle(KeyAction::Press)),
            delivered(toggle(KeyAction::Release)),
        ]
    );
    assert_eq!(harness.controller.state(), CaptureState::Active);
}

#[test]
fn a_release_while_the_toggle_press_is_withheld_waits_for_the_toggle_key() {
    let mut harness = Harness::started(EVDEV);
    harness.captured(toggle(KeyAction::Press));

    // Lua never saw the press, so no release of it is delivered.
    assert_eq!(
        harness.step(Input::Stop),
        [
            Effect::Release,
            Effect::Inhibit(false),
            ended(EndReason::Request),
        ]
    );
    assert_eq!(
        harness.step(Input::Start),
        [changed(CaptureChange::Pending {
            source: SourceKind::Evdev
        })]
    );
    assert_eq!(harness.observed(toggle(KeyAction::Release)), [Effect::Grab]);
}

#[test]
fn a_toggle_tap_while_pending_cancels_the_start() {
    let mut harness = Harness::presenting(Some(EVDEV), Presence::Visible);
    harness.observed(key(A, KeyAction::Press));
    harness.step(Input::Start);
    harness.observed(key(A, KeyAction::Release));
    harness.step(Input::Grabbed(Ok(Grab::Held(Vec::new()))));
    harness.observed(toggle(KeyAction::Press));

    assert_eq!(
        harness.observed(toggle(KeyAction::Release)),
        [ended(EndReason::Toggle)]
    );
}

#[test]
fn a_release_delivers_the_releases_of_every_held_key_and_button() {
    let mut harness = Harness::started(EVDEV);
    harness.captured(key(A, KeyAction::Press));
    harness.captured(CapturedEvent::Button {
        button: ButtonCode::RIGHT,
        pressed: true,
    });

    assert_eq!(
        harness.step(Input::Stop),
        [
            Effect::Release,
            delivered(key(A, KeyAction::Release)),
            delivered(CapturedEvent::Button {
                button: ButtonCode::RIGHT,
                pressed: false,
            }),
            Effect::Inhibit(false),
            ended(EndReason::Request),
        ]
    );
}

#[test]
fn a_key_still_held_after_a_release_delays_the_next_start() {
    let mut harness = Harness::started(EVDEV);
    harness.captured(key(A, KeyAction::Press));
    harness.step(Input::Stop);

    assert_eq!(
        harness.step(Input::Start),
        [changed(CaptureChange::Pending {
            source: SourceKind::Evdev
        })]
    );
    assert_eq!(harness.observed(key(A, KeyAction::Release)), [Effect::Grab]);
}

#[test]
fn a_captured_release_without_a_delivered_press_goes_no_further() {
    let mut harness = Harness::started(EVDEV);

    assert_eq!(harness.captured(key(A, KeyAction::Release)), []);
    assert_eq!(harness.captured(key(A, KeyAction::Repeat)), []);
}

#[test]
fn captured_input_after_a_release_is_not_delivered() {
    let mut harness = Harness::started(EVDEV);
    harness.step(Input::Stop);

    assert_eq!(
        harness.captured(CapturedEvent::Motion { dx: 3.0, dy: 0.0 }),
        []
    );
}

#[test]
fn a_release_read_before_an_automatic_release_lets_capture_start_again() {
    for report in [
        HostReport::Locked,
        HostReport::SessionInactive,
        HostReport::Sleeping,
    ] {
        let mut harness = Harness::started(EVDEV);
        harness.captured(key(A, KeyAction::Press));
        harness.step(Input::Host(report));

        // The source read the release while the device was still grabbed, and
        // the worker handled it after the release.
        assert_eq!(
            harness.captured(key(A, KeyAction::Release)),
            [],
            "{report:?}"
        );
        assert_eq!(
            harness.step(Input::Start),
            [
                changed(CaptureChange::Pending {
                    source: SourceKind::Evdev
                }),
                Effect::Grab,
            ],
            "{report:?}"
        );
    }
}

#[test]
fn a_late_captured_release_lets_a_pending_start_grab() {
    let mut harness = Harness::started(EVDEV);
    harness.captured(key(A, KeyAction::Press));
    harness.advance(STALL_TIMEOUT);
    harness.step(Input::Tick);
    harness.step(Input::Frame(Presence::Visible));
    assert_eq!(
        harness.step(Input::Start),
        [changed(CaptureChange::Pending {
            source: SourceKind::Evdev
        })]
    );

    assert_eq!(harness.captured(key(A, KeyAction::Release)), [Effect::Grab]);
}

#[test]
fn a_key_held_on_a_device_left_to_the_host_still_delays_the_next_start() {
    const B: u16 = 48;
    let mut harness = Harness::started(EVDEV);
    // A device another process grabs keeps reporting observed input.
    harness.observed(key(B, KeyAction::Press));
    harness.captured(key(A, KeyAction::Press));
    harness.step(Input::Stop);
    harness.step(Input::Start);

    assert_eq!(harness.observed(key(A, KeyAction::Release)), []);
    assert_eq!(harness.observed(key(B, KeyAction::Release)), [Effect::Grab]);
}

#[test]
fn a_stalled_frame_releases_capture_after_the_timeout() {
    let mut harness = Harness::started(EVDEV);

    harness.advance(STALL_TIMEOUT - Duration::from_millis(1));
    assert_eq!(harness.step(Input::Tick), []);

    harness.advance(Duration::from_millis(1));
    assert_eq!(
        harness.step(Input::Tick),
        [
            Effect::Release,
            Effect::Inhibit(false),
            ended(EndReason::Stall),
        ]
    );
}

#[test]
fn frames_keep_the_watchdog_from_releasing() {
    let mut harness = Harness::started(EVDEV);
    for _ in 0..10 {
        harness.advance(STALL_TIMEOUT / 2);
        harness.step(Input::Frame(Presence::Visible));
        assert_eq!(harness.step(Input::Tick), []);
    }
    assert_eq!(harness.controller.state(), CaptureState::Active);
}

#[test]
fn a_stall_also_cancels_a_pending_start() {
    let mut harness = Harness::presenting(Some(EVDEV), Presence::Visible);
    harness.observed(key(A, KeyAction::Press));
    harness.step(Input::Start);
    harness.advance(STALL_TIMEOUT);

    assert_eq!(harness.step(Input::Tick), [ended(EndReason::Stall)]);
}

#[test]
fn an_xr_session_that_stops_being_visible_releases_capture() {
    let mut harness = Harness::started(EVDEV);

    assert_eq!(
        harness.step(Input::Frame(Presence::Hidden)),
        [
            Effect::Release,
            Effect::Inhibit(false),
            ended(EndReason::Hidden),
        ]
    );
}

#[test]
fn an_xr_session_that_ends_releases_capture() {
    let mut harness = Harness::started(EVDEV);

    assert_eq!(
        harness.step(Input::Frame(Presence::Simulator)).last(),
        Some(&ended(EndReason::Hidden))
    );
}

#[test]
fn a_visible_session_keeps_capture() {
    let mut harness = Harness::started(EVDEV);

    assert_eq!(harness.step(Input::Frame(Presence::Visible)), []);
    assert_eq!(harness.controller.state(), CaptureState::Active);
}

#[test]
fn a_simulator_frame_keeps_capture_that_started_in_the_simulator() {
    let mut harness = Harness::presenting(Some(EVDEV), Presence::Simulator);
    harness.step(Input::Start);
    harness.step(Input::Grabbed(Ok(Grab::Grabbed)));

    assert_eq!(harness.step(Input::Frame(Presence::Simulator)), []);
    assert_eq!(harness.controller.state(), CaptureState::Active);
}

#[test]
fn host_lock_session_switch_and_sleep_each_release_with_their_reason() {
    for (report, reason) in [
        (HostReport::Locked, EndReason::Locked),
        (HostReport::SessionInactive, EndReason::Inactive),
        (HostReport::Sleeping, EndReason::Sleep),
    ] {
        let mut harness = Harness::started(EVDEV);
        assert_eq!(
            harness.step(Input::Host(report)),
            [Effect::Release, Effect::Inhibit(false), ended(reason)],
            "{report:?}"
        );
    }
}

#[test]
fn a_host_report_while_inactive_does_nothing() {
    let mut harness = Harness::presenting(Some(EVDEV), Presence::Visible);

    assert_eq!(harness.step(Input::Host(HostReport::Locked)), []);
}

#[test]
fn a_full_delivery_queue_releases_as_a_stall() {
    let mut harness = Harness::started(EVDEV);

    assert_eq!(
        harness.step(Input::Overflow).last(),
        Some(&ended(EndReason::Stall))
    );
}

#[test]
fn the_portal_starts_at_its_barrier_and_ends_on_deactivation() {
    let mut harness = Harness::presenting(Some(PORTAL), Presence::Visible);

    assert_eq!(
        harness.step(Input::Source(SourceReport::Activated)),
        [
            Effect::Inhibit(true),
            changed(CaptureChange::Started {
                source: SourceKind::Portal
            }),
        ]
    );
    assert_eq!(
        harness.step(Input::Source(SourceReport::Ended {
            reason: EndReason::Deactivated,
            detail: None,
        })),
        [
            Effect::Release,
            Effect::Inhibit(false),
            changed(CaptureChange::Ended {
                source: SourceKind::Portal,
                reason: EndReason::Deactivated,
                detail: None,
            }),
        ]
    );
}

#[test]
fn the_portal_toggle_ends_capture() {
    let mut harness = Harness::presenting(Some(PORTAL), Presence::Visible);
    harness.step(Input::Source(SourceReport::Activated));
    harness.captured(toggle(KeyAction::Press));

    let effects = harness.captured(toggle(KeyAction::Release));
    assert!(effects.contains(&Effect::Release), "{effects:?}");
    assert_eq!(
        effects.last(),
        Some(&changed(CaptureChange::Ended {
            source: SourceKind::Portal,
            reason: EndReason::Toggle,
            detail: None,
        }))
    );
}

#[test]
fn a_portal_activation_while_hidden_is_released_and_refused() {
    let mut harness = Harness::presenting(Some(PORTAL), Presence::Hidden);

    assert_eq!(
        harness.step(Input::Source(SourceReport::Activated)),
        [
            Effect::Release,
            changed(CaptureChange::Refused {
                reason: Refusal::Hidden
            }),
        ]
    );
}

#[test]
fn a_source_ending_while_inactive_is_ignored() {
    let mut harness = Harness::presenting(Some(EVDEV), Presence::Visible);

    assert_eq!(
        harness.step(Input::Source(SourceReport::Ended {
            reason: EndReason::HookRemoved,
            detail: None,
        })),
        []
    );
}

#[test]
fn without_a_toggle_taps_do_nothing() {
    let mut harness = Harness::presenting(Some(EVDEV), Presence::Visible);
    harness.step(Input::SetToggle(None));
    harness.observed(toggle(KeyAction::Press));

    assert_eq!(harness.observed(toggle(KeyAction::Release)), []);
}

#[test]
fn a_stop_after_a_grab_was_requested_releases_the_late_grab() {
    let mut harness = Harness::presenting(Some(EVDEV), Presence::Visible);
    harness.step(Input::Start);
    harness.step(Input::Stop);

    assert_eq!(
        harness.step(Input::Grabbed(Ok(Grab::Grabbed))),
        [Effect::Release]
    );
}
