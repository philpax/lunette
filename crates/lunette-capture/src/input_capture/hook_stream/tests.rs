use std::time::{Duration, Instant};

use pretty_assertions::assert_eq;

use super::*;
use crate::input_capture::hook_watch::WINDOW;

const KEY_A: KeyCode = KeyCode::new(30);
/// `VK_A` and its scan code.
const A: HookKey = HookKey {
    vk: 0x41,
    scan: 0x1e,
    extended: false,
    up: false,
};

struct Harness {
    stream: HookStream,
    now: Instant,
}

impl Harness {
    fn new() -> Self {
        Self {
            stream: HookStream::new(),
            now: Instant::now(),
        }
    }

    fn push(&mut self, item: impl FnOnce(Instant) -> Item) -> Vec<Output> {
        let mut out = Vec::new();
        self.stream.push(item(self.now), &mut out);
        out
    }

    fn advance(&mut self, by: Duration) {
        self.now += by;
    }

    /// A key from the hook and its Raw Input report, as both arrive normally.
    fn key(&mut self, key: HookKey, swallowed: bool) -> Vec<Output> {
        self.push(|at| Item::RawKeyboard { at });
        self.push(|at| Item::Key { at, key, swallowed })
    }
}

fn down(key: HookKey) -> HookKey {
    HookKey { up: false, ..key }
}

fn up(key: HookKey) -> HookKey {
    HookKey { up: true, ..key }
}

fn observed(event: CapturedEvent, at: Instant) -> Output {
    Output::Report(SourceReport::Observed(TimedEvent::new(event, at)))
}

fn captured(event: CapturedEvent, at: Instant) -> Output {
    Output::Report(SourceReport::Captured(TimedEvent::new(event, at)))
}

fn key_event(key: KeyCode, action: KeyAction) -> CapturedEvent {
    CapturedEvent::Key { key, action }
}

#[test]
fn a_press_a_repeat_and_a_release_are_told_apart() {
    let mut harness = Harness::new();
    assert_eq!(
        harness.key(down(A), false),
        [observed(key_event(KEY_A, KeyAction::Press), harness.now)]
    );
    assert_eq!(
        harness.key(down(A), false),
        [observed(key_event(KEY_A, KeyAction::Repeat), harness.now)]
    );
    assert_eq!(
        harness.key(up(A), false),
        [observed(key_event(KEY_A, KeyAction::Release), harness.now)]
    );
    assert_eq!(
        harness.key(down(A), false),
        [observed(key_event(KEY_A, KeyAction::Press), harness.now)]
    );
}

#[test]
fn the_hooks_decision_makes_an_event_captured() {
    let mut harness = Harness::new();
    assert_eq!(
        harness.key(down(A), true),
        [captured(key_event(KEY_A, KeyAction::Press), harness.now)]
    );
    // A repeat stays a repeat across the grab, because the hook saw the press.
    assert_eq!(
        harness.key(down(A), false),
        [observed(key_event(KEY_A, KeyAction::Repeat), harness.now)]
    );
    assert_eq!(
        harness.push(|at| Item::Button {
            at,
            button: HookButton::Left,
            pressed: true,
            swallowed: true,
        }),
        [captured(
            CapturedEvent::Button {
                button: ButtonCode::LEFT,
                pressed: true,
            },
            harness.now
        )]
    );
}

#[test]
fn every_hook_button_has_its_evdev_button() {
    let mut harness = Harness::new();
    for (button, code) in [
        (HookButton::Left, ButtonCode::LEFT),
        (HookButton::Right, ButtonCode::RIGHT),
        (HookButton::Middle, ButtonCode::MIDDLE),
        (HookButton::X1, ButtonCode::SIDE),
        (HookButton::X2, ButtonCode::EXTRA),
    ] {
        assert_eq!(
            harness.push(|at| Item::Button {
                at,
                button,
                pressed: false,
                swallowed: false,
            }),
            [observed(
                CapturedEvent::Button {
                    button: code,
                    pressed: false,
                },
                harness.now
            )],
            "{button:?}"
        );
    }
}

