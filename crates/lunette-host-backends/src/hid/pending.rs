// SPDX-License-Identifier: GPL-3.0-only

//! Adapted from WayVR's `subsystem/hid/mod.rs` at commit
//! 98f800c644719d3f23a20e50bd3237c29a8082cb.
//! Copyright (c) the WayVR authors (galister, oo8dev). Licensed GPL-3.0-only.
//!
//! What accumulates between two commits of a frame's pointer input.
//!
//! Every provider batches the same way, so both share this copy of it, and it is
//! tested without opening a device. Nothing here does I/O.

use std::collections::{BTreeSet, VecDeque};

use lunette_capture::hid::{DesktopPoint, PointerButton, RelativeMotion, WheelDelta};

/// What a frame's pointer calls add up to.
///
/// Pointer and button calls accumulate, and `commit` flushes once per frame,
/// as WayVR's `MouseAction` does. A frame may produce several pointer calls,
/// for example two hands or a laser that moved and then clicked. Sending each
/// one as it arrives puts the host cursor at a position no call requested.
///
/// The type is pure. The providers own one of these and differ only in what
/// they do with what it yields.
#[derive(Clone, Debug, Default)]
pub struct PendingPointer {
    /// Relative motion requested this frame, summed.
    relative: RelativeMotion,
    /// Where the last call requested the cursor to be, whether or not that
    /// position is still going to be sent. A click lands here, and it
    /// survives a commit so that a click in a frame with no motion lands
    /// where the previous frame left the cursor.
    last_requested: Option<DesktopPoint>,
    position: Option<DesktopPoint>,
    /// The button changes not sent yet, oldest first.
    buttons: VecDeque<ButtonChange>,
    /// The buttons that what was sent leaves pressed on the host.
    pressed: BTreeSet<PointerButton>,
    wheel: Option<WheelDelta>,
}

impl PendingPointer {
    #[must_use]
    pub const fn new() -> Self {
        Self {
            relative: RelativeMotion::ZERO,
            last_requested: None,
            position: None,
            buttons: VecDeque::new(),
            pressed: BTreeSet::new(),
            wheel: None,
        }
    }

    /// Requests relative motion, which relative mouse mode sends. Every motion
    /// of a frame counts, so the frame's motion is their sum.
    pub fn move_by(&mut self, delta: RelativeMotion) {
        self.relative = RelativeMotion {
            dx: self.relative.dx + delta.dx,
            dy: self.relative.dy + delta.dy,
        };
    }

    /// Requests an absolute position.
    ///
    /// The first position of a frame is the one sent, as in WayVR. A laser
    /// that crosses a panel produces a stream of positions. The first position
    /// is where the laser was when the frame's other events were decided.
    ///
    /// A scroll already recorded suppresses the move entirely, and
    /// [`Self::scroll`] clears a motion that was recorded before it.
    pub fn move_to(&mut self, position: DesktopPoint) {
        if self.position.is_none() && self.wheel.is_none() {
            self.position = Some(position);
        }
        self.last_requested = Some(position);
    }

    /// Records a button change, which [`Self::take`] never drops.
    ///
    /// The change carries the latest requested position, so a click lands where
    /// the laser is, not where the frame's first move was, and a later move
    /// does not reach a click that waits. When a scroll has already suppressed
    /// this frame's motion there is no position to send, and reinstating one
    /// would put a motion event back among the wheel events [`Self::scroll`]
    /// removed.
    pub fn press(&mut self, button: PointerButton, down: bool) {
        let position = if self.wheel.is_none() {
            self.position = None;
            self.last_requested
        } else {
            None
        };
        self.buttons.push_back(ButtonChange {
            position,
            button,
            down,
        });
    }

    /// Records a scroll, and suppresses this frame's motion.
    ///
    /// WayVR drops the motion for the same reason: Chromium and everything
    /// built on it stop scrolling when a motion event interleaves with the
    /// wheel events.
    pub fn scroll(&mut self, delta: WheelDelta) {
        if !delta.is_zero() {
            let turned = self.wheel.unwrap_or_default();
            self.wheel = Some(WheelDelta::new(turned.x + delta.x, turned.y + delta.y));
            self.position = None;
        }
    }

    /// Drops everything not sent yet, and releases every button the host has
    /// seen pressed, where the cursor is.
    ///
    /// Capture ends with this. The devices are on their way back to the host,
    /// so a press that waited would reach it late, beside the user's own input.
    pub fn release(&mut self) {
        self.relative = RelativeMotion::ZERO;
        self.position = None;
        self.wheel = None;
        self.buttons = self
            .pressed
            .iter()
            .map(|button| ButtonChange {
                position: None,
                button: *button,
                down: false,
            })
            .collect();
    }

