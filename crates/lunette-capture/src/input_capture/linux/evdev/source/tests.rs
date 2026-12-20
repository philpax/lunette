#![expect(
    clippy::expect_used,
    reason = "a failed expectation is how a test reports a failure; the ban is on production code"
)]

use std::{
    sync::{
        OnceLock,
        mpsc::{self, Receiver},
    },
    time::{Duration, Instant},
};

use pretty_assertions::assert_eq;

use super::*;
use crate::{
    hid::identity::Product,
    input_capture::{
        event::{CapturedEvent, KeyAction, KeyCode, TimedEvent},
        heartbeat::{Heartbeat, WORKER_TIMEOUT},
        linux::evdev::{
            fake::{
                FakeHost, FakePlatform, KEY_A, keyboard, lid, lunette, motion, mouse, name, press,
            },
            hotplug::NodeChange,
            reader::Ready,
        },
        source::{SourceErrorKind, SourceReport},
        state::EndReason,
        worker::Message,
    },
};

/// How long a test waits for a report before it fails.
const PATIENCE: Duration = Duration::from_secs(10);

fn start(host: &FakeHost) -> Result<(Source<FakePlatform>, Receiver<Message>), String> {
    start_beating(host, Heartbeat::new(Instant::now(), WORKER_TIMEOUT))
}

/// Starts the source with a heartbeat the test controls, which the worker
/// never beats.
fn start_beating(
    host: &FakeHost,
    heartbeat: Heartbeat,
) -> Result<(Source<FakePlatform>, Receiver<Message>), String> {
    let (sender, receiver) = mpsc::sync_channel(64);
    Source::start(
        host.platform(),
        Path::new("/dev/input"),
        Reporter::new(sender, heartbeat),
    )
    .map(|source| (source, receiver))
    .map_err(|unavailable| unavailable.reason())
}

fn started(host: &FakeHost) -> (Source<FakePlatform>, Receiver<Message>) {
    start(host).expect("the source starts")
}

/// The next report, with each event's time replaced by [`epoch`]: the reading
/// thread stamps the fake's unstamped events with the time it read them.
fn next(receiver: &Receiver<Message>) -> SourceReport {
    match receiver.recv_timeout(PATIENCE).expect("a report") {
        Message::Source(SourceReport::Observed(timed)) => observed(timed.event),
        Message::Source(SourceReport::Captured(timed)) => captured(timed.event),
        Message::Source(report) => report,
        other => panic!("not a source report: {other:?}"),
    }
}

fn epoch() -> Instant {
    static EPOCH: OnceLock<Instant> = OnceLock::new();
    *EPOCH.get_or_init(Instant::now)
}

fn observed(event: CapturedEvent) -> SourceReport {
    SourceReport::Observed(TimedEvent::new(event, epoch()))
}

fn captured(event: CapturedEvent) -> SourceReport {
    SourceReport::Captured(TimedEvent::new(event, epoch()))
}

fn key(code: u16, action: KeyAction) -> CapturedEvent {
    CapturedEvent::Key {
        key: KeyCode::new(code),
        action,
    }
}

fn appear(host: &FakeHost, node: &str) {
    host.ready(Ready::Node(NodeChange::Appeared(name(node))));
    host.settle();
}

#[test]
fn the_source_starts_capture_by_request() {
    let host = FakeHost::default();
    host.plug("event3", &keyboard());
    let (source, _receiver) = started(&host);
    assert_eq!(source.kind(), SourceKind::Evdev);
    assert_eq!(source.activation(), Activation::Request);
}

#[test]
fn opening_reports_refused_access_as_unavailable() {
    let host = FakeHost::default();
    host.refuse("event0");
    host.refuse("event1");
    host.plug("event2", &lid());
    let reason = start(&host).err().unwrap_or_default();
    assert!(reason.contains("input group"), "{reason}");
}

#[test]
fn opening_an_empty_directory_is_unavailable() {
    let host = FakeHost::default();
    assert_eq!(
        start(&host).err(),
        Some("/dev/input has no event devices".to_owned())
    );
}

#[test]
fn opening_with_no_keyboard_or_mouse_yet_is_available() {
    let host = FakeHost::default();
    host.plug("event0", &lid());
    let (_source, _receiver) = started(&host);
    assert_eq!(host.watched(), 0);
}

