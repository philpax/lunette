mod activation;
mod endings;
mod opening;
mod pump;
mod rearming;
mod release;
mod stale_worker;

use std::{
    collections::VecDeque,
    sync::{Arc, OnceLock},
    time::{Duration, Instant},
};

use parking_lot::Mutex;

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

/// The worker's inbox, or a stopped or unresponsive worker.
#[derive(Debug, Default)]
struct Reports {
    reports: Vec<SourceReport>,
    stopped: bool,
    /// Whether the worker's heartbeat is stale.
    stale: bool,
    /// Whether the worker's inbox is full, which holds a report until the
    /// worker takes one, or for good while the worker is stale.
    full: bool,
}

impl Report for Reports {
    fn report(&mut self, report: SourceReport) -> Result<(), Unsent> {
        if self.stopped {
            return Err(Unsent::Stopped);
        }
        if self.stale && self.full {
            return Err(Unsent::Full(report));
        }
        self.reports.push(report);
        Ok(())
    }

    fn worker_stale(&self) -> bool {
        self.stale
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
