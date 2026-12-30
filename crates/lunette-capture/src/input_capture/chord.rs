//! The native capture chord: the keys that, held together, end capture.
//!
//! The chord completes when the last of its keys goes down, whatever else is
//! held or moving, so a stuck key or a moving mouse cannot keep it from ending
//! capture.

use std::collections::BTreeSet;

use crate::input_capture::event::{Held, HeldInputs, KeyCode};

/// A set of keys held together, on either side of a modifier.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Chord(BTreeSet<KeyCode>);

impl Chord {
    /// The chord of `keys`, or `None` without a key, which nothing could press.
    /// A modifier's two sides name one key of the chord.
    #[must_use]
    pub fn new(keys: impl IntoIterator<Item = KeyCode>) -> Option<Self> {
        let keys: BTreeSet<KeyCode> = keys.into_iter().map(|key| key.sides()[0]).collect();
        (!keys.is_empty()).then_some(Self(keys))
    }

    /// The chord's keys, a modifier as its left side.
    pub fn keys(&self) -> impl ExactSizeIterator<Item = KeyCode> + '_ {
        self.0.iter().copied()
    }

    /// Whether a press of `pressed` completes the chord, given what the two
    /// streams show held.
    pub(crate) fn completed_by(&self, pressed: KeyCode, held: [&HeldInputs; 2]) -> bool {
        let down = |key: KeyCode| {
            key.sides().into_iter().any(|side| {
                side == pressed || held.iter().any(|held| held.contains(Held::Key(side)))
            })
        };
        self.0.contains(&pressed.sides()[0]) && self.0.iter().copied().all(down)
    }
}

/// Super+Shift+Escape.
impl Default for Chord {
    fn default() -> Self {
        Self(BTreeSet::from([
            KeyCode::ESCAPE,
            KeyCode::LEFT_SHIFT,
            KeyCode::LEFT_META,
        ]))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::input_capture::event::{CapturedEvent, KeyAction};

    const A: KeyCode = KeyCode::new(30);

    fn held(keys: &[KeyCode]) -> HeldInputs {
        let mut held = HeldInputs::default();
        for key in keys {
            held.apply(&CapturedEvent::Key {
                key: *key,
                action: KeyAction::Press,
            });
        }
        held
    }

    fn completes(pressed: KeyCode, down: &[KeyCode]) -> bool {
        Chord::default().completed_by(pressed, [&held(down), &HeldInputs::default()])
    }

    #[test]
    fn the_last_key_completes_the_chord_in_any_order_and_on_either_side() {
        use KeyCode as K;
        assert!(completes(K::ESCAPE, &[K::LEFT_META, K::LEFT_SHIFT]));
        assert!(completes(K::RIGHT_META, &[K::ESCAPE, K::RIGHT_SHIFT]));
        assert!(completes(K::LEFT_SHIFT, &[K::LEFT_META, K::ESCAPE]));
    }

    #[test]
    fn other_held_keys_and_a_stuck_chord_key_do_not_keep_it_from_completing() {
        use KeyCode as K;
        assert!(completes(K::ESCAPE, &[A, K::LEFT_META, K::LEFT_SHIFT]));
        assert!(completes(
            K::ESCAPE,
            &[K::ESCAPE, K::LEFT_META, K::LEFT_SHIFT]
        ));
    }

    #[test]
    fn a_missing_key_or_a_key_outside_the_chord_does_not_complete_it() {
        use KeyCode as K;
        assert!(!completes(K::ESCAPE, &[K::LEFT_META]));
        assert!(!completes(A, &[K::ESCAPE, K::LEFT_META, K::LEFT_SHIFT]));
    }

    #[test]
    fn keys_spread_over_both_streams_complete_it() {
        let observed = held(&[KeyCode::LEFT_META]);
        let captured = held(&[KeyCode::LEFT_SHIFT]);
        assert!(Chord::default().completed_by(KeyCode::ESCAPE, [&observed, &captured]));
    }

    #[test]
    fn a_chord_has_a_key_and_one_entry_for_both_sides_of_a_modifier() {
        assert_eq!(Chord::new([]), None);
        let shift = Chord::new([KeyCode::LEFT_SHIFT, KeyCode::RIGHT_SHIFT]);
        assert_eq!(shift.map(|chord| chord.keys().len()), Some(1));
    }
}
