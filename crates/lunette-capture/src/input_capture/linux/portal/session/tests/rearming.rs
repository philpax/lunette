use pretty_assertions::assert_eq;

use super::*;

#[test]
fn a_disabled_session_ends_capture_and_is_enabled_again() {
    let bus = FakeBus::default();
    let mut session = open(&bus);
    let mut out = Reports::default();
    session.signal(PortalSignal::Disabled { session: handle() }, &mut out);
    assert_eq!(out.take(), Vec::new());
    assert_eq!(bus.calls(), vec![Call::Enable]);

    bus.clear_calls();
    session.signal(activated(2), &mut out);
    session.signal(PortalSignal::Disabled { session: handle() }, &mut out);
    assert_eq!(
        out.take(),
        vec![SourceReport::Activated, ended(EndReason::Deactivated, None)]
    );
    assert_eq!(bus.calls(), vec![Call::Enable]);
}

#[test]
fn changed_zones_move_the_barrier_and_the_release_position() {
    let bus = FakeBus::default();
    let mut session = open(&bus);
    let laptop = Zone {
        width: 1280,
        height: 800,
        x: 3840,
        y: 200,
    };
    bus.0.lock().zones = VecDeque::from([Zones {
        zones: vec![left_zone(), right_zone(), laptop],
        zone_set: 12,
    }]);
    let mut out = Reports::default();
    session.signal(
        PortalSignal::ZonesChanged {
            session: handle(),
            zone_set: Some(7),
        },
        &mut out,
    );
    let moved = Barrier {
        id: BARRIER_ID,
        x1: 5120,
        y1: 200,
        x2: 5120,
        y2: 999,
    };
    assert_eq!(
        bus.calls(),
        vec![
            Call::GetZones(RUNTIME_TIMEOUT),
            Call::SetPointerBarriers(vec![moved], 12, RUNTIME_TIMEOUT),
            Call::Enable,
        ]
    );
    assert_eq!(out.take(), Vec::new());

    bus.clear_calls();
    session.signal(activated(3), &mut out);
    session.release(clock().instant(), &mut out);
    assert_eq!(
        bus.calls(),
        vec![Call::Release(Some(3), Some((4480.0, 600.0)))]
    );
}

#[test]
fn a_change_to_an_earlier_zone_set_is_ignored() {
    let bus = FakeBus::default();
    let mut session = open(&bus);
    let mut out = Reports::default();
    session.signal(
        PortalSignal::ZonesChanged {
            session: handle(),
            zone_set: Some(6),
        },
        &mut out,
    );
    assert_eq!(bus.calls(), Vec::new());
}

#[test]
fn changed_zones_end_an_active_capture_before_rearming() {
    let bus = FakeBus::default();
    let mut session = open(&bus);
    let mut out = Reports::default();
    session.signal(activated(4), &mut out);
    session.signal(
        PortalSignal::ZonesChanged {
            session: handle(),
            zone_set: None,
        },
        &mut out,
    );
    assert_eq!(
        out.take(),
        vec![
            SourceReport::Activated,
            ended(EndReason::Deactivated, Some("the host's screens changed")),
        ]
    );
    assert_eq!(
        bus.calls(),
        vec![
            Call::Release(Some(4), Some((2880.0, 540.0))),
            Call::GetZones(RUNTIME_TIMEOUT),
            Call::SetPointerBarriers(vec![right_edge_barrier()], 7, RUNTIME_TIMEOUT),
            Call::Enable,
        ]
    );
}

#[test]
fn zones_with_no_room_for_a_barrier_clear_it_and_release_without_a_position() {
    let bus = FakeBus::default();
    let mut session = open(&bus);
    bus.0.lock().zones = VecDeque::from([Zones {
        zones: Vec::new(),
        zone_set: 8,
    }]);
    let mut out = Reports::default();
    session.signal(
        PortalSignal::ZonesChanged {
            session: handle(),
            zone_set: Some(7),
        },
        &mut out,
    );
    assert_eq!(
        bus.calls(),
        vec![
            Call::GetZones(RUNTIME_TIMEOUT),
            Call::SetPointerBarriers(Vec::new(), 8, RUNTIME_TIMEOUT),
            Call::Enable,
        ]
    );
    bus.clear_calls();
    session.signal(activated(1), &mut out);
    session.release(clock().instant(), &mut out);
    assert_eq!(bus.calls(), vec![Call::Release(Some(1), None)]);
}
