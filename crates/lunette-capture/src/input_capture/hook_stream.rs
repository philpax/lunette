//! What the Windows low-level hooks and Raw Input report, and its conversion
//! into source reports.
//!
//! The Windows source's hook thread copies each hook call and Raw Input report
//! into an [`Item`] and returns at once, because Windows removes a low-level
//! hook that answers late. A forwarding thread runs the items through a
//! [`HookStream`], which converts keys into evdev codes, tells a repeat from a
//! press, and compares the hooks with Raw Input to notice a removed hook. The
//! hooks decide what to withhold from the host with a [`HostHeld`]. Nothing
//! here calls Windows, so all of it is tested on every platform.

use std::{
    collections::{BTreeSet, HashMap},
    sync::atomic::{AtomicBool, Ordering},
    time::Instant,
};

use crate::{
    hid::scancode::{self, Set1},
    input_capture::{
        event::{ButtonCode, CapturedEvent, KeyAction, KeyCode, TimedEvent},
        heartbeat::Heartbeat,
        hook_watch::{Device, HookWatch},
        source::SourceReport,
        state::{EndReason, HostReport},
    },
};

/// The wheel distance of one detent, `WHEEL_DELTA`.
const WHEEL_DELTA: f64 = 120.0;

/// What the low-level keyboard hook reported for a key.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct HookKey {
    /// The virtual-key code.
    pub(crate) vk: u32,
    pub(crate) scan: u32,
    /// `LLKHF_EXTENDED`: the scan code carried the `E0` prefix.
    pub(crate) extended: bool,
    /// `LLKHF_UP`.
    pub(crate) up: bool,
}

/// A mouse button the low-level mouse hook reports.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum HookButton {
    Left,
    Right,
    Middle,
    X1,
    X2,
}

impl HookButton {
    const fn code(self) -> ButtonCode {
        match self {
            Self::Left => ButtonCode::LEFT,
            Self::Right => ButtonCode::RIGHT,
            Self::Middle => ButtonCode::MIDDLE,
            Self::X1 => ButtonCode::SIDE,
            Self::X2 => ButtonCode::EXTRA,
        }
    }