    /// Takes what this frame sends, and keeps the last requested position.
    ///
    /// A press and a release of one button in the same frame would be a click
    /// that an application reading the button's state each frame cannot
    /// observe, so the second change of a button waits for the next frame,
    /// and whatever was recorded after it waits with it.
    #[must_use]
    pub fn take(&mut self) -> PointerBatch {
        let mut buttons: Vec<ButtonChange> = Vec::new();
        while let Some(change) = self
            .buttons
            .pop_front_if(|change| buttons.iter().all(|sent| sent.button != change.button))
        {
            if change.down {
                self.pressed.insert(change.button);
            } else {
                self.pressed.remove(&change.button);
            }
            buttons.push(change);
        }
        let relative = std::mem::replace(&mut self.relative, RelativeMotion::ZERO);
        let waiting = !self.buttons.is_empty();
        PointerBatch {
            relative: (!relative.is_zero()).then_some(relative),
            buttons,
            position: if waiting { None } else { self.position.take() },
            wheel: if waiting { None } else { self.wheel.take() },
        }
    }
}

/// A button change, and where the cursor was requested to be for it.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct ButtonChange {
    pub position: Option<DesktopPoint>,
    pub button: PointerButton,
    pub down: bool,
}

/// One frame's worth of pointer activity, sent in the order of its fields.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct PointerBatch {
    pub relative: Option<RelativeMotion>,
    pub buttons: Vec<ButtonChange>,
    /// Where the cursor goes after the button changes.
    pub position: Option<DesktopPoint>,
    pub wheel: Option<WheelDelta>,
}

#[cfg(test)]
mod tests {
    use pretty_assertions::assert_eq;

    use super::*;

    #[test]
    fn nothing_accumulated_commits_nothing() {
        let mut pending = PendingPointer::new();

        assert_eq!(pending.take(), PointerBatch::default());
    }

    #[test]
    fn relative_motion_in_one_frame_is_summed_and_sent_once() {
        let mut pending = PendingPointer::new();
        pending.move_by(RelativeMotion { dx: 3.0, dy: -1.0 });
        pending.move_by(RelativeMotion { dx: 0.5, dy: 2.0 });

        assert_eq!(
            pending.take().relative,
            Some(RelativeMotion { dx: 3.5, dy: 1.0 })
        );
        assert_eq!(pending.take().relative, None);
    }

    #[test]
    fn relative_motion_survives_a_scroll_in_the_same_frame() {
        let mut pending = PendingPointer::new();
        pending.move_by(RelativeMotion { dx: 1.0, dy: 0.0 });
        pending.scroll(WheelDelta::new(0.0, 1.0));

        let batch = pending.take();
        assert_eq!(batch.relative, Some(RelativeMotion { dx: 1.0, dy: 0.0 }));
        assert_eq!(batch.wheel, Some(WheelDelta::new(0.0, 1.0)));
    }

    #[test]
    fn the_first_position_of_a_frame_is_the_one_sent() {
        let mut pending = PendingPointer::new();
        pending.move_to(DesktopPoint::new(10.0, 10.0));
        pending.move_to(DesktopPoint::new(20.0, 20.0));

        assert_eq!(pending.take().position, Some(DesktopPoint::new(10.0, 10.0)));
    }

    #[test]
    fn a_click_lands_where_the_laser_last_was_rather_than_where_it_entered() {
        let mut pending = PendingPointer::new();
        pending.move_to(DesktopPoint::new(10.0, 10.0));
        pending.move_to(DesktopPoint::new(20.0, 20.0));
        pending.press(PointerButton::Left, true);

        let batch = pending.take();

        assert_eq!(batch.position, None);
        assert_eq!(batch.buttons, [change(20.0, PointerButton::Left, true)]);
    }

    fn change(at: f64, button: PointerButton, down: bool) -> ButtonChange {
        ButtonChange {
            position: Some(DesktopPoint::new(at, at)),
            button,
            down,
        }
    }

    #[test]
    fn clicks_shorter_than_a_frame_reach_the_host_as_presses_and_releases_in_order() {
        use PointerButton::{Left, Right};
        let mut pending = PendingPointer::new();
        pending.move_to(DesktopPoint::new(10.0, 10.0));
        for (button, down) in [
            (Left, true),
            (Right, true),
            (Left, false),
            (Left, true),
            (Left, false),
        ] {
            pending.press(button, down);
        }

        let frames: Vec<Vec<ButtonChange>> = (0..4).map(|_| pending.take().buttons).collect();
        assert_eq!(
            frames,
            [
                vec![change(10.0, Left, true), change(10.0, Right, true)],
                vec![change(10.0, Left, false)],
                vec![change(10.0, Left, true)],
                vec![change(10.0, Left, false)],
            ]
        );
        assert_eq!(pending.take(), PointerBatch::default());
    }

