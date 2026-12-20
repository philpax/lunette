//! Linux-only: which event devices the evdev source captures.
//!
//! The source takes devices that report typing keys or a relative pointer. It
//! never takes a power button, a lid switch, a tablet, a touch surface, a game
//! controller, or a device a lunette instance created for host injection, so
//! the host keeps handling power and lid events and injected input does not
//! return to capture.

use std::ops::RangeInclusive;

use crate::{
    hid::{
        evdev::{EV_ABS, EV_KEY, EV_REL, EV_SW, REL_X, REL_Y},
        identity::is_lunette_device,
    },
    input_capture::linux::evdev::{capabilities::Capabilities, device::DeviceInfo},
};

/// Whether the source captures a device.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Selection {
    Capture,
    Ignore(Ignored),
}

/// Why the source leaves a device to the host.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Ignored {
    /// A lunette instance created it for host injection.
    Lunette,
    /// It reports switches, such as a laptop lid or tablet mode, which the host
    /// keeps handling.
    Switch,
    Tablet,
    GameController,
    /// It reports neither typing keys nor a relative pointer, as a power
    /// button, a touchpad, a touchscreen, or a media-key device does.
    NotKeyboardOrPointer,
}

impl Ignored {
    pub(crate) const fn as_str(self) -> &'static str {
        match self {
            Self::Lunette => "a lunette injection device",
            Self::Switch => "a switch",
            Self::Tablet => "a tablet",
            Self::GameController => "a game controller",
            Self::NotKeyboardOrPointer => "neither a keyboard nor a relative pointer",
        }
    }
}

/// Decides whether the source captures a device, from what it reported when
/// it opened.
pub(crate) fn classify(info: &DeviceInfo) -> Selection {
    let capabilities = &info.capabilities;
    let ignored = if is_lunette_device(&info.identity) {
        Ignored::Lunette
    } else if capabilities.events.contains(EV_SW) {
        Ignored::Switch
    } else if is_tablet(capabilities) {
        Ignored::Tablet
    } else if is_game_controller(capabilities) {
        Ignored::GameController
    } else if is_keyboard(capabilities) || is_relative_pointer(capabilities) {
        return Selection::Capture;
    } else {
        Ignored::NotKeyboardOrPointer
    };
    Selection::Ignore(ignored)
}

/// The keys that make a device a keyboard: the letters, the space bar, and the
/// keypad digits, so a standalone numeric keypad counts. A power button, a
/// sleep button, or a media-key device reports none of them.
const TYPING_KEYS: [RangeInclusive<u16>; 7] = [
    // `KEY_Q` through `KEY_P`.
    16..=25,
    // `KEY_A` through `KEY_L`.
    30..=38,
    // `KEY_Z` through `KEY_M`.
    44..=50,
    // `KEY_SPACE`.
    57..=57,
    // `KEY_KP7` through `KEY_KP9`.
    71..=73,
    // `KEY_KP4` through `KEY_KP6`.
    75..=77,
    // `KEY_KP1` through `KEY_KP3`, and `KEY_KP0`.
    79..=82,
];

/// `BTN_TOOL_PEN`.
const BTN_TOOL_PEN: u16 = 0x140;
/// `BTN_STYLUS`.
const BTN_STYLUS: u16 = 0x14b;

/// `BTN_JOYSTICK` through the end of the `BTN_GAMEPAD` range, past `BTN_THUMBR`.
const JOYSTICK_BUTTONS: RangeInclusive<u16> = 0x120..=0x13f;
/// `BTN_TRIGGER_HAPPY1` through `BTN_TRIGGER_HAPPY40`.
const TRIGGER_HAPPY_BUTTONS: RangeInclusive<u16> = 0x2c0..=0x2e7;
/// The last code of the kernel's mouse button range, before `BTN_JOYSTICK`.
const LAST_MOUSE_BUTTON: u16 = 0x11f;

