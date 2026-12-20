//! The input a capture source reports, in the evdev numbering every source shares.

use std::{collections::BTreeSet, fmt, ops::RangeInclusive, time::Instant};

use crate::hid::{PointerButton, VirtualKey};

/// An evdev key code, `KEY_*`, which every source reports keys as.
///
/// A Windows source converts scan codes into this numbering, so the toggle and
/// the delivery to Lua have one numbering on every host.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct KeyCode(u16);

impl KeyCode {
    /// `KEY_LEFTCTRL`.
    pub const LEFT_CTRL: Self = Self(29);
    /// `KEY_LEFTSHIFT`.
    pub const LEFT_SHIFT: Self = Self(42);
    /// `KEY_RIGHTSHIFT`.
    pub const RIGHT_SHIFT: Self = Self(54);
    /// `KEY_LEFTALT`.
    pub const LEFT_ALT: Self = Self(56);
    /// `KEY_CAPSLOCK`.
    pub const CAPS_LOCK: Self = Self(58);
    /// `KEY_NUMLOCK`.
    pub const NUM_LOCK: Self = Self(69);
    /// `KEY_RIGHTCTRL`, the shipped capture toggle.
    pub const RIGHT_CTRL: Self = Self(97);
    /// `KEY_RIGHTALT`.
    pub const RIGHT_ALT: Self = Self(100);
    /// `KEY_LEFTMETA`.
    pub const LEFT_META: Self = Self(125);
    /// `KEY_RIGHTMETA`.
    pub const RIGHT_META: Self = Self(126);

    #[must_use]
    pub const fn new(code: u16) -> Self {
        Self(code)
    }

    /// The key an evdev code names, or `None` for `KEY_RESERVED` and for a
    /// code in one of the button ranges, such as a touch or tool report, a
    /// joystick or gamepad button, or a mouse button past `BTN_TASK`.
    #[must_use]
    pub fn key(code: u16) -> Option<Self> {
        KEYS.iter()
            .any(|keys| keys.contains(&code))
            .then_some(Self(code))
    }

    #[must_use]
    pub const fn get(self) -> u16 {
        self.0
    }
}

/// The evdev codes that name keys: `KEY_ESC` up to the button ranges, and
/// `KEY_OK` up to `KEY_MAX` without the gamepad's directional pad,
/// `BTN_DPAD_UP` through `BTN_DPAD_RIGHT`, and the `BTN_TRIGGER_HAPPY` buttons.
const KEYS: [RangeInclusive<u16>; 4] = [0x001..=0x0ff, 0x160..=0x21f, 0x224..=0x2bf, 0x2e8..=0x2ff];

impl fmt::Display for KeyCode {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "key {}", self.0)
    }
}

/// An evdev mouse button code, `BTN_LEFT` through `BTN_TASK`.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct ButtonCode(u16);

impl ButtonCode {
    /// `BTN_LEFT`, the primary button.
    pub const LEFT: Self = Self(0x110);
    /// `BTN_RIGHT`, the secondary button.
    pub const RIGHT: Self = Self(0x111);
    /// `BTN_MIDDLE`.
    pub const MIDDLE: Self = Self(0x112);
    /// `BTN_SIDE`, which a host desktop usually reads as back.
    pub const SIDE: Self = Self(0x113);
    /// `BTN_EXTRA`, which a host desktop usually reads as forward.
    pub const EXTRA: Self = Self(0x114);

    /// The range of evdev codes that name mouse buttons.
    const MOUSE: RangeInclusive<u16> = 0x110..=0x117;

    /// The button an evdev code names, or `None` for a code outside the mouse
    /// button range.
    #[must_use]
    pub fn new(code: u16) -> Option<Self> {
        Self::MOUSE.contains(&code).then_some(Self(code))
    }

    #[must_use]
    pub const fn get(self) -> u16 {
        self.0
    }
}

impl fmt::Display for ButtonCode {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "button {:#x}", self.0)
    }
}

/// What happened to a key.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum KeyAction {
    Press,
    Release,
    /// The device's or the operating system's autorepeat of a held key.
    Repeat,
}

/// One input event from a capture source.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum CapturedEvent {
    Key {
        key: KeyCode,
        action: KeyAction,
    },
    Button {
        button: ButtonCode,
        pressed: bool,
    },
    /// Relative pointer motion in device units, x rightward and y downward.
    Motion {
        dx: f64,
        dy: f64,
    },
    /// Wheel motion in detents, x rightward and y away from the user.
    Wheel {
        dx: f64,
        dy: f64,
    },
}

/// A captured event and when its source received it.
///
/// The time is on the clock [`Instant`] reads. A source converts the stamp
/// that the kernel, the compositor, or the Windows hook gave the event, so a
/// backlog in the capture worker does not change how long a key was held.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct TimedEvent {
    pub event: CapturedEvent,
    pub at: Instant,
}