    #[test]
    fn a_release_ends_what_the_host_saw_pressed_and_drops_what_it_did_not() {
        use PointerButton::{Left, Middle, Right};
        let mut pending = PendingPointer::new();
        pending.press(Left, true);
        pending.press(Middle, true);
        pending.press(Middle, false);
        let _ = pending.take();
        let _ = pending.take();
        // A stalled frame left all of this unsent.
        pending.press(Right, true);
        pending.press(Left, false);
        pending.press(Left, true);
        pending.move_to(DesktopPoint::new(10.0, 10.0));
        pending.move_by(RelativeMotion { dx: 1.0, dy: 0.0 });
        pending.scroll(WheelDelta::new(0.0, 1.0));

        pending.release();

        assert_eq!(
            pending.take(),
            PointerBatch {
                buttons: vec![ButtonChange {
                    position: None,
                    button: Left,
                    down: false,
                }],
                ..PointerBatch::default()
            }
        );
        pending.release();
        assert_eq!(pending.take(), PointerBatch::default(), "released once");
    }

    #[test]
    fn what_follows_a_waiting_release_waits_with_it() {
        let mut pending = PendingPointer::new();
        pending.move_to(DesktopPoint::new(10.0, 10.0));
        pending.press(PointerButton::Left, true);
        pending.press(PointerButton::Left, false);
        pending.move_to(DesktopPoint::new(20.0, 20.0));

        let batch = pending.take();
        assert_eq!(batch.buttons, [change(10.0, PointerButton::Left, true)]);
        assert_eq!(batch.position, None, "the click is not a drag");

        let batch = pending.take();
        assert_eq!(batch.buttons, [change(10.0, PointerButton::Left, false)]);
        assert_eq!(batch.position, Some(DesktopPoint::new(20.0, 20.0)));
    }

    #[test]
    fn scrolls_in_one_frame_add_up() {
        let mut pending = PendingPointer::new();
        pending.scroll(WheelDelta::new(0.0, 0.25));
        pending.scroll(WheelDelta::new(1.0, 0.5));
        assert_eq!(pending.take().wheel, Some(WheelDelta::new(1.0, 0.75)));
    }

    #[test]
    fn a_scroll_suppresses_the_frames_motion() {
        // Chromium stops scrolling when motion interleaves with the wheel.
        let mut pending = PendingPointer::new();
        pending.move_to(DesktopPoint::new(10.0, 10.0));
        pending.scroll(WheelDelta::new(0.0, 5.0));

        let batch = pending.take();

        assert_eq!(batch.position, None);
        assert_eq!(batch.wheel, Some(WheelDelta::new(0.0, 5.0)));

        pending.scroll(WheelDelta::new(0.0, 5.0));
        pending.move_to(DesktopPoint::new(10.0, 10.0));

        assert_eq!(pending.take().position, None, "a motion after the scroll");
    }

    #[test]
    fn a_scroll_of_nothing_is_not_a_scroll() {
        let mut pending = PendingPointer::new();
        pending.move_to(DesktopPoint::new(10.0, 10.0));
        pending.scroll(WheelDelta::new(0.0, 0.0));

        let batch = pending.take();

        assert_eq!(batch.wheel, None);
        assert_eq!(batch.position, Some(DesktopPoint::new(10.0, 10.0)));
    }

    #[test]
    fn a_click_in_a_scrolling_frame_does_not_put_the_motion_back() {
        // `press` forces the recorded position to the latest requested one,
        // which after a scroll would reinstate the motion event `scroll`
        // removed. A motion event interleaved with the wheel events stops
        // Chromium scrolling.
        let mut pending = PendingPointer::new();
        pending.move_to(DesktopPoint::new(10.0, 10.0));
        pending.scroll(WheelDelta::new(0.0, 5.0));
        pending.press(PointerButton::Left, true);

        let batch = pending.take();

        assert_eq!(batch.position, None);
        assert_eq!(
            batch.buttons,
            [ButtonChange {
                position: None,
                button: PointerButton::Left,
                down: true,
            }]
        );
        assert_eq!(batch.wheel, Some(WheelDelta::new(0.0, 5.0)));
    }

    #[test]
    fn a_click_in_a_frame_with_no_motion_lands_where_the_last_frame_left_the_cursor() {
        let mut pending = PendingPointer::new();
        pending.move_to(DesktopPoint::new(100.0, 100.0));
        let _ = pending.take();
        pending.press(PointerButton::Left, true);

        assert_eq!(
            pending.take().buttons,
            [change(100.0, PointerButton::Left, true)]
        );
    }
}
