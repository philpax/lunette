use std::{
    collections::VecDeque,
    sync::{Arc, OnceLock},
    time::{Duration, Instant},
};

use parking_lot::Mutex;
use pretty_assertions::assert_eq;

use super::*;
use crate::input_capture::{
    event::{ButtonCode, CapturedEvent, KeyAction, KeyCode, TimedEvent},
    linux::{
        clock::MonotonicTime,
        portal::{
            bus::{BusErrorKind, Created, Method, Response, Zones},
            input::RawInput,
            zones::{BARRIER_ID, Barrier, Zone},
        },
    },
};

const SESSION: &str = "/org/freedesktop/portal/desktop/session/1_42/lunette1";
const OTHER_SESSION: &str = "/org/freedesktop/portal/desktop/session/1_42/other";

/// A call the session made, in order.
#[derive(Clone, Debug, PartialEq)]
enum Call {
    Version,
    CreateSession(u32, Duration),
    GetZones(Duration),
    SetPointerBarriers(Vec<Barrier>, u32, Duration),
    ConnectToEis,
    Enable,
    Disable,
    Release(Option<u32>, Option<(f64, f64)>),
    Close,
}

/// What the fake portal answers, and what it was asked.
#[derive(Debug)]
struct Portal {
    calls: Vec<Call>,
    version: Result<u32, BusErrorKind>,
    granted: u32,
    /// The zones each `GetZones` answers, in order; the last one repeats.
    zones: VecDeque<Zones>,
    refused_barriers: Vec<u32>,
    /// The methods that fail, and how.
    failing: Vec<(Method, BusErrorKind)>,
    signals: VecDeque<PortalSignal>,
    disconnected: bool,
}

impl Default for Portal {
    fn default() -> Self {
        Self {
            calls: Vec::new(),
            version: Ok(1),
            granted: 3,
            zones: VecDeque::from([side_by_side(7)]),
            refused_barriers: Vec::new(),
            failing: Vec::new(),
            signals: VecDeque::new(),
            disconnected: false,
        }
    }
}

#[derive(Clone, Debug, Default)]
struct FakeBus(Arc<Mutex<Portal>>);

impl FakeBus {
    fn with(configure: impl FnOnce(&mut Portal)) -> Self {
        let bus = Self::default();
        configure(&mut bus.0.lock());
        bus
    }

    fn calls(&self) -> Vec<Call> {
        self.0.lock().calls.clone()
    }

    fn clear_calls(&self) {
        self.0.lock().calls.clear();
    }

    fn send(&self, signal: PortalSignal) {
        self.0.lock().signals.push_back(signal);
    }

    fn answer<T>(
        &self,
        method: Method,
        call: Call,
        answer: impl FnOnce(&mut Portal) -> T,
    ) -> Result<T, BusError> {
        let mut portal = self.0.lock();
        portal.calls.push(call);
        if let Some((_, kind)) = portal
            .failing
            .iter()
            .find(|(failing, _)| *failing == method)
        {
            return Err(BusError::new(method, kind.clone()));
        }
        Ok(answer(&mut portal))
    }
}

impl PortalBus for FakeBus {
    type Eis = ();

    fn version(&mut self) -> Result<u32, BusError> {
        let mut portal = self.0.lock();
        portal.calls.push(Call::Version);
        portal
            .version
            .clone()
            .map_err(|kind| BusError::new(Method::Version, kind))
    }

    fn create_session(
        &mut self,
        capabilities: Capabilities,
        timeout: Duration,
    ) -> Result<Created, BusError> {
        self.answer(
            Method::CreateSession,
            Call::CreateSession(capabilities.bits(), timeout),
            |portal| Created {
                session: SessionHandle::new(SESSION.to_owned()),
                capabilities: Capabilities::from_bits(portal.granted),
            },
        )
    }

    fn get_zones(&mut self, _: &SessionHandle, timeout: Duration) -> Result<Zones, BusError> {
        self.answer(Method::GetZones, Call::GetZones(timeout), |portal| {
            if portal.zones.len() > 1 {
                portal.zones.pop_front().unwrap_or_else(|| side_by_side(0))
            } else {
                portal
                    .zones
                    .front()
                    .cloned()
                    .unwrap_or_else(|| side_by_side(0))
            }
        })
    }

    fn set_pointer_barriers(
        &mut self,
        _: &SessionHandle,
        barriers: &[Barrier],
        zone_set: u32,
        timeout: Duration,
    ) -> Result<Vec<u32>, BusError> {
        self.answer(
            Method::SetPointerBarriers,
            Call::SetPointerBarriers(barriers.to_vec(), zone_set, timeout),
            |portal| portal.refused_barriers.clone(),
        )
    }

    fn connect_to_eis(&mut self, _: &SessionHandle) -> Result<(), BusError> {
        self.answer(Method::ConnectToEis, Call::ConnectToEis, |_| ())
    }

