#![expect(
    clippy::expect_used,
    reason = "a failed expectation is how a test reports a failure; the ban is on production code"
)]

use std::time::{Duration, Instant};

use pretty_assertions::assert_eq;

use super::*;
use crate::input_capture::{
    CaptureSource, Chord, Grab, KeyAction, KeyCode, Locks, NoInjection, Refusal, STALL_TIMEOUT,
    SourceKind, SourceReport, Waiting,
    fake::{FakeClock, FakeInhibitor, FakeSource, FakeSourceLog},
    state::{Activation, HostCondition},
};

/// How long a test waits for another thread before it fails.
const PATIENCE: Duration = Duration::from_secs(10);

/// A worker driven by hand, without its thread. The opening threads are real,
/// so a test takes their answers from the inbox.
struct Harness {
    worker: Worker,
    receiver: Receiver<Message>,
    clock: FakeClock,
    log: Arc<Mutex<FakeSourceLog>>,
    inhibitor: FakeInhibitor,
}

impl Harness {
    fn new() -> Self {
        let inhibitor = FakeInhibitor::default();
        Self::with_inhibitor(inhibitor.clone(), Box::new(inhibitor))
    }

    /// A worker whose idle inhibitor is `inhibiting`, and `inhibitor` the
    /// fake that records what it was asked, where the two differ.
    fn with_inhibitor(inhibitor: FakeInhibitor, inhibiting: Box<dyn IdleInhibitor>) -> Self {
        let source = FakeSource::new(SourceKind::Evdev, Activation::Request);
        let clock = FakeClock::new();
        let (mut worker, receiver) = Worker::new(WorkerConfig {
            opener: source.opener(),
            injection: source.injection(),
            inhibitor: inhibiting,
            clock: Box::new(clock.clone()),
        })
        .expect("the worker");
        worker.handle(Message::Frame(Presence::Visible));
        Self {
            worker,
            receiver,
            clock,
            log: source.log(),
            inhibitor,
        }
    }

    /// Requests a start, and hands the worker what the opening thread
    /// answers.
    fn start(&mut self) {
        self.worker.handle(Message::Start);
        let opened = self
            .receiver
            .recv_timeout(PATIENCE)
            .expect("the opening thread answers");
        self.worker.handle(opened);
    }

    fn captured(&mut self, event: CapturedEvent) {
        let opening = self.worker.opening;
        self.worker.handle(Message::Report {
            opening,
            report: Report::Source(SourceReport::Captured(event)),
        });
    }

    fn observed(&mut self, event: CapturedEvent) {
        let opening = self.worker.opening;
        self.worker.handle(Message::Report {
            opening,
            report: Report::Source(SourceReport::Observed(event)),
        });
    }

    fn grabbed(&self) -> bool {
        self.log.lock().grabbed
    }

    /// Waits until the closing thread has closed the source.
    fn closed(&self) {
        let deadline = Instant::now() + PATIENCE;
        while self.log.lock().open {
            assert!(Instant::now() < deadline, "the source never closed");
            thread::yield_now();
        }
    }

    fn changes(&self) -> Vec<CaptureChange> {
        self.worker
            .deliveries
            .drain()
            .into_iter()
            .filter_map(|delivery| match delivery {
                Delivery::Changed(change) => Some(change),
                Delivery::Input(_) | Delivery::Listening(_) => None,
            })
            .collect()
    }
}

fn press(key: KeyCode) -> CapturedEvent {
    CapturedEvent::Key {
        key,
        action: KeyAction::Press,
    }
}

fn started() -> CaptureChange {
    CaptureChange::Started {
        source: SourceKind::Evdev,
        locks: Locks::default(),
    }
}

fn ended(reason: EndReason) -> CaptureChange {
    CaptureChange::Ended {
        reason,
        detail: None,
    }
}