    const fn bit(self) -> u8 {
        match self {
            Self::Left => 1,
            Self::Right => 1 << 1,
            Self::Middle => 1 << 2,
            Self::X1 => 1 << 3,
            Self::X2 => 1 << 4,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum WheelAxis {
    Vertical,
    Horizontal,
}

/// The pointer motion in a Raw Input mouse report.
#[derive(Clone, Copy, Debug, PartialEq)]
pub(crate) enum RawMotion {
    None,
    /// Relative motion in device units.
    Relative {
        dx: i32,
        dy: i32,
    },
    /// An absolute position in desktop pixels, which a remote desktop session
    /// or a virtual machine's tablet reports. `device` tells the devices apart,
    /// so that motion is the distance from the same device's last position.
    Absolute {
        device: usize,
        x: f64,
        y: f64,
    },
}

/// One report from the hook thread, stamped when the hook thread received it.
///
/// Injected input never becomes an item: the hooks pass it on and Raw Input
/// reports it without a device, so lunette's own injection never returns to
/// capture.
#[derive(Clone, Copy, Debug, PartialEq)]
pub(crate) enum Item {
    /// A key the keyboard hook saw. `swallowed` is the hook's decision, which
    /// makes the event captured rather than observed.
    Key {
        at: Instant,
        key: HookKey,
        swallowed: bool,
    },
    Button {
        at: Instant,
        button: HookButton,
        pressed: bool,
        swallowed: bool,
    },
    /// A wheel turn, in `WHEEL_DELTA` units, positive away from the user or
    /// to the right.
    Wheel {
        at: Instant,
        axis: WheelAxis,
        delta: i16,
        swallowed: bool,
    },
    /// The mouse hook saw the pointer move. Its positions are absolute and
    /// stop at the edge of the desktop, so Raw Input reports the distance.
    Move {
        at: Instant,
    },
    /// A Raw Input keyboard report.
    RawKeyboard {
        at: Instant,
    },
    /// A Raw Input mouse report with motion, a button, or a wheel turn.
    /// `grabbed` is whether the hooks swallowed input when it arrived.
    RawMouse {
        at: Instant,
        motion: RawMotion,
        grabbed: bool,
    },
    /// User Interface Privilege Isolation started or stopped withholding input
    /// from the hooks.
    Withheld {
        at: Instant,
        withheld: bool,
    },
    /// The input desktop switched away from the source's desktop.
    SecureDesktop {
        at: Instant,
    },
    Host(HostReport),
    /// The hook thread's periodic wake, which lets the comparison decide while
    /// no input arrives.
    Tick {
        at: Instant,
    },
}

/// What the forwarding thread does for an item.
#[derive(Clone, Debug, PartialEq)]
pub(crate) enum Output {
    Report(SourceReport),
    Host(HostReport),
    /// The source ends capture on its own: the hooks stop swallowing before
    /// the report goes out.
    End {
        reason: EndReason,
        detail: Option<String>,
    },
    /// Windows removed the device's hook, so the hook thread installs it again.
    Reinstall(Device),
    /// A key with no evdev code, which capture cannot deliver.
    Unmapped(HookKey),
}

/// The forwarding thread's conversion of items into outputs.
#[derive(Debug, Default)]
pub(crate) struct HookStream {
    watch: HookWatch,
    /// The keys the keyboard hook saw go down and not up, to tell a repeat
    /// from a press.
    down: BTreeSet<KeyCode>,
    /// Each absolute device's last position.
    absolute: HashMap<usize, (f64, f64)>,
}

impl HookStream {
    pub(crate) fn new() -> Self {
        Self::default()
    }

    pub(crate) fn push(&mut self, item: Item, out: &mut Vec<Output>) {
        let at = match item {
            Item::Key { at, key, swallowed } => {
                self.watch.hook(Device::Keyboard, at);
                self.key(key, at, swallowed, out);
                Some(at)
            }
            Item::Button {
                at,
                button,
                pressed,
                swallowed,
            } => {
                self.watch.hook(Device::Mouse, at);
                let event = CapturedEvent::Button {
                    button: button.code(),
                    pressed,
                };
                out.push(Output::Report(report(event, at, swallowed)));
                Some(at)
            }
            Item::Wheel {
                at,
                axis,
                delta,
                swallowed,
            } => {
                self.watch.hook(Device::Mouse, at);
                let detents = f64::from(delta) / WHEEL_DELTA;
                let (dx, dy) = match axis {
                    WheelAxis::Vertical => (0.0, detents),
                    WheelAxis::Horizontal => (detents, 0.0),
                };
                out.push(Output::Report(report(
                    CapturedEvent::Wheel { dx, dy },
                    at,
                    swallowed,
                )));
                Some(at)
            }
            Item::Move { at } => {
                self.watch.hook(Device::Mouse, at);
                Some(at)
            }
            Item::RawKeyboard { at } => {
                self.watch.raw(Device::Keyboard, at);
                Some(at)
            }
            Item::RawMouse {
                at,
                motion,
                grabbed,
            } => {
                self.watch.raw(Device::Mouse, at);
                if let Some((dx, dy)) = self.motion(motion) {
                    out.push(Output::Report(report(
                        CapturedEvent::Motion { dx, dy },
                        at,
                        grabbed,
                    )));
                }
                Some(at)
            }
            Item::Withheld { at, withheld } => {
                self.watch.withheld(withheld, at);
                if !withheld {
                    // The hook saw none of the releases while it was withheld.
                    self.down.clear();
                }
                Some(at)
            }
            Item::SecureDesktop { at } => {
                // The hook sees no input on the secure desktop.
                self.down.clear();
                out.push(Output::End {
                    reason: EndReason::SecureDesktop,
                    detail: None,
                });
                Some(at)
            }
            Item::Host(report) => {
                out.push(Output::Host(report));
                None
            }
            Item::Tick { at } => Some(at),
        };
        if let Some(at) = at
            && let Some(loss) = self.watch.check(at)
        {
            self.down.clear();
            out.push(Output::End {
                reason: EndReason::HookRemoved,
                detail: Some(loss.to_string()),
            });
            out.push(Output::Reinstall(loss.device));
        }
    }

    /// The hook thread could not queue some input, so capture lost it and the
    /// comparison can no longer be trusted.
    pub(crate) fn overflowed(&mut self, out: &mut Vec<Output>) {
        self.watch.reset();
        self.down.clear();
        out.push(Output::End {
            reason: EndReason::Failed,
            detail: Some(
                "the Windows hook thread's queue overflowed, so input was lost".to_owned(),
            ),
        });
    }

    fn key(&mut self, key: HookKey, at: Instant, swallowed: bool, out: &mut Vec<Output>) {
        if key.vk == VK_NONE {
            return;
        }
        let Some(code) = key_code(key) else {
            out.push(Output::Unmapped(key));
            return;
        };
        let action = if key.up {
            self.down.remove(&code);
            KeyAction::Release
        } else if self.down.insert(code) {
            KeyAction::Press
        } else {
            KeyAction::Repeat
        };
        let event = CapturedEvent::Key { key: code, action };
        out.push(Output::Report(report(event, at, swallowed)));
    }

    fn motion(&mut self, motion: RawMotion) -> Option<(f64, f64)> {
        let (dx, dy) = match motion {
            RawMotion::None => return None,
            RawMotion::Relative { dx, dy } => (f64::from(dx), f64::from(dy)),
            RawMotion::Absolute { device, x, y } => {
                let (last_x, last_y) = self.absolute.insert(device, (x, y))?;
                (x - last_x, y - last_y)
            }
        };
        (dx != 0.0 || dy != 0.0).then_some((dx, dy))
    }
}

/// The report of an event the hook thread received at `at`.
fn report(event: CapturedEvent, at: Instant, swallowed: bool) -> SourceReport {
    let timed = TimedEvent::new(event, at);
    if swallowed {
        SourceReport::Captured(timed)
    } else {
        SourceReport::Observed(timed)
    }
}

/// `VK_CANCEL`, which Windows reports for Ctrl+Pause.
const VK_CANCEL: u32 = 0x03;
/// `VK_PAUSE`.
const VK_PAUSE: u32 = 0x13;
/// `VK_SNAPSHOT`, Print Screen.
const VK_SNAPSHOT: u32 = 0x2c;
/// `VK_NUMLOCK`.
const VK_NUMLOCK: u32 = 0x90;
/// `VK_RSHIFT`.
const VK_RSHIFT: u32 = 0xa1;
/// No virtual key: Windows reports one for the parts of an escape sequence.
const VK_NONE: u32 = 0xff;

/// `KEY_SYSRQ`, which evdev reports for Print Screen.
const KEY_SYSRQ: KeyCode = KeyCode::new(99);
/// `KEY_PAUSE`.
const KEY_PAUSE: KeyCode = KeyCode::new(119);

/// The evdev code of a key the keyboard hook reported, or `None` for a key
/// with no counterpart.
///
/// The scan code decides, through the table injection uses, except for the
/// keys whose hook report differs from the keyboard's make code. Windows
/// reports Num Lock with the extended flag, and Pause under Num Lock's
/// unprefixed scan code, which is the reverse of the keyboard. Print Screen
/// arrives as a prefixed `0x37`, or as `0x54` with Alt held, and Ctrl+Pause as
/// a prefixed `0x46`. Some keyboards report right Shift with the extended
/// flag. The virtual-key code names each of these unambiguously.
pub(crate) fn key_code(key: HookKey) -> Option<KeyCode> {
    match key.vk {
        VK_NUMLOCK => Some(KeyCode::NUM_LOCK),
        VK_PAUSE => Some(KEY_PAUSE),
        VK_CANCEL if key.extended => Some(KEY_PAUSE),
        VK_SNAPSHOT => Some(KEY_SYSRQ),
        VK_RSHIFT => Some(KeyCode::RIGHT_SHIFT),
        _ => {
            let code = u16::try_from(key.scan).ok()?;
            scancode::to_evdev(Set1 {
                code,
                extended: key.extended,
            })
            .map(KeyCode::new)
        }
    }
}

/// Whether the hooks swallow input, shared by the worker, which grabs and
/// releases, the hook procedure, which asks on every event, and the
/// forwarding thread, which reports a release the hooks made themselves.
#[derive(Debug)]
pub(crate) struct HookGrab {
    grabbed: AtomicBool,
    /// Set when a hook found the worker stopped responding and stopped
    /// swallowing, until the forwarding thread reports it.
    took_back: AtomicBool,
    worker: Heartbeat,
}

impl HookGrab {
    pub(crate) const fn new(worker: Heartbeat) -> Self {
        Self {
            grabbed: AtomicBool::new(false),
            took_back: AtomicBool::new(false),
            worker,
        }
    }

    pub(crate) fn grab(&self) {
        self.grabbed.store(true, Ordering::SeqCst);
    }

    /// Stops swallowing. Idempotent.
    pub(crate) fn release(&self) {
        self.grabbed.store(false, Ordering::SeqCst);
    }

    pub(crate) fn grabbed(&self) -> bool {
        self.grabbed.load(Ordering::SeqCst)
    }

    /// Whether the hooks swallow input at `now`: capture is grabbed, and the
    /// worker still responds. A worker that stopped responding gets the input
    /// back at the next event, and the forwarding thread then reports the end
    /// of capture. It reads atomics and allocates nothing, which keeps the
    /// hook procedure quick.
    pub(crate) fn swallowing(&self, now: Instant) -> bool {
        if !self.grabbed() {
            return false;
        }
        if self.worker.stale(now) {
            if self.grabbed.swap(false, Ordering::SeqCst) {
                self.took_back.store(true, Ordering::SeqCst);
            }
            return false;
        }
        true
    }

    /// Whether the hooks released capture for a worker that stopped
    /// responding since this was last asked.
    pub(crate) fn take_took_back(&self) -> bool {
        self.took_back.swap(false, Ordering::SeqCst)
    }
}

/// The keys and buttons whose press a hook passed to the host.
///
/// While grabbed, a hook swallows every press and release except the release
/// of a key or button whose press reached the host. A press that raced the
/// grab would otherwise stay held on the host, which never sees its release.
/// The hook thread calls this inside the hook procedure, so it allocates
/// nothing.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) struct HostHeld {
    /// One bit per virtual-key code.
    keys: [u64; 4],
    buttons: u8,
}

/// Something a hook can pass to the host held.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum HookInput {
    /// A key by its virtual-key code.
    Key(u32),
    Button(HookButton),
}

impl HostHeld {
    /// Whether a hook swallows a press or a release, given whether capture is
    /// grabbed, and records what reaches the host.
    pub(crate) fn swallows(&mut self, input: HookInput, pressed: bool, grabbed: bool) -> bool {
        if !pressed && self.take(input) {
            return false;
        }
        if grabbed {
            return true;
        }
        if pressed {
            self.put(input);
        }
        false
    }

