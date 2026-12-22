//! Where a host sink's input goes.
//!
//! A host sink reaches the user's desktop through `lunette-capture`'s `HidProvider`, not a
//! hosted client. Every host sink shares one cursor and one keyboard focus, because the host
//! desktop has one of each.

use std::fmt;

use lunette_capture::{
    hid::{
        KeyModifiers, PanelPoint, PointerButton as HostButton, RelativeMotion, RelativeSupport,
        VirtualKey, WheelDelta, XkbKeymap, identity::InjectionGrab,
    },
    monitor::MonitorKey,
};
use lunette_compositor::protocol::{KeyModifier, Keycode, ModifierState, PointerButton};
#[cfg(target_os = "linux")]
use {
    lunette_capture::{
        hid::{DesktopLayout, HostInput, MonitorMapping, ProviderError, ProviderKind},
        monitor::Roster,
    },
    std::{
        cell::RefCell,
        collections::{BTreeSet, VecDeque},
    },
    tracing::{debug, warn},
};

/// The host desktop, as a sink reaches it.
///
/// Every method takes `&self`, the reference a Lua callback holds.
pub trait HostSinks: fmt::Debug {
    /// Places the host cursor at a hit on a mirrored monitor.
    ///
    /// `hit` is normalised over the monitor's surface. Reports whether the
    /// monitor is part of the current host desktop layout.
    fn pointer(&self, monitor: &MonitorKey, hit: PanelPoint) -> bool;

    /// Presses or releases a host pointer button.
    ///
    /// Not per-monitor, because the host has one cursor.
    fn button(&self, button: HostButton, pressed: bool);

    /// Scrolls the host's wheel.
    fn wheel(&self, delta: WheelDelta);

    /// Presses or releases a key on the host's keyboard.
    ///
    /// A pressed key stays down until its release, and releasing a key that is
    /// not held does nothing.
    ///
    /// Reports whether the key is one the provider declared, because the kernel
    /// silently drops a key a uinput device did not declare. The key reaches
    /// whatever the host compositor focuses.
    fn key(&self, key: VirtualKey, pressed: bool) -> bool;

    /// Brings the host's held modifiers to a set.
    fn modifiers(&self, modifiers: KeyModifiers) -> bool;

    /// Tells the host which layout its keycodes should be read under.
    ///
    /// `zwp_virtual_keyboard_v1` disconnects a provider that sends a key before
    /// a keymap, so this must precede the first keystroke. Reports whether the
    /// host now has this layout.
    fn set_keymap(&self, keymap: &XkbKeymap) -> bool;

    /// Sends what accumulated this frame. Called once, at frame end.
    ///
    /// `HidProvider` sends one motion per frame however many moves accumulated.
    fn commit(&self);

    /// Moves the host cursor by raw relative motion, which relative mouse
    /// mode sends. Reports whether relative motion reaches the host.
    fn relative(&self, delta: RelativeMotion) -> bool;

    /// Whether relative motion reaches the host.
    fn relative_support(&self) -> RelativeSupport;

    /// Releases every key and button that host injection holds, so the host
    /// desktop keeps no stuck key when host input capture ends.
    fn release_held(&self);

    /// Whether another process grabs a device host injection goes through,
    /// checked now. Asked when host input capture starts.
    fn injection_grab(&self) -> InjectionGrab;
}

/// The host desktop of the machine lunette is running on.
///
/// The mappings are rebuilt from the roster, because an incremental update is
/// easier to get wrong when a monitor move changes the bounding box.
#[cfg(target_os = "linux")]
pub struct HostPointer {
    input: RefCell<HostInput>,
    /// One mapping per mappable monitor, in the roster's own order.
    monitors: RefCell<Vec<(MonitorKey, MonitorMapping)>>,
    /// The keys and buttons host injection pressed and has not released.
    held: RefCell<Held>,
}

/// What host injection holds down.
#[cfg(target_os = "linux")]
#[derive(Debug, Default)]
struct Held {
    keys: BTreeSet<VirtualKey>,
    buttons: BTreeSet<HostButton>,
    /// Buttons waiting to be released, one per frame, because the provider
    /// sends one button change per frame.
    releasing: VecDeque<HostButton>,
}

#[cfg(target_os = "linux")]
impl HostPointer {
    #[must_use]
    pub fn new(input: HostInput) -> Self {
        Self {
            input: RefCell::new(input),
            monitors: RefCell::new(Vec::new()),
            held: RefCell::default(),
        }
    }

