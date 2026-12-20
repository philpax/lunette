//! Linux-only: turns one device's `input_event` stream into captured events.
//!
//! Events reach the output a frame at a time, at the frame's `SYN_REPORT`.
//! Relative motion and wheel turns accumulate within a frame and are emitted
//! before the next key or button and at the frame's end, which is the order
//! libinput gives them. After a `SYN_DROPPED`, the stream is discarded until the
//! next `SYN_REPORT`, and the caller resynchronises the held keys from the
//! device, which this module turns into the presses and releases the stream
//! missed.

use std::mem;

use crate::{
    hid::evdev::{
        EV_KEY, EV_REL, EV_SYN, REL_HWHEEL, REL_HWHEEL_HI_RES, REL_WHEEL, REL_WHEEL_HI_RES, REL_X,
        REL_Y, SYN_DROPPED, SYN_REPORT, WHEEL_HI_RES_PER_DETENT,
    },
    input_capture::{
        event::{ButtonCode, CapturedEvent, Held, KeyAction, KeyCode},
        linux::{
            clock::MonotonicTime,
            evdev::{
                capabilities::{Capabilities, KeyBits},
                device::RawEvent,
            },
        },
    },
};

/// What the caller does after pushing an event.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Step {
    Continue,
    /// Events were lost: read the held keys from the device and pass them to
    /// [`Translator::resync`].
    Resync,
}

/// A translated event and the stamp of the frame it ended in.
#[derive(Clone, Copy, Debug, PartialEq)]
pub(crate) struct Stamped {
    pub(crate) event: CapturedEvent,
    pub(crate) time: MonotonicTime,
}

/// The translation state of one device's stream.
#[derive(Debug)]
pub(crate) struct Translator {
    /// Whether the vertical wheel is read from `REL_WHEEL_HI_RES`. The kernel
    /// also emits `REL_WHEEL` for a device that reports the high-resolution
    /// axis, so only one of the two is read.
    hi_res_wheel: bool,
    hi_res_hwheel: bool,
    /// The keys and buttons the translated stream shows held.
    held: KeyBits,
    /// The current frame's keys, buttons, and flushed motion and wheel turns.
    frame: Vec<CapturedEvent>,
    motion: Option<(f64, f64)>,
    wheel: Option<(f64, f64)>,
    /// Whether events are discarded until the next `SYN_REPORT`.
    dropping: bool,
}

impl Translator {
    pub(crate) fn new(capabilities: &Capabilities, held: KeyBits) -> Self {
        Self {
            hi_res_wheel: capabilities.relative.contains(REL_WHEEL_HI_RES),
            hi_res_hwheel: capabilities.relative.contains(REL_HWHEEL_HI_RES),
            held: held.capturable(),
            frame: Vec::new(),
            motion: None,
            wheel: None,
            dropping: false,
        }
    }

    /// Whether the stream shows no key or button held.
    pub(crate) fn idle(&self) -> bool {
        self.held.is_empty()
    }

