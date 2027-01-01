// SPDX-License-Identifier: GPL-3.0-only

//! Lends the default seat to a seat that a client does not know.
//!
//! lunette gives each controller a seat of its own. Chromium, and so every
//! Electron application, binds only the first seat that the compositor
//! advertises, which is the default one, and hears nothing from the others.
//! Input that another seat sends to such a client is therefore delivered
//! through the default seat. The seat that acts is the *holder*, and the seat
//! that carries its events is the *wire*.
//!
//! The mouse and the keyboard use the default seat themselves, and one
//! `wl_seat` has one pointer and one keyboard focus. Each seat keeps where it
//! last wanted its pointer and its focus, and the default seat takes on the
//! wishes of whichever seat acts:
//!
//! - A press or a scroll takes the pointer, unless its holder has a button down.
//! - A movement of the default seat's own pointer takes it back in the same way,
//!   because a mouse moves only when its user moves it.
//! - A controller is never still, so its movement alone takes the pointer only
//!   when the holder has rested for [`QUIET`].
//! - Giving a seat the keyboard focus takes the keyboard, and so does a key.
//!
//! When the holder leaves the client, the default seat returns to its own
//! pointer position and focus. A client that bound several seats hears each
//! seat directly, and nothing here applies to it.

use std::time::Duration;

use glam::DVec2;
use smithay::{
    reexports::wayland_server::{Resource, protocol::wl_surface::WlSurface},
    utils::SERIAL_COUNTER,
};
use tracing::debug;

use crate::{
    protocol::{DEFAULT_SEAT, KeyModifier, ModifierState, PixelPoint, SeatId, SinkId},
    seat,
    wayvr::comp::Application,
};

/// How long the holder's pointer rests before the movement of another seat's
/// takes the default seat from it.
const QUIET: Duration = Duration::from_millis(500);

/// The seats that act through the default seat, or `None` while it acts for
/// itself.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) struct Lent {
    pub(crate) pointer: Option<SeatId>,
    pub(crate) keyboard: Option<SeatId>,
}

impl Application {
    /// Whether the client of `surface` bound the default seat and not `seat`.
    fn needs_stand_in(&self, seat: SeatId, surface: &WlSurface) -> bool {
        if seat == DEFAULT_SEAT {
            return false;
        }
        let Some(client) = surface.client() else {
            return false;
        };
        let bound = |seat| {
            self.seats
                .get(seat)
                .is_some_and(|entry| !entry.seat().client_seats(&client).is_empty())
        };
        !bound(seat) && bound(DEFAULT_SEAT)
    }

    /// The seat that the default seat's pointer acts for.
    pub(crate) fn pointer_holder(&self) -> SeatId {
        self.seats.lent().pointer.unwrap_or(DEFAULT_SEAT)
    }

    /// The seat that carries the pointer events of `seat` now.
    pub(crate) fn pointer_wire(&self, seat: SeatId) -> SeatId {
        if self.pointer_holder() == seat {
            DEFAULT_SEAT
        } else {
            seat
        }
    }

    /// Whether `seat` holds a button down on a window that is still there. Lua
    /// sends no release to a window that has gone.
    fn holds_button(&self, seat: SeatId) -> bool {
        self.seats.get(seat).is_some_and(|entry| {
            entry
                .pressed_windows()
                .any(|window| self.windows.get(window).is_some_and(|window| window.mapped))
        })
    }

    fn rests(&self, seat: SeatId) -> bool {
        self.seats.get(seat).is_none_or(|entry| {
            entry.mouse().is_none() || self.elapsed().saturating_sub(entry.moved()) >= QUIET
        })
    }

    /// Where `seat` last wanted its pointer.
    fn hovered(&self, seat: SeatId) -> Option<(SinkId, PixelPoint)> {
        let mouse = self.seats.get(seat)?.mouse()?;
        let window = self.windows.get(mouse.hovered)?;
        window.mapped.then_some((window.sink, mouse.position))
    }

    /// Whether the pointer of `seat` is on a client that does not know the seat.
    /// A holder with a button down keeps the default seat wherever its pointer
    /// goes, because a drag belongs to the seat that it was started on.
    fn pointer_needs_stand_in(&self, seat: SeatId) -> bool {
        if self.seats.lent().pointer == Some(seat) && self.holds_button(seat) {
            return true;
        }
        self.hovered(seat)
            .and_then(|(sink, _)| self.windows.by_sink(sink))
            .is_some_and(|window| self.needs_stand_in(seat, window.toplevel.wl_surface()))
    }

