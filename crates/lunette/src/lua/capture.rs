//! The Lua side of host input capture: its state, the native bindings, relative
//! motion support, and the dispatcher that hands captured input to LÖVR's
//! callbacks.
//!
//! Captured input reaches `lovr.keypressed`, `lovr.keyreleased`,
//! `lovr.textinput`, and the mouse callbacks through LÖVR's event queue, in
//! order with the window's own events. Each call carries LÖVR's arguments and
//! then the source `'capture'`; the key and text callbacks carry their
//! modifier table before it. A window event carries no source, which the frame
//! dispatch reads as `'window'`.

use std::rc::Rc;

use lunette_capture::input_capture::{
    Activation, CaptureChange, CaptureState, EndReason, Refusal, SourceKind,
};
use lunette_luau::{Type, Typed};
use mlua::{Function, IntoLua, Lua, Table, Value};
use tracing::error;

use crate::{
    capture::{
        bindings::{self, KeyGesture, NativeContext},
        conf::read_toggle,
        translate::{CapturedInput, Modifiers},
    },
    events::{CAPTURED_INPUT, handlers_table},
    lua::{LuaTexture, Session, declarations::record},
};

/// The source a captured callback names.
const SOURCE: &str = "capture";

/// Marks a Lua state whose configuration the capture toggle was read from.
///
/// A source reload requires the module again in the same state, and Lua can
/// change LÖVR's resolved configuration table after startup, so the toggle is
/// read once per state: when the module first loads, after `conf.luau` ran.
struct ToggleRead;

/// Installs the dispatcher for captured input and, on the state's first load
/// of the module, applies the toggle that `conf.luau` set.
pub(crate) fn install<T: LuaTexture>(lua: &Lua, session: &Rc<Session<T>>) -> mlua::Result<()> {
    if lua.app_data_ref::<ToggleRead>().is_none() {
        lua.set_app_data(ToggleRead);
        match read_toggle(lua) {
            Ok(setting) => session.capture().configure(setting),
            Err(error) => error!("{error}; the capture toggle stays on its default key"),
        }
    }

    let handlers = handlers_table(lua)?;
    let dispatching = Rc::clone(session);
    let dispatcher = lua.create_function(move |lua, ()| dispatch(lua, &dispatching))?;
    handlers.set(CAPTURED_INPUT.as_str(), dispatcher)
}

/// Calls the LÖVR callback for the next captured input.
fn dispatch<T>(lua: &Lua, session: &Session<T>) -> mlua::Result<()> {
    let Some(input) = session.capture().take_input() else {
        return Ok(());
    };
    let Some(handler) = handlers_table(lua)?.get::<Option<Function>>(input.callback())? else {
        return Ok(());
    };
    match input {
        CapturedInput::KeyPressed {
            key,
            scancode,
            repeat,
            modifiers,
        } => handler.call((
            key,
            scancode,
            repeat,
            modifier_table(lua, modifiers)?,
            SOURCE,
        )),
        CapturedInput::KeyReleased {
            key,
            scancode,
            modifiers,
        } => handler.call((key, scancode, modifier_table(lua, modifiers)?, SOURCE)),
        CapturedInput::Text {
            text,
            code,
            modifiers,
        } => handler.call((text, code, modifier_table(lua, modifiers)?, SOURCE)),
        CapturedInput::MouseMoved { x, y, dx, dy } => handler.call((x, y, dx, dy, SOURCE)),
        CapturedInput::MousePressed { x, y, button }
        | CapturedInput::MouseReleased { x, y, button } => handler.call((x, y, button, SOURCE)),
        CapturedInput::WheelMoved { dx, dy } => handler.call((dx, dy, SOURCE)),
    }
}

/// The read-only modifier table LÖVR passes to its key callbacks.
fn modifier_table(lua: &Lua, modifiers: Modifiers) -> mlua::Result<Table> {
    let table = lua.create_table_with_capacity(0, 6)?;
    table.set("shift", modifiers.shift)?;
    table.set("control", modifiers.control)?;
    table.set("alt", modifiers.alt)?;
    table.set("super", modifiers.super_)?;
    table.set("capsLock", modifiers.caps_lock)?;
    table.set("numLock", modifiers.num_lock)?;
    table.set_readonly(true);
    Ok(table)
}