#[test]
fn opening_leaves_unwanted_and_lunette_devices_unread() {
    let host = FakeHost::default();
    let keyboard = host.plug("event3", &keyboard());
    host.plug("event0", &lid());
    for (index, product) in Product::ALL.into_iter().enumerate() {
        host.plug(&format!("event{}", 20 + index), &lunette(product));
    }
    let (mut source, _receiver) = started(&host);

    assert_eq!(host.watched(), 1);
    assert!(host.key(&keyboard).is_some());
    assert_eq!(
        source.grab().map_err(|error| error.to_string()),
        Ok(Grab::Grabbed)
    );
}

#[test]
fn events_reach_the_worker_tagged_by_the_grab() {
    let host = FakeHost::default();
    let keyboard = host.plug("event3", &keyboard());
    let (mut source, receiver) = started(&host);

    host.input(&keyboard, &press(KEY_A, true));
    assert_eq!(next(&receiver), observed(key(KEY_A, KeyAction::Press)));
    host.input(&keyboard, &press(KEY_A, false));
    assert_eq!(next(&receiver), observed(key(KEY_A, KeyAction::Release)));

    assert_eq!(
        source.grab().map_err(|error| error.to_string()),
        Ok(Grab::Grabbed)
    );
    assert!(keyboard.grabbed());
    host.input(&keyboard, &press(KEY_A, true));
    assert_eq!(next(&receiver), captured(key(KEY_A, KeyAction::Press)));

    source.release();
    assert!(!keyboard.grabbed());
}

#[test]
fn a_device_plugged_in_during_capture_is_grabbed_and_one_unplugged_is_dropped() {
    let host = FakeHost::default();
    host.plug("event3", &keyboard());
    let (mut source, receiver) = started(&host);
    assert_eq!(
        source.grab().map_err(|error| error.to_string()),
        Ok(Grab::Grabbed)
    );

    let mouse = host.plug("event5", &mouse());
    appear(&host, "event5");
    assert!(mouse.grabbed());
    host.input(&mouse, &motion(3));
    assert_eq!(
        next(&receiver),
        captured(CapturedEvent::Motion { dx: 3.0, dy: 0.0 })
    );

    // This instance's own relative mouse, created for mirror passthrough.
    let injection = host.plug("event6", &lunette(Product::RelativeMouse));
    appear(&host, "event6");
    assert!(!injection.grabbed());
    assert_eq!(host.watched(), 2);

    host.unplug("event5");
    host.ready(Ready::Node(NodeChange::Removed(name("event5"))));
    host.settle();
    assert_eq!(host.key(&mouse), None);
    assert_eq!(host.watched(), 1);
}

#[test]
fn a_node_that_refused_access_opens_once_its_permissions_change() {
    let host = FakeHost::default();
    host.plug("event3", &keyboard());
    let (_source, _receiver) = started(&host);

    host.refuse("event5");
    appear(&host, "event5");
    assert_eq!(host.watched(), 1);

    // udev applied the node's permissions: an attribute change.
    let mouse = host.plug("event5", &mouse());
    appear(&host, "event5");
    assert!(host.key(&mouse).is_some());
}

#[test]
fn an_ignored_node_is_not_opened_again_until_it_is_replaced() {
    let host = FakeHost::default();
    host.plug("event0", &lid());
    let (_source, _receiver) = started(&host);

    // The node's device changed, but an attribute change alone does not
    // reopen a node whose device capture leaves to the host.
    let keyboard = host.plug("event0", &keyboard());
    appear(&host, "event0");
    assert_eq!(host.key(&keyboard), None);

    host.ready(Ready::Node(NodeChange::Removed(name("event0"))));
    appear(&host, "event0");
    assert!(host.key(&keyboard).is_some());
}

#[test]
fn a_rescan_drops_vanished_devices_and_opens_new_ones() {
    let host = FakeHost::default();
    let keyboard = host.plug("event3", &keyboard());
    let (_source, _receiver) = started(&host);

    host.unplug("event3");
    let mouse = host.plug("event4", &mouse());
    host.ready(Ready::Node(NodeChange::Rescan));
    host.settle();
    assert_eq!(host.key(&keyboard), None);
    assert!(host.key(&mouse).is_some());
}