    /// Rebuilds the desktop layout from the attached monitors.
    ///
    /// Called on every output change. A monitor with a zero logical dimension
    /// is left out.
    pub fn attach(&self, roster: &Roster) {
        let mut monitors = Vec::with_capacity(roster.monitors().len());
        for monitor in roster.monitors() {
            match MonitorMapping::new(monitor.geometry()) {
                Ok(mapping) => monitors.push((monitor.key().clone(), mapping)),
                Err(error) => warn!(
                    monitor = %monitor.key(),
                    %error,
                    "a monitor was left out of the host desktop layout",
                ),
            }
        }

        match DesktopLayout::new(monitors.iter().map(|(_, mapping)| *mapping)) {
            Ok(layout) => {
                debug!(%layout, "the host desktop layout changed");
                self.input.borrow_mut().set_desktop(&layout);
            }
            // Not a fault: lunette may not see the host's screens. The provider
            // keeps its previous extent.
            Err(error) => debug!(%error, "no host desktop layout could be built"),
        }

        *self.monitors.borrow_mut() = monitors;
    }
}

#[cfg(target_os = "linux")]
impl fmt::Debug for HostPointer {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("HostPointer")
            .field("monitors", &self.monitors.borrow().len())
            .finish_non_exhaustive()
    }
}

#[cfg(target_os = "linux")]
impl HostSinks for HostPointer {
    fn pointer(&self, monitor: &MonitorKey, hit: PanelPoint) -> bool {
        let Some(position) = self
            .monitors
            .borrow()
            .iter()
            .find_map(|(key, mapping)| (key == monitor).then(|| mapping.map(hit)))
        else {
            return false;
        };

        self.input.borrow_mut().provider().mouse_move(position);
        true
    }

    fn button(&self, button: HostButton, pressed: bool) {
        let mut held = self.held.borrow_mut();
        if pressed {
            held.buttons.insert(button);
        } else {
            held.buttons.remove(&button);
        }
        self.input
            .borrow_mut()
            .provider()
            .send_button(button, pressed);
    }

    fn wheel(&self, delta: WheelDelta) {
        self.input.borrow_mut().provider().wheel(delta);
    }

    fn key(&self, key: VirtualKey, pressed: bool) -> bool {
        let mut held = self.held.borrow_mut();
        if pressed {
            held.keys.insert(key);
        } else if !held.keys.remove(&key) {
            // Ending capture already released it.
            return true;
        }
        let modifiers = held_modifiers(&held.keys);
        let mut input = self.input.borrow_mut();
        let sent = report("a key could not be sent to the host desktop", || {
            // `zwp_virtual_keyboard_v1` leaves the modifier state to its
            // client, so a modifier key goes as the state it brings about,
            // which the provider sends with the key.
            if input.kind() == ProviderKind::WlVirtual && modifier_of(key).is_some() {
                input.set_modifiers(modifiers)
            } else {
                input.send_key(key, pressed)
            }
        });
        if pressed && !sent {
            held.keys.remove(&key);
        }
        sent
    }

    fn modifiers(&self, modifiers: KeyModifiers) -> bool {
        report("the host's modifiers could not be set", || {
            self.input.borrow_mut().set_modifiers(modifiers)
        })
    }

    fn set_keymap(&self, keymap: &XkbKeymap) -> bool {
        report("the host's layout could not be set", || {
            self.input.borrow_mut().set_keymap(keymap)
        })
    }

    fn commit(&self) {
        let mut input = self.input.borrow_mut();
        if let Some(button) = self.held.borrow_mut().releasing.pop_front() {
            input.provider().send_button(button, false);
        }
        input.commit();
    }

    fn relative(&self, delta: RelativeMotion) -> bool {
        let mut input = self.input.borrow_mut();
        if input.relative_support() != RelativeSupport::Available {
            return false;
        }
        input.provider().move_by(delta);
        true
    }

    fn relative_support(&self) -> RelativeSupport {
        self.input.borrow().relative_support()
    }

    fn release_held(&self) {
        let keys = {
            let mut held = self.held.borrow_mut();
            let buttons = std::mem::take(&mut held.buttons);
            held.releasing.extend(buttons);
            held.keys.clone()
        };
        for key in keys {
            self.key(key, false);
        }
    }

    fn injection_grab(&self) -> InjectionGrab {
        self.input.borrow_mut().injection_grab()
    }
}

/// The modifier a key holds, or `None` for any other key. A lock toggles rather
/// than holds, so it counts as an ordinary key.
#[cfg(target_os = "linux")]
const fn modifier_of(key: VirtualKey) -> Option<KeyModifiers> {
    match key {
        VirtualKey::LeftShift | VirtualKey::RightShift => Some(KeyModifiers::SHIFT),
        VirtualKey::LeftCtrl | VirtualKey::RightCtrl => Some(KeyModifiers::CTRL),
        VirtualKey::LeftAlt => Some(KeyModifiers::ALT),
        VirtualKey::RightAlt => Some(KeyModifiers::ALT_GR),
        VirtualKey::LeftMeta | VirtualKey::RightMeta => Some(KeyModifiers::SUPER),
        _ => None,
    }
}

