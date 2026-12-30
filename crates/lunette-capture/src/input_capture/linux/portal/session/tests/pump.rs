use pretty_assertions::assert_eq;

use super::*;

#[test]
fn a_pump_reports_signals_before_input_and_carries_out_a_release() {
    let bus = FakeBus::default();
    let mut session = open(&bus);
    let mut ei = FakeEi {
        reads: VecDeque::from([vec![EiInput::StartEmulating { device: 1 }, key(30, true)]]),
    };
    let control = Control::default();
    let mut out = Reports::default();
    bus.send(activated(7));
    assert_eq!(
        pump(&mut session, &mut ei, &control, &mut out, clock),
        Flow::Continue
    );
    assert_eq!(
        out.take(),
        vec![SourceReport::Activated, captured_key(30, KeyAction::Press)]
    );

    control.request_release();
    ei.reads.push_back(vec![key(30, false)]);
    assert_eq!(
        pump(&mut session, &mut ei, &control, &mut out, clock),
        Flow::Continue
    );
    assert_eq!(
        bus.calls(),
        vec![Call::Release(Some(7), Some((2880.0, 540.0)))]
    );
    assert_eq!(
        out.take(),
        Vec::new(),
        "input after a release is not captured"
    );
}

#[test]
fn a_pump_stops_when_asked_after_releasing() {
    let bus = FakeBus::default();
    let mut session = open(&bus);
    let mut out = Reports::default();
    session.signal(activated(7), &mut out);
    let control = Control::default();
    control.request_release();
    control.request_stop();
    assert_eq!(
        pump(
            &mut session,
            &mut FakeEi::default(),
            &control,
            &mut out,
            clock
        ),
        Flow::Stop
    );
    assert_eq!(
        bus.calls(),
        vec![Call::Release(Some(7), Some((2880.0, 540.0)))]
    );
}

#[test]
fn a_pump_stops_when_the_bus_or_the_worker_is_gone() {
    let bus = FakeBus::default();
    let mut session = open(&bus);
    let mut out = Reports::default();
    session.signal(activated(7), &mut out);
    bus.0.lock().disconnected = true;
    let control = Control::default();
    assert_eq!(
        pump(
            &mut session,
            &mut FakeEi::default(),
            &control,
            &mut out,
            clock
        ),
        Flow::Stop
    );
    assert_eq!(
        out.take().last(),
        Some(&ended(
            EndReason::Failed,
            Some("receiving portal signals: the bus connection closed")
        ))
    );

    let bus = FakeBus::default();
    let mut session = open(&bus);
    let mut out = Reports {
        stopped: true,
        ..Reports::default()
    };
    bus.send(activated(1));
    assert_eq!(
        pump(
            &mut session,
            &mut FakeEi::default(),
            &control,
            &mut out,
            clock
        ),
        Flow::Stop
    );
}

#[test]
fn a_newer_zone_set_supersedes_across_the_wrap() {
    assert!(supersedes(8, 7));
    assert!(!supersedes(7, 7));
    assert!(!supersedes(7, 8));
    assert!(supersedes(2, u32::MAX - 1));
    assert!(!supersedes(u32::MAX - 1, 2));
}
