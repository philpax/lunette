//! Host input capture through the Lua API: its state, its changes, the
//! captured input LÖVR's callbacks receive tagged with their source, the native
//! bindings, and relative motion.

use std::{
    cell::RefCell,
    rc::Rc,
    time::{Duration, Instant},
};

use lunette_capture::{
    hid::{
        RelativeMotion,
        identity::{InjectionGrab, Product},
    },
    input_capture::{
        Activation, Availability, ButtonCode, CaptureChange, CaptureHandle, CapturedEvent,
        Delivery, EndReason, KeyAction, KeyCode, Presence, Refusal, SourceKind, SystemClock,
        TimedEvent, Toggle, Unavailable, WorkerConfig, channel,
        fake::{FakeInhibitor, FakeSource},
    },
};
use mlua::Table;
use pretty_assertions::assert_eq;

use super::*;
use crate::{
    capture::CaptureControl,
    lua::tests::monitors::{FakeMirrors, HostEvent, RecordingHost},
};

/// A capture control that records requests and hands back scripted deliveries.
#[derive(Debug, Default)]
struct ScriptedCapture {
    availability: Availability,
    requests: RefCell<Vec<&'static str>>,
    toggles: RefCell<Vec<Option<Toggle>>>,
    frames: RefCell<Vec<Presence>>,
    pending: RefCell<Vec<Delivery>>,
}

impl ScriptedCapture {
    fn evdev() -> Rc<Self> {
        Rc::new(Self {
            availability: Availability {
                source: Some((SourceKind::Evdev, Activation::Request)),
                unavailable: Vec::new(),
            },
            ..Self::default()
        })
    }

    fn deliver(&self, delivery: Delivery) {
        self.pending.borrow_mut().push(delivery);
    }
}

impl CaptureControl for ScriptedCapture {
    fn availability(&self) -> Availability {
        self.availability.clone()
    }

    fn request_start(&self) {
        self.requests.borrow_mut().push("start");
    }

    fn request_stop(&self) {
        self.requests.borrow_mut().push("stop");
    }

    fn set_toggle(&self, toggle: Option<Toggle>) {
        self.toggles.borrow_mut().push(toggle);
    }

    fn frame(&self, presence: Presence) {
        self.frames.borrow_mut().push(presence);
    }

    fn drain(&self) -> Vec<Delivery> {
        std::mem::take(&mut self.pending.borrow_mut())
    }
}

struct Harness {
    session: TestSession,
    sink: RecordingEventSink,
    host: Rc<RecordingHost>,
    lua: Lua,
}

impl Harness {
    fn new(capture: Rc<dyn CaptureControl>) -> Self {
        Self::configured(capture, None)
    }

