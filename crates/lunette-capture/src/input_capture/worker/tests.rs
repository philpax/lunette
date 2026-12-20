#![expect(
    clippy::expect_used,
    reason = "a failed expectation is how a test reports a failure; the ban is on production code"
)]

use std::time::{Duration, Instant};

use pretty_assertions::assert_eq;

use super::*;
use crate::input_capture::{
    CaptureState, EndReason, Grab, KeyAction, KeyCode, STALL_TIMEOUT, SourceKind, TimedEvent,
    fake::{FakeClock, FakeInhibitor, FakeSource},
    state::Activation,
};

struct Harness {
    worker: Worker,
    clock: FakeClock,
    source: FakeSource,
    inhibitor: FakeInhibitor,
    deliveries: Arc<DeliveryQueue>,
}

impl Harness {
    fn new() -> Self {
        let inhibitor = FakeInhibitor::default();
        Self::with_inhibitor(inhibitor.clone(), Box::new(inhibitor))
    }

    /// A worker whose idle inhibitor is `inhibiting`, and `inhibitor` the
    /// fake that records what it was asked, where the two differ.
    fn with_inhibitor(inhibitor: FakeInhibitor, inhibiting: Box<dyn IdleInhibitor>) -> Self {
        let (_reporter, inbox) = channel();
        let source = FakeSource::new(SourceKind::Evdev, Activation::Request);
        let clock = FakeClock::new();
        let (worker, _receiver, deliveries) = Worker::new(WorkerConfig {
            inbox,
            source: Some(Box::new(source.clone())),
            availability: Availability::default(),
            inhibitor: inhibiting,
            clock: Box::new(clock.clone()),
            toggle: Some(Toggle::new(KeyCode::RIGHT_CTRL)),
        })
        .expect("the worker");
        Self {
            worker,
            clock,
            source,
            inhibitor,
            deliveries,
        }
    }

    fn changes(&self) -> Vec<CaptureChange> {
        self.deliveries
            .drain()
            .into_iter()
            .filter_map(|delivery| match delivery {
                Delivery::Changed(change) => Some(change),
                Delivery::Input(_) => None,
            })
            .collect()
    }
}

#[test]
fn a_start_grabs_inhibits_idle_and_reports_the_change() {
    let mut harness = Harness::new();
    harness.worker.handle(Message::Frame(Presence::Visible));
    harness.worker.handle(Message::Start);

    assert!(harness.source.log().lock().grabbed);
    harness.inhibitor.wait_until(true);
    assert_eq!(
        harness.changes(),
        [
            CaptureChange::Pending {
                source: SourceKind::Evdev
            },
            CaptureChange::Started {
                source: SourceKind::Evdev
            },
        ]
    );
}

#[test]
fn a_stalled_frame_releases_under_paused_time() {
    let mut harness = Harness::new();
    harness.worker.handle(Message::Frame(Presence::Visible));
    harness.worker.handle(Message::Start);
    harness.changes();

    harness.clock.advance(STALL_TIMEOUT);
    harness.worker.step(Input::Tick);

    assert!(!harness.source.log().lock().grabbed);
    harness.inhibitor.wait_until(false);
    assert_eq!(
        harness.changes(),
        [CaptureChange::Ended {
            source: SourceKind::Evdev,
            reason: EndReason::Stall,
            detail: None,
        }]
    );
}

#[test]
fn a_stream_of_input_does_not_hide_a_stall() {
    let mut harness = Harness::new();
    harness.worker.handle(Message::Frame(Presence::Visible));
    harness.worker.handle(Message::Start);
    harness.changes();

    harness.clock.advance(STALL_TIMEOUT);
    harness
        .worker
        .handle(Message::Source(SourceReport::Captured(TimedEvent::new(
            CapturedEvent::Motion { dx: 1.0, dy: 1.0 },
            Instant::now(),
        ))));

    assert_eq!(
        harness.changes().last().map(CaptureChange::state),
        Some(CaptureState::Inactive)
    );
}