    /// The seat that carries a movement of `seat`, or `None` when the movement
    /// waits, because the default seat acts for another one.
    pub(crate) fn route_motion(&mut self, seat: SeatId, moved: bool) -> Option<SeatId> {
        let holder = self.pointer_holder();
        if self.pointer_needs_stand_in(seat) {
            if holder != seat {
                if self.holds_button(holder) || !self.rests(holder) {
                    self.withdraw_pointer(seat);
                    return None;
                }
                self.lend_pointer(seat);
            }
            return Some(DEFAULT_SEAT);
        }
        if seat == DEFAULT_SEAT {
            if holder != seat {
                if !moved || self.holds_button(holder) {
                    return None;
                }
                self.lend_pointer(seat);
            }
        } else if holder == seat {
            self.lend_pointer(DEFAULT_SEAT);
            let own = self.hovered(DEFAULT_SEAT);
            self.send_motion(DEFAULT_SEAT, own, DVec2::ZERO);
        }
        Some(seat)
    }

    /// The seat that carries a press or a scroll of `seat`, which takes the
    /// default seat where it needs to. `None` while another seat has a button
    /// down there.
    pub(crate) fn act_with_pointer(&mut self, seat: SeatId) -> Option<SeatId> {
        let wire = if self.pointer_needs_stand_in(seat) {
            DEFAULT_SEAT
        } else {
            seat
        };
        let holder = self.pointer_holder();
        if wire != DEFAULT_SEAT || holder == seat {
            return Some(wire);
        }
        if self.holds_button(holder) {
            debug!(%seat, %holder, "the default seat is held by a button of another seat");
            return None;
        }
        self.lend_pointer(seat);
        let target = self.hovered(seat);
        self.send_motion(DEFAULT_SEAT, target, DVec2::ZERO);
        Some(DEFAULT_SEAT)
    }

    /// Returns the default seat once a release leaves the holder with no reason
    /// to keep it.
    pub(crate) fn settle_pointer(&mut self, seat: SeatId) {
        if self.seats.lent().pointer != Some(seat) || self.pointer_needs_stand_in(seat) {
            return;
        }
        if let Some(wire) = self.route_motion(seat, false) {
            let target = self.hovered(seat);
            self.send_motion(wire, target, DVec2::ZERO);
        }
    }

    /// Returns the default seat from each seat that no longer needs it. A client
    /// can bind a seat after it was given that seat's pointer or focus, and a
    /// window can close under either.
    pub(crate) fn return_unneeded_loans(&mut self) {
        let lent = self.seats.lent();
        if let Some(seat) = lent.pointer {
            self.settle_pointer(seat);
        }
        if let Some(seat) = lent.keyboard
            && !self.keyboard_needs_stand_in(seat)
        {
            self.apply_focus(seat);
        }
    }

    /// Hands the default seat's pointer to `seat`. The caller moves it.
    fn lend_pointer(&mut self, seat: SeatId) {
        // The previous holder has no button down on a window that is still
        // there, so what remains was pressed on one that closed. The default
        // seat would keep the pointer on that window until a release.
        let stale = self
            .seats
            .get_mut(self.pointer_holder())
            .map(seat::SeatEntry::take_pressed)
            .unwrap_or_default();
        if let Some(mut compositor) = self.seat_view(DEFAULT_SEAT) {
            for button in stale {
                compositor.send_pointer_button(button, false);
            }
        }
        if seat != DEFAULT_SEAT {
            self.withdraw_pointer(seat);
        }
        self.seats.lent_mut().pointer = (seat != DEFAULT_SEAT).then_some(seat);
        self.touch();
    }

    /// Takes the seat's own pointer off whatever client it is on.
    fn withdraw_pointer(&mut self, seat: SeatId) {
        if self
            .seats
            .get(seat)
            .is_some_and(|entry| entry.seat_pointer.current_focus().is_some())
        {
            self.send_motion(seat, None, DVec2::ZERO);
        }
    }

    /// The seat that the default seat's keyboard acts for.
    pub(crate) fn keyboard_holder(&self) -> SeatId {
        self.seats.lent().keyboard.unwrap_or(DEFAULT_SEAT)
    }

    /// The surface that `seat` last gave its keyboard focus to.
    fn wanted_focus(&self, seat: SeatId) -> Option<WlSurface> {
        let sink = self.seats.get(seat)?.focus()?;
        Some(self.windows.by_sink(sink)?.toplevel.wl_surface().clone())
    }

