//! Provides the native `lunette` module to Lua.
//!
//! Each frame reads one immutable snapshot, and mutations queue until [`Session::flush`]. Dead
//! handles return `false` and keep their last-known values.
//! [The Lua API](../../../docs/development/native/lua-api.md#errors) states the error boundaries.

mod audio;
pub(crate) mod capture;
mod capture_window;
mod claim;
mod cursor;
pub mod declarations;
mod drag;
pub mod glyphs;
pub mod keys;
pub mod layout;
mod monitor;
#[cfg(windows)]
pub(crate) mod monitor_input;
mod output;
mod process;
pub mod save_file;
mod seat;
mod sink;
mod subscribers;
pub mod svg;
#[cfg(test)]
mod tests;
mod text;
pub mod values;
mod window;

#[cfg(target_os = "linux")]
use std::cell::OnceCell;
#[cfg(unix)]
use std::os::unix::ffi::OsStringExt;
use std::{
    cell::{Cell, RefCell},
    collections::HashMap,
    ffi::{OsString, c_void},
    mem,
    path::PathBuf,
    rc::Rc,
    sync::Arc,
};

use lunette_capture::input_capture::{CapturedEvent, KeyAction};
use lunette_lovr::raw::{_luax_pushtype, ObjectType_T_Texture};
use lunette_protocol::{
    ADOPTED_PROCESS_ID_MIN, Argv, Command, DEFAULT_OUTPUT, DEFAULT_SEAT, OutputId, PixelSize,
    ProcessId, RepeatPolicy, SURFACE_UNITS_PER_DETENT, SeatId, Snapshot, SpawnRequest, WindowId,
    WindowSnapshot,
};
use mlua::{ErrorContext, Function, Lua, Table, Value};

pub use crate::lua::{
    claim::{Claim, ClaimRegistry, LuaLayer, PoolRegistry},
    drag::Drag,
    monitor::Monitor,
    output::Output,
    process::Process,
    seat::Seat,
    sink::Sink,
    text::text_boundaries,
    window::Window,
};
use crate::{
    applications::Application,
    audio::AudioRegistry,
    callback_error::{self, TracedError},
    capture::{CaptureControl, CaptureSession, desktop_keys::desktop_key},
    events::{
        CAPTURED_INPUT, ERROR, EventName, EventQueue, EventSink, LuaEvent, install_dispatchers,
        subscription_functions,
    },
    host::HostSinks,
    lua::{
        audio::{AudioCapture, AudioSource, open_audio},
        capture::{
            InputCaptureStatus, NativeBinding, RelativeMotionSupport, input_capture_status,
            native_bindings, relative_motion_support,
        },
        claim::{ClaimLayer, claim_layer},
        declarations::{FunctionSpec, NullTexture, Options, Record, Type, module, record},
        keys::{KeyCodes, ModifierName, locking_modifier_names, modifier_names},
        monitor::{MonitorSelection, monitor_selection, monitors, select_monitors},
        output::{NewOutput, new_output, outputs},
        seat::{
            KeyRepeat, NewSeat, SetKeymap, default_seat, new_seat, seats, set_key_repeat,
            set_keymap,
        },
        subscribers::{Subscribers, SubscriptionId},
        values::{Cancel, ErrorListener},
        window::ResizeRequests,
    },
    mirrors::MirrorRegistry,
    plugin::{
        attachment::{PluginFailure, set_reporter},
        declarations::install as install_plugin,
    },
    properties::WindowProperties,
    reload::reload_from_lua,
    safe_mode::{BootEntry, SafeModeRequest, restart_into_safe_mode},
    scale,
    scene::{Gate, SceneRendering, install_gate},
    texture::{CopyableTexture, FrameGeneration, LovrTexture, MonitorTextures, TextureLedger},
};

/// The name `require` resolves through, and the root of the native surface.
pub const MODULE_NAME: &str = "@lunette";

/// Registers [`MODULE_NAME`] in `package.preload`.
///
/// Each `require` creates a module table for the current session, so a reload keeps no reference to
/// the prior state.
///
/// # Errors
///
/// Returns an error if `package.preload` is unavailable or the loader cannot be created.
pub fn install<T: LuaTexture>(lua: &Lua, session: &Rc<Session<T>>) -> mlua::Result<()> {
    // A plugin's load or cleanup failure reaches `lunette.onError` listeners like a callback error.
    let reporter_session = Rc::clone(session);
    set_reporter(
        lua,
        Rc::new(move |lua: &Lua, failure: &PluginFailure| {
            callback_error::report(
                lua,
                &reporter_session.listeners(ERROR),
                &failure.context(),
                &failure.lua_error(),
            );
        }),
    );

    // The gate belongs to the state, not the module, so a configuration that never requires
    // `lunette` still has it.
    let gate_session = Rc::clone(session);
    install_gate(lua, move || gate_session.scene_gate())?;

    let preload: Table = lua.globals().get::<Table>("package")?.get("preload")?;
    let session = Rc::clone(session);
    let loader = lua.create_function(move |lua, ()| module(lua, &session))?;
    preload.set(MODULE_NAME, loader)
}

#[cfg(target_os = "linux")]
use crate::{applications::ApplicationCatalog, keymaps::KeymapCache};