#[test]
fn a_device_that_will_not_let_go_is_closed_and_opened_again() {
    let host = FakeHost::default();
    let keyboard = host.plug("event3", &keyboard());
    let (mut source, _receiver) = started(&host);
    assert_eq!(
        source.grab().map_err(|error| error.to_string()),
        Ok(Grab::Grabbed)
    );
    keyboard.state().stuck = true;

    source.release();
    host.settle();
    assert!(!keyboard.grabbed(), "closing the device dropped its grab");
    assert_eq!(keyboard.state().closed_grabbed, 1);
    assert!(host.key(&keyboard).is_some(), "the node was opened again");

    keyboard.state().stuck = false;
    assert_eq!(
        source.grab().map_err(|error| error.to_string()),
        Ok(Grab::Grabbed)
    );
    assert!(keyboard.grabbed());
}

#[test]
fn a_worker_that_stops_responding_gets_the_devices_taken_back() {
    let host = FakeHost::default();
    let keyboard = host.plug("event3", &keyboard());
    // A heartbeat that is stale as soon as it is read.
    let (mut source, receiver) =
        start_beating(&host, Heartbeat::new(Instant::now(), Duration::ZERO)).expect("the source");
    assert_eq!(
        source.grab().map_err(|error| error.to_string()),
        Ok(Grab::Grabbed)
    );

    // The thread checks the heartbeat whenever it wakes.
    host.ready(Ready::Control);
    let SourceReport::Ended { reason, detail } = next(&receiver) else {
        panic!("capture did not end");
    };
    assert_eq!(reason, EndReason::Failed);
    assert!(
        detail
            .as_deref()
            .is_some_and(|detail| detail.starts_with("the capture worker stopped responding")),
        "{detail:?}"
    );
    assert!(!keyboard.grabbed());
}

#[test]
fn a_full_inbox_does_not_keep_the_thread_from_stopping() {
    let host = FakeHost::default();
    let keyboard = host.plug("event3", &keyboard());
    let (sender, receiver) = mpsc::sync_channel(0);
    let source = Source::start(
        host.platform(),
        Path::new("/dev/input"),
        Reporter::new(sender, Heartbeat::new(Instant::now(), WORKER_TIMEOUT)),
    )
    .map_err(|unavailable| unavailable.reason())
    .expect("the source");

    // Nothing reads the inbox, so the report waits for room.
    host.input(&keyboard, &press(KEY_A, true));
    drop(source);
    host.exited();
    drop(receiver);
}

#[test]
fn a_failed_wait_ends_capture_and_refuses_later_grabs() {
    let host = FakeHost::default();
    let keyboard = host.plug("event3", &keyboard());
    let (mut source, receiver) = started(&host);
    assert_eq!(
        source.grab().map_err(|error| error.to_string()),
        Ok(Grab::Grabbed)
    );

    host.fail_wait();
    let SourceReport::Ended { reason, detail } = next(&receiver) else {
        panic!("capture did not end");
    };
    assert_eq!(reason, EndReason::Failed);
    assert!(
        detail
            .as_deref()
            .is_some_and(|detail| detail
                .starts_with("evdev input capture: could not wait for input devices: ")),
        "{detail:?}"
    );
    assert!(!keyboard.grabbed());
    assert!(source.grab().is_err());
}

#[test]
fn the_thread_exits_when_the_worker_stops_taking_reports() {
    let host = FakeHost::default();
    let keyboard = host.plug("event3", &keyboard());
    let (mut source, receiver) = started(&host);
    drop(receiver);

    host.input(&keyboard, &press(KEY_A, true));
    host.exited();
    assert_eq!(
        source.grab().err().map(|error| error.kind().clone()),
        Some(SourceErrorKind::Stopped)
    );
}

#[test]
fn dropping_the_source_releases_the_devices_and_joins_the_thread() {
    let host = FakeHost::default();
    let keyboard = host.plug("event3", &keyboard());
    let (mut source, _receiver) = started(&host);
    assert_eq!(
        source.grab().map_err(|error| error.to_string()),
        Ok(Grab::Grabbed)
    );

    drop(source);
    assert!(!keyboard.grabbed());
    // The thread dropped its platform before the join returned.
    host.exited();
}
