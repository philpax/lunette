//! Windows Set 1 scan codes and the evdev key codes they correspond to.
//!
//! Windows injection sends a key as a scan code, and the Windows capture source
//! reads one from its low-level keyboard hook, so both directions read this one
//! table. The codes are the keyboard's make codes, which `SendInput` accepts
//! and the hook reports. The table compiles on every platform so that its
//! round trips are tested wherever the tests run.

/// A Set 1 make code, with the `E0` prefix that marks an extended key.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub(crate) struct Set1 {
    pub(crate) code: u16,
    pub(crate) extended: bool,
}

/// The scan code of an evdev key code, or `None` for a key the table lacks.
pub(crate) fn from_evdev(evdev: u32) -> Option<Set1> {
    if is_shared(evdev) {
        let code = u16::try_from(evdev).ok()?;
        return Some(Set1 {
            code,
            extended: false,
        });
    }
    EXTENDED
        .iter()
        .find(|(key, _)| u32::from(*key) == evdev)
        .map(|&(_, code)| Set1 {
            code,
            extended: true,
        })
}

/// The evdev key code of a scan code, or `None` for a scan code the table lacks.
pub(crate) fn to_evdev(scan: Set1) -> Option<u16> {
    if scan.extended {
        EXTENDED
            .iter()
            .find(|(_, code)| *code == scan.code)
            .map(|&(key, _)| key)
    } else {
        is_shared(u32::from(scan.code)).then_some(scan.code)
    }
}

/// Whether a code names the same key in both numberings: the original PC
/// keyboard block uses the same positions in both.
const fn is_shared(code: u32) -> bool {
    matches!(code, 1..=83 | 86..=88)
}

/// The extended keys, as the evdev code and the Set 1 code after the `E0` prefix.
const EXTENDED: [(u16, u16); 17] = [
    (96, 0x1c),  // Keypad Enter.
    (97, 0x1d),  // Right Control.
    (98, 0x35),  // Keypad Divide.
    (100, 0x38), // Right Alt.
    (102, 0x47), // Home.
    (103, 0x48), // Up.
    (104, 0x49), // Page Up.
    (105, 0x4b), // Left.
    (106, 0x4d), // Right.
    (107, 0x4f), // End.
    (108, 0x50), // Down.
    (109, 0x51), // Page Down.
    (110, 0x52), // Insert.
    (111, 0x53), // Delete.
    (125, 0x5b), // Left Windows.
    (126, 0x5c), // Right Windows.
    (127, 0x5d), // Menu.
];

#[cfg(test)]
mod tests {
    use pretty_assertions::assert_eq;

    use super::*;

    /// Every scan code a hook can report, with and without the prefix.
    fn every_scan_code() -> impl Iterator<Item = Set1> {
        (0..=u16::from(u8::MAX))
            .flat_map(|code| [false, true].map(|extended| Set1 { code, extended }))
    }

    #[test]
    fn every_mapped_key_round_trips_through_its_scan_code() {
        let mut mapped = 0;
        for evdev in 0..=0x2ff {
            if let Some(scan) = from_evdev(evdev) {
                mapped += 1;
                assert_eq!(to_evdev(scan).map(u32::from), Some(evdev), "{scan:?}");
            }
        }
        assert_eq!(mapped, 86 + EXTENDED.len());
    }

    #[test]
    fn every_mapped_scan_code_round_trips_through_its_key() {
        for scan in every_scan_code() {
            if let Some(evdev) = to_evdev(scan) {
                assert_eq!(from_evdev(u32::from(evdev)), Some(scan), "{evdev}");
            }
        }
    }

    #[test]
    fn the_prefix_tells_a_key_from_its_keypad_or_right_hand_twin() {
        let plain = |code| Set1 {
            code,
            extended: false,
        };
        let extended = |code| Set1 {
            code,
            extended: true,
        };
        assert_eq!(to_evdev(plain(0x1c)), Some(28));
        assert_eq!(to_evdev(extended(0x1c)), Some(96));
        assert_eq!(to_evdev(plain(0x1d)), Some(29));
        assert_eq!(to_evdev(extended(0x1d)), Some(97));
        assert_eq!(to_evdev(plain(0x48)), Some(72));
        assert_eq!(to_evdev(extended(0x48)), Some(103));
    }

    #[test]
    fn codes_outside_the_table_have_no_counterpart() {
        assert_eq!(
            to_evdev(Set1 {
                code: 0,
                extended: false
            }),
            None
        );
        assert_eq!(
            to_evdev(Set1 {
                code: 84,
                extended: false
            }),
            None
        );
        // The prefixed left shift is a fake shift, not a key.
        assert_eq!(
            to_evdev(Set1 {
                code: 0x2a,
                extended: true
            }),
            None
        );
        assert_eq!(from_evdev(0), None);
        assert_eq!(from_evdev(119), None);
    }
}