/// Holds session state shared by Lua handles and the frame loop.
///
/// It outlives Lua states and serves only the main Lua state. The texture type is generic so tests
/// run without a graphics device.
#[derive(Debug)]
pub struct Session<T> {
    #[cfg(windows)]
    pub(crate) window_picker: RefCell<capture_window::WindowPicker>,
    frame: RefCell<Frame>,
    textures: RefCell<TextureLedger<T>>,
    /// Mirrored monitor textures, keyed by monitor. [`crate::texture::MonitorTextures`] states why
    /// they are apart from the surface ledger.
    monitors: RefCell<MonitorTextures<T>>,
    events: RefCell<EventQueue>,
    /// The listeners for each event, in subscription order. Held on the session so library and
    /// configuration handlers are peers.
    subscribers: RefCell<Subscribers>,
    /// Where a pushed event is announced. Boxed because a second type parameter on every handle
    /// costs more to read than the indirection costs to run.
    sink: Box<dyn EventSink>,
    /// The shared layer pool used by Lua handles and frame rendering.
    claims: Rc<dyn ClaimRegistry>,
    /// The host mirrors shared by Lua handles and frame lifecycle updates.
    mirrors: Rc<dyn MirrorRegistry>,
    /// The host input provider used by sink handles.
    host: Rc<dyn HostSinks>,
    /// Audio reader ownership and frame publications, independent of graphics.
    audio: Rc<dyn AudioRegistry>,
    /// Host input capture as the main state sees it. It outlives Lua states,
    /// so a reload keeps capture.
    capture: CaptureSession,
    /// The host's applications, where an entry point attached a scanner. It outlives Lua states.
    #[cfg(target_os = "linux")]
    applications: OnceCell<ApplicationCatalog>,
    /// Each seat's published layout, compiled on this thread; [`crate::keymaps`] states why.
    #[cfg(target_os = "linux")]
    keymaps: RefCell<KeymapCache>,
    seat_names: RefCell<seat::SeatNames>,
    /// The repeat policy every seat takes, which survives Lua state reloads.
    key_repeat: Cell<RepeatPolicy>,
    /// Per-window properties that survive Lua state reloads.
    properties: RefCell<WindowProperties>,
    /// The latest size request of each window, which survives Lua state reloads.
    resizes: RefCell<ResizeRequests>,
    /// Requested scene-rendering state. The frame latches it so layer submission and the headset
    /// gate use the same value. The value survives Lua reloads.
    scene: Cell<SceneRendering>,
    /// Whether this frame recorded layer copies that nothing has submitted yet.
    /// [`crate::scene`] describes what happens if they are left unsubmitted.
    unflushed_copies: Cell<bool>,
    /// Whether the next boot runs safe mode. It survives the restart that follows the request.
    safe_mode: SafeModeRequest,
}

impl<T> Session<T> {
    /// Constructs a session around an audio registry.
    #[must_use]
    pub fn new_with_audio(
        sink: Box<dyn EventSink>,
        claims: Rc<dyn ClaimRegistry>,
        mirrors: Rc<dyn MirrorRegistry>,
        host: Rc<dyn HostSinks>,
        audio: Rc<dyn AudioRegistry>,
        capture: Rc<dyn CaptureControl>,
    ) -> Rc<Self> {
        let empty = Arc::new(Snapshot::default());
        Rc::new(Self {
            #[cfg(windows)]
            window_picker: RefCell::default(),
            frame: RefCell::new(Frame {
                snapshot: Arc::clone(&empty),
                previous: empty,
                generation: FrameGeneration::INITIAL,
                commands: Vec::new(),
                processes: 0,
                seats: 0,
                outputs: 0,
                scene: SceneRendering::default(),
            }),
            textures: RefCell::new(TextureLedger::new()),
            monitors: RefCell::new(MonitorTextures::new()),
            events: RefCell::new(EventQueue::default()),
            subscribers: RefCell::new(Subscribers::default()),
            sink,
            claims,
            mirrors,
            host,
            audio,
            capture: CaptureSession::new(capture),
            #[cfg(target_os = "linux")]
            applications: OnceCell::new(),
            #[cfg(target_os = "linux")]
            keymaps: RefCell::new(KeymapCache::default()),
            seat_names: RefCell::new(seat::SeatNames::default()),
            key_repeat: Cell::new(RepeatPolicy::default()),
            properties: RefCell::new(WindowProperties::new()),
            resizes: RefCell::default(),
            scene: Cell::new(SceneRendering::default()),
            unflushed_copies: Cell::new(false),
            safe_mode: SafeModeRequest::default(),
        })
    }

    /// Answers what the boot that is starting runs, and resets any safe-mode request.
    pub fn take_boot_entry(&self) -> BootEntry {
        self.safe_mode.take()
    }

    /// Runs `body` against the windows' latest size requests, bounding the
    /// borrow as [`Session::with_textures`] does.
    pub(crate) fn with_resizes<R>(&self, body: impl FnOnce(&mut ResizeRequests) -> R) -> R {
        body(&mut self.resizes.borrow_mut())
    }

    /// Runs `body` against the per-window properties, bounding the borrow as
    /// [`Session::with_textures`] does.
    pub fn with_properties<R>(&self, body: impl FnOnce(&mut WindowProperties) -> R) -> R {
        body(&mut self.properties.borrow_mut())
    }

    /// Runs `body` against the compiled keymaps, bounding the borrow as
    /// [`Session::with_textures`] does.
    #[cfg(target_os = "linux")]
    pub(crate) fn with_keymaps<R>(&self, body: impl FnOnce(&mut KeymapCache) -> R) -> R {
        body(&mut self.keymaps.borrow_mut())
    }

    #[must_use]
    pub fn claims(&self) -> &dyn ClaimRegistry {
        self.claims.as_ref()
    }

    #[must_use]
    pub fn mirrors(&self) -> &dyn MirrorRegistry {
        self.mirrors.as_ref()
    }

    #[must_use]
    pub fn host(&self) -> &dyn HostSinks {
        self.host.as_ref()
    }

    #[must_use]
    pub fn capture(&self) -> &CaptureSession {
        &self.capture
    }

    pub fn audio(&self) -> &dyn AudioRegistry {
        self.audio.as_ref()
    }

