//! The native bindings, which the native API reports to binding inspection.
//!
//! Neither binding is a plugin registration: the capture chord comes from
//! `conf.luau` and the safe mode bindings from the compiled-in safe mode. The
//! bindings service lists them with the plugin registrations under the
//! pseudo-entry ids `native/capture` and `native/safe-mode`, as
//! `lua/lunette-contracts/docs/manipulation.md#bindings` states, so the
//! bindings reference lists them too.

use lunette_capture::input_capture::CaptureSettings;

use crate::{
    capture::keys::lovr_name,
    safe_mode::{RELOAD_HOLD_SECONDS, RELOAD_KEY},
};

/// One native binding, in the vocabulary binding inspection reports.
#[derive(Clone, Debug, PartialEq)]
pub(crate) struct NativeBinding {
    pub entry: &'static str,
    pub id: &'static str,
    /// The action in a few words, for a list that shows it beside its input.
    pub title: &'static str,
    pub description: &'static str,
    pub context: NativeContext,
    /// LÖVR's names for the keys held together. A modifier stands for either
    /// side.
    pub keys: Vec<&'static str>,
    pub controllers: Option<ControllerInput>,
}

/// Where a native binding is reserved.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum NativeContext {
    Always,
    SafeMode,
}

/// A controller input held on both hands together.
#[derive(Clone, Copy, Debug, PartialEq)]
pub(crate) struct ControllerInput {
    /// LÖVR's name for the button.
    pub button: &'static str,
    /// How long it is held, in seconds.
    pub hold: f64,
}

/// Every native binding, given the capture settings `conf.luau` set.
pub(crate) fn native_bindings(settings: &CaptureSettings) -> [NativeBinding; 2] {
    [
        NativeBinding {
            entry: "native/capture",
            id: "native/capture.chord",
            title: if settings.listen {
                "Start or end capture"
            } else {
                "End capture"
            },
            description: if settings.listen {
                "Ends host input capture, whatever else is held, and starts it where lunette can read \
                 the keyboard."
            } else {
                "Ends host input capture, whatever else is held."
            },
            context: NativeContext::Always,
            keys: settings.chord.keys().filter_map(lovr_name).collect(),
            controllers: None,
        },
        NativeBinding {
            entry: "native/safe-mode",
            id: "native/safe-mode.reload",
            title: "Reload the configuration",
            description: "Loads the configuration again.",
            context: NativeContext::SafeMode,
            keys: vec![RELOAD_KEY],
            controllers: Some(ControllerInput {
                button: "trigger",
                hold: RELOAD_HOLD_SECONDS,
            }),
        },
    ]
}