impl TimedEvent {
    #[must_use]
    pub const fn new(event: CapturedEvent, at: Instant) -> Self {
        Self { event, at }
    }
}

impl CapturedEvent {
    /// Whether the event releases a key or a button.
    #[must_use]
    pub const fn is_release(&self) -> bool {
        matches!(
            self,
            Self::Key {
                action: KeyAction::Release,
                ..
            } | Self::Button { pressed: false, .. }
        )
    }
}

/// One held key or button, ordered so that releases synthesise in a stable order.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub enum Held {
    Key(KeyCode),
    Button(ButtonCode),
}

impl Held {
    /// The key or mouse button an evdev key code names, or `None` for a code
    /// capture neither delivers nor counts as held, which
    /// [`KeyCode::key`] lists.
    #[must_use]
    pub fn from_code(code: u16) -> Option<Self> {
        ButtonCode::new(code)
            .map(Self::Button)
            .or_else(|| KeyCode::key(code).map(Self::Key))
    }
}

/// Names the key or button as the host-injection key names do, so a person
/// can find it on the keyboard.
impl fmt::Display for Held {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match *self {
            Self::Key(key) => match VirtualKey::from_evdev(key.get()) {
                Some(named) => write!(f, "{named}"),
                None => write!(f, "{key}"),
            },
            Self::Button(button) => match PointerButton::ALL
                .iter()
                .find(|named| named.evdev_code() == button.get())
            {
                Some(named) => write!(f, "the {named} button"),
                None => write!(f, "{button}"),
            },
        }
    }
}

/// The keys and buttons one stream shows held.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub(crate) struct HeldInputs(BTreeSet<Held>);

impl HeldInputs {
    /// Applies an event and answers whether it is consistent with the held set:
    /// false for a release or repeat of something not held, or a second press.
    pub(crate) fn apply(&mut self, event: &CapturedEvent) -> bool {
        match *event {
            CapturedEvent::Key { key, action } => match action {
                KeyAction::Press => self.0.insert(Held::Key(key)),
                KeyAction::Release => self.0.remove(&Held::Key(key)),
                KeyAction::Repeat => self.0.contains(&Held::Key(key)),
            },
            CapturedEvent::Button { button, pressed } => {
                if pressed {
                    self.0.insert(Held::Button(button))
                } else {
                    self.0.remove(&Held::Button(button))
                }
            }
            CapturedEvent::Motion { .. } | CapturedEvent::Wheel { .. } => true,
        }
    }

    pub(crate) fn is_empty(&self) -> bool {
        self.0.is_empty()
    }

    /// Whether anything other than `key` is held.
    pub(crate) fn any_besides(&self, key: KeyCode) -> bool {
        self.0.iter().any(|held| *held != Held::Key(key))
    }

    /// The releases that would empty the set, keys first, each in code order.
    pub(crate) fn releases(&self) -> Vec<CapturedEvent> {
        self.0
            .iter()
            .map(|held| match *held {
                Held::Key(key) => CapturedEvent::Key {
                    key,
                    action: KeyAction::Release,
                },
                Held::Button(button) => CapturedEvent::Button {
                    button,
                    pressed: false,
                },
            })
            .collect()
    }

    pub(crate) fn clear(&mut self) {
        self.0.clear();
    }

    /// Adds everything `other` holds.
    pub(crate) fn merge(&mut self, other: Self) {
        self.0.extend(other.0);
    }

    /// Adds each of `held`.
    pub(crate) fn extend(&mut self, held: impl IntoIterator<Item = Held>) {
        self.0.extend(held);
    }

    /// Everything held, in order.
    pub(crate) fn iter(&self) -> impl Iterator<Item = Held> + '_ {
        self.0.iter().copied()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn keys_and_mouse_buttons_count_and_the_other_button_ranges_do_not() {
        for code in [1, 30, 97, 0xff, 0x160, 0x21f, 0x224, 0x2bf, 0x2e8, 0x2ff] {
            assert_eq!(
                Held::from_code(code),
                Some(Held::Key(KeyCode::new(code))),
                "{code:#x}"
            );
        }
        for code in 0x110..=0x117 {
            assert!(
                matches!(Held::from_code(code), Some(Held::Button(_))),
                "{code:#x}"
            );
        }
        // `KEY_RESERVED`, `BTN_0`, an MMO mouse's buttons past `BTN_TASK`, a
        // joystick trigger, `BTN_TOOL_FINGER`, `BTN_TOUCH`, `BTN_GEAR_UP`,
        // `BTN_DPAD_UP`, and `BTN_TRIGGER_HAPPY1`.
        for code in [
            0, 0x100, 0x118, 0x11f, 0x120, 0x145, 0x14a, 0x151, 0x220, 0x2c0,
        ] {
            assert_eq!(Held::from_code(code), None, "{code:#x}");
        }
    }
}
