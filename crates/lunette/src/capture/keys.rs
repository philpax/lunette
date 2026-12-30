//! LÖVR's names for the keys capture reports in evdev codes.
//!
//! The desktop window reports keys under LÖVR's `KeyCode` names, which name
//! physical positions, so captured keys use the same names and the frame
//! dispatch translates both sources the same way.

use std::borrow::Cow;

use lunette_capture::{hid::VirtualKey, input_capture::KeyCode};

/// LÖVR's name for a key, or `None` for a key LÖVR does not name, which the
/// desktop window does not report either.
pub(crate) fn lovr_name(key: KeyCode) -> Option<&'static str> {
    NAMES
        .iter()
        .find(|(code, _)| *code == key.get())
        .map(|(_, name)| *name)
}

/// The name a captured key has in LÖVR's callbacks: LÖVR's own, or the evdev
/// code of a key LÖVR does not name, such as Print Screen or the extra key of
/// an ISO keyboard, as `evdev:99`. The frame dispatch reads the code back.
///
/// `None` keeps a power key from Lua, because the focus can be on a mirror,
/// which would hand the key to the host's power handling.
pub(crate) fn captured_name(key: KeyCode) -> Option<Cow<'static, str>> {
    if let Some(name) = lovr_name(key) {
        return Some(Cow::Borrowed(name));
    }
    let power = VirtualKey::from_evdev(key.get()).is_some_and(|key| POWER_KEYS.contains(&key));
    (!power).then(|| Cow::Owned(format!("evdev:{}", key.get())))
}

const POWER_KEYS: [VirtualKey; 4] = [
    VirtualKey::Power,
    VirtualKey::Sleep,
    VirtualKey::Suspend,
    VirtualKey::WakeUp,
];

/// The evdev key a LÖVR name stands for.
pub(crate) fn from_lovr_name(name: &str) -> Option<KeyCode> {
    NAMES
        .iter()
        .find(|(_, candidate)| *candidate == name)
        .map(|(code, _)| KeyCode::new(*code))
}

/// The scan code the desktop window would report for a key: GLFW reports the
/// XKB keycode on Linux, which is the evdev code plus eight.
#[cfg(not(windows))]
pub(crate) fn scancode(key: KeyCode) -> u32 {
    u32::from(key.get()) + 8
}

/// The scan code the desktop window would report for a key: GLFW reports the
/// Set 1 scan code with 0x100 for an extended key.
#[cfg(windows)]
pub(crate) fn scancode(key: KeyCode) -> u32 {
    use lunette_capture::windows::ScanCode;
    use lunette_protocol::Keycode;

    ScanCode::from_evdev(Keycode::from_evdev(u32::from(key.get())))
        .map_or(0, ScanCode::glfw_scancode)
}

/// Every key LÖVR names, by evdev code, in LÖVR's own order.
const NAMES: &[(u16, &str)] = &[
    (30, "a"),
    (48, "b"),
    (46, "c"),
    (32, "d"),
    (18, "e"),
    (33, "f"),
    (34, "g"),
    (35, "h"),
    (23, "i"),
    (36, "j"),
    (37, "k"),
    (38, "l"),
    (50, "m"),
    (49, "n"),
    (24, "o"),
    (25, "p"),
    (16, "q"),
    (19, "r"),
    (31, "s"),
    (20, "t"),
    (22, "u"),
    (47, "v"),
    (17, "w"),
    (45, "x"),
    (21, "y"),
    (44, "z"),
    (11, "0"),
    (2, "1"),
    (3, "2"),
    (4, "3"),
    (5, "4"),
    (6, "5"),
    (7, "6"),
    (8, "7"),
    (9, "8"),
    (10, "9"),
    (57, "space"),
    (28, "return"),
    (15, "tab"),
    (1, "escape"),
    (14, "backspace"),
    (103, "up"),
    (108, "down"),
    (105, "left"),
    (106, "right"),
    (102, "home"),
    (107, "end"),
    (104, "pageup"),
    (109, "pagedown"),
    (110, "insert"),
    (111, "delete"),
    (59, "f1"),
    (60, "f2"),
    (61, "f3"),
    (62, "f4"),
    (63, "f5"),
    (64, "f6"),
    (65, "f7"),
    (66, "f8"),
    (67, "f9"),
    (68, "f10"),
    (87, "f11"),
    (88, "f12"),
    (41, "`"),
    (12, "-"),
    (13, "="),
    (26, "["),
    (27, "]"),
    (43, "\\"),
    (39, ";"),
    (40, "'"),
    (51, ","),
    (52, "."),
    (53, "/"),
    (82, "kp0"),
    (79, "kp1"),
    (80, "kp2"),
    (81, "kp3"),
    (75, "kp4"),
    (76, "kp5"),
    (77, "kp6"),
    (71, "kp7"),
    (72, "kp8"),
    (73, "kp9"),
    (83, "kp."),
    (98, "kp/"),
    (55, "kp*"),
    (74, "kp-"),
    (78, "kp+"),
    (96, "kpenter"),
    (117, "kp="),
    (29, "lctrl"),
    (42, "lshift"),
    (56, "lalt"),
    (125, "lgui"),
    (97, "rctrl"),
    (54, "rshift"),
    (100, "ralt"),
    (126, "rgui"),
    (58, "capslock"),
    (70, "scrolllock"),
    (69, "numlock"),
];

#[cfg(test)]
mod tests {
    use std::collections::HashSet;

    use lunette_capture::input_capture::Chord;

    use super::*;

    #[test]
    fn every_name_and_code_appears_once() {
        let codes: HashSet<u16> = NAMES.iter().map(|(code, _)| *code).collect();
        let names: HashSet<&str> = NAMES.iter().map(|(_, name)| *name).collect();
        assert_eq!(codes.len(), NAMES.len());
        assert_eq!(names.len(), NAMES.len());
    }

    #[test]
    fn names_and_codes_round_trip() {
        for (code, name) in NAMES {
            assert_eq!(lovr_name(KeyCode::new(*code)), Some(*name));
            assert_eq!(from_lovr_name(name), Some(KeyCode::new(*code)));
        }
    }

    #[test]
    fn every_key_of_the_shipped_chord_has_a_name() {
        let names: Vec<_> = Chord::default().keys().map(lovr_name).collect();
        assert_eq!(names, [Some("escape"), Some("lshift"), Some("lgui")]);
    }

    #[test]
    fn a_key_lovr_does_not_name_has_no_name() {
        // KEY_102ND, the extra key of an ISO keyboard.
        assert_eq!(lovr_name(KeyCode::new(86)), None);
        assert_eq!(from_lovr_name("menu"), None);
    }
}