#[test]
fn a_wheel_turn_is_measured_in_detents() {
    let mut harness = Harness::new();
    assert_eq!(
        harness.push(|at| Item::Wheel {
            at,
            axis: WheelAxis::Vertical,
            delta: 120,
            swallowed: true,
        }),
        [captured(
            CapturedEvent::Wheel { dx: 0.0, dy: 1.0 },
            harness.now
        )]
    );
    assert_eq!(
        harness.push(|at| Item::Wheel {
            at,
            axis: WheelAxis::Horizontal,
            delta: -60,
            swallowed: false,
        }),
        [observed(
            CapturedEvent::Wheel { dx: -0.5, dy: 0.0 },
            harness.now
        )]
    );
}

#[test]
fn raw_input_reports_relative_motion() {
    let mut harness = Harness::new();
    harness.push(|at| Item::Move { at });
    assert_eq!(
        harness.push(|at| Item::RawMouse {
            at,
            motion: RawMotion::Relative { dx: 3, dy: -4 },
            grabbed: true,
        }),
        [captured(
            CapturedEvent::Motion { dx: 3.0, dy: -4.0 },
            harness.now
        )]
    );
    assert_eq!(
        harness.push(|at| Item::RawMouse {
            at,
            motion: RawMotion::Relative { dx: 0, dy: 0 },
            grabbed: false,
        }),
        []
    );
    assert_eq!(
        harness.push(|at| Item::RawMouse {
            at,
            motion: RawMotion::None,
            grabbed: false,
        }),
        []
    );
}

#[test]
fn absolute_motion_is_the_distance_from_the_same_devices_last_position() {
    let mut harness = Harness::new();
    let absolute = |harness: &mut Harness, device, x, y| {
        harness.push(|at| Item::Move { at });
        harness.push(|at| Item::RawMouse {
            at,
            motion: RawMotion::Absolute { device, x, y },
            grabbed: false,
        })
    };
    assert_eq!(absolute(&mut harness, 1, 100.0, 100.0), []);
    assert_eq!(
        absolute(&mut harness, 1, 110.0, 95.0),
        [observed(
            CapturedEvent::Motion { dx: 10.0, dy: -5.0 },
            harness.now
        )]
    );
    assert_eq!(absolute(&mut harness, 2, 500.0, 500.0), []);
    assert_eq!(
        absolute(&mut harness, 1, 110.0, 100.0),
        [observed(
            CapturedEvent::Motion { dx: 0.0, dy: 5.0 },
            harness.now
        )]
    );
}

#[test]
fn a_silent_hook_ends_capture_and_is_installed_again() {
    let mut harness = Harness::new();
    let past_the_window = WINDOW + Duration::from_millis(1);
    harness.key(down(A), true);
    harness.advance(past_the_window);
    harness.push(|at| Item::RawKeyboard { at });
    assert_eq!(harness.push(|at| Item::Tick { at }), []);
    harness.advance(past_the_window);
    let out = harness.push(|at| Item::Tick { at });
    let [
        Output::End {
            reason: EndReason::HookRemoved,
            detail: Some(_),
        },
        Output::Reinstall(Device::Keyboard),
    ] = out.as_slice()
    else {
        panic!("expected hook loss, got {out:?}");
    };
    // The hook missed the release, so the next press is a press.
    assert_eq!(
        harness.key(down(A), false),
        [observed(key_event(KEY_A, KeyAction::Press), harness.now)]
    );
}

#[test]
fn raw_input_with_a_reporting_hook_is_not_hook_loss() {
    let mut harness = Harness::new();
    for _ in 0..100 {
        harness.push(|at| Item::RawMouse {
            at,
            motion: RawMotion::Relative { dx: 1, dy: 0 },
            grabbed: true,
        });
        harness.push(|at| Item::Move { at });
        harness.advance(Duration::from_millis(50));
        assert!(
            harness
                .push(|at| Item::Tick { at })
                .iter()
                .all(|output| !matches!(output, Output::End { .. }))
        );
    }
}