#[test]
fn a_full_delivery_queue_releases_capture() {
    let mut harness = Harness::new();
    harness.worker.handle(Message::Frame(Presence::Visible));
    harness.worker.handle(Message::Start);
    harness.changes();

    // Alternating presses of two keys never coalesce, so they fill the queue.
    for index in 0..=DELIVERY_CAPACITY {
        let key = KeyCode::new(if index % 2 == 0 { 30 } else { 31 });
        let action = if index % 4 < 2 {
            KeyAction::Press
        } else {
            KeyAction::Release
        };
        harness.worker.handle(Message::Frame(Presence::Visible));
        harness
            .worker
            .handle(Message::Source(SourceReport::Captured(TimedEvent::new(
                CapturedEvent::Key { key, action },
                Instant::now(),
            ))));
    }

    assert!(!harness.source.log().lock().grabbed);
    assert_eq!(
        harness.changes().last(),
        Some(&CaptureChange::Ended {
            source: SourceKind::Evdev,
            reason: EndReason::Stall,
            detail: None,
        })
    );
}

#[test]
fn a_grab_answered_held_retries_after_the_next_release() {
    let mut harness = Harness::new();
    harness
        .source
        .log()
        .lock()
        .answers
        .push_back(Ok(Grab::Held(Vec::new())));
    harness.worker.handle(Message::Frame(Presence::Visible));
    harness.worker.handle(Message::Start);
    assert!(!harness.source.log().lock().grabbed);

    harness
        .worker
        .handle(Message::Source(SourceReport::Observed(TimedEvent::new(
            CapturedEvent::Key {
                key: KeyCode::new(30),
                action: KeyAction::Release,
            },
            Instant::now(),
        ))));

    let log = harness.source.log();
    let log = log.lock();
    assert_eq!(log.grabs, 2);
    assert!(log.grabbed);
}

#[test]
fn shutdown_releases_the_devices() {
    let mut harness = Harness::new();
    harness.worker.handle(Message::Frame(Presence::Visible));
    harness.worker.handle(Message::Start);

    harness.worker.handle(Message::Shutdown);

    assert!(!harness.source.log().lock().grabbed);
    harness.inhibitor.wait_until(false);
}

/// An inhibitor whose inhibit does not answer until the test lets it, as a
/// host service that does not answer.
struct Unanswered {
    answer: mpsc::Receiver<()>,
}

impl IdleInhibitor for Unanswered {
    fn inhibit(&mut self) -> Result<(), crate::input_capture::InhibitError> {
        let _ = self.answer.recv();
        Ok(())
    }

    fn allow(&mut self) {}
}

#[test]
fn an_inhibitor_that_does_not_answer_holds_up_neither_a_start_nor_the_toggle() {
    let (answer, waiting) = mpsc::channel();
    let mut harness = Harness::with_inhibitor(
        FakeInhibitor::default(),
        Box::new(Unanswered { answer: waiting }),
    );
    harness.worker.handle(Message::Frame(Presence::Visible));
    harness.worker.handle(Message::Start);
    assert_eq!(
        harness.changes().last(),
        Some(&CaptureChange::Started {
            source: SourceKind::Evdev
        })
    );

    let now = harness.clock.now();
    for action in [KeyAction::Press, KeyAction::Release] {
        harness
            .worker
            .handle(Message::Source(SourceReport::Captured(TimedEvent::new(
                CapturedEvent::Key {
                    key: KeyCode::RIGHT_CTRL,
                    action,
                },
                now,
            ))));
    }
    assert!(!harness.source.log().lock().grabbed);
    assert_eq!(
        harness.changes(),
        [CaptureChange::Ended {
            source: SourceKind::Evdev,
            reason: EndReason::Toggle,
            detail: None,
        }]
    );
    drop(answer);
}

