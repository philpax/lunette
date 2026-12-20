//! Turns captured events into the arguments of LÖVR's key, text, and mouse
//! callbacks, as the desktop window would report the same input.
//!
//! The window receives text from the host's input method. Captured input has
//! none, so a key press produces text through the session keymap here, with the
//! modifiers capture shows held, and a command chord produces no text, as a
//! toolkit's text input produces none.

use std::collections::BTreeSet;

use lunette_capture::input_capture::{ButtonCode, CapturedEvent, KeyAction, KeyCode};
use lunette_compositor::protocol::{KeyModifier, ModifierState};

use crate::capture::keys::{lovr_name, scancode};

/// One LÖVR callback, ready to be called with its source.
#[derive(Clone, Debug, PartialEq)]
pub(crate) enum CapturedInput {
    KeyPressed {
        key: &'static str,
        scancode: u32,
        repeat: bool,
        modifiers: Modifiers,
    },
    KeyReleased {
        key: &'static str,
        scancode: u32,
        modifiers: Modifiers,
    },
    Text {
        text: String,
        code: u32,
        modifiers: Modifiers,
    },
    MouseMoved {
        x: f64,
        y: f64,
        dx: f64,
        dy: f64,
    },
    MousePressed {
        x: f64,
        y: f64,
        button: u32,
    },
    MouseReleased {
        x: f64,
        y: f64,
        button: u32,
    },
    WheelMoved {
        dx: f64,
        dy: f64,
    },
}

impl CapturedInput {
    /// The LÖVR callback this input calls.
    pub(crate) const fn callback(&self) -> &'static str {
        match self {
            Self::KeyPressed { .. } => "keypressed",
            Self::KeyReleased { .. } => "keyreleased",
            Self::Text { .. } => "textinput",
            Self::MouseMoved { .. } => "mousemoved",
            Self::MousePressed { .. } => "mousepressed",
            Self::MouseReleased { .. } => "mousereleased",
            Self::WheelMoved { .. } => "wheelmoved",
        }
    }
}

/// The modifier table LÖVR passes to its key callbacks.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
#[expect(
    clippy::struct_excessive_bools,
    reason = "the fields mirror the six booleans of LÖVR's modifier table"
)]
pub(crate) struct Modifiers {
    pub shift: bool,
    pub control: bool,
    pub alt: bool,
    pub super_: bool,
    pub caps_lock: bool,
    pub num_lock: bool,
}

/// What capture shows held, and where its relative motion has carried the
/// pointer since capture started.
#[derive(Debug, Default)]
pub(crate) struct CaptureKeyboard {
    held: BTreeSet<KeyCode>,
    caps_lock: bool,
    num_lock: bool,
    x: f64,
    y: f64,
}

impl CaptureKeyboard {
    /// Forgets everything, when capture starts. The host's lock state is not
    /// visible to capture, so Caps Lock and Num Lock start off.
    pub(crate) fn reset(&mut self) {
        *self = Self::default();
    }

    /// Translates one event. `text` answers what a key produces under the
    /// session keymap with the given modifiers.
    pub(crate) fn translate(
        &mut self,
        event: CapturedEvent,
        text: &dyn Fn(KeyCode, &ModifierState) -> Option<String>,
    ) -> Vec<CapturedInput> {
        match event {
            CapturedEvent::Key { key, action } => self.key(key, action, text),
            CapturedEvent::Button { button, pressed } => {
                let button = lovr_button(button);
                let (x, y) = (self.x, self.y);
                vec![if pressed {
                    CapturedInput::MousePressed { x, y, button }
                } else {
                    CapturedInput::MouseReleased { x, y, button }
                }]
            }
            CapturedEvent::Motion { dx, dy } => {
                self.x += dx;
                self.y += dy;
                vec![CapturedInput::MouseMoved {
                    x: self.x,
                    y: self.y,
                    dx,
                    dy,
                }]
            }
            CapturedEvent::Wheel { dx, dy } => vec![CapturedInput::WheelMoved { dx, dy }],
        }
    }