    /// Gives the session the scanner that `lunette.applications()` reads. A session keeps the first.
    #[cfg(target_os = "linux")]
    pub fn attach_applications(&self, catalog: ApplicationCatalog) {
        // A refused catalog is dropped here, which stops its thread.
        let _ = self.applications.set(catalog);
    }

    /// The latest finished scan of the host's desktop entries, empty without a scanner.
    fn applications(&self) -> Vec<Application> {
        #[cfg(target_os = "linux")]
        if let Some(catalog) = self.applications.get() {
            return catalog.latest();
        }
        Vec::new()
    }

    /// Resolves layer claims at the frame boundary.
    ///
    /// Call after [`Session::begin`] and before `lovr.update`. Claims created during callbacks take
    /// effect no earlier than the next frame. Lua reads the outcome from each claim's `granted` and
    /// `layer`.
    pub fn resolve_layers(&self) {
        self.claims.resolve(self.generation());
    }

    /// Installs a frame snapshot and advances the texture generation.
    ///
    /// Call once per frame, even when the snapshot is unchanged, to invalidate prior-frame texture
    /// references. Events are queued after this call so handlers read the snapshot associated with
    /// each event.
    pub fn begin(&self, snapshot: Arc<Snapshot>) {
        self.events.borrow_mut().clear();
        self.capture.clear_inputs();

        #[cfg(target_os = "linux")]
        {
            let live: Vec<SeatId> = snapshot.seats.iter().map(|seat| seat.seat).collect();
            self.keymaps.borrow_mut().retain(&live);
        }
        self.seat_names.borrow_mut().reconcile(&snapshot.seats);

        let mut frame = self.frame.borrow_mut();
        frame.previous = mem::replace(&mut frame.snapshot, snapshot);
        frame.generation = frame.generation.next();
        // Latched here so this frame's `setLayers` and gate agree.
        frame.scene = self.scene.get();
        self.unflushed_copies.set(false);

        // Properties outlive the window by one frame, because `lunwindowclosed` handlers read them
        // from the frame the window has left.
        let live: Vec<WindowId> = frame
            .snapshot
            .windows
            .iter()
            .chain(frame.previous.windows.iter())
            .map(|window| window.window)
            .collect();
        self.properties.borrow_mut().retain(&live);
        self.resizes.borrow_mut().retain(&live);
    }

    /// Reports the frame to host input capture and queues what it delivered,
    /// each callback after the ones before it. Answers whether capture ended.
    /// The capture worker has then released what host injection holds, and
    /// this makes sure of it.
    ///
    /// Call after [`Session::begin`], as for [`Session::push_event`]. A frame
    /// with no presence has no user to capture input for and opens nothing.
    pub fn pump_capture(&self, presence: Option<lunette_capture::input_capture::Presence>) -> bool {
        let mut ended = false;
        for delivery in self.capture.pump(presence) {
            match delivery {
                lunette_capture::input_capture::Delivery::Input(event)
                    if self.forward_desktop_key(&event) => {}
                lunette_capture::input_capture::Delivery::Input(event) => {
                    let queued = self
                        .capture
                        .queue_input(event, &|key, modifiers| self.capture_text(key, modifiers));
                    for _ in 0..queued {
                        self.sink.push(CAPTURED_INPUT);
                    }
                }
                lunette_capture::input_capture::Delivery::Changed(change) => {
                    ended |= self.capture.apply(&change);
                    if let lunette_capture::input_capture::CaptureChange::Started { .. } = change {
                        // Checked as capture starts, because a remapper grabs
                        // injection's devices some time after they appear.
                        self.capture.note_injection_grab(self.host.injection_grab());
                    }
                    self.push_event(LuaEvent::InputCaptureChanged(change));
                }
                lunette_capture::input_capture::Delivery::Listening(listening) => {
                    self.capture.note_listening(listening);
                }
            }
        }
        if ended {
            self.host.release_held();
        }
        // While capture is off, or has started again, every end so far has
        // been read.
        if ended || !self.capture.active() {
            self.host.capture_end_applied();
        }
        ended
    }

    /// Sends a captured key that acts on the whole desktop to the host, and
    /// answers whether the event was one. The host repeats a held key itself.
    /// While injected input would return to capture, the key goes nowhere.
    fn forward_desktop_key(&self, event: &CapturedEvent) -> bool {
        let CapturedEvent::Key { key, action } = event else {
            return false;
        };
        let Some(key) = desktop_key(*key) else {
            return false;
        };
        match action {
            KeyAction::Press if !self.capture.blocks_host_injection() => {
                self.host.key(key, true);
            }
            KeyAction::Release => {
                self.host.key(key, false);
            }
            KeyAction::Press | KeyAction::Repeat => {}
        }
        true
    }

    /// What a captured key types under the default seat's keymap.
    #[cfg(target_os = "linux")]
    fn capture_text(
        &self,
        key: lunette_capture::input_capture::KeyCode,
        modifiers: &lunette_protocol::ModifierState,
    ) -> Option<String> {
        let snapshot = self.snapshot();
        let seat = snapshot
            .seats
            .iter()
            .find(|seat| seat.seat == DEFAULT_SEAT)?;
        let keymap = self.with_keymaps(|cache| cache.compiled(DEFAULT_SEAT, &seat.keymap))?;
        keymap.character(
            lunette_protocol::Keycode::from_evdev(u32::from(key.get())),
            modifiers,
        )
    }

    /// What a captured key types under the foreground window's layout.
    #[cfg(windows)]
    fn capture_text(
        &self,
        key: lunette_capture::input_capture::KeyCode,
        modifiers: &lunette_protocol::ModifierState,
    ) -> Option<String> {
        lunette_capture::windows::character(
            lunette_protocol::Keycode::from_evdev(u32::from(key.get())),
            modifiers,
        )
    }