#[test]
fn motion_and_wheel_coalesce_and_keys_keep_their_order() {
    let queue = DeliveryQueue::new(8);
    let a = CapturedEvent::Key {
        key: KeyCode::new(30),
        action: KeyAction::Press,
    };
    for delivery in [
        Delivery::Input(CapturedEvent::Motion { dx: 1.0, dy: 2.0 }),
        Delivery::Input(CapturedEvent::Motion { dx: 3.0, dy: -1.0 }),
        Delivery::Input(a),
        Delivery::Input(CapturedEvent::Motion { dx: 1.0, dy: 0.0 }),
        Delivery::Input(CapturedEvent::Wheel { dx: 0.0, dy: 1.0 }),
        Delivery::Input(CapturedEvent::Wheel { dx: 0.0, dy: 0.5 }),
    ] {
        assert!(queue.push(delivery));
    }

    assert_eq!(
        queue.drain(),
        [
            Delivery::Input(CapturedEvent::Motion { dx: 4.0, dy: 1.0 }),
            Delivery::Input(a),
            Delivery::Input(CapturedEvent::Motion { dx: 1.0, dy: 0.0 }),
            Delivery::Input(CapturedEvent::Wheel { dx: 0.0, dy: 1.5 }),
        ]
    );
}

#[test]
fn a_full_queue_still_accepts_releases_and_changes() {
    let queue = DeliveryQueue::new(1);
    let press = |code| CapturedEvent::Key {
        key: KeyCode::new(code),
        action: KeyAction::Press,
    };
    assert!(queue.push(Delivery::Input(press(30))));
    assert!(!queue.push(Delivery::Input(press(31))));
    assert!(queue.push(Delivery::Input(CapturedEvent::Key {
        key: KeyCode::new(30),
        action: KeyAction::Release,
    })));
    assert!(queue.push(Delivery::Changed(CaptureChange::Refused {
        reason: crate::input_capture::Refusal::Hidden,
    })));
    assert_eq!(queue.drain().len(), 3);
}

/// Polls the handle until `done` accepts what it delivered, or fails after a bound.
fn wait_for(handle: &CaptureHandle, mut done: impl FnMut(&[Delivery]) -> bool) -> Vec<Delivery> {
    let deadline = Instant::now() + Duration::from_secs(10);
    let mut seen = Vec::new();
    loop {
        seen.extend(handle.drain());
        if done(&seen) {
            return seen;
        }
        assert!(
            Instant::now() < deadline,
            "capture never delivered: {seen:?}"
        );
        thread::yield_now();
    }
}

#[test]
fn the_worker_thread_captures_through_a_reporter_and_releases_when_dropped() {
    let (reporter, inbox) = channel();
    let source = FakeSource::new(SourceKind::Evdev, Activation::Request);
    let log = source.log();
    let handle = CaptureHandle::spawn(WorkerConfig {
        inbox,
        source: Some(Box::new(source)),
        availability: Availability::default(),
        inhibitor: Box::new(FakeInhibitor::default()),
        clock: Box::new(SystemClock),
        toggle: Some(Toggle::new(KeyCode::RIGHT_CTRL)),
    })
    .expect("the worker thread");

    handle.frame(Presence::Simulator);
    handle.request_start();
    wait_for(&handle, |seen| {
        seen.iter()
            .any(|delivery| matches!(delivery, Delivery::Changed(CaptureChange::Started { .. })))
    });

    let motion = CapturedEvent::Motion { dx: 2.0, dy: 0.0 };
    assert!(reporter.source(SourceReport::Captured(TimedEvent::new(
        motion,
        Instant::now()
    ))));
    handle.frame(Presence::Simulator);
    let seen = wait_for(&handle, |seen| !seen.is_empty());
    assert_eq!(seen, [Delivery::Input(motion)]);

    drop(handle);
    assert!(!log.lock().grabbed);
    assert!(!reporter.source(SourceReport::Captured(TimedEvent::new(
        motion,
        Instant::now()
    ))));
}