    /// Takes one event, and appends to `out` the events of a frame it ends,
    /// each stamped with the time of the report that ends the frame, which
    /// the kernel gives every event of a frame.
    ///
    /// Event types and axes that captured input has no form for, such as scan
    /// codes, LEDs, and dials, are skipped.
    pub(crate) fn push(&mut self, event: RawEvent, out: &mut Vec<Stamped>) -> Step {
        match (event.kind, event.code) {
            (EV_SYN, SYN_DROPPED) => {
                self.discard();
                self.dropping = true;
            }
            (EV_SYN, SYN_REPORT) => {
                if mem::take(&mut self.dropping) {
                    self.discard();
                    return Step::Resync;
                }
                self.flush_pointer();
                for translated in self.frame.drain(..) {
                    record(&mut self.held, &translated);
                    out.push(Stamped {
                        event: translated,
                        time: event.time,
                    });
                }
            }
            _ if self.dropping => {}
            (EV_KEY, code) => {
                self.flush_pointer();
                self.frame.extend(key_event(code, event.value));
            }
            (EV_REL, REL_X) => accumulate(&mut self.motion, f64::from(event.value), 0.0),
            (EV_REL, REL_Y) => accumulate(&mut self.motion, 0.0, f64::from(event.value)),
            (EV_REL, REL_WHEEL) if !self.hi_res_wheel => {
                accumulate(&mut self.wheel, 0.0, f64::from(event.value));
            }
            (EV_REL, REL_WHEEL_HI_RES) if self.hi_res_wheel => {
                accumulate(&mut self.wheel, 0.0, detents(event.value));
            }
            (EV_REL, REL_HWHEEL) if !self.hi_res_hwheel => {
                accumulate(&mut self.wheel, f64::from(event.value), 0.0);
            }
            (EV_REL, REL_HWHEEL_HI_RES) if self.hi_res_hwheel => {
                accumulate(&mut self.wheel, detents(event.value), 0.0);
            }
            _ => {}
        }
        Step::Continue
    }

    /// Brings the stream's held keys and buttons in line with the device's:
    /// releases first, then presses, each in code order, so the stream never
    /// shows a key released and pressed at once. Each is stamped `time`,
    /// because the stream lost the events' own stamps.
    pub(crate) fn resync(&mut self, device: &KeyBits, time: MonotonicTime, out: &mut Vec<Stamped>) {
        let device = device.capturable();
        let stamp = |event| Stamped { event, time };
        let released = self.held.codes().filter(|code| !device.contains(*code));
        out.extend(
            released
                .filter_map(|code| transition(code, false))
                .map(stamp),
        );
        let pressed = device.codes().filter(|code| !self.held.contains(*code));
        out.extend(pressed.filter_map(|code| transition(code, true)).map(stamp));
        self.held = device;
    }

    /// Emits a pending motion and wheel turn into the frame.
    fn flush_pointer(&mut self) {
        if let Some((dx, dy)) = self.motion.take() {
            self.frame.push(CapturedEvent::Motion { dx, dy });
        }
        if let Some((dx, dy)) = self.wheel.take() {
            self.frame.push(CapturedEvent::Wheel { dx, dy });
        }
    }

    fn discard(&mut self) {
        self.frame.clear();
        self.motion = None;
        self.wheel = None;
    }
}

fn accumulate(pending: &mut Option<(f64, f64)>, dx: f64, dy: f64) {
    let (x, y) = pending.get_or_insert((0.0, 0.0));
    *x += dx;
    *y += dy;
}

fn detents(value: i32) -> f64 {
    f64::from(value) / WHEEL_HI_RES_PER_DETENT
}

/// A key or button event. A button does not repeat, so its autorepeat, which
/// the kernel generates for a combined keyboard and pointer, is skipped, as is
/// a value the kernel never sends. A code that is neither a key nor a mouse
/// button, such as a resting finger's `BTN_TOUCH`, is skipped too, so it
/// neither reaches Lua nor counts as held.
fn key_event(code: u16, value: i32) -> Option<CapturedEvent> {
    if let Some(button) = ButtonCode::new(code) {
        return match value {
            0 | 1 => Some(CapturedEvent::Button {
                button,
                pressed: value == 1,
            }),
            _ => None,
        };
    }
    let key = KeyCode::key(code)?;
    let action = match value {
        0 => KeyAction::Release,
        1 => KeyAction::Press,
        2 => KeyAction::Repeat,
        _ => return None,
    };
    Some(CapturedEvent::Key { key, action })
}

fn transition(code: u16, pressed: bool) -> Option<CapturedEvent> {
    Some(match Held::from_code(code)? {
        Held::Button(button) => CapturedEvent::Button { button, pressed },
        Held::Key(key) => CapturedEvent::Key {
            key,
            action: if pressed {
                KeyAction::Press
            } else {
                KeyAction::Release
            },
        },
    })
}

