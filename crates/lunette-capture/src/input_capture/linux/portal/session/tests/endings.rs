use pretty_assertions::assert_eq;

use super::*;

#[test]
fn signals_for_another_session_are_ignored() {
    let bus = FakeBus::default();
    let mut session = open(&bus);
    let mut out = Reports::default();
    session.signal(
        PortalSignal::Activated {
            session: SessionHandle::new(OTHER_SESSION.to_owned()),
            activation_id: Some(1),
        },
        &mut out,
    );
    assert_eq!(out.take(), Vec::new());
}

#[test]
fn a_closed_session_ends_capture_and_is_not_closed_again() {
    let bus = FakeBus::default();
    let mut session = open(&bus);
    let mut out = Reports::default();
    session.signal(activated(1), &mut out);
    assert_eq!(
        session.signal(PortalSignal::Closed { session: handle() }, &mut out),
        Flow::Stop
    );
    assert_eq!(
        out.take(),
        vec![
            SourceReport::Activated,
            ended(
                EndReason::Failed,
                Some("the desktop portal closed the input capture session")
            ),
        ]
    );
    drop(session);
    assert_eq!(bus.calls(), Vec::new());
}

#[test]
fn a_session_that_closes_while_the_barrier_waits_still_reports_it() {
    let mut session = open(&FakeBus::default());
    let mut out = Reports::default();
    assert_eq!(
        session.signal(PortalSignal::Closed { session: handle() }, &mut out),
        Flow::Stop
    );
    assert_eq!(
        out.take(),
        vec![ended(
            EndReason::Failed,
            Some("the desktop portal closed the input capture session")
        )]
    );
}

#[test]
fn a_lost_eis_connection_ends_capture_and_closes_the_session() {
    let bus = FakeBus::default();
    let mut session = open(&bus);
    let mut out = Reports::default();
    session.signal(activated(1), &mut out);
    let flow = session.ei(
        EiInput::Disconnected {
            detail: "the compositor closed the connection".to_owned(),
        },
        clock(),
        &mut out,
    );
    assert_eq!(flow, Flow::Stop);
    assert_eq!(
        out.take(),
        vec![
            SourceReport::Activated,
            ended(
                EndReason::Failed,
                Some("the compositor's EIS connection ended: the compositor closed the connection")
            ),
        ]
    );
    drop(session);
    assert_eq!(bus.calls(), vec![Call::Disable, Call::Close]);
}

#[test]
fn dropping_the_session_disables_and_closes_it() {
    let bus = FakeBus::default();
    drop(open(&bus));
    assert_eq!(bus.calls(), vec![Call::Disable, Call::Close]);
}
