use pretty_assertions::assert_eq;

use super::*;

#[test]
fn opening_runs_the_portal_steps_in_order() {
    let bus = FakeBus::default();
    let Ok((mut session, ())) = Session::establish(bus.clone()) else {
        panic!("the fake portal opens");
    };
    assert!(session.enable().is_ok());
    assert_eq!(
        bus.calls(),
        vec![
            Call::Version,
            Call::CreateSession(3, OPEN_TIMEOUT),
            Call::GetZones(OPEN_TIMEOUT),
            Call::SetPointerBarriers(vec![right_edge_barrier()], 7, OPEN_TIMEOUT),
            Call::ConnectToEis,
            Call::Enable,
        ]
    );
    assert_eq!(
        session.placement().map(|placement| placement.zone),
        Some(right_zone())
    );
}

#[test]
fn a_backend_without_the_interface_is_unavailable_before_any_session() {
    let bus = FakeBus::with(|portal| portal.version = Err(BusErrorKind::NoInterface));
    let Err(error) = Session::establish(bus.clone()) else {
        panic!("the portal is unavailable");
    };
    assert_eq!(
        error.reason(),
        "the desktop portal backend has no InputCapture interface"
    );
    assert_eq!(bus.calls(), vec![Call::Version]);
}

#[test]
fn a_refused_step_is_unavailable_with_a_reason_naming_it() {
    for (method, name) in [
        (Method::CreateSession, "CreateSession"),
        (Method::GetZones, "GetZones"),
        (Method::SetPointerBarriers, "SetPointerBarriers"),
        (Method::ConnectToEis, "ConnectToEIS"),
        (Method::Enable, "Enable"),
    ] {
        let (reason, calls) = refusal(method);
        assert_eq!(reason, format!("{name}: the user refused the request"));
        // A session that was created is closed again.
        let closed = method != Method::CreateSession;
        assert_eq!(
            calls.ends_with(&[Call::Disable, Call::Close]),
            closed,
            "{name}: {calls:?}"
        );
    }
}

#[test]
fn a_timed_out_step_states_the_bound() {
    let bus = FakeBus::with(|portal| {
        portal.failing = vec![(Method::CreateSession, BusErrorKind::TimedOut(OPEN_TIMEOUT))];
    });
    let Err(error) = Session::establish(bus) else {
        panic!("the portal is unavailable");
    };
    assert_eq!(
        error.reason(),
        "CreateSession: the portal did not answer within 60 s"
    );
}

#[test]
fn a_session_without_the_keyboard_is_unavailable_and_closed() {
    let bus = FakeBus::with(|portal| portal.granted = Capabilities::POINTER.bits());
    let Err(error) = Session::establish(bus.clone()) else {
        panic!("the portal is unavailable");
    };
    assert_eq!(
        error.reason(),
        "CreateSession: the portal granted no keyboard capability"
    );
    assert_eq!(
        bus.calls(),
        vec![
            Call::Version,
            Call::CreateSession(3, OPEN_TIMEOUT),
            Call::Disable,
            Call::Close
        ]
    );
}

#[test]
fn no_zone_or_a_refused_barrier_is_unavailable() {
    let bus = FakeBus::with(|portal| {
        portal.zones = VecDeque::from([Zones {
            zones: Vec::new(),
            zone_set: 1,
        }])
    });
    let Err(error) = Session::establish(bus) else {
        panic!("the portal is unavailable");
    };
    assert!(
        error.reason().starts_with("GetZones: "),
        "{}",
        error.reason()
    );

    let bus = FakeBus::with(|portal| portal.refused_barriers = vec![BARRIER_ID]);
    let Err(error) = Session::establish(bus) else {
        panic!("the portal is unavailable");
    };
    assert!(
        error.reason().starts_with("SetPointerBarriers: "),
        "{}",
        error.reason()
    );
}