fn is_keyboard(capabilities: &Capabilities) -> bool {
    capabilities.events.contains(EV_KEY)
        && TYPING_KEYS
            .iter()
            .any(|keys| capabilities.keys.any_in(keys.clone()))
}

/// A device that reports both relative axes. A touchpad or a touchscreen
/// reports absolute axes instead.
fn is_relative_pointer(capabilities: &Capabilities) -> bool {
    capabilities.events.contains(EV_REL)
        && capabilities.relative.contains(REL_X)
        && capabilities.relative.contains(REL_Y)
}

fn is_tablet(capabilities: &Capabilities) -> bool {
    capabilities.events.contains(EV_ABS)
        && (capabilities.keys.contains(BTN_TOOL_PEN) || capabilities.keys.contains(BTN_STYLUS))
}

/// A mouse with more buttons than the mouse range holds runs on into the
/// joystick range, so a device that also reports the last mouse-range code is
/// a mouse, as udev's `input_id` builtin decides.
fn is_game_controller(capabilities: &Capabilities) -> bool {
    let keys = &capabilities.keys;
    (!keys.contains(LAST_MOUSE_BUTTON) && keys.any_in(JOYSTICK_BUTTONS))
        || keys.any_in(TRIGGER_HAPPY_BUTTONS)
}

#[cfg(test)]
mod tests {
    use pretty_assertions::assert_eq;

    use super::*;
    use crate::{
        hid::{
            evdev::{ABS_X, ABS_Y, REL_HWHEEL, REL_WHEEL, REL_WHEEL_HI_RES},
            identity::{BUS_USB, BUS_VIRTUAL, DeviceIdentity, Product, VENDOR},
        },
        input_capture::linux::evdev::capabilities::{AbsBits, EventBits, KeyBits, RelBits},
    };

    const KEY_ESC: u16 = 1;
    const KEY_A: u16 = 30;
    const KEY_SPACE: u16 = 57;
    const KEY_KP5: u16 = 76;
    const KEY_NUMLOCK: u16 = 69;
    const KEY_VOLUMEUP: u16 = 115;
    const KEY_POWER: u16 = 116;
    const KEY_SLEEP: u16 = 142;
    const BTN_LEFT: u16 = 0x110;
    const BTN_RIGHT: u16 = 0x111;
    const BTN_TRIGGER: u16 = 0x120;
    const BTN_SOUTH: u16 = 0x130;
    const BTN_TOOL_FINGER: u16 = 0x145;
    const BTN_TOUCH: u16 = 0x14a;
    const ABS_PRESSURE: u16 = 0x18;
    const ABS_MT_POSITION_X: u16 = 0x35;

    fn device(
        name: &str,
        events: &[u16],
        keys: &[u16],
        relative: &[u16],
        absolute: &[u16],
    ) -> DeviceInfo {
        DeviceInfo {
            identity: DeviceIdentity {
                name: name.to_owned(),
                phys: "usb-0000:00:14.0-2/input0".to_owned(),
                bustype: BUS_USB,
                vendor: 0x046d,
                product: 0xc52b,
            },
            capabilities: Capabilities {
                events: EventBits::from_codes(events.iter().copied()),
                keys: KeyBits::from_codes(keys.iter().copied()),
                relative: RelBits::from_codes(relative.iter().copied()),
                absolute: AbsBits::from_codes(absolute.iter().copied()),
            },
            held: KeyBits::EMPTY,
        }
    }

    fn full_keyboard() -> Vec<u16> {
        (KEY_ESC..=KEY_SPACE).collect()
    }

    #[test]
    fn a_keyboard_is_captured() {
        let keyboard = device(
            "AT Translated Set 2 keyboard",
            &[EV_KEY],
            &full_keyboard(),
            &[],
            &[],
        );
        assert_eq!(classify(&keyboard), Selection::Capture);
    }