    /// Queues an event for `boot.lua`'s poll loop to dispatch this frame.
    ///
    /// Call after [`Session::begin`] has installed the snapshot the event belongs with.
    pub fn push_event(&self, event: LuaEvent) {
        self.sink.push(event.name());
        self.events.borrow_mut().push(event);
    }

    /// Adds a listener, answering the ticket that removes it.
    pub(crate) fn subscribe(&self, name: EventName, handler: Function) -> SubscriptionId {
        self.subscribers.borrow_mut().add(name, handler)
    }

    /// Removes a listener. A cancelled or discarded ticket removes nothing.
    pub(crate) fn unsubscribe(&self, id: SubscriptionId) {
        self.subscribers.borrow_mut().remove(id);
    }

    /// Everyone listening for an event, in the order they subscribed.
    ///
    /// Returns a snapshot of listeners. Changes made by handlers affect later dispatches, not the
    /// current listener list.
    pub(crate) fn listeners(&self, name: EventName) -> Vec<Function> {
        self.subscribers.borrow().listeners(name)
    }

    /// Discards every listener before a soft reload re-runs the configuration.
    pub fn clear_subscribers(&self) {
        self.subscribers.borrow_mut().clear();
    }

    /// Takes the event a dispatch is for, if it is still pending.
    pub(crate) fn take_event(&self, name: EventName) -> Option<LuaEvent> {
        self.events.borrow_mut().take(name)
    }

    /// Returns current or previous-frame data for a window.
    ///
    /// The previous snapshot supplies last-known values to `lunwindowclosed` handles.
    pub(crate) fn window(&self, id: WindowId) -> Option<WindowSnapshot> {
        let frame = self.frame.borrow();
        [&frame.snapshot, &frame.previous]
            .into_iter()
            .find_map(|snapshot| {
                snapshot
                    .windows
                    .iter()
                    .find(|window| window.window == id)
                    .cloned()
            })
    }

    /// Returns queued mutations in submission order and clears the frame queue.
    ///
    /// The caller sends them outside Lua callbacks because sending can block.
    #[must_use]
    pub fn flush(&self) -> Vec<Command> {
        #[cfg(not(windows))]
        return mem::take(&mut self.frame.borrow_mut().commands);
        #[cfg(windows)]
        self.flush_windows()
            .into_iter()
            .filter_map(|command| match command {
                monitor_input::WindowsCommand::Native(command) => Some(command),
                monitor_input::WindowsCommand::Monitor { .. } => None,
            })
            .collect()
    }

    #[cfg(windows)]
    pub(crate) fn flush_windows(&self) -> Vec<monitor_input::WindowsCommand> {
        mem::take(&mut self.frame.borrow_mut().commands)
    }

    #[cfg(windows)]
    pub(crate) fn queue_monitor(
        &self,
        seat: SeatId,
        monitor: &lunette_capture::monitor::MonitorKey,
        input: monitor_input::MonitorInput,
    ) {
        self.frame
            .borrow_mut()
            .commands
            .push(monitor_input::WindowsCommand::Monitor {
                seat,
                monitor: monitor.clone(),
                input,
            });
    }

    /// The snapshot the frame is answering from.
    #[must_use]
    pub fn snapshot(&self) -> Arc<Snapshot> {
        Arc::clone(&self.frame.borrow().snapshot)
    }

    /// Which frame is being drawn.
    #[must_use]
    pub fn generation(&self) -> FrameGeneration {
        self.frame.borrow().generation
    }

    /// Whether lunette renders a scene of its own this frame.
    ///
    /// The frame's `setLayers` carries it as `main`, and the gate on
    /// `lovr.headset.getPass` answers from it.
    #[must_use]
    pub fn scene(&self) -> SceneRendering {
        self.frame.borrow().scene
    }

    /// Records the value `lunette.setSceneEnabled` received, for the next boundary.
    pub fn set_scene(&self, scene: SceneRendering) {
        self.scene.set(scene);
    }

    /// Records that this frame copied into at least one layer.
    ///
    /// On a frame that draws no scene, nothing else submits LÖVR's stream before the swapchain
    /// images are released; [`crate::scene`] describes the flush.
    pub fn note_copies_recorded(&self) {
        self.unflushed_copies.set(true);
    }

    /// Returns the action for a gated headset call.
    ///
    /// The pending flush is consumed so one frame submits its stream at most once.
    #[must_use]
    pub fn scene_gate(&self) -> Gate {
        if self.scene().drawn() {
            return Gate::Through;
        }
        if self.unflushed_copies.replace(false) {
            Gate::SkipAfterFlush
        } else {
            Gate::Skip
        }
    }

    /// Runs `body` with mutable access to the texture ledger.
    ///
    /// The closure bounds the borrow so it cannot remain held across Lua callback re-entry.
    pub fn with_textures<R>(&self, body: impl FnOnce(&mut TextureLedger<T>) -> R) -> R {
        body(&mut self.textures.borrow_mut())
    }

    /// Runs `body` with mutable access to mirrored-monitor textures.
    pub fn with_monitor_textures<R>(&self, body: impl FnOnce(&mut MonitorTextures<T>) -> R) -> R {
        body(&mut self.monitors.borrow_mut())
    }

    /// Queues a mutation for the frame's flush.
    pub(crate) fn queue(&self, command: Command) {
        if let Command::Spawn(request) = &command {
            self.audio.pending_process(request.process);
        }
        self.seat_names.borrow_mut().apply(&command);
        #[cfg(windows)]
        let command = monitor_input::WindowsCommand::Native(command);
        self.frame.borrow_mut().commands.push(command);
    }

    /// Allocates an identifier before the spawn request reaches the compositor.
    ///
    /// The main thread returns the process handle immediately. Compositor-assigned identifiers for
    /// adopted processes use a disjoint range. Both ranges stay exactly representable in Luau.
    fn mint_process(&self) -> Option<ProcessId> {
        let mut frame = self.frame.borrow_mut();
        let next = frame.processes.checked_add(1)?;
        if next >= ADOPTED_PROCESS_ID_MIN {
            return None;
        }
        let id = ProcessId::new(next)?;
        frame.processes = next;
        Some(id)
    }