    fn keyboard_needs_stand_in(&self, seat: SeatId) -> bool {
        self.wanted_focus(seat)
            .is_some_and(|surface| self.needs_stand_in(seat, &surface))
    }

    /// Moves the keyboard focus of `seat` to where it last wanted it, on the
    /// seat that its client knows.
    pub(crate) fn apply_focus(&mut self, seat: SeatId) {
        let holder = self.keyboard_holder();
        if self.keyboard_needs_stand_in(seat) {
            if holder != seat {
                self.lend_keyboard(seat);
            }
            self.focus_wire(seat, None);
            let wanted = self.wanted_focus(seat);
            self.focus_wire(DEFAULT_SEAT, wanted);
            return;
        }
        if seat == DEFAULT_SEAT && holder != seat {
            self.lend_keyboard(seat);
        } else if seat != DEFAULT_SEAT && holder == seat {
            self.lend_keyboard(DEFAULT_SEAT);
            let own = self.wanted_focus(DEFAULT_SEAT);
            self.focus_wire(DEFAULT_SEAT, own);
        }
        let wanted = self.wanted_focus(seat);
        self.focus_wire(seat, wanted);
    }

    fn focus_wire(&mut self, wire: SeatId, surface: Option<WlSurface>) {
        let Some(keyboard) = self
            .seats
            .get(wire)
            .map(|entry| entry.seat_keyboard.clone())
        else {
            return;
        };
        keyboard.set_focus(self, surface, SERIAL_COUNTER.next_serial());
    }

    /// The seat that carries what `seat` types, which takes the default seat
    /// where it needs to.
    pub(crate) fn act_with_keyboard(&mut self, seat: SeatId) -> SeatId {
        let wire = if self.keyboard_needs_stand_in(seat) {
            DEFAULT_SEAT
        } else {
            seat
        };
        if wire == DEFAULT_SEAT && self.keyboard_holder() != seat {
            self.apply_focus(seat);
        }
        wire
    }

    /// The seat that carries the release of a key, which is the one that has
    /// the key down.
    pub(crate) fn release_wire(&self, seat: SeatId, key: u32) -> SeatId {
        let down = |seat| {
            self.seats.get(seat).is_some_and(|entry| {
                entry
                    .seat_keyboard
                    .pressed_keys()
                    .into_iter()
                    .any(|pressed| pressed.raw() == key)
            })
        };
        if !down(seat) && down(DEFAULT_SEAT) {
            DEFAULT_SEAT
        } else {
            seat
        }
    }

    /// The seats that carry the modifiers of `seat`. An empty set says that
    /// nothing is held, which is no reason to take the default seat from the
    /// seat that it acts for.
    pub(crate) fn modifier_wires(
        &mut self,
        seat: SeatId,
        modifiers: &ModifierState,
    ) -> Vec<SeatId> {
        let idle = modifiers.iter().all(|modifier| is_lock(*modifier));
        let holds = self.keyboard_holder() == seat;
        if self.keyboard_needs_stand_in(seat) {
            // The seat's own keyboard has no focus there and only records them.
            return if holds || !idle {
                vec![seat, self.act_with_keyboard(seat)]
            } else {
                vec![seat]
            };
        }
        if seat == DEFAULT_SEAT && !holds {
            return if idle {
                Vec::new()
            } else {
                vec![self.act_with_keyboard(seat)]
            };
        }
        vec![seat]
    }

    /// Hands the default seat's keyboard to `seat`, with the modifiers that the
    /// seat holds in place of the previous holder's. The caller moves the focus.
    fn lend_keyboard(&mut self, seat: SeatId) {
        let modifiers_of = |state: &Self, seat| {
            state
                .seats
                .get(seat)
                .map(|entry| seat::held(entry.seat_keyboard.modifier_state()))
                .unwrap_or_default()
        };
        let mut modifiers = ModifierState::new();
        for modifier in modifiers_of(self, DEFAULT_SEAT).iter().copied() {
            if is_lock(modifier) {
                modifiers.insert(modifier);
            }
        }
        if seat != DEFAULT_SEAT {
            for modifier in modifiers_of(self, seat).iter().copied() {
                modifiers.insert(modifier);
            }
        }
        self.apply_modifiers_on(DEFAULT_SEAT, &modifiers);
        self.seats.lent_mut().keyboard = (seat != DEFAULT_SEAT).then_some(seat);
        self.touch();
    }
}

const fn is_lock(modifier: KeyModifier) -> bool {
    matches!(modifier, KeyModifier::CapsLock | KeyModifier::NumLock)
}