    /// A harness whose resolved `conf.luau` configuration is `configuration`.
    fn configured(capture: Rc<dyn CaptureControl>, configuration: Option<&str>) -> Self {
        let sink = RecordingEventSink::default();
        let host = Rc::new(RecordingHost::default());
        let session = Session::new_with_audio(
            Box::new(sink.clone()),
            Rc::new(PoolRegistry::new(LayerPool::new(FakeLayers::new(
                GENEROUS_LAYER_LIMIT,
            )))),
            FakeMirrors::one() as Rc<_>,
            Rc::clone(&host) as Rc<_>,
            Rc::new(NoAudioRegistry::new(
                "audio capture has no backend in this test",
            )),
            capture,
        );
        session.begin(snapshot(Vec::new(), Vec::new()));
        let lua = crate::test_lua::session_lua();
        if let Some(configuration) = configuration {
            let table: Table = lua
                .load(configuration)
                .eval()
                .expect("a configuration table");
            lua.set_named_registry_value("_lovrconf", table)
                .expect("LÖVR's resolved configuration registry entry");
        }
        install(&lua, &session).expect("the module installs");
        lua.load(
            "lovr = {} lovr.handlers = setmetatable({}, { __index = lovr })
             calls = {}
             local function record(name)
               return function(...)
                 calls[#calls + 1] = { name = name, args = table.pack(...) }
               end
             end
             lovr.keypressed = record('keypressed')
             lovr.keyreleased = record('keyreleased')
             lovr.textinput = record('textinput')
             lovr.mousemoved = record('mousemoved')
             lovr.mousepressed = record('mousepressed')
             lovr.mousereleased = record('mousereleased')
             lovr.wheelmoved = record('wheelmoved')",
        )
        .exec()
        .expect("the lovr scaffolding loads");
        lua.load("lunette = require '@lunette'")
            .exec()
            .expect("require resolves the module");
        Self {
            session,
            sink,
            host,
            lua,
        }
    }

    /// Runs one frame boundary and dispatches what it queued.
    fn frame(&self, presence: Presence) {
        self.session.begin(snapshot(Vec::new(), Vec::new()));
        self.session.pump_capture(Some(presence));
        poll(&self.lua, &self.sink);
    }
}

fn started() -> Delivery {
    Delivery::Changed(CaptureChange::Started {
        source: SourceKind::Evdev,
    })
}

fn key(code: u16, action: KeyAction) -> Delivery {
    Delivery::Input(CapturedEvent::Key {
        key: KeyCode::new(code),
        action,
    })
}

#[test]
fn the_status_reports_the_source_and_why_others_are_unavailable() {
    let capture = Rc::new(ScriptedCapture {
        availability: Availability {
            source: Some((SourceKind::Portal, Activation::Barrier)),
            unavailable: vec![Unavailable {
                source: SourceKind::Evdev,
                reason: "no read access to /dev/input".to_owned(),
            }],
        },
        ..ScriptedCapture::default()
    });
    let harness = Harness::new(capture);

    let (state, source, activation, available, unavailable_source, reason): (
        String,
        String,
        String,
        bool,
        String,
        String,
    ) = run(
        &harness.lua,
        "local status = lunette.inputCapture()
         return status.state, status.source, status.activation, status.available,
           status.unavailable[1].source, status.unavailable[1].reason",
    );
    assert_eq!(
        (
            state.as_str(),
            source.as_str(),
            activation.as_str(),
            available,
            unavailable_source.as_str(),
            reason.as_str()
        ),
        (
            "inactive",
            "portal",
            "barrier",
            true,
            "evdev",
            "no read access to /dev/input"
        )
    );
}

#[test]
fn a_host_without_a_source_refuses_a_start_as_unavailable() {
    let harness = Harness::new(Rc::new(NoCapture::new(vec![Unavailable {
        source: SourceKind::Portal,
        reason: "the desktop portal backend has no InputCapture interface".to_owned(),
    }])));
    run::<()>(
        &harness.lua,
        "changes = {}
         lunette.onInputCaptureChanged(function(event) changes[#changes + 1] = event end)
         lunette.startInputCapture()",
    );
    harness.frame(Presence::Visible);

    let (available, change, reason): (bool, String, String) = run(
        &harness.lua,
        "return lunette.inputCapture().available, changes[1].change, changes[1].reason",
    );
    assert_eq!(
        (available, change.as_str(), reason.as_str()),
        (false, "refused", "unavailable")
    );
}

#[test]
fn requests_reach_capture_and_each_frame_reports_its_presence() {
    let capture = ScriptedCapture::evdev();
    let harness = Harness::new(Rc::clone(&capture) as Rc<_>);

    run::<()>(
        &harness.lua,
        "lunette.startInputCapture() lunette.stopInputCapture()",
    );
    harness.frame(Presence::Hidden);

    assert_eq!(*capture.requests.borrow(), ["start", "stop"]);
    assert_eq!(*capture.frames.borrow(), [Presence::Hidden]);
}

#[test]
fn changes_reach_listeners_and_the_status_follows_them() {
    let capture = ScriptedCapture::evdev();
    let harness = Harness::new(Rc::clone(&capture) as Rc<_>);
    run::<()>(
        &harness.lua,
        "changes = {}
         lunette.onInputCaptureChanged(function(event) changes[#changes + 1] = event end)",
    );

    capture.deliver(started());
    harness.frame(Presence::Visible);
    assert_eq!(
        run::<String>(&harness.lua, "return lunette.inputCapture().state"),
        "active"
    );

    capture.deliver(Delivery::Changed(CaptureChange::Ended {
        source: SourceKind::Evdev,
        reason: EndReason::Failed,
        detail: Some("every device vanished".to_owned()),
    }));
    capture.deliver(Delivery::Changed(CaptureChange::Refused {
        reason: Refusal::Hidden,
    }));
    harness.frame(Presence::Visible);

    let summary: String = run(
        &harness.lua,
        "local parts = {}
         for _, event in changes do
           parts[#parts + 1] = table.concat({ event.change, event.state, event.source or '-',
             event.reason or '-', event.detail or '-' }, ' ')
         end
         return table.concat(parts, '; ')",
    );
    assert_eq!(
        summary,
        "started active evdev - -; ended inactive evdev failed every device vanished; \
         refused inactive - hidden -"
    );
    assert_eq!(
        run::<String>(&harness.lua, "return lunette.inputCapture().state"),
        "inactive"
    );
}

#[test]
fn captured_keys_reach_lovrs_callbacks_tagged_with_their_source() {
    let capture = ScriptedCapture::evdev();
    let harness = Harness::new(Rc::clone(&capture) as Rc<_>);
    capture.deliver(started());
    capture.deliver(key(42, KeyAction::Press));
    capture.deliver(key(42, KeyAction::Release));
    harness.frame(Presence::Visible);

    let (pressed, released): (String, String) = run(
        &harness.lua,
        "local press, release = calls[1], calls[2]
         return table.concat({ press.name, press.args[1], tostring(press.args[2]),
             tostring(press.args[3]), tostring(press.args[4].shift), press.args[5] }, ' '),
           table.concat({ release.name, release.args[1], tostring(release.args[3].shift),
             release.args[4] }, ' ')",
    );
    assert_eq!(
        (pressed.as_str(), released.as_str()),
        (
            "keypressed lshift 50 false true capture",
            "keyreleased lshift false capture"
        )
    );
    assert!(
        error(&harness.lua, "calls[1].args[4].shift = false").contains("readonly"),
        "the modifier table is read-only, as LÖVR's is"
    );
}

#[test]
fn captured_mouse_input_reaches_lovrs_mouse_callbacks() {
    let capture = ScriptedCapture::evdev();
    let harness = Harness::new(Rc::clone(&capture) as Rc<_>);
    capture.deliver(started());
    capture.deliver(Delivery::Input(CapturedEvent::Motion { dx: 3.0, dy: -2.0 }));
    capture.deliver(Delivery::Input(CapturedEvent::Button {
        button: ButtonCode::RIGHT,
        pressed: true,
    }));
    capture.deliver(Delivery::Input(CapturedEvent::Wheel { dx: 0.0, dy: 1.0 }));
    harness.frame(Presence::Visible);

    let calls: String = run(
        &harness.lua,
        "local parts = {}
         for _, call in calls do
           local strings = {}
           for index = 1, call.args.n do strings[index] = tostring(call.args[index]) end
           parts[#parts + 1] = call.name .. ' ' .. table.concat(strings, ' ')
         end
         return table.concat(parts, '; ')",
    );
    assert_eq!(
        calls,
        "mousemoved 3 -2 3 -2 capture; mousepressed 3 -2 2 capture; wheelmoved 0 1 capture"
    );
}

#[test]
fn a_frame_boundary_discards_captured_input_left_undispatched() {
    let capture = ScriptedCapture::evdev();
    let harness = Harness::new(Rc::clone(&capture) as Rc<_>);
    capture.deliver(started());
    capture.deliver(Delivery::Input(CapturedEvent::Motion { dx: 1.0, dy: 0.0 }));
    harness.session.begin(snapshot(Vec::new(), Vec::new()));
    harness.session.pump_capture(Some(Presence::Visible));
    harness.sink.take();

    harness.frame(Presence::Visible);

    assert_eq!(run::<usize>(&harness.lua, "return #calls"), 0);
}

#[test]
fn an_ended_capture_releases_what_host_injection_holds() {
    let capture = ScriptedCapture::evdev();
    let harness = Harness::new(Rc::clone(&capture) as Rc<_>);
    capture.deliver(started());
    harness.frame(Presence::Visible);
    assert!(!harness.host.events().contains(&HostEvent::ReleasedHeld));

    capture.deliver(Delivery::Changed(CaptureChange::Ended {
        source: SourceKind::Evdev,
        reason: EndReason::Stall,
        detail: None,
    }));
    harness.frame(Presence::Visible);

    assert!(harness.host.events().contains(&HostEvent::ReleasedHeld));
}

#[test]
fn the_native_bindings_report_the_configured_toggle_and_safe_mode() {
    let capture = ScriptedCapture::evdev();
    let harness = Harness::configured(
        Rc::clone(&capture) as Rc<_>,
        Some("return { lunette = { capture = { toggle = 'scrolllock' } } }"),
    );

    assert_eq!(
        *capture.toggles.borrow(),
        [Some(Toggle::new(KeyCode::new(70)))]
    );
    let summary: String = run(
        &harness.lua,
        "local parts = {}
         for _, binding in lunette.nativeBindings() do
           parts[#parts + 1] = table.concat({ binding.entry, binding.id, binding.context,
             tostring(binding.enabled), binding.keyboard.key, binding.keyboard.gesture,
             binding.controllers and (binding.controllers.button .. ' ' .. binding.controllers.hold) or '-' }, ' ')
         end
         return table.concat(parts, '; ')",
    );
    assert_eq!(
        summary,
        "native/capture native/capture.toggle always true scrolllock tap -; \
         native/safe-mode native/safe-mode.reload safe-mode true f5 press trigger 2"
    );
}

#[test]
fn the_toggle_is_read_once_per_state_and_not_again_on_reload() {
    let capture = ScriptedCapture::evdev();
    let harness = Harness::configured(
        Rc::clone(&capture) as Rc<_>,
        Some("return { lunette = { capture = { toggle = 'scrolllock' } } }"),
    );

    // Lua changes the resolved configuration, and a source reload requires
    // the module again in the same state.
    let changed: Table = harness
        .lua
        .load("return { lunette = { capture = { toggle = 'f1' } } }")
        .eval()
        .expect("a configuration table");
    harness
        .lua
        .set_named_registry_value("_lovrconf", changed)
        .expect("the registry entry");
    run::<()>(
        &harness.lua,
        "package.loaded['@lunette'] = nil lunette = require '@lunette'",
    );

    assert_eq!(
        *capture.toggles.borrow(),
        [Some(Toggle::new(KeyCode::new(70)))]
    );
    let key: String = run(
        &harness.lua,
        "return lunette.nativeBindings()[1].keyboard.key",
    );
    assert_eq!(key, "scrolllock");
}

#[test]
fn a_disabled_toggle_is_reported_disabled_with_its_input_reserved() {
    let capture = ScriptedCapture::evdev();
    let harness = Harness::configured(
        Rc::clone(&capture) as Rc<_>,
        Some("return { lunette = { capture = { toggle = false } } }"),
    );

    assert_eq!(*capture.toggles.borrow(), [None]);
    let (enabled, key): (bool, String) = run(
        &harness.lua,
        "local binding = lunette.nativeBindings()[1]
         return binding.enabled, binding.keyboard.key",
    );
    assert_eq!((enabled, key.as_str()), (false, "rctrl"));
}

#[test]
fn relative_motion_reaches_a_host_sink_and_not_a_window_sink() {
    let capture = ScriptedCapture::evdev();
    let harness = Harness::new(Rc::clone(&capture) as Rc<_>);

    let (available, moved): (bool, bool) = run(
        &harness.lua,
        "return lunette.relativeMotion().available, lunette.monitors()[1].sink:moveRelative(4, -1)",
    );

    assert!(available);
    assert!(moved);
    assert!(harness.host.events().contains(&HostEvent::Relative {
        delta: RelativeMotion { dx: 4.0, dy: -1.0 },
    }));
    assert!(
        error(
            &harness.lua,
            "lunette.monitors()[1].sink:moveRelative(0 / 0, 0)"
        )
        .contains("two finite numbers")
    );
}

#[test]
fn host_sinks_refuse_input_while_portal_capture_is_active() {
    let capture = Rc::new(ScriptedCapture {
        availability: Availability {
            source: Some((SourceKind::Portal, Activation::Barrier)),
            unavailable: Vec::new(),
        },
        ..ScriptedCapture::default()
    });
    let harness = Harness::new(Rc::clone(&capture) as Rc<_>);
    capture.deliver(Delivery::Changed(CaptureChange::Started {
        source: SourceKind::Portal,
    }));
    harness.frame(Presence::Visible);

    let (pointed, moved, available, dead): (bool, bool, bool, bool) = run(
        &harness.lua,
        "local sink = lunette.monitors()[1].sink
         return sink:pointer(1, 1), sink:moveRelative(1, 0), lunette.relativeMotion().available, sink.dead",
    );
    assert_eq!(
        (pointed, moved, available, dead),
        (false, false, false, false)
    );

    capture.deliver(Delivery::Changed(CaptureChange::Ended {
        source: SourceKind::Portal,
        reason: EndReason::Deactivated,
        detail: None,
    }));
    harness.frame(Presence::Visible);
    let (pointed, available): (bool, bool) = run(
        &harness.lua,
        "return lunette.monitors()[1].sink:pointer(1, 1), lunette.relativeMotion().available",
    );
    assert_eq!((pointed, available), (true, true));
}

#[test]
fn host_sinks_refuse_input_while_a_remapper_grabs_the_injection_devices() {
    let capture = ScriptedCapture::evdev();
    let harness = Harness::new(Rc::clone(&capture) as Rc<_>);
    *harness.host.grab.borrow_mut() = InjectionGrab::Grabbed(vec![Product::Keyboard]);
    capture.deliver(Delivery::Changed(CaptureChange::Started {
        source: SourceKind::Evdev,
    }));
    harness.frame(Presence::Visible);

    let (pointed, available, reason): (bool, bool, String) = run(
        &harness.lua,
        "local support = lunette.relativeMotion()
         return lunette.monitors()[1].sink:pointer(1, 1), support.available, support.reason",
    );
    assert_eq!((pointed, available), (false, false));
    assert!(reason.contains("lunette Keyboard"), "{reason}");

    capture.deliver(Delivery::Changed(CaptureChange::Ended {
        source: SourceKind::Evdev,
        reason: EndReason::Request,
        detail: None,
    }));
    harness.frame(Presence::Visible);
    let pointed: bool = run(
        &harness.lua,
        "return lunette.monitors()[1].sink:pointer(1, 1)",
    );
    assert!(pointed, "the refusal lasts as long as capture");
}

#[test]
fn host_sinks_take_input_during_capture_when_nothing_grabs_the_injection_devices() {
    let capture = ScriptedCapture::evdev();
    let harness = Harness::new(Rc::clone(&capture) as Rc<_>);
    capture.deliver(Delivery::Changed(CaptureChange::Started {
        source: SourceKind::Evdev,
    }));
    harness.frame(Presence::Visible);

    let pointed: bool = run(
        &harness.lua,
        "return lunette.monitors()[1].sink:pointer(1, 1)",
    );
    assert!(pointed);
}

#[test]
fn relative_motion_is_unavailable_when_host_input_is_off() {
    let (session, _sink, _registry) = layered_session(Vec::new(), GENEROUS_LAYER_LIMIT);
    let lua = lua(&session);

    let (available, reason): (bool, String) = run(
        &lua,
        "local support = lunette.relativeMotion() return support.available, support.reason",
    );
    assert_eq!(
        (available, reason.as_str()),
        (false, "host input is switched off")
    );
}

#[test]
fn a_start_through_lua_captures_through_the_worker_and_its_fake_source() {
    let (reporter, inbox) = channel();
    let source = FakeSource::new(SourceKind::Evdev, Activation::Request);
    let log = source.log();
    let handle = CaptureHandle::spawn(WorkerConfig {
        inbox,
        availability: Availability {
            source: Some((SourceKind::Evdev, Activation::Request)),
            unavailable: Vec::new(),
        },
        source: Some(Box::new(source)),
        inhibitor: Box::new(FakeInhibitor::default()),
        clock: Box::new(SystemClock),
        toggle: Some(Toggle::new(KeyCode::RIGHT_CTRL)),
    })
    .expect("the worker thread");
    let harness = Harness::new(Rc::new(handle));

    // The first frame reports the simulator, so the start is not refused.
    harness.frame(Presence::Simulator);
    run::<()>(&harness.lua, "lunette.startInputCapture()");
    wait_for(&harness, "active");
    assert!(log.lock().grabbed);

    // The toggle ends capture from captured input alone, without Lua.
    let pressed = Instant::now();
    for action in [KeyAction::Press, KeyAction::Release] {
        assert!(
            reporter.source(lunette_capture::input_capture::SourceReport::Captured(
                TimedEvent::new(
                    CapturedEvent::Key {
                        key: KeyCode::RIGHT_CTRL,
                        action,
                    },
                    pressed,
                )
            ))
        );
    }
    wait_for(&harness, "inactive");
    assert!(!log.lock().grabbed);
}

/// Runs frames until the reported state is `state`, or fails after a bound.
fn wait_for(harness: &Harness, state: &str) {
    let deadline = Instant::now() + Duration::from_secs(10);
    loop {
        harness.frame(Presence::Simulator);
        if run::<String>(&harness.lua, "return lunette.inputCapture().state") == state {
            return;
        }
        assert!(Instant::now() < deadline, "capture never became {state}");
        std::thread::yield_now();
    }
}
