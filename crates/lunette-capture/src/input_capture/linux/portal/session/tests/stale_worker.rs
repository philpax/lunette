use std::sync::mpsc;

use pretty_assertions::assert_eq;

use super::*;
use crate::input_capture::{
    NoInjection,
    heartbeat::{Heartbeat, WORKER_TIMEOUT},
};

const TOOK_BACK: &str =
    "the capture worker stopped responding, so the portal source released capture";

fn release_call() -> Call {
    Call::Release(Some(5), Some((2880.0, 540.0)))
}

/// Pumps a session that has nothing to read.
fn pump_idle(session: &mut Session<FakeBus>, out: &mut Reports) -> Flow {
    pump(
        session,
        &mut FakeEi::default(),
        &Control::default(),
        out,
        clock,
    )
}

#[test]
fn a_stale_worker_gets_the_capture_released_and_is_told_when_it_responds() {
    let bus = FakeBus::default();
    let mut out = Reports::default();
    let mut session = capturing(&bus, &mut out);

    out.stale = true;
    out.full = true;
    assert_eq!(pump_idle(&mut session, &mut out), Flow::Continue);
    assert_eq!(
        bus.calls(),
        [release_call()],
        "the compositor lets go with the worker hung"
    );
    assert_eq!(out.take(), Vec::new(), "a full inbox takes no report");

    assert_eq!(pump_idle(&mut session, &mut out), Flow::Continue);
    assert_eq!(bus.calls(), [release_call()], "the release is asked once");

    out.stale = false;
    out.full = false;
    assert_eq!(pump_idle(&mut session, &mut out), Flow::Continue);
    assert_eq!(
        out.take(),
        vec![ended(EndReason::Failed, Some(TOOK_BACK))],
        "the worker learns of the end when it responds"
    );
    assert_eq!(pump_idle(&mut session, &mut out), Flow::Continue);
    assert_eq!(out.take(), Vec::new(), "the end is reported once");
}

#[test]
fn a_stale_worker_with_room_in_its_inbox_is_told_at_once() {
    let bus = FakeBus::default();
    let mut out = Reports::default();
    let mut session = capturing(&bus, &mut out);

    out.stale = true;
    assert_eq!(pump_idle(&mut session, &mut out), Flow::Continue);
    assert_eq!(bus.calls(), [release_call()]);
    assert_eq!(out.take(), vec![ended(EndReason::Failed, Some(TOOK_BACK))]);
}

#[test]
fn a_worker_that_responds_keeps_its_capture() {
    let bus = FakeBus::default();
    let mut out = Reports::default();
    let mut session = capturing(&bus, &mut out);

    out.full = true;
    assert_eq!(pump_idle(&mut session, &mut out), Flow::Continue);
    assert_eq!(
        bus.calls(),
        Vec::new(),
        "a full inbox alone releases nothing"
    );
    assert_eq!(out.take(), Vec::new());
}

#[test]
fn an_activation_while_the_worker_is_stale_is_released_at_once() {
    let bus = FakeBus::default();
    let mut session = open(&bus);
    let mut out = Reports {
        stale: true,
        full: true,
        ..Reports::default()
    };
    let mut ei = FakeEi {
        reads: VecDeque::from([vec![EiInput::StartEmulating { device: 1 }, key(30, true)]]),
    };
    bus.send(activated(5));
    assert_eq!(
        pump(&mut session, &mut ei, &Control::default(), &mut out, clock),
        Flow::Continue
    );
    assert_eq!(
        bus.calls(),
        [release_call()],
        "the user's input is not held for a hung worker"
    );
    assert_eq!(out.take(), Vec::new());
}

#[test]
fn input_a_stale_worker_cannot_take_never_reaches_it_after_it_recovers() {
    let bus = FakeBus::default();
    let mut out = Reports::default();
    let mut session = capturing(&bus, &mut out);

    out.stale = true;
    out.full = true;
    let mut ei = FakeEi {
        reads: VecDeque::from([vec![key(30, true)], vec![key(30, false)]]),
    };
    let control = Control::default();
    assert_eq!(
        pump(&mut session, &mut ei, &control, &mut out, clock),
        Flow::Continue
    );
    out.stale = false;
    out.full = false;
    assert_eq!(
        pump(&mut session, &mut ei, &control, &mut out, clock),
        Flow::Continue
    );
    assert_eq!(
        out.take(),
        vec![ended(EndReason::Failed, Some(TOOK_BACK))],
        "no input follows the end"
    );
}

#[test]
fn a_stale_worker_with_a_compositor_that_will_not_let_go_closes_the_session() {
    let bus = FakeBus::with(|portal| {
        portal.failing = vec![failing(Method::Release), failing(Method::Disable)];
    });
    let mut out = Reports::default();
    let mut session = capturing(&bus, &mut out);

    out.stale = true;
    assert_eq!(pump_idle(&mut session, &mut out), Flow::Stop);
    assert_eq!(bus.calls().last(), Some(&Call::Close));
    assert_eq!(
        out.take().len(),
        1,
        "only the close is reported, not a second end"
    );
}

/// A reporter whose inbox holds one message, with the heartbeat given.
fn reporter_with_full_inbox(
    heartbeat: Heartbeat,
) -> (
    Reporter,
    mpsc::Receiver<crate::input_capture::worker::Message>,
) {
    let (sender, receiver) = mpsc::sync_channel(1);
    let reporter = Reporter::new(sender, heartbeat, Arc::new(NoInjection), 1);
    assert!(reporter.source(SourceReport::Activated));
    (reporter, receiver)
}

#[test]
fn a_full_inbox_hands_the_report_back_once_the_worker_is_stale() {
    let (mut reporter, receiver) =
        reporter_with_full_inbox(Heartbeat::new(Instant::now(), Duration::ZERO));
    assert!(Report::worker_stale(&reporter));
    assert!(matches!(
        reporter.report(SourceReport::Activated),
        Err(Unsent::Full(SourceReport::Activated))
    ));
    drop(receiver);
}

#[test]
fn a_full_inbox_takes_the_report_once_a_responsive_worker_makes_room() {
    let (mut reporter, receiver) =
        reporter_with_full_inbox(Heartbeat::new(Instant::now(), WORKER_TIMEOUT));
    assert!(!Report::worker_stale(&reporter));
    thread::scope(|scope| {
        scope.spawn(move || {
            assert!(
                receiver.recv().is_ok(),
                "the worker takes the first message"
            );
            assert!(receiver.recv().is_ok(), "and then the one that waited");
        });
        assert!(reporter.report(SourceReport::Activated).is_ok());
    });
}

#[test]
fn a_stopped_worker_is_reported_as_gone() {
    let (mut reporter, receiver) =
        reporter_with_full_inbox(Heartbeat::new(Instant::now(), WORKER_TIMEOUT));
    drop(receiver);
    assert!(matches!(
        reporter.report(SourceReport::Activated),
        Err(Unsent::Stopped)
    ));
}