#[test]
fn a_start_opens_grabs_and_inhibits_and_the_end_closes_the_source() {
    let mut harness = Harness::new();
    assert_eq!(harness.log.lock().opens, 0, "a frame opens nothing");
    harness.start();

    assert!(harness.grabbed());
    harness.inhibitor.wait_until(true);
    assert_eq!(
        harness.changes(),
        [
            CaptureChange::Pending(Waiting::Opening),
            CaptureChange::Pending(Waiting::Held),
            started(),
        ]
    );

    harness.worker.handle(Message::Stop);
    assert!(!harness.grabbed());
    harness.closed();
    harness.inhibitor.wait_until(false);
    assert_eq!(harness.changes(), [ended(EndReason::Request)]);
}

#[test]
fn a_locked_host_refuses_a_start_without_a_grab() {
    let mut harness = Harness::new();
    harness.log.lock().host = HostCondition {
        locked: true,
        inactive: false,
    };
    harness.start();

    assert_eq!(harness.log.lock().grabs, 0);
    harness.closed();
    assert_eq!(
        harness.changes().last(),
        Some(&CaptureChange::Refused(Refusal::Locked.into()))
    );
}

#[test]
fn input_reported_before_the_source_is_handed_over_is_handled_after_it() {
    let mut harness = Harness::new();
    harness.worker.handle(Message::Configure(CaptureSettings {
        listen: true,
        ..CaptureSettings::default()
    }));
    harness.worker.handle(Message::Frame(Presence::Visible));
    for key in Chord::default().keys() {
        harness.observed(press(key));
    }
    assert_eq!(harness.changes(), []);

    let opened = harness.receiver.recv_timeout(PATIENCE).expect("an answer");
    harness.worker.handle(opened);
    assert_eq!(harness.changes(), [CaptureChange::Pending(Waiting::Held)]);
}

#[test]
fn a_source_that_has_closed_is_no_longer_heard() {
    let mut harness = Harness::new();
    harness.start();
    let closed = harness.worker.opening;
    harness.worker.handle(Message::Stop);
    harness.start();
    harness.changes();

    harness.worker.handle(Message::Report {
        opening: closed,
        report: Report::Source(SourceReport::Ended {
            reason: EndReason::Failed,
            detail: None,
        }),
    });
    assert_eq!(harness.changes(), []);
    assert!(harness.grabbed());
}

#[test]
fn an_opener_that_panics_refuses_the_start() {
    let mut harness = Harness::new();
    harness.worker.opener = Arc::new(|_, _| panic!("the opener fails"));
    harness.start();
    assert_eq!(
        harness.changes().last(),
        Some(&CaptureChange::Refused(Refused::unavailable(Vec::new())))
    );
}

#[test]
fn a_stream_of_input_does_not_hide_a_stalled_frame() {
    let mut harness = Harness::new();
    harness.start();
    harness.changes();

    harness.clock.advance(STALL_TIMEOUT);
    harness.captured(CapturedEvent::Motion { dx: 1.0, dy: 1.0 });

    assert!(!harness.grabbed());
    harness.inhibitor.wait_until(false);
    assert_eq!(harness.changes(), [ended(EndReason::Stall)]);
}

#[test]
fn a_stalled_frame_releases_what_injection_holds_before_the_devices_go_back() {
    let mut harness = Harness::new();
    harness.start();
    assert!(harness.log.lock().injection_released.is_empty());

    harness.clock.advance(STALL_TIMEOUT);
    harness.worker.handle(Message::Frame(Presence::Visible));
    assert!(harness.grabbed(), "a frame that runs again is no stall");
    harness.clock.advance(STALL_TIMEOUT);
    harness.captured(CapturedEvent::Motion { dx: 1.0, dy: 1.0 });

    assert!(!harness.grabbed());
    assert_eq!(harness.log.lock().injection_released, [true]);
}

#[test]
fn a_start_that_gives_up_leaves_what_injection_holds() {
    let mut harness = Harness::new();
    harness
        .log
        .lock()
        .answers
        .push_back(Ok(Grab::Held(Vec::new())));
    harness.start();
    harness.worker.handle(Message::Stop);

    assert!(harness.log.lock().injection_released.is_empty());
}

