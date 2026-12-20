//! The native bindings, which the native API reports to binding inspection.
//!
//! Neither binding is a plugin registration: the capture toggle comes from
//! `conf.luau` and the safe mode bindings from the compiled-in safe mode. The
//! bindings service lists them with the plugin registrations under the
//! pseudo-entry ids `native/capture` and `native/safe-mode`, as
//! `lua/lunette-contracts/docs/manipulation.md#bindings` states, so the
//! bindings reference lists them too.

use crate::{
    capture::conf::{ToggleSetting, key_name},
    safe_mode::{RELOAD_HOLD_SECONDS, RELOAD_KEY},
};

/// One native binding, in the vocabulary binding inspection reports.
#[derive(Clone, Debug, PartialEq)]
pub(crate) struct NativeBinding {
    pub entry: &'static str,
    pub id: &'static str,
    pub description: &'static str,
    pub context: NativeContext,
    /// False when configuration disables the binding. Its input stays reserved.
    pub enabled: bool,
    pub keyboard: Option<KeyInput>,
    pub controllers: Option<ControllerInput>,
}

/// Where a native binding is reserved.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum NativeContext {
    Always,
    SafeMode,
}

/// How a key triggers a native binding.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum KeyGesture {
    /// A lone tap: pressed and released with nothing else between.
    Tap,
    Press,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct KeyInput {
    /// LÖVR's name for the key.
    pub key: &'static str,
    pub gesture: KeyGesture,
}

/// A controller input held on both hands together.
#[derive(Clone, Copy, Debug, PartialEq)]
pub(crate) struct ControllerInput {
    /// LÖVR's name for the button.
    pub button: &'static str,
    /// How long it is held, in seconds.
    pub hold: f64,
}

/// Every native binding, given the toggle `conf.luau` set.
pub(crate) fn native_bindings(toggle: ToggleSetting) -> [NativeBinding; 2] {
    [
        NativeBinding {
            entry: "native/capture",
            id: "native/capture.toggle",
            description: "Starts or ends host input capture, and releases capture in an emergency.",
            context: NativeContext::Always,
            enabled: toggle != ToggleSetting::Disabled,
            keyboard: Some(KeyInput {
                key: key_name(toggle),
                gesture: KeyGesture::Tap,
            }),
            controllers: None,
        },
        NativeBinding {
            entry: "native/safe-mode",
            id: "native/safe-mode.reload",
            description: "Loads the configuration again.",
            context: NativeContext::SafeMode,
            enabled: true,
            keyboard: Some(KeyInput {
                key: RELOAD_KEY,
                gesture: KeyGesture::Press,
            }),
            controllers: Some(ControllerInput {
                button: "trigger",
                hold: RELOAD_HOLD_SECONDS,
            }),
        },
    ]
}

#[cfg(test)]
mod tests {
    use lunette_capture::input_capture::KeyCode;

    use super::*;

    #[test]
    fn the_toggle_reports_the_configured_key() {
        let [capture, _] = native_bindings(ToggleSetting::Key(KeyCode::new(70)));
        assert_eq!(
            capture.keyboard,
            Some(KeyInput {
                key: "scrolllock",
                gesture: KeyGesture::Tap,
            })
        );
        assert!(capture.enabled);
    }

    #[test]
    fn a_disabled_toggle_still_reports_its_reserved_key() {
        let [capture, _] = native_bindings(ToggleSetting::Disabled);
        assert!(!capture.enabled);
        assert_eq!(capture.keyboard.map(|input| input.key), Some("rctrl"));
    }
}