/// Moves the held set by one emitted event.
fn record(held: &mut KeyBits, event: &CapturedEvent) {
    match *event {
        CapturedEvent::Key { key, action } => match action {
            KeyAction::Press => held.set(key.get(), true),
            KeyAction::Release => held.set(key.get(), false),
            KeyAction::Repeat => {}
        },
        CapturedEvent::Button { button, pressed } => held.set(button.get(), pressed),
        CapturedEvent::Motion { .. } | CapturedEvent::Wheel { .. } => {}
    }
}

#[cfg(test)]
mod tests {
    use pretty_assertions::assert_eq;

    use super::*;
    use crate::input_capture::linux::evdev::capabilities::RelBits;

    const KEY_A: u16 = 30;
    const KEY_B: u16 = 48;
    const BTN_LEFT: u16 = 0x110;
    const BTN_RIGHT: u16 = 0x111;
    const EV_MSC: u16 = 0x04;
    const MSC_SCAN: u16 = 0x04;

    fn event(kind: u16, code: u16, value: i32) -> RawEvent {
        RawEvent {
            kind,
            code,
            value,
            time: MonotonicTime::default(),
        }
    }

    fn report() -> RawEvent {
        event(EV_SYN, SYN_REPORT, 0)
    }

    fn translator(relative: &[u16]) -> Translator {
        let capabilities = Capabilities {
            relative: RelBits::from_codes(relative.iter().copied()),
            ..Capabilities::default()
        };
        Translator::new(&capabilities, KeyBits::EMPTY)
    }

    /// Pushes every event and answers the output, without its stamps, and
    /// the resyncs requested.
    fn translate(translator: &mut Translator, events: &[RawEvent]) -> (Vec<CapturedEvent>, usize) {
        let mut out = Vec::new();
        let resyncs = events
            .iter()
            .filter(|event| translator.push(**event, &mut out) == Step::Resync)
            .count();
        (unstamped(out), resyncs)
    }

    fn unstamped(out: Vec<Stamped>) -> Vec<CapturedEvent> {
        out.into_iter().map(|stamped| stamped.event).collect()
    }

    #[test]
    fn a_frames_events_carry_the_stamp_of_its_report() {
        let mut translator = translator(&[REL_X, REL_Y]);
        let at = |millis| MonotonicTime::new(std::time::Duration::from_millis(millis));
        let mut out = Vec::new();
        for raw in [
            RawEvent {
                time: at(5),
                ..event(EV_REL, REL_X, 2)
            },
            RawEvent {
                time: at(5),
                ..event(EV_KEY, KEY_A, 1)
            },
            RawEvent {
                time: at(5),
                ..report()
            },
        ] {
            translator.push(raw, &mut out);
        }
        translator.resync(&KeyBits::EMPTY, at(9), &mut out);
        assert_eq!(
            out,
            [
                Stamped {
                    event: CapturedEvent::Motion { dx: 2.0, dy: 0.0 },
                    time: at(5),
                },
                Stamped {
                    event: key(KEY_A, KeyAction::Press),
                    time: at(5),
                },
                Stamped {
                    event: key(KEY_A, KeyAction::Release),
                    time: at(9),
                },
            ]
        );
    }

    fn key(code: u16, action: KeyAction) -> CapturedEvent {
        CapturedEvent::Key {
            key: KeyCode::new(code),
            action,
        }
    }

    fn button(code: u16, pressed: bool) -> CapturedEvent {
        CapturedEvent::Button {
            button: ButtonCode::new(code).unwrap_or(ButtonCode::LEFT),
            pressed,
        }
    }

