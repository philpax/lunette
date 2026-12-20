use std::{
    rc::Rc,
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
    time::{Duration, Instant},
};

use lunette_capture::input_capture::{
    Activation, Availability, CaptureChange, CaptureHandle, CaptureState, Delivery, KeyCode,
    Presence, Refusal, SourceKind, SystemClock, Toggle, WorkerConfig, channel,
    fake::{FakeInhibitor, FakeSource},
};
use parking_lot::Mutex;
use pretty_assertions::assert_eq;

use super::*;
use crate::capture::CaptureSession;

/// An opener over a fake source that records that it ran and the toggle it got.
fn opener(opened: Arc<AtomicBool>, toggle: Arc<Mutex<Option<Option<Toggle>>>>) -> CaptureOpener {
    Box::new(move |configured| {
        opened.store(true, Ordering::SeqCst);
        *toggle.lock() = Some(configured);
        let (_reporter, inbox) = channel();
        CaptureHandle::spawn(WorkerConfig {
            inbox,
            source: Some(Box::new(FakeSource::new(
                SourceKind::Evdev,
                Activation::Request,
            ))),
            availability: Availability {
                source: Some((SourceKind::Evdev, Activation::Request)),
                unavailable: Vec::new(),
            },
            inhibitor: Box::new(FakeInhibitor::default()),
            clock: Box::new(SystemClock),
            toggle: configured,
        })
        .map(|handle| OpenedCapture {
            handle,
            guards: Vec::new(),
        })
    })
}

/// Reports frames until `done` accepts what capture delivered, or fails after a bound.
fn frames_until(capture: &LazyCapture, mut done: impl FnMut(&LazyCapture, &[Delivery]) -> bool) {
    let deadline = Instant::now() + Duration::from_secs(10);
    let mut delivered = Vec::new();
    loop {
        capture.frame(Presence::Simulator);
        delivered.extend(capture.drain());
        if done(capture, &delivered) {
            return;
        }
        assert!(
            Instant::now() < deadline,
            "capture never got there: {delivered:?}"
        );
        std::thread::yield_now();
    }
}

#[test]
fn a_headless_session_never_opens_capture_and_answers_every_request() {
    let opened = Arc::new(AtomicBool::new(false));
    let capture = Rc::new(LazyCapture::new(
        opener(Arc::clone(&opened), Arc::default()),
        None,
    ));
    let session = CaptureSession::new(Rc::clone(&capture) as Rc<_>);

    capture.request_start();
    capture.request_stop();
    assert_eq!(
        session.pump(None),
        [
            Delivery::Changed(CaptureChange::Refused {
                reason: Refusal::Unavailable
            }),
            Delivery::Changed(CaptureChange::Unchanged {
                state: CaptureState::Inactive,
                source: None,
            }),
        ]
    );
    for _ in 0..3 {
        assert_eq!(session.pump(None), []);
    }

    assert!(!opened.load(Ordering::SeqCst));
    assert_eq!(capture.availability(), Availability::default());
}

#[test]
fn the_first_frame_opens_capture_with_the_configured_toggle() {
    let opened = Arc::new(AtomicBool::new(false));
    let toggle = Arc::default();
    let capture = LazyCapture::new(
        opener(Arc::clone(&opened), Arc::clone(&toggle)),
        Some(Toggle::new(KeyCode::RIGHT_CTRL)),
    );
    let scroll_lock = Toggle::new(KeyCode::new(70));
    capture.set_toggle(Some(scroll_lock));

    frames_until(&capture, |capture, _| {
        capture.availability().source.is_some()
    });
    assert!(opened.load(Ordering::SeqCst));
    assert_eq!(*toggle.lock(), Some(Some(scroll_lock)));

    capture.request_start();
    frames_until(&capture, |_, delivered| {
        delivered.contains(&Delivery::Changed(CaptureChange::Started {
            source: SourceKind::Evdev,
        }))
    });
}