record! {
    /// Host input capture's state and source.
    struct InputCaptureStatus {
        state: CaptureStateName,
        /// The source capture uses, or nil on a host where no source works.
        source: Option<CaptureSourceName>,
        /// How the source starts capture: `request` when the toggle and `lunette.startInputCapture` start it, and `barrier` when only the host pointer crossing the portal's barrier does. Nil without a source.
        activation: Option<ActivationName>,
        /// Whether a source works on this host.
        available: bool,
        /// Why each source tried before the one in use, or every source when none works, cannot capture.
        unavailable: Vec<InputCaptureUnavailable>,
    }
}

record! {
    /// One capture source that cannot capture on this host.
    struct InputCaptureUnavailable {
        source: CaptureSourceName,
        /// What is missing, such as device access or a portal backend without InputCapture.
        reason: String,
    }
}

pub(crate) fn input_capture_status<T>(session: &Session<T>) -> InputCaptureStatus {
    let status = session.capture().status();
    InputCaptureStatus {
        state: CaptureStateName(status.state),
        source: status.source.map(CaptureSourceName),
        activation: status.activation.map(ActivationName),
        available: status.source.is_some(),
        unavailable: status
            .unavailable
            .into_iter()
            .map(|unavailable| InputCaptureUnavailable {
                source: CaptureSourceName(unavailable.source),
                reason: unavailable.reason,
            })
            .collect(),
    }
}

record! {
    /// A native binding, which no plugin registers and none can rebind.
    struct NativeBinding {
        /// The pseudo-entry id binding inspection lists it under: `native/capture` or `native/safe-mode`.
        entry: String,
        id: String,
        /// What the binding does, as the bindings reference states it.
        description: String,
        /// `always` for a binding reserved in every context, and `safe-mode` for one reserved only within safe mode.
        context: NativeContextName,
        /// False when configuration disables the binding. Its input stays reserved.
        enabled: bool,
        keyboard: Option<NativeKeyInput>,
        controllers: Option<NativeControllerInput>,
    }
}

record! {
    /// A key that triggers a native binding.
    struct NativeKeyInput {
        key: LovrKeyName,
        /// `tap` for a lone press and release with nothing else between, and `press` for a press.
        gesture: GestureName,
    }
}

record! {
    /// A controller button held on both hands together.
    struct NativeControllerInput {
        /// LÖVR's name for the button.
        button: String,
        /// How long both are held, in seconds.
        hold: f64,
    }
}

pub(crate) fn native_bindings<T>(session: &Session<T>) -> Vec<NativeBinding> {
    bindings::native_bindings(session.capture().toggle())
        .into_iter()
        .map(|binding| NativeBinding {
            entry: binding.entry.to_owned(),
            id: binding.id.to_owned(),
            description: binding.description.to_owned(),
            context: NativeContextName(binding.context),
            enabled: binding.enabled,
            keyboard: binding.keyboard.map(|input| NativeKeyInput {
                key: LovrKeyName(input.key),
                gesture: GestureName(input.gesture),
            }),
            controllers: binding.controllers.map(|input| NativeControllerInput {
                button: input.button.to_owned(),
                hold: input.hold,
            }),
        })
        .collect()
}

record! {
    /// Whether raw relative motion reaches the host desktop.
    struct RelativeMotionSupport {
        available: bool,
        /// Why not, when it does not.
        reason: Option<String>,
    }
}

#[cfg(not(windows))]
pub(crate) fn relative_motion_support<T>(session: &Session<T>) -> RelativeMotionSupport {
    use lunette_capture::hid::RelativeSupport;

    if session.capture().blocks_host_injection() {
        return RelativeMotionSupport {
            available: false,
            reason: Some(
                "portal capture is active, and the host compositor sends lunette's injected input \
                 back to capture rather than to the host desktop"
                    .to_owned(),
            ),
        };
    }
    match session.host().relative_support() {
        RelativeSupport::Available => RelativeMotionSupport {
            available: true,
            reason: None,
        },
        RelativeSupport::Unavailable(reason) => RelativeMotionSupport {
            available: false,
            reason: Some(reason),
        },
    }
}

/// `SendInput` injects relative motion on every Windows host.
#[cfg(windows)]
pub(crate) fn relative_motion_support<T>(_session: &Session<T>) -> RelativeMotionSupport {
    RelativeMotionSupport {
        available: true,
        reason: None,
    }
}