    #[test]
    fn keys_press_repeat_and_release() {
        let mut translator = translator(&[]);
        let (out, _) = translate(
            &mut translator,
            &[
                event(EV_MSC, MSC_SCAN, 0x70004),
                event(EV_KEY, KEY_A, 1),
                report(),
                event(EV_KEY, KEY_A, 2),
                report(),
                event(EV_KEY, KEY_A, 0),
                report(),
            ],
        );
        assert_eq!(
            out,
            [
                key(KEY_A, KeyAction::Press),
                key(KEY_A, KeyAction::Repeat),
                key(KEY_A, KeyAction::Release),
            ]
        );
        assert!(translator.idle());
    }

    #[test]
    fn mouse_button_codes_become_buttons_and_do_not_repeat() {
        let mut translator = translator(&[]);
        let (out, _) = translate(
            &mut translator,
            &[
                event(EV_KEY, BTN_RIGHT, 1),
                report(),
                event(EV_KEY, BTN_RIGHT, 2),
                report(),
                event(EV_KEY, BTN_RIGHT, 0),
                report(),
            ],
        );
        assert_eq!(out, [button(BTN_RIGHT, true), button(BTN_RIGHT, false)]);
    }

    #[test]
    fn codes_that_are_neither_keys_nor_mouse_buttons_are_skipped() {
        const BTN_TOUCH: u16 = 0x14a;
        const BTN_TOOL_FINGER: u16 = 0x145;
        const MMO_BUTTON: u16 = 0x118;
        let mut translator = translator(&[]);
        let (out, _) = translate(
            &mut translator,
            &[
                event(EV_KEY, BTN_TOUCH, 1),
                event(EV_KEY, BTN_TOOL_FINGER, 1),
                event(EV_KEY, MMO_BUTTON, 1),
                report(),
            ],
        );
        assert_eq!(out, []);
        assert!(translator.idle(), "a resting finger holds nothing");
    }

    #[test]
    fn a_resting_finger_at_open_and_at_a_resync_holds_nothing() {
        let finger = KeyBits::from_codes([0x14a, 0x145]);
        let mut translator = Translator::new(&Capabilities::default(), finger);
        assert!(translator.idle());
        let mut out = Vec::new();
        translator.resync(&finger, MonotonicTime::default(), &mut out);
        assert_eq!(out, []);
        assert!(translator.idle());
    }

    #[test]
    fn nothing_leaves_before_its_frame_ends() {
        let mut translator = translator(&[]);
        let (out, _) = translate(
            &mut translator,
            &[event(EV_KEY, KEY_A, 1), event(EV_REL, REL_X, 3)],
        );
        assert!(out.is_empty());
        assert!(translator.idle());
    }

    #[test]
    fn relative_motion_accumulates_into_one_motion_per_frame() {
        let mut translator = translator(&[REL_X, REL_Y]);
        let (out, _) = translate(
            &mut translator,
            &[
                event(EV_REL, REL_X, 3),
                event(EV_REL, REL_Y, -2),
                event(EV_REL, REL_X, 4),
                report(),
                event(EV_REL, REL_Y, 5),
                report(),
            ],
        );
        assert_eq!(
            out,
            [
                CapturedEvent::Motion { dx: 7.0, dy: -2.0 },
                CapturedEvent::Motion { dx: 0.0, dy: 5.0 },
            ]
        );
    }

    #[test]
    fn motion_before_a_button_in_a_frame_comes_before_it() {
        let mut translator = translator(&[REL_X, REL_Y]);
        let (out, _) = translate(
            &mut translator,
            &[
                event(EV_REL, REL_X, 1),
                event(EV_KEY, BTN_LEFT, 1),
                event(EV_REL, REL_Y, 2),
                report(),
            ],
        );
        assert_eq!(
            out,
            [
                CapturedEvent::Motion { dx: 1.0, dy: 0.0 },
                button(BTN_LEFT, true),
                CapturedEvent::Motion { dx: 0.0, dy: 2.0 },
            ]
        );
    }