    #[test]
    fn a_device_with_only_a_letter_or_a_keypad_counts_as_a_keyboard() {
        let letter = device("one key", &[EV_KEY], &[KEY_A], &[], &[]);
        let space = device("one key", &[EV_KEY], &[KEY_SPACE], &[], &[]);
        let keypad = device(
            "USB numeric keypad",
            &[EV_KEY],
            &[KEY_NUMLOCK, KEY_KP5],
            &[],
            &[],
        );
        for device in [letter, space, keypad] {
            assert_eq!(classify(&device), Selection::Capture, "{device:?}");
        }
    }

    #[test]
    fn a_mouse_is_captured() {
        let mouse = device(
            "Logitech USB Receiver Mouse",
            &[EV_KEY, EV_REL],
            &[BTN_LEFT, BTN_RIGHT],
            &[REL_X, REL_Y, REL_WHEEL, REL_HWHEEL, REL_WHEEL_HI_RES],
            &[],
        );
        assert_eq!(classify(&mouse), Selection::Capture);
    }

    #[test]
    fn a_keyboard_with_a_pointer_is_captured() {
        let mut keys = full_keyboard();
        keys.extend([BTN_LEFT, BTN_RIGHT]);
        let combo = device(
            "Logitech K400",
            &[EV_KEY, EV_REL],
            &keys,
            &[REL_X, REL_Y],
            &[],
        );
        assert_eq!(classify(&combo), Selection::Capture);
    }

    #[test]
    fn a_mouse_with_a_touch_surface_is_captured() {
        let mouse = device(
            "Magic Mouse",
            &[EV_KEY, EV_REL, EV_ABS],
            &[BTN_LEFT, BTN_RIGHT, BTN_TOOL_FINGER],
            &[REL_X, REL_Y, REL_WHEEL],
            &[ABS_MT_POSITION_X],
        );
        assert_eq!(classify(&mouse), Selection::Capture);
    }

    #[test]
    fn a_power_button_is_left_to_the_host() {
        let power = device("Power Button", &[EV_KEY], &[KEY_POWER], &[], &[]);
        let sleep = device("Sleep Button", &[EV_KEY], &[KEY_SLEEP], &[], &[]);
        for device in [power, sleep] {
            assert_eq!(
                classify(&device),
                Selection::Ignore(Ignored::NotKeyboardOrPointer)
            );
        }
    }

    #[test]
    fn media_keys_alone_are_left_to_the_host() {
        let media = device(
            "Consumer Control",
            &[EV_KEY],
            &[KEY_VOLUMEUP],
            &[REL_HWHEEL],
            &[],
        );
        assert_eq!(
            classify(&media),
            Selection::Ignore(Ignored::NotKeyboardOrPointer)
        );
    }

    #[test]
    fn a_lid_switch_is_left_to_the_host_even_beside_keys() {
        let lid = device("Lid Switch", &[EV_SW], &[], &[], &[]);
        let keyboard_with_switch = device(
            "Extra Buttons",
            &[EV_KEY, EV_SW],
            &full_keyboard(),
            &[],
            &[],
        );
        for device in [lid, keyboard_with_switch] {
            assert_eq!(classify(&device), Selection::Ignore(Ignored::Switch));
        }
    }

    #[test]
    fn a_tablet_is_left_to_the_host() {
        let pen = device(
            "Wacom Intuos Pen",
            &[EV_KEY, EV_ABS, EV_REL],
            &[BTN_TOOL_PEN, BTN_STYLUS, BTN_TOUCH],
            &[REL_WHEEL],
            &[ABS_X, ABS_Y, ABS_PRESSURE],
        );
        assert_eq!(classify(&pen), Selection::Ignore(Ignored::Tablet));
    }

    #[test]
    fn touch_surfaces_are_left_to_the_host() {
        let touchpad = device(
            "SynPS/2 Synaptics TouchPad",
            &[EV_KEY, EV_ABS],
            &[BTN_LEFT, BTN_TOOL_FINGER, BTN_TOUCH],
            &[],
            &[ABS_X, ABS_Y, ABS_MT_POSITION_X],
        );
        let touchscreen = device(
            "ELAN Touchscreen",
            &[EV_KEY, EV_ABS],
            &[BTN_TOUCH],
            &[],
            &[ABS_X, ABS_Y],
        );
        for device in [touchpad, touchscreen] {
            assert_eq!(
                classify(&device),
                Selection::Ignore(Ignored::NotKeyboardOrPointer)
            );
        }
    }