#[test]
fn withheld_input_is_not_hook_loss_and_forgets_held_keys() {
    let mut harness = Harness::new();
    harness.key(down(A), false);
    harness.push(|at| Item::Withheld { at, withheld: true });
    harness.push(|at| Item::RawKeyboard { at });
    harness.advance(Duration::from_secs(2));
    harness.push(|at| Item::Withheld {
        at,
        withheld: false,
    });
    harness.advance(Duration::from_secs(2));
    assert_eq!(harness.push(|at| Item::Tick { at }), []);
    assert_eq!(
        harness.key(down(A), false),
        [observed(key_event(KEY_A, KeyAction::Press), harness.now)]
    );
}

#[test]
fn a_secure_desktop_ends_capture() {
    let mut harness = Harness::new();
    assert_eq!(
        harness.push(|at| Item::SecureDesktop { at }),
        [Output::End {
            reason: EndReason::SecureDesktop,
            detail: None,
        }]
    );
}

#[test]
fn host_reports_pass_through() {
    let mut harness = Harness::new();
    assert_eq!(
        harness.push(|_| Item::Host(HostReport::Locked)),
        [Output::Host(HostReport::Locked)]
    );
}

#[test]
fn an_overflow_ends_capture_as_failed() {
    let mut harness = Harness::new();
    harness.key(down(A), true);
    let mut out = Vec::new();
    harness.stream.overflowed(&mut out);
    assert!(matches!(
        out.as_slice(),
        [Output::End {
            reason: EndReason::Failed,
            detail: Some(_),
        }]
    ));
    assert_eq!(
        harness.key(down(A), true),
        [captured(key_event(KEY_A, KeyAction::Press), harness.now)]
    );
}

#[test]
fn a_key_without_an_evdev_code_is_reported_unmapped() {
    let mut harness = Harness::new();
    // A prefixed left shift is the fake shift around some extended keys.
    let fake_shift = HookKey {
        vk: 0xa0,
        scan: 0x2a,
        extended: true,
        up: false,
    };
    assert_eq!(
        harness.key(fake_shift, true),
        [Output::Unmapped(fake_shift)]
    );
    // An escape sequence's part has no virtual key and reports nothing.
    let part = HookKey {
        vk: 0xff,
        scan: 0x1d,
        extended: false,
        up: false,
    };
    assert_eq!(harness.key(part, true), []);
}

fn hook_key(vk: u32, scan: u32, extended: bool) -> HookKey {
    HookKey {
        vk,
        scan,
        extended,
        up: false,
    }
}

#[test]
fn keys_convert_through_their_scan_codes() {
    assert_eq!(key_code(A), Some(KEY_A));
    // Right Control.
    assert_eq!(
        key_code(hook_key(0xa3, 0x1d, true)),
        Some(KeyCode::RIGHT_CTRL)
    );
    // Left Control.
    assert_eq!(
        key_code(hook_key(0xa2, 0x1d, false)),
        Some(KeyCode::LEFT_CTRL)
    );
    // Keypad Enter and Enter.
    assert_eq!(key_code(hook_key(0x0d, 0x1c, true)), Some(KeyCode::new(96)));
    assert_eq!(
        key_code(hook_key(0x0d, 0x1c, false)),
        Some(KeyCode::new(28))
    );
}

