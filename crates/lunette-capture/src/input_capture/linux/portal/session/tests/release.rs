use pretty_assertions::assert_eq;

use super::*;

#[test]
fn a_failed_release_is_retried_then_disabled_and_enabled_again() {
    let bus = FakeBus::with(|portal| portal.failing = vec![failing(Method::Release)]);
    let mut out = Reports::default();
    let mut session = capturing(&bus, &mut out);

    assert_eq!(session.release(clock().instant(), &mut out), Flow::Continue);
    let release = Call::Release(Some(5), Some((2880.0, 540.0)));
    assert_eq!(
        bus.calls(),
        [release.clone(), release, Call::Disable, Call::Enable]
    );
    assert_eq!(out.take(), Vec::new(), "the worker ended capture itself");
}

#[test]
fn a_release_that_nothing_takes_closes_the_session() {
    let bus = FakeBus::with(|portal| {
        portal.failing = vec![failing(Method::Release), failing(Method::Disable)];
    });
    let mut out = Reports::default();
    let mut session = capturing(&bus, &mut out);

    assert_eq!(session.release(clock().instant(), &mut out), Flow::Stop);
    let release = Call::Release(Some(5), Some((2880.0, 540.0)));
    assert_eq!(
        bus.calls(),
        [release.clone(), release, Call::Disable, Call::Close]
    );
    assert_eq!(
        out.take(),
        vec![ended(
            EndReason::Failed,
            Some(
                "the host compositor kept capturing after lunette released it, so the portal \
                 source closed its session"
            )
        )]
    );
    bus.clear_calls();
    drop(session);
    assert_eq!(
        bus.calls(),
        Vec::new(),
        "a closed session is not closed again"
    );
}

#[test]
fn input_that_keeps_arriving_after_a_release_asks_ever_more_firmly() {
    let bus = FakeBus::default();
    let mut out = Reports::default();
    let mut session = capturing(&bus, &mut out);
    let release = Call::Release(Some(5), Some((2880.0, 540.0)));

    session.release(clock().instant(), &mut out);
    assert_eq!(bus.calls(), std::slice::from_ref(&release));

    // Input the compositor sent before it let go arrives at once.
    session.ei(key(30, true), &later(Duration::from_millis(20)), &mut out);
    assert_eq!(bus.calls(), std::slice::from_ref(&release));

    // Input well after the release shows that the compositor still captures.
    let mut at = Duration::from_millis(600);
    session.ei(key(30, false), &later(at), &mut out);
    assert_eq!(bus.calls(), [release.clone(), release.clone()]);
    at += Duration::from_millis(600);
    session.ei(key(31, true), &later(at), &mut out);
    assert_eq!(
        bus.calls(),
        [
            release.clone(),
            release.clone(),
            Call::Disable,
            Call::Enable
        ]
    );
    at += Duration::from_millis(600);
    assert_eq!(session.ei(key(31, false), &later(at), &mut out), Flow::Stop);
    assert_eq!(bus.calls().last(), Some(&Call::Close));
    assert_eq!(
        out.take().len(),
        1,
        "nothing captured is reported, only the session's end"
    );
}

#[test]
fn a_release_the_devices_confirm_asks_nothing_more() {
    let bus = FakeBus::default();
    let mut out = Reports::default();
    let mut session = capturing(&bus, &mut out);

    session.release(clock().instant(), &mut out);
    session.ei(EiInput::StopEmulating { device: 3 }, &clock(), &mut out);
    session.ei(key(30, true), &later(Duration::from_secs(5)), &mut out);

    assert_eq!(bus.calls(), [Call::Release(Some(5), Some((2880.0, 540.0)))]);
    assert_eq!(out.take(), Vec::new());
}

#[test]
fn input_held_during_a_failed_release_never_reaches_the_next_activation() {
    let bus = FakeBus::with(|portal| portal.failing = vec![failing(Method::Release)]);
    let mut out = Reports::default();
    let mut session = capturing(&bus, &mut out);

    session.release(clock().instant(), &mut out);
    session.ei(key(30, true), &later(Duration::from_millis(10)), &mut out);
    session.signal(activated(6), &mut out);
    session.ei(key(31, true), &later(Duration::from_millis(20)), &mut out);

    assert_eq!(
        out.take(),
        vec![
            SourceReport::Activated,
            SourceReport::Captured(TimedEvent::new(
                CapturedEvent::Key {
                    key: KeyCode::new(31),
                    action: KeyAction::Press,
                },
                later(Duration::from_millis(20)).instant(),
            )),
        ]
    );
}

#[test]
fn a_release_names_the_activation_and_places_the_cursor_on_the_barrier_zone() {
    let bus = FakeBus::default();
    let mut session = open(&bus);
    let mut out = Reports::default();
    session.release(clock().instant(), &mut out);
    assert_eq!(bus.calls(), Vec::new(), "nothing to release while idle");
    session.signal(activated(9), &mut out);
    session.release(clock().instant(), &mut out);
    session.release(clock().instant(), &mut out);
    assert_eq!(
        bus.calls(),
        vec![Call::Release(Some(9), Some((2880.0, 540.0)))]
    );
    // The worker initiated the release, so nothing reports it back.
    assert_eq!(out.take(), vec![SourceReport::Activated]);
}

#[test]
fn an_activation_without_an_id_releases_without_one() {
    let bus = FakeBus::default();
    let mut session = open(&bus);
    let mut out = Reports::default();
    session.signal(
        PortalSignal::Activated {
            session: handle(),
            activation_id: None,
        },
        &mut out,
    );
    session.release(clock().instant(), &mut out);
    assert_eq!(
        bus.calls(),
        vec![Call::Release(None, Some((2880.0, 540.0)))]
    );
}