    /// Allocates an identifier before the seat creation request reaches the compositor.
    ///
    /// The range begins after the default seat's identifier.
    fn mint_seat(&self) -> Option<SeatId> {
        let mut frame = self.frame.borrow_mut();
        frame.seats = frame.seats.checked_add(1)?;
        SeatId::new(DEFAULT_SEAT.get().checked_add(frame.seats)?)
    }

    /// Allocates an identifier after the default output's identifier.
    fn mint_output(&self) -> Option<OutputId> {
        let mut frame = self.frame.borrow_mut();
        frame.outputs = frame.outputs.checked_add(1)?;
        OutputId::new(DEFAULT_OUTPUT.get().checked_add(frame.outputs)?)
    }
}

/// A frame's snapshot, mutations, and minted identifiers.
#[derive(Debug)]
struct Frame {
    snapshot: Arc<Snapshot>,
    /// The previous frame's snapshot, which answers for handles absent from the current one.
    previous: Arc<Snapshot>,
    generation: FrameGeneration,
    /// The mutations made so far this frame, in the order they were made.
    #[cfg(not(windows))]
    commands: Vec<Command>,
    #[cfg(windows)]
    commands: Vec<monitor_input::WindowsCommand>,
    /// The highest process identifier minted so far.
    processes: u64,
    seats: u64,
    outputs: u64,
    /// Whether lunette renders a scene of its own this frame, latched from
    /// [`Session::scene`] at the boundary.
    scene: SceneRendering,
}

/// Converts a texture into the value Lua receives.
///
/// This boundary needs a graphics device. Snapshot-backed handle behavior does not, so tests can
/// use an integer texture. [`CopyableTexture`] also supports `window:stabilize()`.
pub trait LuaTexture: CopyableTexture + 'static {
    /// Produces the value Lua holds for this texture.
    ///
    /// # Errors
    ///
    /// If the value could not be pushed onto the stack.
    fn push(&self, lua: &Lua) -> mlua::Result<Value>;
}

impl LuaTexture for LovrTexture {
    /// Pushes LÖVR's own `Texture` userdata, not a wrapper.
    ///
    /// A wrapper would re-export every method LÖVR binds and would not be accepted by LÖVR
    /// functions that take a texture.
    fn push(&self, lua: &Lua) -> mlua::Result<Value> {
        let pointer = self.as_raw().cast::<c_void>();

        // SAFETY: `exec_raw` locks the state and hands the closure the raw
        // pointer under a stack guard, and it runs the closure inside a
        // protected call, so the allocation `_luax_pushtype` performs cannot
        // longjmp past mlua. `_luax_pushtype` retains the object itself, so
        // the reference this type holds is untouched.
        unsafe {
            lua.exec_raw((), |state| {
                _luax_pushtype(state.cast(), ObjectType_T_Texture as _, pointer);
            })
        }
    }
}

/// Builds the module table.
fn module<T: LuaTexture>(lua: &Lua, session: &Rc<Session<T>>) -> mlua::Result<Table> {
    let module = lua.create_table()?;

    for function in module_functions::<T>()
        .into_iter()
        .chain(subscription_functions::<T>())
    {
        module.set(function.spec.name, (function.build)(lua, session)?)?;
    }

    // Here and not in `install`, because `boot.lua` creates `lovr.handlers` after
    // `package.preload` is populated.
    install_dispatchers(lua, session)?;
    capture::install(lua, session)?;
    install_plugin(lua, &module)?;

    Ok(module)
}

/// One entry on the module table. The declaration and the closure are one item, so the generated
/// Luau cannot describe a function that is not there.
pub(crate) struct ModuleFunction<T> {
    pub spec: FunctionSpec,
    /// The Luau type, derived from what the closure takes and returns.
    pub ty: fn() -> Type,
    pub build: fn(&Lua, &Rc<Session<T>>) -> mlua::Result<mlua::Function>,
}