#[test]
fn a_full_delivery_queue_releases_capture() {
    let mut harness = Harness::new();
    harness.start();
    harness.changes();

    // Alternating presses of two keys never coalesce, so they fill the queue.
    for index in 0..=DELIVERY_CAPACITY {
        let action = if index % 4 < 2 {
            KeyAction::Press
        } else {
            KeyAction::Release
        };
        harness.worker.handle(Message::Frame(Presence::Visible));
        harness.captured(CapturedEvent::Key {
            key: KeyCode::new(if index % 2 == 0 { 30 } else { 31 }),
            action,
        });
    }

    assert!(!harness.grabbed());
    assert_eq!(harness.changes().last(), Some(&ended(EndReason::Stall)));
}

#[test]
fn a_grab_answered_held_retries_after_the_next_release() {
    let mut harness = Harness::new();
    harness
        .log
        .lock()
        .answers
        .push_back(Ok(Grab::Held(Vec::new())));
    harness.start();
    assert!(!harness.grabbed());

    harness.observed(CapturedEvent::Key {
        key: KeyCode::new(30),
        action: KeyAction::Release,
    });

    assert_eq!(harness.log.lock().grabs, 2);
    assert!(harness.grabbed());
}

#[test]
fn shutdown_releases_the_devices() {
    let mut harness = Harness::new();
    harness.start();

    harness.worker.handle(Message::Shutdown);

    assert!(!harness.grabbed());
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
fn an_inhibitor_that_does_not_answer_holds_up_neither_a_start_nor_the_chord() {
    let (answer, waiting) = mpsc::channel();
    let mut harness = Harness::with_inhibitor(
        FakeInhibitor::default(),
        Box::new(Unanswered { answer: waiting }),
    );
    harness.start();
    assert_eq!(harness.changes().last(), Some(&started()));

    for key in Chord::default().keys() {
        harness.captured(press(key));
    }
    assert!(!harness.grabbed());
    assert_eq!(harness.changes(), [ended(EndReason::Chord)]);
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
    assert!(queue.push(Delivery::Changed(CaptureChange::Refused(
        Refusal::Hidden.into()
    ))));
    assert_eq!(queue.drain().len(), 3);
}

/// Runs the worker thread over `opener`.
fn spawn(opener: Opener) -> CaptureHandle {
    spawn_injecting(opener, Arc::new(NoInjection))
}

fn spawn_injecting(opener: Opener, injection: Arc<dyn InjectionHold>) -> CaptureHandle {
    let handle = CaptureHandle::spawn(WorkerConfig {
        opener,
        injection,
        inhibitor: Box::new(FakeInhibitor::default()),
        clock: Box::new(SystemClock),
    })
    .expect("the worker thread");
    handle.frame(Presence::Simulator);
    handle
}

/// Polls the handle until `done` accepts what it delivered, or fails after a bound.
fn wait_for(handle: &CaptureHandle, mut done: impl FnMut(&[Delivery]) -> bool) -> Vec<Delivery> {
    let deadline = Instant::now() + PATIENCE;
    let mut seen = Vec::new();
    loop {
        handle.frame(Presence::Simulator);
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

fn wait_until_started(handle: &CaptureHandle) {
    wait_for(handle, |seen| {
        seen.iter()
            .any(|delivery| matches!(delivery, Delivery::Changed(CaptureChange::Started { .. })))
    });
}

#[test]
fn the_worker_thread_captures_through_a_reporter_and_releases_when_dropped() {
    let source = FakeSource::new(SourceKind::Evdev, Activation::Request);
    let log = source.log();
    let handle = spawn(source.opener());
    handle.request_start();
    wait_until_started(&handle);

    let reporter = log.lock().reporter.clone().expect("an open source");
    let motion = CapturedEvent::Motion { dx: 2.0, dy: 0.0 };
    assert!(reporter.source(SourceReport::Captured(motion)));
    let seen = wait_for(&handle, |seen| !seen.is_empty());
    assert_eq!(seen, [Delivery::Input(motion)]);

    drop(handle);
    assert!(!log.lock().grabbed);
    assert!(!log.lock().open);
    assert!(!reporter.source(SourceReport::Captured(motion)));
}

/// Opens a source that `make` builds from its reporter.
fn opening<S: CaptureSource + 'static>(
    make: impl Fn(Reporter) -> S + Send + Sync + 'static,
) -> Opener {
    Arc::new(move |reporter, _purpose| {
        Ok(Opened {
            source: Box::new(make(reporter)),
            host: HostCondition::default(),
            guards: Vec::new(),
        })
    })
}

/// A source whose release panics, which kills the worker thread.
struct DyingSource;

const A_PRESS: CapturedEvent = CapturedEvent::Key {
    key: KeyCode::new(30),
    action: KeyAction::Press,
};

impl CaptureSource for DyingSource {
    fn kind(&self) -> SourceKind {
        SourceKind::Evdev
    }

    fn activation(&self) -> Activation {
        Activation::Request
    }

    fn grab(&mut self) -> Result<Grab, crate::input_capture::SourceError> {
        Ok(Grab::Grabbed(Locks::default()))
    }

    fn release(&mut self) {
        panic!("the source fails as the worker releases it");
    }
}

#[test]
fn a_worker_that_dies_still_ends_capture_and_listening() {
    let (hand_over, reporter) = mpsc::channel();
    let handle = spawn(opening(move |reporter| {
        let _ = hand_over.send(reporter);
        DyingSource
    }));
    handle.request_start();
    wait_until_started(&handle);
    // A source reports from a thread of its own, as this one does: the worker
    // cannot make room in its own inbox while it waits for some.
    let reporter = reporter.recv_timeout(PATIENCE).expect("an open source");
    assert!(reporter.source(SourceReport::Captured(A_PRESS)));
    wait_for(&handle, |seen| seen.contains(&Delivery::Input(A_PRESS)));
    handle.configure(CaptureSettings {
        listen: true,
        ..CaptureSettings::default()
    });
    wait_for(&handle, |seen| seen.contains(&Delivery::Listening(true)));

    // The release kills the worker before it delivers anything.
    handle.request_stop();
    let seen = wait_for(&handle, |seen| !seen.is_empty());
    assert_eq!(
        seen,
        [
            Delivery::Changed(CaptureChange::Ended {
                reason: EndReason::Failed,
                detail: Some("the capture worker stopped".to_owned()),
            }),
            Delivery::Listening(false),
        ]
    );
    handle.frame(Presence::Simulator);
    assert_eq!(handle.drain(), [], "the end is delivered once");
}

/// A source whose drop joins a thread that reports until the inbox closes or
/// the source stops it, as a platform source joins its reading thread.
struct FloodingSource {
    stop: Arc<std::sync::atomic::AtomicBool>,
    thread: Option<std::thread::JoinHandle<()>>,
}

impl FloodingSource {
    fn new(reporter: Reporter) -> Self {
        let stop = Arc::new(std::sync::atomic::AtomicBool::new(false));
        let flood = Arc::clone(&stop);
        Self {
            stop,
            thread: Some(std::thread::spawn(move || {
                let motion = CapturedEvent::Motion { dx: 1.0, dy: 0.0 };
                while !flood.load(std::sync::atomic::Ordering::Acquire)
                    && reporter.source(SourceReport::Captured(motion))
                {}
            })),
        }
    }
}

impl CaptureSource for FloodingSource {
    fn kind(&self) -> SourceKind {
        SourceKind::Evdev
    }

    fn activation(&self) -> Activation {
        Activation::Request
    }

    fn grab(&mut self) -> Result<Grab, crate::input_capture::SourceError> {
        Ok(Grab::Grabbed(Locks::default()))
    }

    fn release(&mut self) {}
}

impl Drop for FloodingSource {
    fn drop(&mut self) {
        self.stop.store(true, std::sync::atomic::Ordering::Release);
        if let Some(thread) = self.thread.take() {
            thread.join().expect("the reporting thread");
        }
    }
}

#[test]
fn a_reading_thread_blocked_on_a_full_inbox_holds_up_neither_a_close_nor_a_stop() {
    let handle = spawn(opening(FloodingSource::new));
    // The thread blocks on the full inbox again and again while its source
    // closes and the next one opens.
    for _ in 0..3 {
        handle.request_start();
        wait_until_started(&handle);
        handle.request_stop();
        wait_for(&handle, |seen| {
            seen.contains(&Delivery::Changed(ended(EndReason::Request)))
        });
    }

    // Returns once the worker has dropped the source, which joined the thread.
    handle.request_start();
    drop(handle);
}
