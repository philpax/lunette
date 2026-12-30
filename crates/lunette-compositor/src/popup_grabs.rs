// SPDX-License-Identifier: GPL-3.0-only

//! Closes the popups that one seat grabbed when another seat presses outside
//! them.
//!
//! A popup's grab belongs to the seat that its client names, and both smithay
//! and the client close the popup on a press outside it by that seat alone.
//! GTK names the first seat the compositor advertises, whichever seat opened
//! the menu. lunette gives the mouse and each controller a seat of its own, so
//! that press never comes, and the open menu takes what the user types next.

use smithay::{
    desktop::{PopupKind, PopupManager},
    input::Seat,
    reexports::wayland_server::protocol::wl_surface::WlSurface,
    utils::IsAlive,
    wayland::{
        compositor::{get_parent, get_role},
        shell::xdg::XDG_POPUP_ROLE,
    },
};
use tracing::debug;

use crate::{protocol::SeatId, wayvr::comp::Application};

/// The popups whose clients hold a grab, in the order they took it.
#[derive(Default)]
pub struct PopupGrabs(Vec<Grabbed>);

struct Grabbed {
    popup: PopupKind,
    /// The toplevel that the popup belongs to.
    root: WlSurface,
    seat: Seat<Application>,
}

impl PopupGrabs {
    pub(crate) fn remember(&mut self, popup: PopupKind, root: WlSurface, seat: Seat<Application>) {
        self.0.retain(|grabbed| grabbed.popup.alive());
        self.0.push(Grabbed { popup, root, seat });
    }

    /// Takes the popups that seats other than this one grabbed.
    fn take_from_others(&mut self, seat: &Seat<Application>) -> Vec<Grabbed> {
        let (taken, kept) = std::mem::take(&mut self.0)
            .into_iter()
            .filter(|grabbed| grabbed.popup.alive())
            .partition(|grabbed| grabbed.seat != *seat);
        self.0 = kept;
        taken
    }
}

impl Application {
    /// Closes the popups that other seats grabbed, unless the seat's pointer is
    /// on a popup. A press on a popup is its client's to answer.
    pub(crate) fn close_popups_of_other_seats(&mut self, id: SeatId) {
        let Some(entry) = self.seats.get(id) else {
            return;
        };
        if entry
            .seat_pointer
            .current_focus()
            .is_some_and(|surface| on_popup(&surface))
        {
            return;
        }
        let seat = entry.seat().clone();
        // A popup closes before the one that it was opened from.
        for grabbed in self.popup_grabs.take_from_others(&seat).iter().rev() {
            if let Err(error) = PopupManager::dismiss_popup(&grabbed.root, &grabbed.popup) {
                debug!(%error, "a popup went before it could be closed");
            }
        }
    }
}

/// Whether a surface is a popup or a subsurface of one.
fn on_popup(surface: &WlSurface) -> bool {
    let mut root = surface.clone();
    while let Some(parent) = get_parent(&root) {
        root = parent;
    }
    get_role(&root) == Some(XDG_POPUP_ROLE)
}