module! {
    /// Every mapped toplevel, as of this frame's snapshot.
    fn windows(lua, session) -> Vec<Window<T>> { window_handles(lua, session) }

    /// Native windows available for capture, or nil when the host lacks a window picker.
    fn captureWindows(_lua, session) -> Option<Vec<capture_window::CaptureWindow>> {
        capture_window::choices(session)
    }

    /// Queues capture of one available window. A successful capture opens a normal Window handle.
    fn captureWindow(_lua, session, id: u64) -> bool {
        Ok(capture_window::capture(session, id))
    }

    /// Stops sharing the selected native window. The Windows application stays open.
    fn stopCaptureWindow(_lua, session, id: u64) -> bool {
        Ok(capture_window::stop(session, id))
    }

    /// The applications that the host's desktop entries describe, sorted by name. Reads the latest finished scan and never waits, so the list is empty until the first scan finishes. A call that finds the scan old starts another, which a later call reads. The list is empty on a host without desktop entries.
    fn applications(_lua, session) -> Vec<Application> { Ok(session.applications()) }

    /// Every registered process, including adopted clients, as of this frame's snapshot.
    fn processes(_lua, session) -> Vec<Process<T>> {
        Ok(session.snapshot().processes.iter()
            .map(|process| Process::new(Rc::clone(session), process.process)).collect())
    }

    /// Runs a program as a client of this compositor. The handle comes back
    /// before the request reaches the compositor, so it describes a process
    /// that does not exist yet: `dead` is true until the snapshot lists it.
    fn spawn(_lua, session, options: Options<Spawn>) -> Process<T> { spawn(session, &options) }

    /// Opens an independent non-routing audio reader for the system mix or a process in this session.
    /// A queued spawn is valid. Close the reader explicitly when its owner releases it.
    fn openAudio(_lua, session, source: AudioSource<T>) -> AudioCapture<T> {
        open_audio(session, source)
    }

    /// The user's own screens, whether or not they are being mirrored.
    fn monitors(lua, session) -> Vec<Monitor<T>> { monitors(lua, session) }

    /// Requests fresh host-monitor selection without a restore token. Existing captures continue until success. False returns a refusal message.
    fn selectMonitors(_lua, session) -> (bool, Option<String>) { Ok(select_monitors(session)) }

    /// The latest explicit selection's status. A failed or pending request can coexist with running captures.
    fn monitorSelection(_lua, session) -> MonitorSelection { Ok(monitor_selection(session)) }

    /// Requests a composition layer for a window's pixels. Claims are ranked at the frame boundary, so a fresh claim is granted no earlier than the next frame.
    fn claimLayer(_lua, session, options: Options<ClaimLayer>) -> Claim<T> {
        claim_layer(session, &options)
    }

    /// A seat with its own pointer, keyboard, and keymap. Dead until the compositor has created it; the same rule applies to `spawn`.
    fn newSeat(_lua, session, options: Options<NewSeat>) -> Seat<T> {
        new_seat(session, &options)
    }

    /// Sets how long a held key waits before it repeats and how often it repeats after, for every seat, including seats created later. Seats start with a 0.5-second delay and 50 repeats per second, and the policy is kept across a soft reload.
    fn setKeyRepeat(_lua, session, options: Options<KeyRepeat>) -> () {
        set_key_repeat(session, &options)
    }

    /// Chooses the keymap every seat takes the names it was not given from, in place of the desktop's, including seats created later. An absent name keeps the desktop's, so an empty table returns to the desktop keymap. A seat given its own layout keeps it. The choice is kept across a soft reload.
    fn setKeymap(_lua, session, options: Options<SetKeymap>) -> () {
        set_keymap(session, &options)
    }

    /// Every seat, including the one each session starts with.
    fn seats(lua, session) -> Vec<Seat<T>> { seats(lua, session) }

    /// The seat used when an input call omits its seat argument. Returns nil when this frame's snapshot has no default seat. Each call returns a fresh handle, and `==` compares the seats two handles name.
    fn defaultSeat(_lua, session) -> Option<Seat<T>> { Ok(default_seat(session)) }

    /// An output for clients to lay out against.
    fn newOutput(_lua, session, options: Options<NewOutput>) -> Output<T> {
        new_output(session, &options)
    }

    /// Every output, including the default one.
    fn outputs(lua, session) -> Vec<Output<T>> { outputs(lua, session) }

    /// Whether lunette draws a scene of its own. Latched at the next frame boundary, and kept across a soft reload.
    fn setSceneEnabled(_lua, session, enabled: bool) -> () {
        session.set_scene(SceneRendering::from_enabled(enabled));
        Ok(())
    }

    /// Calls `handler` whenever a callback raises, and answers the function that stops it. The standard library's error module subscribes to draw a panel; without a subscription, the error reaches the log and nothing else.
    fn onError(lua, session, handler: ErrorListener) -> Cancel {
        let id = session.subscribe(ERROR, handler.0);
        let cancelling = Rc::clone(session);
        lua.create_function(move |_, ()| {
            cancelling.unsubscribe(id);
            Ok(())
        })
        .map(Cancel)
    }

    /// Reports an error as a raising callback is reported: it is logged and every `lunette.onError` listener is notified. `context` leads the message. A dispatcher that protects each of several handlers reports one handler's error with it and continues with the next.
    fn reportError(lua, session, options: Options<ReportError>) -> () {
        let report = report_error_fields(options.table())?;
        callback_error::report_traced(lua, &session.listeners(ERROR), &report);
        Ok(())
    }

    /// Host input capture's state, what a start waits for, the source while capture is active, and why each source could not capture when that refused the last start. Nothing opens before a start, so a host's sources are unknown until one. The state is the one the last delivered `lunette.onInputCaptureChanged` event reported.
    fn inputCapture(_lua, session) -> InputCaptureStatus { Ok(input_capture_status(session)) }

    /// Asks host input capture to start, which opens its source. A start takes effect once no key or button is held, or with the portal source once the host pointer crosses the right edge of the rightmost screen. The native layer refuses it while the XR session is not visible, while the host is locked or its session inactive, and when no source works. `lunette.onInputCaptureChanged` reports the outcome, which is `unchanged` while a start waits or capture is active.
    fn startInputCapture(_lua, session) -> () {
        session.capture().request_start();
        Ok(())
    }

    /// Asks host input capture to end, or a waiting start to give up. `lunette.onInputCaptureChanged` reports the outcome, which is `unchanged` while capture is inactive.
    fn stopInputCapture(_lua, session) -> () {
        session.capture().request_stop();
        Ok(())
    }

    /// The native bindings, the capture chord that `conf.luau` sets and the safe mode bindings, for binding inspection under the pseudo-entry ids `native/capture` and `native/safe-mode`. A plugin can neither rebind nor consume them. The table is fresh on each call.
    fn nativeBindings(_lua, session) -> Vec<NativeBinding> { Ok(native_bindings(session)) }

    /// Whether host injection takes the raw relative motion `sink:moveRelative` sends for relative mouse mode, and why not when it does not.
    fn relativeMotion(_lua, session) -> RelativeMotionSupport { Ok(relative_motion_support(session)) }

    /// The scroll distance in surface pixels that a host sink sends the host desktop as one wheel detent. A caller that counts a wheel in detents, as relative mouse mode does, passes `sink:scroll` its detents times this.
    fn scrollUnitsPerDetent(_lua, _session) -> f64 { Ok(SURFACE_UNITS_PER_DETENT) }

    /// Every modifier name a seat accepts, in the order a keymap numbers them. `sink:setModifiers` takes these names.
    fn modifierNames(_lua, _session) -> Vec<ModifierName> { Ok(modifier_names()) }

    /// The subset of `modifierNames()` that toggles on a press.
    fn lockingModifierNames(_lua, _session) -> Vec<ModifierName> { Ok(locking_modifier_names()) }

    /// Every key lunette names, by name, as the evdev keycode `sink:key` takes. The table is fresh on each call.
    fn keyCodes(_lua, _session) -> KeyCodes { Ok(KeyCodes) }

    /// Returns a fresh array of one-based byte offsets for extended grapheme clusters, including the terminal offset `#text + 1`. Empty text returns `{ 1 }`. The text must be valid UTF-8; invalid byte strings raise an error.
    fn textBoundaries(_lua, _session, text: mlua::LuaString) -> Vec<usize> {
        text_boundaries(text)
    }

    /// A new, empty UI layout tree. Trees in one Lua state share their fonts, whose database is built the first time a tree is created.
    fn newLayoutTree(lua, _session) -> layout::LayoutTree { layout::new_layout_tree(lua) }

    /// Adds the faces in a font file's bytes to the fonts layout trees shape with, and answers how many faces it held. Read the file with `lovr.filesystem.read`.
    fn loadLayoutFont(lua, _session, data: mlua::LuaString) -> usize { layout::load_layout_font(lua, &data) }

    /// The distance field glyph atlas shared by every layout tree's fonts in this Lua state, created on first use.
    fn glyphAtlas(lua, _session) -> glyphs::GlyphAtlas { Ok(glyphs::glyph_atlas(lua)) }

    /// Rasterises an SVG or svgz document into a canvas of `width` by `height` pixels, each a whole number from 1 to 4096, scaled to fit with its aspect ratio preserved and centred. Answers the pixels as tightly packed rows of straight-alpha RGBA8, top row first, which `lovr.data.newBlob` wraps for `lovr.data.newImage`, and the width and height of the canvas. Hrefs to files are not followed and text elements are not drawn. A document that does not parse raises an error.
    fn rasterizeSvg(lua, _session, svg: mlua::LuaString, width: f64, height: f64) -> (mlua::LuaString, u32, u32) {
        svg::rasterize_svg(lua, &svg, width, height)
    }

    /// Observes coherent CPU frame records after host collection. Only one observer may be active. The record is reused, so listeners copy fields before returning. Durations are seconds and heap samples are net KiB, not allocation counts. Native work sampled at sync describes preceding work. Missing phases remain nil. No GPU timing is enabled or read. The returned cancellation function is idempotent; a plugin owns it through context:on. Custom lovr.run overrides are not observed.
    fn observeFrameTiming(lua, _session, listener: crate::frame_timing::Listener) -> Cancel {
        crate::frame_timing::observe(lua, listener)
    }

    /// Writes `contents` to the file `name` inside `directory` atomically: to a temporary file beside it, flushed and renamed over the target, so a reader sees the old file or the new one. `directory` is an absolute path to an existing directory, such as `lovr.filesystem.getSaveDirectory()`, and `name` is a file name with no separator. A failure raises an error. Errors before replacement leave any previous file in place. A directory-flush error after replacement leaves the new file visible, but its survival across a crash or power loss is unconfirmed.
    fn saveFile(_lua, _session, directory: String, name: String, contents: mlua::LuaString) -> () {
        save_file::save(std::path::Path::new(&directory), &name, &contents.as_bytes())
            .map_err(|error| mlua::Error::runtime(error.to_string()))
    }

    /// The ladder a layer's requested size is quantised up, ascending. A panel whose scale Lua raises requests a size the free list already holds.
    fn scaleSteps(_lua, _session) -> Vec<f64> { Ok(scale::ladder()) }

    /// Shuts down plugin runtimes, retires their contract epoch, and re-runs the configuration in the same Lua state, keeping the compositor, the clients, and their textures. Answers whether it loaded, and the error if it did not.
    fn reload(lua, session) -> (bool, Option<String>) {
        Ok(reload_from_lua(
            lua,
            session.mirrors(),
            session.as_ref(),
            &|| {
                session.clear_subscribers();
                if let Err(error) = crate::frame_timing::clear(lua) {
                    callback_error::report(lua, &session.listeners(ERROR), "frame timing reload", &error);
                }
            },
        ))
    }

    /// Requests a hard restart whose next boot runs the compiled-in safe mode instead of the configuration. The restart happens after the frame's callbacks return; reloading from safe mode loads the configuration again. Answers whether the restart was queued, and the error if it was not.
    fn restartIntoSafeMode(lua, session) -> (bool, Option<String>) {
        match restart_into_safe_mode(lua, &session.safe_mode) {
            Ok(()) => Ok((true, None)),
            Err(error) => {
                tracing::warn!("{error}");
                Ok((false, Some(error.to_string())))
            }
        }
    }
}