    #[test]
    fn game_controllers_are_left_to_the_host() {
        let gamepad = device(
            "Xbox Wireless Controller",
            &[EV_KEY, EV_ABS],
            &[BTN_SOUTH],
            &[],
            &[ABS_X, ABS_Y],
        );
        let joystick = device(
            "Flight Stick",
            &[EV_KEY, EV_ABS],
            &[BTN_TRIGGER],
            &[],
            &[ABS_X, ABS_Y],
        );
        let dance_mat = device("Dance Pad", &[EV_KEY], &[0x2c0], &[], &[]);
        let mut chatpad_keys = full_keyboard();
        chatpad_keys.push(BTN_SOUTH);
        let gamepad_with_keys = device(
            "Controller with keyboard",
            &[EV_KEY],
            &chatpad_keys,
            &[],
            &[],
        );
        for device in [gamepad, joystick, dance_mat, gamepad_with_keys] {
            assert_eq!(
                classify(&device),
                Selection::Ignore(Ignored::GameController),
                "{device:?}"
            );
        }
    }

    #[test]
    fn a_mouse_whose_buttons_run_into_the_joystick_range_is_captured() {
        let keys: Vec<u16> = (BTN_LEFT..=BTN_TRIGGER + 2).collect();
        let mouse = device("MMO mouse", &[EV_KEY, EV_REL], &keys, &[REL_X, REL_Y], &[]);
        assert_eq!(classify(&mouse), Selection::Capture);
    }

    /// The devices each product's provider creates: the keyboard declares
    /// keys, the absolute mouse absolute axes and buttons, and the relative
    /// mouse relative axes and buttons.
    fn lunette_device(product: Product) -> DeviceInfo {
        let mut info = match product {
            Product::Keyboard => device("", &[EV_KEY], &full_keyboard(), &[], &[]),
            Product::Mouse => device(
                "",
                &[EV_KEY, EV_REL, EV_ABS],
                &[BTN_LEFT, BTN_RIGHT],
                &[REL_WHEEL_HI_RES],
                &[ABS_X, ABS_Y],
            ),
            Product::RelativeMouse => device(
                "",
                &[EV_KEY, EV_REL],
                &[BTN_LEFT, BTN_RIGHT],
                &[REL_X, REL_Y, REL_WHEEL_HI_RES],
                &[],
            ),
        };
        info.identity = DeviceIdentity {
            name: product.name().to_owned(),
            phys: product.phys().to_owned(),
            bustype: BUS_VIRTUAL,
            vendor: VENDOR,
            product: product.id(),
        };
        info
    }

    #[test]
    fn every_lunette_injection_device_is_excluded() {
        for product in Product::ALL {
            assert_eq!(
                classify(&lunette_device(product)),
                Selection::Ignore(Ignored::Lunette),
                "{product:?}"
            );
        }
    }

    #[test]
    fn another_instances_injection_devices_are_excluded() {
        // Another instance creates its devices from the same identity, so its
        // devices differ from this instance's only in their nodes, which
        // classification does not read.
        for product in Product::ALL {
            let theirs = lunette_device(product);
            assert_eq!(theirs, lunette_device(product));
            assert_eq!(classify(&theirs), Selection::Ignore(Ignored::Lunette));
        }
    }

    #[test]
    fn a_virtual_keyboard_sharing_only_part_of_lunettes_identity_is_captured() {
        let mut renamed = lunette_device(Product::Keyboard);
        renamed.identity.name = "keyd virtual keyboard".to_owned();
        let mut unplaced = lunette_device(Product::Keyboard);
        unplaced.identity.phys = String::new();
        for keyboard in [renamed, unplaced] {
            assert_eq!(classify(&keyboard), Selection::Capture, "{keyboard:?}");
        }
    }
}
