// SPDX-License-Identifier: GPL-3.0-only

//! Adapted from WayVR's `subsystem/hid/mod.rs` at commit
//! 98f800c644719d3f23a20e50bd3237c29a8082cb.
//! Copyright (c) the WayVR authors (galister, oo8dev). Licensed GPL-3.0-only.
//!
//! What accumulates between two commits of a frame's pointer input.
//!
//! Every provider batches the same way, so both share this copy of it, and it is
//! tested without opening a device. Nothing here does I/O.

use lunette_capture::hid::{DesktopPoint, PointerButton, WheelDelta};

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
    /// Where the last call requested the cursor to be, whether or not that
    /// position is still going to be sent. A click lands here, and it
    /// survives a commit so that a click in a frame with no motion lands
    /// where the previous frame left the cursor.
    last_requested: Option<DesktopPoint>,
    position: Option<DesktopPoint>,
    button: Option<(PointerButton, bool)>,
    wheel: Option<WheelDelta>,
}

impl PendingPointer {
    #[must_use]
    pub const fn new() -> Self {
        Self {
            last_requested: None,
            position: None,
            button: None,
            wheel: None,
        }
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

    /// Records a button change.
    ///
    /// One per frame. A press and a release in the same frame would be a click
    /// the host cannot observe. The second event is delayed by a frame, which
    /// keeps it from being lost.
    ///
    /// The recorded position is forced to the latest requested one, so a click
    /// lands where the laser is, not where the frame's first move was.
    /// When a scroll has already suppressed this frame's motion there is no
    /// position to send, and reinstating one would put a motion event back
    /// among the wheel events [`Self::scroll`] removed.
    pub fn press(&mut self, button: PointerButton, down: bool) {
        if self.button.is_none() {
            self.button = Some((button, down));
            if self.wheel.is_none() {
                self.position = self.last_requested;
            }
        }
    }

    /// Records a scroll, and suppresses this frame's motion.
    ///
    /// WayVR drops the motion for the same reason: Chromium and everything
    /// built on it stop scrolling when a motion event interleaves with the
    /// wheel events.
    pub fn scroll(&mut self, delta: WheelDelta) {
        if self.wheel.is_none() && !delta.is_zero() {
            self.wheel = Some(delta);
            self.position = None;
        }
    }

    /// Takes what accumulated, and keeps the last requested position.
    #[must_use]
    pub fn take(&mut self) -> PointerBatch {
        PointerBatch {
            position: self.position.take(),
            button: self.button.take(),
            wheel: self.wheel.take(),
        }
    }
}

/// One frame's worth of pointer activity, ready to be sent.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct PointerBatch {
    pub position: Option<DesktopPoint>,
    pub button: Option<(PointerButton, bool)>,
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

        assert_eq!(batch.position, Some(DesktopPoint::new(20.0, 20.0)));
        assert_eq!(batch.button, Some((PointerButton::Left, true)));
    }

    #[test]
    fn a_second_button_in_one_frame_waits_for_the_next() {
        let mut pending = PendingPointer::new();
        pending.press(PointerButton::Left, true);
        pending.press(PointerButton::Left, false);

        assert_eq!(pending.take().button, Some((PointerButton::Left, true)));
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
        assert_eq!(batch.button, Some((PointerButton::Left, true)));
        assert_eq!(batch.wheel, Some(WheelDelta::new(0.0, 5.0)));
    }

    #[test]
    fn a_click_in_a_frame_with_no_motion_lands_where_the_last_frame_left_the_cursor() {
        let mut pending = PendingPointer::new();
        pending.move_to(DesktopPoint::new(100.0, 100.0));
        let _ = pending.take();
        pending.press(PointerButton::Left, true);

        assert_eq!(
            pending.take().position,
            Some(DesktopPoint::new(100.0, 100.0)),
        );
    }
}
