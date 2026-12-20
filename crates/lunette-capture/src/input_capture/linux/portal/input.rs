//! The libei receiver's input as plain data, the seam the session reads it
//! through, and its translation into captured events.
//!
//! EI key codes are evdev codes and EI buttons are evdev button codes, so keys
//! and buttons pass through in the numbering every source shares. EI has no
//! key repeat, so the portal source reports none.

use crate::input_capture::{
    event::{ButtonCode, CapturedEvent, KeyAction, KeyCode},
    linux::clock::MonotonicTime,
};

/// EI's discrete scroll units in one wheel detent.
const DISCRETE_PER_DETENT: f64 = 120.0;

/// Logical pixels of smooth scroll counted as one detent.
///
/// A touchpad scrolls smoothly in logical pixels. Fifteen is the axis value
/// that libinput and most Wayland compositors report for one wheel detent, so
/// smooth scrolling turns at the rate a wheel would.
const SMOOTH_PER_DETENT: f64 = 15.0;

/// Something the EIS connection reported, as the session reads it.
#[derive(Clone, Debug, PartialEq)]
pub(crate) enum EiInput {
    /// The compositor started sending a device's input. The device is the EI
    /// object id, which is unique within the connection.
    StartEmulating {
        device: u64,
    },
    StopEmulating {
        device: u64,
    },
    DeviceRemoved {
        device: u64,
    },
    /// One input event, with the compositor's stamp.
    Input {
        raw: RawInput,
        time: MonotonicTime,
    },
    /// The connection ended or broke, with what the compositor or the socket
    /// said about it.
    Disconnected {
        detail: String,
    },
}

/// One input event in EI's own units and sign conventions.
#[derive(Clone, Copy, Debug, PartialEq)]
pub(crate) enum RawInput {
    Key {
        key: u32,
        pressed: bool,
    },
    Button {
        button: u32,
        pressed: bool,
    },
    /// Relative motion in logical pixels, x rightward and y downward.
    Motion {
        dx: f32,
        dy: f32,
    },
    /// Wheel motion in 120ths of a detent, x rightward and y downward.
    ScrollDiscrete {
        dx: i32,
        dy: i32,
    },
    /// Smooth scroll in logical pixels, x rightward and y downward.
    ScrollSmooth {
        dx: f32,
        dy: f32,
    },
}

/// The EIS connection, read without blocking.
pub(crate) trait EiStream {
    /// Everything that arrived since the last read, in order. A connection that
    /// ended answers [`EiInput::Disconnected`] last.
    fn read(&mut self) -> Vec<EiInput>;
}

/// The captured event an EI event stands for, or `None` for one with no
/// captured form: a key code outside evdev's keys, a button outside the mouse
/// buttons, or motion or scrolling of zero.
pub(crate) fn translate(raw: RawInput) -> Option<CapturedEvent> {
    match raw {
        RawInput::Key { key, pressed } => Some(CapturedEvent::Key {
            key: KeyCode::key(u16::try_from(key).ok()?)?,
            action: if pressed {
                KeyAction::Press
            } else {
                KeyAction::Release
            },
        }),
        RawInput::Button { button, pressed } => Some(CapturedEvent::Button {
            button: ButtonCode::new(u16::try_from(button).ok()?)?,
            pressed,
        }),
        RawInput::Motion { dx, dy } => {
            nonzero(f64::from(dx), f64::from(dy)).map(|(dx, dy)| CapturedEvent::Motion { dx, dy })
        }
        RawInput::ScrollDiscrete { dx, dy } => wheel(
            f64::from(dx) / DISCRETE_PER_DETENT,
            f64::from(dy) / DISCRETE_PER_DETENT,
        ),
        RawInput::ScrollSmooth { dx, dy } => wheel(
            f64::from(dx) / SMOOTH_PER_DETENT,
            f64::from(dy) / SMOOTH_PER_DETENT,
        ),
    }
}

/// A wheel turn from EI's downward y, which captured events count away from
/// the user.
fn wheel(dx: f64, dy: f64) -> Option<CapturedEvent> {
    nonzero(dx, -dy).map(|(dx, dy)| CapturedEvent::Wheel { dx, dy })
}