    #[test]
    fn a_high_resolution_wheel_is_read_in_detents_and_its_low_resolution_copy_is_skipped() {
        let mut translator =
            translator(&[REL_WHEEL, REL_WHEEL_HI_RES, REL_HWHEEL, REL_HWHEEL_HI_RES]);
        let (out, _) = translate(
            &mut translator,
            &[
                event(EV_REL, REL_WHEEL, 1),
                event(EV_REL, REL_WHEEL_HI_RES, 120),
                event(EV_REL, REL_HWHEEL_HI_RES, -60),
                report(),
            ],
        );
        assert_eq!(out, [CapturedEvent::Wheel { dx: -0.5, dy: 1.0 }]);
    }

    #[test]
    fn a_low_resolution_wheel_is_read_in_detents() {
        let mut translator = translator(&[REL_WHEEL, REL_HWHEEL]);
        let (out, _) = translate(
            &mut translator,
            &[
                event(EV_REL, REL_WHEEL, -2),
                event(EV_REL, REL_HWHEEL, 1),
                report(),
            ],
        );
        assert_eq!(out, [CapturedEvent::Wheel { dx: 1.0, dy: -2.0 }]);
    }

    #[test]
    fn each_wheel_axis_follows_its_own_resolution() {
        let mut translator = translator(&[REL_WHEEL, REL_WHEEL_HI_RES, REL_HWHEEL]);
        let (out, _) = translate(
            &mut translator,
            &[
                event(EV_REL, REL_WHEEL, 1),
                event(EV_REL, REL_WHEEL_HI_RES, 120),
                event(EV_REL, REL_HWHEEL, 1),
                report(),
            ],
        );
        assert_eq!(out, [CapturedEvent::Wheel { dx: 1.0, dy: 1.0 }]);
    }

    #[test]
    fn a_dropped_buffer_discards_until_the_next_report_and_asks_for_a_resync() {
        let mut translator = translator(&[REL_X, REL_Y]);
        let (out, resyncs) = translate(
            &mut translator,
            &[
                event(EV_KEY, KEY_A, 1),
                report(),
                event(EV_REL, REL_X, 5),
                event(EV_SYN, SYN_DROPPED, 0),
                event(EV_KEY, KEY_A, 0),
                event(EV_REL, REL_X, 9),
                report(),
                event(EV_REL, REL_Y, 1),
                report(),
            ],
        );
        assert_eq!(resyncs, 1);
        assert_eq!(
            out,
            [
                key(KEY_A, KeyAction::Press),
                CapturedEvent::Motion { dx: 0.0, dy: 1.0 },
            ]
        );
    }

    #[test]
    fn a_resync_releases_then_presses_what_the_stream_missed() {
        let mut translator = translator(&[]);
        translate(
            &mut translator,
            &[
                event(EV_KEY, KEY_A, 1),
                event(EV_KEY, BTN_LEFT, 1),
                report(),
            ],
        );

        let mut out = Vec::new();
        translator.resync(
            &KeyBits::from_codes([KEY_A, KEY_B, BTN_RIGHT]),
            MonotonicTime::default(),
            &mut out,
        );
        assert_eq!(
            unstamped(std::mem::take(&mut out)),
            [
                button(BTN_LEFT, false),
                key(KEY_B, KeyAction::Press),
                button(BTN_RIGHT, true),
            ]
        );

        translator.resync(&KeyBits::EMPTY, MonotonicTime::default(), &mut out);
        assert_eq!(
            unstamped(out),
            [
                key(KEY_A, KeyAction::Release),
                key(KEY_B, KeyAction::Release),
                button(BTN_RIGHT, false),
            ]
        );
        assert!(translator.idle());
    }

    #[test]
    fn a_device_opened_with_a_key_held_starts_with_it_held() {
        let mut translator =
            Translator::new(&Capabilities::default(), KeyBits::from_codes([KEY_A]));
        assert!(!translator.idle());
        let (out, _) = translate(&mut translator, &[event(EV_KEY, KEY_A, 0), report()]);
        assert_eq!(out, [key(KEY_A, KeyAction::Release)]);
        assert!(translator.idle());
    }
}