/// `lunette.windows()`: every mapped toplevel, as of this frame's snapshot.
fn window_handles<T: LuaTexture>(
    _lua: &Lua,
    session: &Rc<Session<T>>,
) -> mlua::Result<Vec<Window<T>>> {
    let snapshot = session.snapshot();
    Ok(snapshot
        .windows
        .iter()
        .map(|window| Window::new(Rc::clone(session), window))
        .collect())
}

/// `lunette.spawn{ argv = …, env = …, cwd = …, xwayland = … }`.
///
/// A spawn that fails outright is reported through `lunette.onProcessExited`, not by this call
/// raising.
fn spawn<T: LuaTexture>(
    session: &Rc<Session<T>>,
    options: &Options<Spawn>,
) -> mlua::Result<Process<T>> {
    let options = options.table();

    let argv = Argv::from_list(strings(options, "argv")?).ok_or_else(|| {
        mlua::Error::runtime(
            "lunette: spawn needs an argv naming a program to run, and the list given was empty",
        )
    })?;

    let env = match options.get::<Option<Table>>("env")? {
        Some(table) => {
            let mut env = Vec::new();
            for pair in table.pairs::<mlua::LuaString, mlua::LuaString>() {
                let (name, value) = pair?;
                env.push((os_string(&name)?, os_string(&value)?));
            }
            // A stable order makes the request reproducible.
            env.sort_unstable();
            env
        }
        None => Vec::new(),
    };

    let process = session.mint_process().ok_or_else(|| {
        mlua::Error::runtime("lunette: the process identifier space is exhausted")
    })?;

    session.queue(Command::Spawn(SpawnRequest {
        process,
        argv,
        env,
        cwd: options
            .get::<Option<mlua::LuaString>>("cwd")?
            .map(|cwd| os_string(&cwd).map(PathBuf::from))
            .transpose()?,
        output: spawn_output::<T>(options)?,
        xwayland: options.get::<Option<bool>>("xwayland")?.unwrap_or(false),
    }));

    Ok(Process::new(Rc::clone(session), process))
}