#[test]
fn keys_that_windows_reports_unlike_the_keyboard_convert_by_virtual_key() {
    // Num Lock arrives prefixed, and Pause under Num Lock's scan code.
    assert_eq!(
        key_code(hook_key(0x90, 0x45, true)),
        Some(KeyCode::NUM_LOCK)
    );
    assert_eq!(key_code(hook_key(0x13, 0x45, false)), Some(KEY_PAUSE));
    // Ctrl+Pause.
    assert_eq!(key_code(hook_key(0x03, 0x46, true)), Some(KEY_PAUSE));
    // Ctrl+Scroll Lock is also `VK_CANCEL`, unprefixed, and stays Scroll Lock.
    assert_eq!(
        key_code(hook_key(0x03, 0x46, false)),
        Some(KeyCode::new(70))
    );
    // Print Screen, alone and with Alt held.
    assert_eq!(key_code(hook_key(0x2c, 0x37, true)), Some(KEY_SYSRQ));
    assert_eq!(key_code(hook_key(0x2c, 0x54, false)), Some(KEY_SYSRQ));
    // Right Shift with the extended flag some keyboards set.
    assert_eq!(
        key_code(hook_key(0xa1, 0x36, true)),
        Some(KeyCode::RIGHT_SHIFT)
    );
    assert_eq!(
        key_code(hook_key(0xa1, 0x36, false)),
        Some(KeyCode::RIGHT_SHIFT)
    );
    // The keypad's asterisk shares Print Screen's scan code without the prefix.
    assert_eq!(
        key_code(hook_key(0x6a, 0x37, false)),
        Some(KeyCode::new(55))
    );
}

#[test]
fn a_hook_passes_through_while_not_grabbed() {
    let mut held = HostHeld::default();
    let key = HookInput::Key(0x41);
    assert!(!held.swallows(key, true, false));
    assert!(!held.swallows(key, false, false));
}

#[test]
fn a_hook_swallows_everything_pressed_while_grabbed() {
    let mut held = HostHeld::default();
    let button = HookInput::Button(HookButton::X2);
    assert!(held.swallows(button, true, true));
    assert!(held.swallows(button, false, true));
    // A release after the grab ends reaches the host, which ignores it.
    assert!(held.swallows(button, true, true));
    assert!(!held.swallows(button, false, false));
}

#[test]
fn a_release_of_a_press_the_host_saw_passes_through_a_grab() {
    let mut held = HostHeld::default();
    for input in [
        HookInput::Key(0x41),
        HookInput::Key(0xfe),
        HookInput::Button(HookButton::Left),
    ] {
        assert!(!held.swallows(input, true, false), "{input:?}");
        // The key repeats while grabbed; the host already holds it.
        assert!(held.swallows(input, true, true), "{input:?}");
        assert!(!held.swallows(input, false, true), "{input:?}");
        // Its next press while grabbed is captured, release and all.
        assert!(held.swallows(input, true, true), "{input:?}");
        assert!(held.swallows(input, false, true), "{input:?}");
    }
}

#[test]
fn holding_one_input_does_not_pass_another_through_a_grab() {
    let mut held = HostHeld::default();
    assert!(!held.swallows(HookInput::Key(0x41), true, false));
    assert!(held.swallows(HookInput::Key(0x42), false, true));
    assert!(held.swallows(HookInput::Button(HookButton::Right), false, true));
    // A virtual-key code outside a byte is never recorded.
    assert!(!held.swallows(HookInput::Key(0x1_0041), true, false));
    assert!(held.swallows(HookInput::Key(0x1_0041), false, true));
}

#[test]
fn clearing_forgets_what_the_host_holds() {
    let mut held = HostHeld::default();
    assert!(!held.swallows(HookInput::Key(0x41), true, false));
    held.clear();
    assert!(held.swallows(HookInput::Key(0x41), false, true));
}

#[test]
fn a_grab_stops_swallowing_once_the_worker_stops_responding_and_says_so_once() {
    use crate::input_capture::heartbeat::{Heartbeat, WORKER_TIMEOUT};

    let start = Instant::now();
    let grab = HookGrab::new(Heartbeat::new(start, WORKER_TIMEOUT));
    assert!(!grab.swallowing(start), "nothing is grabbed yet");

    grab.grab();
    assert!(grab.swallowing(start + WORKER_TIMEOUT / 2));
    assert!(!grab.take_took_back());

    assert!(!grab.swallowing(start + WORKER_TIMEOUT));
    assert!(!grab.grabbed(), "the hook released capture itself");
    assert!(grab.take_took_back());
    assert!(!grab.swallowing(start + WORKER_TIMEOUT * 2));
    assert!(!grab.take_took_back(), "the release is reported once");

    grab.release();
    assert!(
        !grab.take_took_back(),
        "a release by the worker is not reported"
    );
}