/// Declares a string value that converts from a closed set to Lua.
macro_rules! name {
    ($(#[doc = $doc:literal])* $name:ident($inner:ty) => $names:expr, $as_str:expr) => {
        $(#[doc = $doc])*
        #[derive(Clone, Copy, Debug)]
        pub(crate) struct $name(pub $inner);

        impl IntoLua for $name {
            fn into_lua(self, lua: &Lua) -> mlua::Result<Value> {
                let as_str: fn($inner) -> &'static str = $as_str;
                as_str(self.0).into_lua(lua)
            }
        }

        impl Typed for $name {
            fn luau() -> Type {
                Type::literals($names)
            }
        }
    };
}

name!(
    /// Whether capture holds the devices.
    CaptureStateName(CaptureState) => CaptureState::NAMES, CaptureState::as_str
);
name!(
    /// Which mechanism captures.
    CaptureSourceName(SourceKind) => SourceKind::NAMES, SourceKind::as_str
);
name!(ActivationName(Activation) => &["request", "barrier"], |activation| match activation {
    Activation::Request => "request",
    Activation::Barrier => "barrier",
});
name!(NativeContextName(NativeContext) => &["always", "safe-mode"], |context| match context {
    NativeContext::Always => "always",
    NativeContext::SafeMode => "safe-mode",
});
name!(GestureName(KeyGesture) => &["tap", "press"], |gesture| match gesture {
    KeyGesture::Tap => "tap",
    KeyGesture::Press => "press",
});

/// LÖVR's name for a key, the `KeyCode` its callbacks report.
#[derive(Clone, Copy, Debug)]
pub(crate) struct LovrKeyName(&'static str);

impl IntoLua for LovrKeyName {
    fn into_lua(self, lua: &Lua) -> mlua::Result<Value> {
        self.0.into_lua(lua)
    }
}

impl Typed for LovrKeyName {
    fn luau() -> Type {
        Type::Named("KeyCode")
    }
}

/// What a capture change reports, as `lunette.onInputCaptureChanged` names it.
#[derive(Clone, Copy, Debug)]
pub(crate) struct ChangeName(&'static str);

impl ChangeName {
    pub(crate) const fn of(change: &CaptureChange) -> Self {
        Self(match change {
            CaptureChange::Pending { .. } => "pending",
            CaptureChange::Started { .. } => "started",
            CaptureChange::Ended { .. } => "ended",
            CaptureChange::Refused { .. } => "refused",
            CaptureChange::Unchanged { .. } => "unchanged",
        })
    }
}

impl IntoLua for ChangeName {
    fn into_lua(self, lua: &Lua) -> mlua::Result<Value> {
        self.0.into_lua(lua)
    }
}

impl Typed for ChangeName {
    fn luau() -> Type {
        Type::literals(&["pending", "started", "ended", "refused", "unchanged"])
    }
}

/// Why capture ended or a start was refused.
#[derive(Clone, Copy, Debug)]
pub(crate) struct ReasonName(&'static str);

impl ReasonName {
    pub(crate) const fn of(change: &CaptureChange) -> Option<Self> {
        match change {
            CaptureChange::Ended { reason, .. } => Some(Self(reason.as_str())),
            CaptureChange::Refused { reason } => Some(Self(reason.as_str())),
            CaptureChange::Pending { .. }
            | CaptureChange::Started { .. }
            | CaptureChange::Unchanged { .. } => None,
        }
    }
}

impl IntoLua for ReasonName {
    fn into_lua(self, lua: &Lua) -> mlua::Result<Value> {
        self.0.into_lua(lua)
    }
}

impl Typed for ReasonName {
    fn luau() -> Type {
        let mut names: Vec<&'static str> = EndReason::NAMES.to_vec();
        names.extend(
            Refusal::NAMES
                .iter()
                .filter(|name| !EndReason::NAMES.contains(name)),
        );
        Type::literals(&names)
    }
}

/// The source a change names, which a refusal does not, nor an unchanged
/// answer on a host without a source.
pub(crate) const fn change_source(change: &CaptureChange) -> Option<CaptureSourceName> {
    match change {
        CaptureChange::Pending { source }
        | CaptureChange::Started { source }
        | CaptureChange::Ended { source, .. } => Some(CaptureSourceName(*source)),
        CaptureChange::Unchanged {
            source: Some(source),
            ..
        } => Some(CaptureSourceName(*source)),
        CaptureChange::Unchanged { source: None, .. } => None,
        CaptureChange::Refused { .. } => None,
    }
}

/// What failed, for a capture that ended with `failed`.
pub(crate) fn change_detail(change: &CaptureChange) -> Option<String> {
    match change {
        CaptureChange::Ended { detail, .. } => detail.clone(),
        CaptureChange::Pending { .. }
        | CaptureChange::Started { .. }
        | CaptureChange::Refused { .. }
        | CaptureChange::Unchanged { .. } => None,
    }
}
