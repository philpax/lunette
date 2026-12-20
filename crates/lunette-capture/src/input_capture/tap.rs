//! Recognises the capture toggle: a lone tap of one key.
//!
//! A tap counts only when the key is pressed and released with no other key
//! press, button press, pointer motion, or wheel turn between, with nothing
//! else held when it goes down, and within the tap duration by the events' own
//! times. A user who holds the same key as a modifier during a drag, a chord,
//! or a wheel zoom therefore never toggles capture.
//!
//! The recogniser tells its caller what to do with each event, so that a
//! caller delivering captured input can withhold the toggle press while it may
//! still become a tap, and deliver it before whatever shows that it did not.

use std::time::Instant;

use crate::input_capture::{
    event::{CapturedEvent, HeldInputs, KeyAction},
    state::Toggle,
};

/// What an event means for the toggle.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Tap {
    /// The event has nothing to do with a tap in progress.
    Pass,
    /// The event is the toggle press that may become a tap, or its repeat;
    /// a caller withholds it.
    Withhold,
    /// The event shows that the withheld press did not become a tap: a caller
    /// delivers the press, then this event.
    Cancel,
    /// The event is the release that completes a tap; a caller delivers
    /// neither it nor the press.
    Complete,
}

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

    /// Observes one event at the time its source received it, given the
    /// inputs held before it.
    pub(crate) fn observe(
        &mut self,
        event: &CapturedEvent,
        held_before: &HeldInputs,
        at: Instant,
    ) -> Tap {
        // A press held past the tap duration is no longer a candidate, which
        // the first event after the duration shows.
        if let Some(pressed) = self.candidate
            && at.saturating_duration_since(pressed) > self.toggle.tap
        {
            self.candidate = None;
            return Tap::Cancel;
        }
        match *event {
            CapturedEvent::Key { key, action } if key == self.toggle.key => match action {
                KeyAction::Press => {
                    if self.candidate.take().is_some() {
                        // A second press without a release, from a second
                        // keyboard, ends the first candidate.
                        return Tap::Cancel;
                    }
                    if held_before.any_besides(key) {
                        return Tap::Pass;
                    }
                    self.candidate = Some(at);
                    Tap::Withhold
                }
                KeyAction::Repeat if self.candidate.is_some() => Tap::Withhold,
                KeyAction::Repeat => Tap::Pass,
                KeyAction::Release if self.candidate.take().is_some() => Tap::Complete,
                KeyAction::Release => Tap::Pass,
            },
            CapturedEvent::Key {
                action: KeyAction::Press,
                ..
            }
            | CapturedEvent::Button { pressed: true, .. }
            | CapturedEvent::Wheel { .. } => self.cancel(),
            CapturedEvent::Motion { dx, dy } if dx != 0.0 || dy != 0.0 => self.cancel(),
            // Releases and repeats of other keys, button releases, and motion
            // of nothing leave a candidate standing.
            CapturedEvent::Key { .. }
            | CapturedEvent::Button { .. }
            | CapturedEvent::Motion { .. } => Tap::Pass,
        }
    }

    /// Forgets a press in progress, when the stream it came from stops.
    pub(crate) fn reset(&mut self) {
        self.candidate = None;
    }

    fn cancel(&mut self) -> Tap {
        if self.candidate.take().is_some() {
            Tap::Cancel
        } else {
            Tap::Pass
        }
    }
}

#[cfg(test)]
mod tests {
    use std::time::Duration;

    use pretty_assertions::assert_eq;

    use super::*;
    use crate::input_capture::event::{ButtonCode, KeyCode};

    const TOGGLE: Toggle = Toggle::new(KeyCode::RIGHT_CTRL);

    fn key(key: KeyCode, action: KeyAction) -> CapturedEvent {
        CapturedEvent::Key { key, action }
    }

    fn toggle(action: KeyAction) -> CapturedEvent {
        key(KeyCode::RIGHT_CTRL, action)
    }

    /// Runs a sequence of events stamped at the given offsets and answers
    /// what each meant.
    fn run(events: &[(u64, CapturedEvent)]) -> Vec<Tap> {
        let start = Instant::now();
        let mut held = HeldInputs::default();
        let mut tap = TapRecogniser::new(TOGGLE);
        events
            .iter()
            .map(|(millis, event)| {
                let meant = tap.observe(event, &held, start + Duration::from_millis(*millis));
                held.apply(event);
                meant
            })
            .collect()
    }

    #[test]
    fn a_lone_quick_press_and_release_is_a_tap() {
        assert_eq!(
            run(&[
                (0, toggle(KeyAction::Press)),
                (100, toggle(KeyAction::Release)),
            ]),
            [Tap::Withhold, Tap::Complete]
        );
    }

    #[test]
    fn a_press_held_past_the_tap_duration_is_not_a_tap() {
        assert_eq!(
            run(&[
                (0, toggle(KeyAction::Press)),
                (300, toggle(KeyAction::Repeat)),
                (501, toggle(KeyAction::Repeat)),
                (700, toggle(KeyAction::Release)),
            ]),
            [Tap::Withhold, Tap::Withhold, Tap::Cancel, Tap::Pass]
        );
    }