    /// Forgets everything, for when the hook missed input, such as after
    /// Windows removed it.
    pub(crate) fn clear(&mut self) {
        *self = Self::default();
    }

    fn put(&mut self, input: HookInput) {
        match input {
            HookInput::Key(vk) => {
                if let Some((word, bit)) = key_bit(vk)
                    && let Some(word) = self.keys.get_mut(word)
                {
                    *word |= bit;
                }
            }
            HookInput::Button(button) => self.buttons |= button.bit(),
        }
    }

    /// Removes an input and answers whether it was held.
    fn take(&mut self, input: HookInput) -> bool {
        match input {
            HookInput::Key(vk) => key_bit(vk)
                .and_then(|(word, bit)| self.keys.get_mut(word).map(|word| (word, bit)))
                .is_some_and(|(word, bit)| {
                    let held = *word & bit != 0;
                    *word &= !bit;
                    held
                }),
            HookInput::Button(button) => {
                let held = self.buttons & button.bit() != 0;
                self.buttons &= !button.bit();
                held
            }
        }
    }
}

/// The word and bit of a virtual-key code, or `None` for a code outside the
/// byte that virtual keys occupy.
fn key_bit(vk: u32) -> Option<(usize, u64)> {
    let vk = u8::try_from(vk).ok()?;
    Some((usize::from(vk / 64), 1 << (vk % 64)))
}

#[cfg(test)]
mod tests;