/// The only output the spawned client is shown, if the caller named one.
///
/// The value is a handle, not an identifier, so a caller cannot pass an unrelated number.
fn spawn_output<T: LuaTexture>(options: &Table) -> mlua::Result<Option<OutputId>> {
    let Some(value) = options.get::<Option<Value>>("output")? else {
        return Ok(None);
    };

    match &value {
        Value::UserData(handle) => Ok(Some(handle.borrow::<Output<T>>()?.id())),
        other => Err(mlua::Error::runtime(format!(
            "lunette: spawn's output takes an output handle from lunette.newOutput, not a {}",
            other.type_name()
        ))),
    }
}

record! {
    /// What a listener for an error raised inside a callback is given.
    struct ErrorEvent {
        /// The error, with the boundary it came through leading it.
        message: String,
        /// Where it was raised, as Lua reports it.
        traceback: String,
    }
}

record! {
    /// What `lunette.reportError` takes.
    options ReportError as ReportErrorOptions {
        /// The dispatcher or operation the error came through. It leads the message.
        context: String,
        /// The error itself.
        message: String,
        /// Where it was raised, as Lua reports it.
        traceback: Option<String>,
    }
}

/// Reads `lunette.reportError` fields and names a missing or mistyped one in the error.
fn report_error_fields(options: &Table) -> mlua::Result<TracedError> {
    let context: String = options
        .get("context")
        .context("lunette: reportError's context")?;
    let message: String = options
        .get("message")
        .context("lunette: reportError's message")?;
    let traceback: Option<String> = options
        .get("traceback")
        .context("lunette: reportError's traceback")?;
    Ok(TracedError {
        message: format!("{context}: {message}"),
        traceback: traceback.unwrap_or_default(),
    })
}

record! {
    /// What `lunette.spawn` takes.
    options Spawn as SpawnOptions {
        /// The program and its arguments. The list may not be empty.
        argv: Vec<String>,
        cwd: Option<String>,
        /// Added to the environment the session was started with.
        env: Option<HashMap<String, String>>,
        /// The only output the client is shown. Absent means the default one;
        /// a client lunette did not spawn is shown that output too.
        output: Option<Output<NullTexture>>,
        xwayland: Option<bool>,
    }
}

/// Refuses a table carrying an option this build does not act on.
///
/// An ignored option fails only as behaviour. The accepted names come from the declaration the
/// Luau is generated from, so the two agree.
pub(crate) fn reject_unknown_options(options: &Table, known: &Record) -> mlua::Result<()> {
    for pair in options.pairs::<Value, Value>() {
        let (key, _) = pair?;
        let name = match &key {
            Value::String(name) => name.to_string_lossy(),
            other => other.type_name().to_owned(),
        };
        if !known.names().any(|accepted| accepted == name) {
            return Err(mlua::Error::runtime(format!(
                "lunette: '{name}' is not an option here; this call takes {}",
                known.names().collect::<Vec<_>>().join(", ")
            )));
        }
    }

    Ok(())
}

/// Reads an array of strings out of an option table.
fn strings(options: &Table, name: &str) -> mlua::Result<Vec<OsString>> {
    let Some(list) = options.get::<Option<Table>>(name)? else {
        return Ok(Vec::new());
    };

    list.sequence_values::<mlua::LuaString>()
        .map(|value| value.and_then(|value| os_string(&value)))
        .collect()
}

/// A Lua string as an operating-system string.
///
/// Unix accepts arbitrary path bytes in addition to UTF-8.
#[cfg(unix)]
fn os_string(value: &mlua::LuaString) -> mlua::Result<OsString> {
    Ok(OsString::from_vec(value.as_bytes().to_vec()))
}

/// Strings passed from Lua to Windows use UTF-8.
#[cfg(windows)]
fn os_string(value: &mlua::LuaString) -> mlua::Result<OsString> {
    Ok(OsString::from(value.to_str()?.as_ref()))
}

/// Checks a pair of numbers before they are taken for a size in pixels.
///
/// `noun` names what is being sized in the error message.
fn pixel_size(width: f64, height: f64, noun: &str) -> mlua::Result<PixelSize> {
    let pixels = |value: f64| {
        // The bound makes the cast below exact.
        (value.is_finite() && value >= 1.0 && value <= f64::from(u32::MAX) && value.fract() == 0.0)
            .then_some(value as u32)
    };

    match (pixels(width), pixels(height)) {
        (Some(width), Some(height)) => Ok(PixelSize::new(width, height)),
        _ => Err(mlua::Error::runtime(format!(
            "lunette: ({width}, {height}) is not a {noun}; both are whole pixel counts and have to \
             be at least one"
        ))),
    }
}
