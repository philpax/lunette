//! Recognises the capture toggle: a lone tap of one key.
//!
//! A tap counts only when the key is pressed and released with no other key
//! press, button press, or pointer motion between, with nothing else held when
//! it goes down, and within the tap duration. A user who holds the same key as a
//! modifier during a drag or a chord therefore never toggles capture.

use std::time::Instant;

use crate::input_capture::{
    event::{CapturedEvent, HeldInputs, KeyAction},
    state::Toggle,
};

#[derive(Clone, Debug)]
pub(crate) struct TapRecogniser {
    toggle: Toggle,
    /// When the toggle key went down alone, while that press can still become a tap.
    candidate: Option<Instant>,
}

impl TapRecogniser {
    pub(crate) const fn new(toggle: Toggle) -> Self {
        Self {
            toggle,
            candidate: None,
        }
    }

    /// Observes one event, given the inputs held before it. Answers true when
    /// the event completes a tap.
    pub(crate) fn observe(
        &mut self,
        event: &CapturedEvent,
        held_before: &HeldInputs,
        now: Instant,
    ) -> bool {
        match *event {
            CapturedEvent::Key { key, action } if key == self.toggle.key => match action {
                KeyAction::Press => {
                    self.candidate = (!held_before.any_besides(key)).then_some(now);
                    false
                }
                KeyAction::Repeat => false,
                KeyAction::Release => self.candidate.take().is_some_and(|pressed| {
                    now.saturating_duration_since(pressed) <= self.toggle.tap
                }),
            },
            CapturedEvent::Key {
                action: KeyAction::Press,
                ..
            }
            | CapturedEvent::Button { pressed: true, .. } => {
                self.candidate = None;
                false
            }
            CapturedEvent::Motion { dx, dy } if dx != 0.0 || dy != 0.0 => {
                self.candidate = None;
                false
            }
            // Releases of other keys and buttons, repeats, and wheel turns leave a candidate standing.
            CapturedEvent::Key { .. }
            | CapturedEvent::Button { .. }
            | CapturedEvent::Motion { .. }
            | CapturedEvent::Wheel { .. } => false,
        }
    }

    /// Forgets a press in progress, when the stream it came from stops.
    pub(crate) fn reset(&mut self) {
        self.candidate = None;
    }
}

#[cfg(test)]
mod tests {
    use std::time::Duration;

    use super::*;
    use crate::input_capture::event::{ButtonCode, KeyCode};

    const TOGGLE: Toggle = Toggle::new(KeyCode::RIGHT_CTRL);

    fn key(key: KeyCode, action: KeyAction) -> CapturedEvent {
        CapturedEvent::Key { key, action }
    }

    /// Runs a sequence of events at the given offsets and answers which completed a tap.
    fn run(events: &[(u64, CapturedEvent)]) -> Vec<bool> {
        let start = Instant::now();
        let mut held = HeldInputs::default();
        let mut tap = TapRecogniser::new(TOGGLE);
        events
            .iter()
            .map(|(millis, event)| {
                let tapped = tap.observe(event, &held, start + Duration::from_millis(*millis));
                held.apply(event);
                tapped
            })
            .collect()
    }

    #[test]
    fn a_lone_quick_press_and_release_is_a_tap() {
        assert_eq!(
            run(&[
                (0, key(KeyCode::RIGHT_CTRL, KeyAction::Press)),
                (100, key(KeyCode::RIGHT_CTRL, KeyAction::Release)),
            ]),
            [false, true]
        );
    }

    #[test]
    fn a_press_held_past_the_tap_duration_is_not_a_tap() {
        assert_eq!(
            run(&[
                (0, key(KeyCode::RIGHT_CTRL, KeyAction::Press)),
                (300, key(KeyCode::RIGHT_CTRL, KeyAction::Repeat)),
                (501, key(KeyCode::RIGHT_CTRL, KeyAction::Release)),
            ]),
            [false, false, false]
        );
    }

    #[test]
    fn a_press_released_exactly_at_the_tap_duration_is_a_tap() {
        assert_eq!(
            run(&[
                (0, key(KeyCode::RIGHT_CTRL, KeyAction::Press)),
                (500, key(KeyCode::RIGHT_CTRL, KeyAction::Release)),
            ]),
            [false, true]
        );
    }

    #[test]
    fn a_chord_with_the_toggle_key_as_modifier_is_not_a_tap() {
        let c = KeyCode::new(46);
        assert_eq!(
            run(&[
                (0, key(KeyCode::RIGHT_CTRL, KeyAction::Press)),
                (20, key(c, KeyAction::Press)),
                (40, key(c, KeyAction::Release)),
                (60, key(KeyCode::RIGHT_CTRL, KeyAction::Release)),
            ]),
            [false, false, false, false]
        );
    }

    #[test]
    fn a_toggle_press_while_another_key_is_held_is_not_a_tap() {
        assert_eq!(
            run(&[
                (0, key(KeyCode::LEFT_SHIFT, KeyAction::Press)),
                (10, key(KeyCode::RIGHT_CTRL, KeyAction::Press)),
                (20, key(KeyCode::LEFT_SHIFT, KeyAction::Release)),
                (30, key(KeyCode::RIGHT_CTRL, KeyAction::Release)),
            ]),
            [false, false, false, false]
        );
    }

    #[test]
    fn a_toggle_press_while_a_button_is_held_is_not_a_tap() {
        let left = CapturedEvent::Button {
            button: ButtonCode::LEFT,
            pressed: true,
        };
        assert_eq!(
            run(&[
                (0, left),
                (10, key(KeyCode::RIGHT_CTRL, KeyAction::Press)),
                (30, key(KeyCode::RIGHT_CTRL, KeyAction::Release)),
            ]),
            [false, false, false]
        );
    }

    #[test]
    fn pointer_motion_during_the_press_cancels_the_tap() {
        assert_eq!(
            run(&[
                (0, key(KeyCode::RIGHT_CTRL, KeyAction::Press)),
                (10, CapturedEvent::Motion { dx: 1.0, dy: 0.0 }),
                (20, key(KeyCode::RIGHT_CTRL, KeyAction::Release)),
            ]),
            [false, false, false]
        );
    }

    #[test]
    fn a_button_press_during_the_press_cancels_the_tap() {
        assert_eq!(
            run(&[
                (0, key(KeyCode::RIGHT_CTRL, KeyAction::Press)),
                (
                    10,
                    CapturedEvent::Button {
                        button: ButtonCode::RIGHT,
                        pressed: true,
                    }
                ),
                (
                    15,
                    CapturedEvent::Button {
                        button: ButtonCode::RIGHT,
                        pressed: false,
                    }
                ),
                (20, key(KeyCode::RIGHT_CTRL, KeyAction::Release)),
            ]),
            [false, false, false, false]
        );
    }

    #[test]
    fn a_release_without_a_press_is_not_a_tap() {
        assert_eq!(
            run(&[(0, key(KeyCode::RIGHT_CTRL, KeyAction::Release))]),
            [false]
        );
    }

    #[test]
    fn a_tap_after_an_interrupted_one_still_counts() {
        assert_eq!(
            run(&[
                (0, key(KeyCode::RIGHT_CTRL, KeyAction::Press)),
                (10, CapturedEvent::Motion { dx: 0.0, dy: 2.0 }),
                (20, key(KeyCode::RIGHT_CTRL, KeyAction::Release)),
                (200, key(KeyCode::RIGHT_CTRL, KeyAction::Press)),
                (260, key(KeyCode::RIGHT_CTRL, KeyAction::Release)),
            ]),
            [false, false, false, false, true]
        );
    }
}
