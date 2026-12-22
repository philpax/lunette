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
        Activation, ButtonCode, CaptureChange, CaptureHandle, CaptureSettings, CaptureState,
        CapturedEvent, Chord, Delivery, EndReason, KeyAction, KeyCode, Locks, Presence, Refusal,
        Refused, SourceKind, SourceReport, SystemClock, Unavailable, Waiting, WorkerConfig,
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
    requests: RefCell<Vec<&'static str>>,
    settings: RefCell<Vec<CaptureSettings>>,
    frames: RefCell<Vec<Presence>>,
    pending: RefCell<Vec<Delivery>>,
}

impl ScriptedCapture {
    fn deliver(&self, delivery: Delivery) {
        self.pending.borrow_mut().push(delivery);
    }
}

impl CaptureControl for ScriptedCapture {
    fn request_start(&self) {
        self.requests.borrow_mut().push("start");
    }

    fn request_stop(&self) {
        self.requests.borrow_mut().push("stop");
    }

    fn configure(&self, settings: CaptureSettings) {
        self.settings.borrow_mut().push(settings);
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

fn started(source: SourceKind) -> Delivery {
    Delivery::Changed(CaptureChange::Started {
        source,
        locks: Locks::default(),
    })
}

fn ended(reason: EndReason) -> Delivery {
    Delivery::Changed(CaptureChange::Ended {
        reason,
        detail: None,
    })
}

fn key(code: u16, action: KeyAction) -> Delivery {
    Delivery::Input(CapturedEvent::Key {
        key: KeyCode::new(code),
        action,
    })
}

/// The status as `state waiting source unavailable…`.
fn status(harness: &Harness) -> String {
    run(
        &harness.lua,
        "local status = lunette.inputCapture()
         local parts = { status.state, status.waiting or '-', status.source or '-' }
         for _, unavailable in status.unavailable do
           parts[#parts + 1] = unavailable.source .. ': ' .. unavailable.reason
         end
         return table.concat(parts, ' ')",
    )
}

#[test]
fn the_status_follows_each_change() {
    let capture = Rc::new(ScriptedCapture::default());
    let harness = Harness::new(Rc::clone(&capture) as Rc<_>);
    assert_eq!(status(&harness), "inactive - -");

    for (delivery, expected) in [
        (
            Delivery::Changed(CaptureChange::Refused(Refused::unavailable(vec![
                Unavailable {
                    source: SourceKind::Evdev,
                    reason: "no read access".to_owned(),
                },
            ]))),
            "inactive - - evdev: no read access",
        ),
        (
            Delivery::Changed(CaptureChange::Pending(Waiting::Opening)),
            "pending opening -",
        ),
        (
            Delivery::Changed(CaptureChange::Pending(Waiting::Barrier)),
            "pending barrier -",
        ),
        (started(SourceKind::Portal), "active - portal"),
        (
            Delivery::Changed(CaptureChange::Unchanged(CaptureState::Active)),
            "active - portal",
        ),
        (ended(EndReason::Chord), "inactive - -"),
    ] {
        capture.deliver(delivery);
        harness.frame(Presence::Visible);
        assert_eq!(status(&harness), expected);
    }
}

#[test]
fn requests_reach_capture_and_each_frame_reports_its_presence() {
    let capture = Rc::new(ScriptedCapture::default());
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
    let capture = Rc::new(ScriptedCapture::default());
    let harness = Harness::new(Rc::clone(&capture) as Rc<_>);
    run::<()>(
        &harness.lua,
        "changes = {}
         lunette.onInputCaptureChanged(function(event) changes[#changes + 1] = event end)",
    );

    capture.deliver(started(SourceKind::Evdev));
    harness.frame(Presence::Visible);
    assert_eq!(
        run::<String>(&harness.lua, "return lunette.inputCapture().state"),
        "active"
    );

    capture.deliver(Delivery::Changed(CaptureChange::Ended {
        reason: EndReason::Failed,
        detail: Some("every device vanished".to_owned()),
    }));
    capture.deliver(Delivery::Changed(CaptureChange::Pending(Waiting::Held)));
    capture.deliver(Delivery::Changed(CaptureChange::Refused(
        Refusal::Locked.into(),
    )));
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
        "started active evdev - -; ended inactive - failed every device vanished; \
         pending pending - held -; refused inactive - locked -"
    );
    assert_eq!(
        run::<String>(&harness.lua, "return lunette.inputCapture().state"),
        "inactive"
    );
}

#[test]
fn captured_keys_reach_lovrs_callbacks_tagged_with_their_source() {
    let capture = Rc::new(ScriptedCapture::default());
    let harness = Harness::new(Rc::clone(&capture) as Rc<_>);
    capture.deliver(started(SourceKind::Evdev));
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
    let capture = Rc::new(ScriptedCapture::default());
    let harness = Harness::new(Rc::clone(&capture) as Rc<_>);
    capture.deliver(started(SourceKind::Evdev));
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
    let capture = Rc::new(ScriptedCapture::default());
    let harness = Harness::new(Rc::clone(&capture) as Rc<_>);
    capture.deliver(started(SourceKind::Evdev));
    capture.deliver(Delivery::Input(CapturedEvent::Motion { dx: 1.0, dy: 0.0 }));
    harness.session.begin(snapshot(Vec::new(), Vec::new()));
    harness.session.pump_capture(Some(Presence::Visible));
    harness.sink.take();

    harness.frame(Presence::Visible);

    assert_eq!(run::<usize>(&harness.lua, "return #calls"), 0);
}

#[test]
fn a_start_that_gives_up_leaves_what_host_injection_holds() {
    let capture = Rc::new(ScriptedCapture::default());
    let harness = Harness::new(Rc::clone(&capture) as Rc<_>);
    capture.deliver(Delivery::Changed(CaptureChange::Pending(Waiting::Barrier)));
    capture.deliver(ended(EndReason::Request));
    harness.frame(Presence::Visible);

    assert!(!harness.host.events().contains(&HostEvent::ReleasedHeld));
}

#[test]
fn an_ended_capture_releases_what_host_injection_holds() {
    let capture = Rc::new(ScriptedCapture::default());
    let harness = Harness::new(Rc::clone(&capture) as Rc<_>);
    capture.deliver(started(SourceKind::Evdev));
    harness.frame(Presence::Visible);
    assert!(!harness.host.events().contains(&HostEvent::ReleasedHeld));

    capture.deliver(ended(EndReason::Stall));
    harness.frame(Presence::Visible);

    assert!(harness.host.events().contains(&HostEvent::ReleasedHeld));
}

/// The native bindings' ids, contexts, keys, and controller holds.
fn bindings(harness: &Harness) -> String {
    run(
        &harness.lua,
        "local parts = {}
         for _, binding in lunette.nativeBindings() do
           parts[#parts + 1] = table.concat({ binding.entry, binding.id, binding.context,
             table.concat(binding.keys, '+'),
             binding.controllers and (binding.controllers.button .. ' ' .. binding.controllers.hold) or '-' }, ' ')
         end
         return table.concat(parts, '; ')",
    )
}

#[test]
fn the_configured_chord_and_listening_reach_capture_and_the_native_bindings() {
    let capture = Rc::new(ScriptedCapture::default());
    let harness = Harness::configured(
        Rc::clone(&capture) as Rc<_>,
        Some("return { lunette = { capture = { chord = { 'rctrl', 'f12' }, listen = true } } }"),
    );

    assert_eq!(
        *capture.settings.borrow(),
        [CaptureSettings {
            chord: Chord::new([KeyCode::LEFT_CTRL, KeyCode::new(88)]).expect("a chord"),
            listen: true,
        }]
    );
    assert_eq!(
        bindings(&harness),
        "native/capture native/capture.toggle always lctrl+f12 -; \
         native/safe-mode native/safe-mode.reload safe-mode f5 trigger 2"
    );
}

#[test]
fn a_malformed_chord_keeps_the_default_emergency_release_and_does_not_listen() {
    let capture = Rc::new(ScriptedCapture::default());
    let harness = Harness::configured(
        Rc::clone(&capture) as Rc<_>,
        Some("return { lunette = { capture = { chord = { 'hyper' }, listen = true } } }"),
    );

    assert_eq!(*capture.settings.borrow(), [CaptureSettings::default()]);
    assert!(bindings(&harness).contains("always escape+lshift+lgui"));
}

#[test]
fn the_settings_are_read_once_per_state_and_not_again_on_reload() {
    let capture = Rc::new(ScriptedCapture::default());
    let harness = Harness::configured(
        Rc::clone(&capture) as Rc<_>,
        Some("return { lunette = { capture = { chord = { 'f12' } } } }"),
    );

    // Lua changes the resolved configuration, and a source reload requires
    // the module again in the same state.
    let changed: Table = harness
        .lua
        .load("return { lunette = { capture = { chord = { 'f1' } } } }")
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

    assert_eq!(capture.settings.borrow().len(), 1);
    assert!(bindings(&harness).contains("always f12 "));
}

#[test]
fn relative_motion_reaches_a_host_sink_and_not_a_window_sink() {
    let capture = Rc::new(ScriptedCapture::default());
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
    let capture = Rc::new(ScriptedCapture::default());
    let harness = Harness::new(Rc::clone(&capture) as Rc<_>);
    capture.deliver(started(SourceKind::Portal));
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

    capture.deliver(ended(EndReason::Deactivated));
    harness.frame(Presence::Visible);
    let (pointed, available): (bool, bool) = run(
        &harness.lua,
        "return lunette.monitors()[1].sink:pointer(1, 1), lunette.relativeMotion().available",
    );
    assert_eq!((pointed, available), (true, true));
}

#[test]
fn host_sinks_refuse_input_while_a_remapper_grabs_the_injection_devices() {
    let capture = Rc::new(ScriptedCapture::default());
    let harness = Harness::new(Rc::clone(&capture) as Rc<_>);
    *harness.host.grab.borrow_mut() = InjectionGrab::Grabbed(vec![Product::Keyboard]);
    capture.deliver(started(SourceKind::Evdev));
    harness.frame(Presence::Visible);

    let (pointed, available, reason): (bool, bool, String) = run(
        &harness.lua,
        "local support = lunette.relativeMotion()
         return lunette.monitors()[1].sink:pointer(1, 1), support.available, support.reason",
    );
    assert_eq!((pointed, available), (false, false));
    assert!(reason.contains("lunette Keyboard"), "{reason}");

    capture.deliver(ended(EndReason::Request));
    harness.frame(Presence::Visible);
    let pointed: bool = run(
        &harness.lua,
        "return lunette.monitors()[1].sink:pointer(1, 1)",
    );
    assert!(pointed, "the refusal lasts as long as capture");
}

#[test]
fn host_sinks_take_input_during_capture_when_nothing_grabs_the_injection_devices() {
    let capture = Rc::new(ScriptedCapture::default());
    let harness = Harness::new(Rc::clone(&capture) as Rc<_>);
    capture.deliver(started(SourceKind::Evdev));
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
fn a_start_through_lua_captures_and_the_chord_ends_it_without_lua() {
    let source = FakeSource::new(SourceKind::Evdev, Activation::Request);
    let log = source.log();
    let handle = CaptureHandle::spawn(WorkerConfig {
        opener: source.opener(),
        inhibitor: Box::new(FakeInhibitor::default()),
        clock: Box::new(SystemClock),
    })
    .expect("the worker thread");
    let harness = Harness::new(Rc::new(handle));

    // The first frame reports the simulator, so the start is not refused.
    harness.frame(Presence::Simulator);
    assert_eq!(log.lock().opens, 0, "nothing opens before the request");
    run::<()>(&harness.lua, "lunette.startInputCapture()");
    wait_for(&harness, "active");
    assert!(log.lock().grabbed);

    let reporter = log.lock().reporter.clone().expect("an open source");
    for key in Chord::default().keys() {
        for event in [
            CapturedEvent::Motion { dx: 1.0, dy: 0.0 },
            CapturedEvent::Key {
                key,
                action: KeyAction::Press,
            },
        ] {
            assert!(reporter.source(SourceReport::Captured(event)));
        }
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
