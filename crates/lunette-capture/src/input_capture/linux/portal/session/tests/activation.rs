use pretty_assertions::assert_eq;

use super::*;

#[test]
fn an_activation_reports_before_its_input_and_a_deactivation_ends_it() {
    let bus = FakeBus::default();
    let mut session = open(&bus);
    let mut out = Reports::default();
    assert_eq!(session.signal(activated(5), &mut out), Flow::Continue);
    assert_eq!(
        session.ei(EiInput::StartEmulating { device: 3 }, &clock(), &mut out),
        Flow::Continue
    );
    session.ei(key(30, true), &clock(), &mut out);
    session.ei(
        input(RawInput::Button {
            button: 0x110,
            pressed: true,
        }),
        &clock(),
        &mut out,
    );
    session.ei(
        input(RawInput::Motion { dx: 2.0, dy: 1.0 }),
        &clock(),
        &mut out,
    );
    session.signal(deactivated(5), &mut out);
    assert_eq!(
        out.take(),
        vec![
            SourceReport::Activated,
            captured_key(30, KeyAction::Press),
            captured(CapturedEvent::Button {
                button: ButtonCode::LEFT,
                pressed: true
            }),
            captured(CapturedEvent::Motion { dx: 2.0, dy: 1.0 }),
            ended(EndReason::Deactivated, None),
        ]
    );
    assert_eq!(bus.calls(), Vec::new());
}

#[test]
fn input_that_precedes_the_activation_signal_follows_it() {
    let bus = FakeBus::default();
    let mut session = open(&bus);
    let mut out = Reports::default();
    // Input from a device that is not emulating is not captured input.
    session.ei(key(1, true), &clock(), &mut out);
    session.ei(EiInput::StartEmulating { device: 3 }, &clock(), &mut out);
    session.ei(key(30, true), &clock(), &mut out);
    session.ei(key(30, false), &clock(), &mut out);
    assert_eq!(out.take(), Vec::new());
    session.signal(activated(5), &mut out);
    assert_eq!(
        out.take(),
        vec![
            SourceReport::Activated,
            captured_key(30, KeyAction::Press),
            captured_key(30, KeyAction::Release),
        ]
    );
}

#[test]
fn input_after_a_release_is_discarded_when_the_devices_stop() {
    let bus = FakeBus::default();
    let mut session = open(&bus);
    let mut out = Reports::default();
    session.signal(activated(5), &mut out);
    session.ei(EiInput::StartEmulating { device: 3 }, &clock(), &mut out);
    session.ei(EiInput::StartEmulating { device: 4 }, &clock(), &mut out);
    session.release(clock().instant(), &mut out);
    session.ei(key(30, true), &clock(), &mut out);
    session.ei(EiInput::StopEmulating { device: 3 }, &clock(), &mut out);
    session.ei(EiInput::DeviceRemoved { device: 4 }, &clock(), &mut out);
    session.ei(EiInput::StartEmulating { device: 3 }, &clock(), &mut out);
    session.ei(key(31, true), &clock(), &mut out);
    session.signal(activated(6), &mut out);
    assert_eq!(
        out.take(),
        vec![
            SourceReport::Activated,
            SourceReport::Activated,
            captured_key(31, KeyAction::Press),
        ]
    );
}
#[test]
fn the_end_of_an_earlier_activation_is_ignored() {
    let bus = FakeBus::default();
    let mut session = open(&bus);
    let mut out = Reports::default();
    session.signal(activated(9), &mut out);
    session.signal(deactivated(8), &mut out);
    session.ei(EiInput::StartEmulating { device: 1 }, &clock(), &mut out);
    session.ei(key(30, true), &clock(), &mut out);
    session.signal(deactivated(9), &mut out);
    session.signal(deactivated(9), &mut out);
    assert_eq!(
        out.take(),
        vec![
            SourceReport::Activated,
            captured_key(30, KeyAction::Press),
            ended(EndReason::Deactivated, None),
        ]
    );
}