/// The modifiers that a set of held keys brings about.
#[cfg(target_os = "linux")]
fn held_modifiers(keys: &BTreeSet<VirtualKey>) -> KeyModifiers {
    keys.iter()
        .filter_map(|key| modifier_of(*key))
        .fold(KeyModifiers::NONE, KeyModifiers::union)
}

/// Runs a provider call, reporting a failure without propagating it.
///
/// Driving the host desktop is best-effort, so a Lua caller gets a boolean and
/// the reason goes to the log.
#[cfg(target_os = "linux")]
fn report(context: &str, call: impl FnOnce() -> Result<(), ProviderError>) -> bool {
    match call() {
        Ok(()) => true,
        Err(error) => {
            warn!(%error, "{context}");
            false
        }
    }
}

/// A host desktop lunette does not drive.
///
/// Installed when host input is switched off. Every call reports a refusal
/// rather than silently succeeding.
#[derive(Clone, Copy, Debug, Default)]
pub struct NoHostSinks;

impl HostSinks for NoHostSinks {
    fn pointer(&self, _monitor: &MonitorKey, _hit: PanelPoint) -> bool {
        false
    }

    fn button(&self, _button: HostButton, _pressed: bool) {}

    fn wheel(&self, _delta: WheelDelta) {}

    fn key(&self, _key: VirtualKey, _pressed: bool) -> bool {
        false
    }

    fn modifiers(&self, _modifiers: KeyModifiers) -> bool {
        false
    }

    fn set_keymap(&self, _keymap: &XkbKeymap) -> bool {
        false
    }

    fn commit(&self) {}

    fn relative(&self, _delta: RelativeMotion) -> bool {
        false
    }

    fn relative_support(&self) -> RelativeSupport {
        RelativeSupport::Unavailable("host input is switched off".to_owned())
    }

    fn release_held(&self) {}

    fn injection_grab(&self) -> InjectionGrab {
        InjectionGrab::Free
    }
}

/// The host's name for a button the Lua surface named.
///
/// The enumerations carry the same buttons.
#[must_use]
pub const fn host_button(button: PointerButton) -> HostButton {
    match button {
        PointerButton::Left => HostButton::Left,
        PointerButton::Right => HostButton::Right,
        PointerButton::Middle => HostButton::Middle,
        // A host desktop reads `BTN_SIDE` and `BTN_EXTRA` as back and forward.
        PointerButton::Back => HostButton::Side,
        PointerButton::Forward => HostButton::Extra,
    }
}

/// The host's name for a key the compositor's numbering named.
///
/// Both are evdev codes, so this only rejects a code the provider did not
/// declare, which the kernel would drop silently.
#[must_use]
pub fn host_key(key: Keycode) -> Option<VirtualKey> {
    VirtualKey::from_evdev(u16::try_from(key.evdev()).ok()?)
}

/// The host's modifier mask for the closed set the compositor carries.
///
/// A set containing `Mod3` maps to `None`, because neither host path has a bit
/// for it. The whole set is refused, because sending the rest would leave the
/// host holding a set the caller did not ask for.
#[must_use]
pub fn host_modifiers(modifiers: &ModifierState) -> Option<KeyModifiers> {
    modifiers.iter().try_fold(
        KeyModifiers::NONE,
        |held, modifier| -> Option<KeyModifiers> {
            Some(held.union(match modifier {
                KeyModifier::Shift => KeyModifiers::SHIFT,
                KeyModifier::CapsLock => KeyModifiers::CAPS_LOCK,
                KeyModifier::Control => KeyModifiers::CTRL,
                KeyModifier::Alt => KeyModifiers::ALT,
                KeyModifier::NumLock => KeyModifiers::NUM_LOCK,
                KeyModifier::Logo => KeyModifiers::SUPER,
                KeyModifier::Mod5 => KeyModifiers::ALT_GR,
                KeyModifier::Mod3 => return None,
            }))
        },
    )
}

#[cfg(all(test, target_os = "linux"))]
mod tests {
    use pretty_assertions::assert_eq;

    use super::*;

    #[test]
    fn either_key_of_a_pair_holds_its_modifier_until_both_are_up() {
        let mut keys = BTreeSet::from([VirtualKey::LeftCtrl, VirtualKey::RightCtrl, VirtualKey::C]);
        assert_eq!(held_modifiers(&keys), KeyModifiers::CTRL);

        keys.remove(&VirtualKey::LeftCtrl);
        assert_eq!(held_modifiers(&keys), KeyModifiers::CTRL);

        keys.remove(&VirtualKey::RightCtrl);
        assert_eq!(held_modifiers(&keys), KeyModifiers::NONE);
    }

    #[test]
    fn right_alt_is_the_third_level_and_a_lock_holds_nothing() {
        let keys = BTreeSet::from([VirtualKey::RightAlt, VirtualKey::CapsLock]);

        assert_eq!(held_modifiers(&keys), KeyModifiers::ALT_GR);
    }
}