/// A source whose release panics, which kills the worker thread.
struct DyingSource;

impl CaptureSource for DyingSource {
    fn kind(&self) -> SourceKind {
        SourceKind::Evdev
    }

    fn activation(&self) -> Activation {
        Activation::Request
    }

    fn grab(&mut self) -> Result<Grab, crate::input_capture::SourceError> {
        Ok(Grab::Grabbed)
    }

    fn release(&mut self) {
        panic!("the source fails as the worker releases it");
    }
}

#[test]
fn a_worker_that_dies_still_ends_capture_with_the_releases() {
    let (reporter, inbox) = channel();
    let handle = CaptureHandle::spawn(WorkerConfig {
        inbox,
        source: Some(Box::new(DyingSource)),
        availability: Availability::default(),
        inhibitor: Box::new(FakeInhibitor::default()),
        clock: Box::new(SystemClock),
        toggle: None,
    })
    .expect("the worker thread");
    handle.frame(Presence::Simulator);
    handle.request_start();
    wait_for(&handle, |seen| {
        seen.iter()
            .any(|delivery| matches!(delivery, Delivery::Changed(CaptureChange::Started { .. })))
    });
    let a = CapturedEvent::Key {
        key: KeyCode::new(30),
        action: KeyAction::Press,
    };
    assert!(reporter.source(SourceReport::Captured(TimedEvent::new(a, Instant::now()))));
    handle.frame(Presence::Simulator);
    wait_for(&handle, |seen| seen.contains(&Delivery::Input(a)));

    // The release kills the worker before it delivers anything.
    handle.request_stop();
    let seen = wait_for(&handle, |seen| !seen.is_empty());
    assert_eq!(
        seen,
        [
            Delivery::Input(CapturedEvent::Key {
                key: KeyCode::new(30),
                action: KeyAction::Release,
            }),
            Delivery::Changed(CaptureChange::Ended {
                source: SourceKind::Evdev,
                reason: EndReason::Failed,
                detail: Some("the capture worker stopped".to_owned()),
            }),
        ]
    );
    handle.frame(Presence::Simulator);
    assert_eq!(handle.drain(), [], "the end is delivered once");
}

/// A source whose drop joins a thread that reports until the inbox closes, as a
/// platform source joins its reading thread.
struct FloodingSource {
    thread: Option<std::thread::JoinHandle<()>>,
}

impl CaptureSource for FloodingSource {
    fn kind(&self) -> SourceKind {
        SourceKind::Evdev
    }

    fn activation(&self) -> Activation {
        Activation::Request
    }

    fn grab(&mut self) -> Result<Grab, crate::input_capture::SourceError> {
        Ok(Grab::Grabbed)
    }

    fn release(&mut self) {}
}

impl Drop for FloodingSource {
    fn drop(&mut self) {
        if let Some(thread) = self.thread.take() {
            thread.join().expect("the reporting thread");
        }
    }
}

#[test]
fn a_reading_thread_blocked_on_a_full_inbox_exits_when_the_worker_stops() {
    let (reporter, inbox) = channel();
    let motion = CapturedEvent::Motion { dx: 1.0, dy: 0.0 };
    // Once the worker stops reading, the inbox fills and the send blocks until
    // the inbox closes.
    let flood = std::thread::spawn(move || {
        while reporter.source(SourceReport::Observed(TimedEvent::new(
            motion,
            Instant::now(),
        ))) {}
    });
    let handle = CaptureHandle::spawn(WorkerConfig {
        inbox,
        source: Some(Box::new(FloodingSource {
            thread: Some(flood),
        })),
        availability: Availability::default(),
        inhibitor: Box::new(FakeInhibitor::default()),
        clock: Box::new(SystemClock),
        toggle: None,
    })
    .expect("the worker thread");

    // Returns once the worker has dropped the source, which joined the thread.
    drop(handle);
}