    fn key(
        &mut self,
        key: KeyCode,
        action: KeyAction,
        text: &dyn Fn(KeyCode, &ModifierState) -> Option<String>,
    ) -> Vec<CapturedInput> {
        match action {
            KeyAction::Press => {
                self.held.insert(key);
                match key {
                    KeyCode::CAPS_LOCK => self.caps_lock = !self.caps_lock,
                    KeyCode::NUM_LOCK => self.num_lock = !self.num_lock,
                    _ => {}
                }
            }
            KeyAction::Release => {
                self.held.remove(&key);
            }
            KeyAction::Repeat => {}
        }
        let modifiers = self.modifiers();
        let mut inputs = Vec::new();
        if let Some(name) = lovr_name(key) {
            let scancode = scancode(key);
            inputs.push(match action {
                KeyAction::Press | KeyAction::Repeat => CapturedInput::KeyPressed {
                    key: name,
                    scancode,
                    repeat: action == KeyAction::Repeat,
                    modifiers,
                },
                KeyAction::Release => CapturedInput::KeyReleased {
                    key: name,
                    scancode,
                    modifiers,
                },
            });
        }
        // A key LÖVR does not name, such as the extra key of an ISO keyboard,
        // still types its character.
        if action != KeyAction::Release && !self.chord() {
            let produced = text(key, &self.modifier_state()).unwrap_or_default();
            inputs.extend(
                produced
                    .chars()
                    .filter(|character| !character.is_control())
                    .map(|character| CapturedInput::Text {
                        text: character.to_string(),
                        code: u32::from(character),
                        modifiers,
                    }),
            );
        }
        inputs
    }

    fn holds(&self, keys: &[KeyCode]) -> bool {
        keys.iter().any(|key| self.held.contains(key))
    }

    fn modifiers(&self) -> Modifiers {
        Modifiers {
            shift: self.holds(&[KeyCode::LEFT_SHIFT, KeyCode::RIGHT_SHIFT]),
            control: self.holds(&[KeyCode::LEFT_CTRL, KeyCode::RIGHT_CTRL]),
            alt: self.holds(&[KeyCode::LEFT_ALT, KeyCode::RIGHT_ALT]),
            super_: self.holds(&[KeyCode::LEFT_META, KeyCode::RIGHT_META]),
            caps_lock: self.caps_lock,
            num_lock: self.num_lock,
        }
    }

    /// Whether the held modifiers make a command chord, which types nothing.
    /// Right Alt alone is AltGr, which selects a level rather than a command.
    fn chord(&self) -> bool {
        self.holds(&[
            KeyCode::LEFT_CTRL,
            KeyCode::RIGHT_CTRL,
            KeyCode::LEFT_ALT,
            KeyCode::LEFT_META,
            KeyCode::RIGHT_META,
        ])
    }

    /// The held modifiers as the keymap reads them.
    fn modifier_state(&self) -> ModifierState {
        let mut state = ModifierState::new();
        if self.holds(&[KeyCode::LEFT_SHIFT, KeyCode::RIGHT_SHIFT]) {
            state.insert(KeyModifier::Shift);
        }
        if self.holds(&[KeyCode::RIGHT_ALT]) {
            state.insert(KeyModifier::Mod5);
        }
        if self.caps_lock {
            state.insert(KeyModifier::CapsLock);
        }
        if self.num_lock {
            state.insert(KeyModifier::NumLock);
        }
        state
    }
}

/// LÖVR's number for a mouse button: 1 primary, 2 secondary, 3 middle, then
/// the side buttons in evdev order.
fn lovr_button(button: ButtonCode) -> u32 {
    u32::from(button.get() - ButtonCode::LEFT.get()) + 1
}

#[cfg(test)]
mod tests;