fn nonzero(dx: f64, dy: f64) -> Option<(f64, f64)> {
    (dx != 0.0 || dy != 0.0).then_some((dx, dy))
}

#[cfg(test)]
mod tests {
    use pretty_assertions::assert_eq;

    use super::*;

    #[test]
    fn keys_pass_through_as_evdev_codes_without_repeat() {
        assert_eq!(
            translate(RawInput::Key {
                key: 97,
                pressed: true
            }),
            Some(CapturedEvent::Key {
                key: KeyCode::RIGHT_CTRL,
                action: KeyAction::Press,
            })
        );
        assert_eq!(
            translate(RawInput::Key {
                key: 30,
                pressed: false
            }),
            Some(CapturedEvent::Key {
                key: KeyCode::new(30),
                action: KeyAction::Release,
            })
        );
    }

    #[test]
    fn a_key_code_beyond_evdev_or_in_a_button_range_has_no_captured_form() {
        // Beyond evdev, `BTN_TOUCH`, and `BTN_TRIGGER_HAPPY1`.
        for key in [0x1_0000, 0x14a, 0x2c0] {
            assert_eq!(
                translate(RawInput::Key { key, pressed: true }),
                None,
                "{key:#x}"
            );
        }
    }

    #[test]
    fn mouse_buttons_from_left_to_task_pass_through() {
        for (code, button) in [
            (0x110, ButtonCode::LEFT),
            (0x111, ButtonCode::RIGHT),
            (0x112, ButtonCode::MIDDLE),
            (0x113, ButtonCode::SIDE),
            (0x114, ButtonCode::EXTRA),
        ] {
            assert_eq!(
                translate(RawInput::Button {
                    button: code,
                    pressed: true
                }),
                Some(CapturedEvent::Button {
                    button,
                    pressed: true,
                }),
                "{code:#x}"
            );
        }
        // BTN_TASK, the last mouse button.
        assert_eq!(
            translate(RawInput::Button {
                button: 0x117,
                pressed: true
            })
            .map(|event| matches!(event, CapturedEvent::Button { button, .. } if button.get() == 0x117)),
            Some(true)
        );
        assert_eq!(
            translate(RawInput::Button {
                button: 0x110,
                pressed: false
            }),
            Some(CapturedEvent::Button {
                button: ButtonCode::LEFT,
                pressed: false,
            })
        );
    }

    #[test]
    fn buttons_outside_the_mouse_range_have_no_captured_form() {
        // BTN_TOUCH, BTN_SOUTH, and a code below BTN_LEFT.
        for code in [0x14a, 0x130, 0x10f, 0x1_0110] {
            assert_eq!(
                translate(RawInput::Button {
                    button: code,
                    pressed: true
                }),
                None,
                "{code:#x}"
            );
        }
    }

    #[test]
    fn relative_motion_keeps_its_axes() {
        assert_eq!(
            translate(RawInput::Motion { dx: 3.5, dy: -2.0 }),
            Some(CapturedEvent::Motion { dx: 3.5, dy: -2.0 })
        );
        assert_eq!(translate(RawInput::Motion { dx: 0.0, dy: 0.0 }), None);
    }

    #[test]
    fn a_discrete_detent_is_120_units_and_downward_turns_towards_the_user() {
        assert_eq!(
            translate(RawInput::ScrollDiscrete { dx: 0, dy: 120 }),
            Some(CapturedEvent::Wheel { dx: 0.0, dy: -1.0 })
        );
        assert_eq!(
            translate(RawInput::ScrollDiscrete { dx: -240, dy: -60 }),
            Some(CapturedEvent::Wheel { dx: -2.0, dy: 0.5 })
        );
    }

    #[test]
    fn smooth_scrolling_counts_fifteen_pixels_a_detent() {
        assert_eq!(
            translate(RawInput::ScrollSmooth { dx: 7.5, dy: -30.0 }),
            Some(CapturedEvent::Wheel { dx: 0.5, dy: 2.0 })
        );
    }

    #[test]
    fn scrolling_nowhere_has_no_captured_form() {
        assert_eq!(translate(RawInput::ScrollDiscrete { dx: 0, dy: 0 }), None);
        assert_eq!(translate(RawInput::ScrollSmooth { dx: 0.0, dy: 0.0 }), None);
    }
}