    fn enable(&mut self, _: &SessionHandle) -> Result<(), BusError> {
        self.answer(Method::Enable, Call::Enable, |_| ())
    }

    fn disable(&mut self, _: &SessionHandle) -> Result<(), BusError> {
        self.answer(Method::Disable, Call::Disable, |_| ())
    }

    fn release(
        &mut self,
        _: &SessionHandle,
        activation_id: Option<u32>,
        cursor: Option<(f64, f64)>,
    ) -> Result<(), BusError> {
        self.answer(
            Method::Release,
            Call::Release(activation_id, cursor),
            |_| (),
        )
    }

    fn close(&mut self, _: &SessionHandle) -> Result<(), BusError> {
        self.answer(Method::Close, Call::Close, |_| ())
    }

    fn dispatch(&mut self) -> Result<Vec<PortalSignal>, BusError> {
        let mut portal = self.0.lock();
        if portal.disconnected {
            return Err(BusError::new(
                Method::Dispatch,
                BusErrorKind::Call("the bus connection closed".to_owned()),
            ));
        }
        Ok(portal.signals.drain(..).collect())
    }
}

/// The worker's inbox, or a stopped worker.
#[derive(Debug, Default)]
struct Reports {
    reports: Vec<SourceReport>,
    stopped: bool,
}

impl Report for Reports {
    fn report(&mut self, report: SourceReport) -> bool {
        if self.stopped {
            return false;
        }
        self.reports.push(report);
        true
    }
}

impl Reports {
    fn take(&mut self) -> Vec<SourceReport> {
        std::mem::take(&mut self.reports)
    }
}

/// An EIS connection that answers scripted reads.
#[derive(Debug, Default)]
struct FakeEi {
    reads: VecDeque<Vec<EiInput>>,
}

impl EiStream for FakeEi {
    fn read(&mut self) -> Vec<EiInput> {
        self.reads.pop_front().unwrap_or_default()
    }
}

fn side_by_side(zone_set: u32) -> Zones {
    Zones {
        zones: vec![left_zone(), right_zone()],
        zone_set,
    }
}

const fn left_zone() -> Zone {
    Zone {
        width: 1920,
        height: 1080,
        x: 0,
        y: 0,
    }
}

const fn right_zone() -> Zone {
    Zone {
        width: 1920,
        height: 1080,
        x: 1920,
        y: 0,
    }
}

const fn right_edge_barrier() -> Barrier {
    Barrier {
        id: BARRIER_ID,
        x1: 3840,
        y1: 0,
        x2: 3840,
        y2: 1079,
    }
}

fn handle() -> SessionHandle {
    SessionHandle::new(SESSION.to_owned())
}

fn open(bus: &FakeBus) -> Session<FakeBus> {
    let Ok((mut session, ())) = Session::establish(bus.clone()) else {
        panic!("the fake portal opens");
    };
    let Ok(()) = session.enable() else {
        panic!("the fake portal enables");
    };
    bus.clear_calls();
    session
}

fn activated(id: u32) -> PortalSignal {
    PortalSignal::Activated {
        session: handle(),
        activation_id: Some(id),
    }
}

fn deactivated(id: u32) -> PortalSignal {
    PortalSignal::Deactivated {
        session: handle(),
        activation_id: Some(id),
    }
}

/// The clocks every test reads, fixed so that the reports compare equal.
fn clock() -> ClockReference {
    static EPOCH: OnceLock<Instant> = OnceLock::new();
    ClockReference::new(
        *EPOCH.get_or_init(Instant::now),
        MonotonicTime::new(Duration::from_secs(100)),
    )
}

/// Input the compositor stamped with nothing, which converts to the clock's
/// instant.
fn input(raw: RawInput) -> EiInput {
    EiInput::Input {
        raw,
        time: MonotonicTime::default(),
    }
}

fn key(code: u32, pressed: bool) -> EiInput {
    input(RawInput::Key { key: code, pressed })
}

fn captured(event: CapturedEvent) -> SourceReport {
    SourceReport::Captured(TimedEvent::new(event, clock().instant()))
}

fn captured_key(code: u16, action: KeyAction) -> SourceReport {
    captured(CapturedEvent::Key {
        key: KeyCode::new(code),
        action,
    })
}

fn ended(reason: EndReason, detail: Option<&str>) -> SourceReport {
    SourceReport::Ended {
        reason,
        detail: detail.map(str::to_owned),
    }
}

/// The unavailable reason when `method` fails while opening.
fn refusal(method: Method) -> (String, Vec<Call>) {
    let bus = FakeBus::with(|portal| {
        portal.failing = vec![(method, BusErrorKind::Refused(Response::Cancelled))];
    });
    let reason = match Session::establish(bus.clone()) {
        Ok((mut session, ())) => match session.enable() {
            Ok(()) => panic!("{method:?} fails"),
            Err(error) => error.reason(),
        },
        Err(error) => error.reason(),
    };
    (reason, bus.calls())
}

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