    #[test]
    fn a_release_after_the_tap_duration_delivers_the_press_first() {
        assert_eq!(
            run(&[
                (0, toggle(KeyAction::Press)),
                (501, toggle(KeyAction::Release)),
            ]),
            [Tap::Withhold, Tap::Cancel]
        );
    }

    #[test]
    fn a_press_released_exactly_at_the_tap_duration_is_a_tap() {
        assert_eq!(
            run(&[
                (0, toggle(KeyAction::Press)),
                (500, toggle(KeyAction::Release)),
            ]),
            [Tap::Withhold, Tap::Complete]
        );
    }

    #[test]
    fn a_chord_with_the_toggle_key_as_modifier_is_not_a_tap() {
        let c = KeyCode::new(46);
        assert_eq!(
            run(&[
                (0, toggle(KeyAction::Press)),
                (20, key(c, KeyAction::Press)),
                (40, key(c, KeyAction::Release)),
                (60, toggle(KeyAction::Release)),
            ]),
            [Tap::Withhold, Tap::Cancel, Tap::Pass, Tap::Pass]
        );
    }

    #[test]
    fn a_toggle_press_while_another_key_is_held_is_not_a_tap() {
        assert_eq!(
            run(&[
                (0, key(KeyCode::LEFT_SHIFT, KeyAction::Press)),
                (10, toggle(KeyAction::Press)),
                (20, key(KeyCode::LEFT_SHIFT, KeyAction::Release)),
                (30, toggle(KeyAction::Release)),
            ]),
            [Tap::Pass, Tap::Pass, Tap::Pass, Tap::Pass]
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
                (10, toggle(KeyAction::Press)),
                (30, toggle(KeyAction::Release)),
            ]),
            [Tap::Pass, Tap::Pass, Tap::Pass]
        );
    }

    #[test]
    fn pointer_motion_during_the_press_cancels_the_tap() {
        assert_eq!(
            run(&[
                (0, toggle(KeyAction::Press)),
                (10, CapturedEvent::Motion { dx: 1.0, dy: 0.0 }),
                (20, toggle(KeyAction::Release)),
            ]),
            [Tap::Withhold, Tap::Cancel, Tap::Pass]
        );
    }

    #[test]
    fn a_wheel_turn_during_the_press_cancels_the_tap() {
        assert_eq!(
            run(&[
                (0, toggle(KeyAction::Press)),
                (40, CapturedEvent::Wheel { dx: 0.0, dy: 1.0 }),
                (80, CapturedEvent::Wheel { dx: 0.0, dy: 1.0 }),
                (120, toggle(KeyAction::Release)),
            ]),
            [Tap::Withhold, Tap::Cancel, Tap::Pass, Tap::Pass]
        );
    }

    #[test]
    fn a_button_press_during_the_press_cancels_the_tap() {
        assert_eq!(
            run(&[
                (0, toggle(KeyAction::Press)),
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
                (20, toggle(KeyAction::Release)),
            ]),
            [Tap::Withhold, Tap::Cancel, Tap::Pass, Tap::Pass]
        );
    }

    #[test]
    fn motion_of_nothing_and_other_releases_leave_the_candidate_standing() {
        assert_eq!(
            run(&[
                (0, toggle(KeyAction::Press)),
                (10, CapturedEvent::Motion { dx: 0.0, dy: 0.0 }),
                (
                    20,
                    CapturedEvent::Button {
                        button: ButtonCode::LEFT,
                        pressed: false,
                    }
                ),
                (30, toggle(KeyAction::Release)),
            ]),
            [Tap::Withhold, Tap::Pass, Tap::Pass, Tap::Complete]
        );
    }

    #[test]
    fn a_release_without_a_press_is_not_a_tap() {
        assert_eq!(run(&[(0, toggle(KeyAction::Release))]), [Tap::Pass]);
    }

    #[test]
    fn a_tap_after_an_interrupted_one_still_counts() {
        assert_eq!(
            run(&[
                (0, toggle(KeyAction::Press)),
                (10, CapturedEvent::Motion { dx: 0.0, dy: 2.0 }),
                (20, toggle(KeyAction::Release)),
                (200, toggle(KeyAction::Press)),
                (260, toggle(KeyAction::Release)),
            ]),
            [
                Tap::Withhold,
                Tap::Cancel,
                Tap::Pass,
                Tap::Withhold,
                Tap::Complete
            ]
        );
    }

    #[test]
    fn a_long_hold_handled_late_is_still_not_a_tap() {
        // A worker that handles both events at once does not shorten the
        // hold: the events' own times decide.
        let start = Instant::now();
        let mut tap = TapRecogniser::new(TOGGLE);
        let held = HeldInputs::default();
        assert_eq!(
            tap.observe(&toggle(KeyAction::Press), &held, start),
            Tap::Withhold
        );
        assert_eq!(
            tap.observe(
                &toggle(KeyAction::Release),
                &held,
                start + Duration::from_secs(2)
            ),
            Tap::Cancel
        );
    }
}