#[test]
fn an_activation_reports_before_its_input_and_a_deactivation_ends_it() {
    let bus = FakeBus::default();
    let mut session = open(&bus);
    let mut out = Reports::default();
    assert_eq!(session.signal(activated(5), &mut out), Flow::Continue);
    assert_eq!(
        session.ei(EiInput::StartEmulating { device: 3 }, &clock(), &mut out),
        Flow::Continue
    );
    session.ei(key(30, true), &clock(), &mut out);
    session.ei(
        input(RawInput::Button {
            button: 0x110,
            pressed: true,
        }),
        &clock(),
        &mut out,
    );
    session.ei(
        input(RawInput::Motion { dx: 2.0, dy: 1.0 }),
        &clock(),
        &mut out,
    );
    session.signal(deactivated(5), &mut out);
    assert_eq!(
        out.take(),
        vec![
            SourceReport::Activated,
            captured_key(30, KeyAction::Press),
            captured(CapturedEvent::Button {
                button: ButtonCode::LEFT,
                pressed: true
            }),
            captured(CapturedEvent::Motion { dx: 2.0, dy: 1.0 }),
            ended(EndReason::Deactivated, None),
        ]
    );
    assert_eq!(bus.calls(), Vec::new());
}

#[test]
fn input_that_precedes_the_activation_signal_follows_it() {
    let bus = FakeBus::default();
    let mut session = open(&bus);
    let mut out = Reports::default();
    // Input from a device that is not emulating is not captured input.
    session.ei(key(1, true), &clock(), &mut out);
    session.ei(EiInput::StartEmulating { device: 3 }, &clock(), &mut out);
    session.ei(key(30, true), &clock(), &mut out);
    session.ei(key(30, false), &clock(), &mut out);
    assert_eq!(out.take(), Vec::new());
    session.signal(activated(5), &mut out);
    assert_eq!(
        out.take(),
        vec![
            SourceReport::Activated,
            captured_key(30, KeyAction::Press),
            captured_key(30, KeyAction::Release),
        ]
    );
}

#[test]
fn input_after_a_release_is_discarded_when_the_devices_stop() {
    let bus = FakeBus::default();
    let mut session = open(&bus);
    let mut out = Reports::default();
    session.signal(activated(5), &mut out);
    session.ei(EiInput::StartEmulating { device: 3 }, &clock(), &mut out);
    session.ei(EiInput::StartEmulating { device: 4 }, &clock(), &mut out);
    session.release(clock().instant(), &mut out);
    session.ei(key(30, true), &clock(), &mut out);
    session.ei(EiInput::StopEmulating { device: 3 }, &clock(), &mut out);
    session.ei(EiInput::DeviceRemoved { device: 4 }, &clock(), &mut out);
    session.ei(EiInput::StartEmulating { device: 3 }, &clock(), &mut out);
    session.ei(key(31, true), &clock(), &mut out);
    session.signal(activated(6), &mut out);
    assert_eq!(
        out.take(),
        vec![
            SourceReport::Activated,
            SourceReport::Activated,
            captured_key(31, KeyAction::Press),
        ]
    );
}

fn failing(method: Method) -> (Method, BusErrorKind) {
    (
        method,
        BusErrorKind::Call("org.freedesktop.DBus.Error.Failed: the backend refused".to_owned()),
    )
}

/// A session with capture active at activation 5 and one device emulating.
fn capturing(bus: &FakeBus, out: &mut Reports) -> Session<FakeBus> {
    let mut session = open(bus);
    session.signal(activated(5), out);
    session.ei(EiInput::StartEmulating { device: 3 }, &clock(), out);
    out.take();
    bus.clear_calls();
    session
}

/// The clocks read `after` past [`clock`].
fn later(after: Duration) -> ClockReference {
    ClockReference::new(
        clock().instant() + after,
        MonotonicTime::new(Duration::from_secs(100) + after),
    )
}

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

#[test]
fn the_end_of_an_earlier_activation_is_ignored() {
    let bus = FakeBus::default();
    let mut session = open(&bus);
    let mut out = Reports::default();
    session.signal(activated(9), &mut out);
    session.signal(deactivated(8), &mut out);
    session.ei(EiInput::StartEmulating { device: 1 }, &clock(), &mut out);
    session.ei(key(30, true), &clock(), &mut out);
    session.signal(deactivated(9), &mut out);
    session.signal(deactivated(9), &mut out);
    assert_eq!(
        out.take(),
        vec![
            SourceReport::Activated,
            captured_key(30, KeyAction::Press),
            ended(EndReason::Deactivated, None),
        ]
    );
}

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
fn a_lost_eis_connection_ends_capture_and_closes_the_session() {
    let bus = FakeBus::default();
    let mut session = open(&bus);
    let mut out = Reports::default();
    session.signal(activated(1), &mut out);
    let flow = session.ei(
        EiInput::Disconnected {
            detail: "the compositor closed the connection".to_owned(),
        },
        &clock(),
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
