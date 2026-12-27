// SPDX-License-Identifier: MIT

//! Clipboard and primary-selection bridging across the host boundary.
//!
//! lunette advertises `wl_data_device`, `zwp_primary_selection_v1`,
//! `zwlr_data_control_v1`, and `ext_data_control_v1` to its clients. A
//! [`HostSelectionSource`] connects the compositor to the host's clipboard, so
//! selections cross the boundary in both directions. The production source is
//! a data-control client of the host compositor, `DataControlSource` in
//! `lunette-capture`, beside the other host desktop integration, and
//! `lunette-protocol` defines the seam and the vocabulary that crosses it.
//!
//! Selections belong to individual seats in lunette. The host exposes one
//! clipboard and one primary selection, so [`SelectionBridge`] maps one
//! designated seat to both host selections; other seats keep their selections
//! local. See `docs/development/native/input.md` for the selection contract.
//!
//! # Descriptor passing
//!
//! lunette forwards selection descriptors without buffering or reading from or
//! writing to a selection pipe.
//!
//! A lunette client requests a host offer through `wl_data_offer.receive` or
//! `zwp_primary_selection_offer.receive`. Smithay invokes
//! [`SelectionHandler::send_selection`], and lunette forwards the descriptor to
//! the selected host data-control offer (`ext_data_control_offer_v1` or
//! `zwlr_data_control_offer_v1`), where the host's selection owner writes.
//! When the host requests a selection lunette owns, the data-control source
//! that lunette published supplies the descriptor. The host worker emits
//! [`HostEvent::Send`], and the compositor forwards the descriptor to the
//! bridge seat's client through `request_data_device_client_selection` or
//! `request_primary_client_selection`. The client that owns the selection
//! writes it.
//!
//! The compositor and host worker do not wait on selection pipes. Their bounded
//! command and event queues use nonblocking sends, so a slow reader stalls the
//! process that owns the bytes.
//!
//! [`HostRead`] owns a host-request descriptor until [`HostSelection::read`]
//! accepts it. A rejected request returns the complete value in [`Rejected`], so
//! the caller remains its owner and closes it by dropping the request.
//!
//! # MIME types
//!
//! lunette re-offers each source's MIME list unchanged in both directions. MIME
//! requests match byte for byte; a request for an unadvertised type is refused
//! with [`Refusal::Unrepresentable`]. The bridge substitutes no encoding.

mod seat;
#[cfg(test)]
mod tests;

use std::{error::Error, fmt};

pub(crate) use lunette_protocol::selection::{
    HostEvent, HostEvents, HostOffer, HostRead, HostSelection, MimeType, OfferId, SelectionKind,
};
use smithay::wayland::selection::SelectionTarget;

use crate::protocol::SeatId;

/// The selection a Wayland selection target names.
pub(crate) const fn selection_kind(target: SelectionTarget) -> SelectionKind {
    match target {
        SelectionTarget::Clipboard => SelectionKind::Clipboard,
        SelectionTarget::Primary => SelectionKind::Primary,
    }
}

/// Why a host-selection read is refused.
///
/// The caller drops the client's destination descriptor without sending it to
/// the host for every variant, so the client observes end-of-file.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Refusal {
    /// The host has no selection of this kind.
    NoSelection,
    /// The offer does not carry the requested MIME type.
    Unrepresentable,
    /// The offer advertised to the client has been replaced.
    Stale,
}

impl Refusal {
    #[must_use]
    pub(crate) const fn as_str(self) -> &'static str {
        match self {
            Self::NoSelection => "the host has no selection of that kind",
            Self::Unrepresentable => "the host's selection does not offer that mime type",
            Self::Stale => "the host replaced that selection before it could be read",
        }
    }
}

impl fmt::Display for Refusal {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "selection: {}", self.as_str())
    }
}

impl Error for Refusal {}

/// Maps one lunette seat to the host's clipboard and primary selection.
///
/// The bridge seat is chosen by Lua policy; other seats keep their selections in
/// lunette.
pub(crate) struct SelectionBridge {
    seat: Option<SeatId>,
    host: Option<Box<dyn HostSelection>>,
    /// The latest host offer for each selection kind.
    offers: [Option<HostOffer>; 2],
    /// Whether lunette owns each selection on the host.
    ///
    /// The data-control protocols clear a selection without checking its owner,
    /// so the bridge withdraws a selection it published and no other.
    published: [bool; 2],
}

impl SelectionBridge {
    pub(crate) fn new(seat: Option<SeatId>, host: Option<Box<dyn HostSelection>>) -> Self {
        Self {
            seat,
            host,
            offers: [None, None],
            published: [false, false],
        }
    }

    pub(crate) const fn seat(&self) -> Option<SeatId> {
        self.seat
    }

    pub(crate) fn bridges(&self, seat: SeatId) -> bool {
        self.seat == Some(seat)
    }

    /// Changes the bridged seat and reports the old and new seats.
    ///
    /// The caller processes the withdrawn seat before the adopted seat: it removes
    /// compositor-owned offers from the old seat, then advertises or clears host
    /// offers on the new seat. Returns `None` when no seat changes.
    pub(crate) fn rebind(&mut self, seat: Option<SeatId>) -> Option<Rebind> {
        if self.seat == seat {
            return None;
        }
        let withdrawn = match seat {
            Some(seat) => self.seat.replace(seat),
            None => self.seat.take(),
        };
        Some(Rebind {
            withdrawn,
            adopted: seat,
        })
    }

    pub(crate) fn remember(&mut self, offer: HostOffer) {
        let index = offer.kind.index();
        self.offers[index] = Some(offer);
    }

    pub(crate) fn forget(&mut self, kind: SelectionKind) {
        self.offers[kind.index()] = None;
    }

    pub(crate) fn offer(&self, kind: SelectionKind) -> Option<&HostOffer> {
        self.offers[kind.index()].as_ref()
    }

    /// Validates a client request against the current host offer.
    ///
    /// This pure operation rejects a cleared, replaced, or MIME-incompatible
    /// offer before any descriptor is sent to the host. `made_from` identifies
    /// the offer advertised to the client.
    pub(crate) fn resolve(
        &self,
        made_from: &HostOffer,
        mime: &str,
    ) -> Result<(SelectionKind, OfferId, MimeType), Refusal> {
        let Some(current) = self.offer(made_from.kind) else {
            return Err(Refusal::NoSelection);
        };
        if current.offer != made_from.offer {
            return Err(Refusal::Stale);
        }
        if !current.carries(mime) {
            return Err(Refusal::Unrepresentable);
        }
        let mime = MimeType::new(mime).ok_or(Refusal::Unrepresentable)?;
        Ok((made_from.kind, current.offer, mime))
    }

    pub(crate) fn host(&self) -> Option<&dyn HostSelection> {
        self.host.as_deref()
    }

    /// Publishes a lunette-owned selection and records its ownership.
    pub(crate) fn publish_to_host(&mut self, kind: SelectionKind, mimes: &[MimeType]) {
        let Some(host) = self.host.as_deref() else {
            return;
        };
        host.publish(kind, mimes);
        self.published[kind.index()] = true;
    }

    /// Withdraws a selection that lunette published.
    ///
    /// Clearing an unowned host selection would destroy another application's
    /// clipboard contents.
    pub(crate) fn withdraw_from_host(&mut self, kind: SelectionKind) {
        if !self.published[kind.index()] {
            return;
        }
        self.published[kind.index()] = false;
        if let Some(host) = self.host.as_deref() {
            host.withdraw(kind);
        }
    }

    pub(crate) const fn host_took_back(&mut self, kind: SelectionKind) {
        self.published[kind.index()] = false;
    }

    /// Clears host state after the host connection ends.
    pub(crate) fn lose_host(&mut self) {
        self.host = None;
        self.offers = [None, None];
        self.published = [false, false];
    }
}

/// Describes a bridge transition in processing order.
///
/// The caller withdraws compositor-owned offers from `withdrawn` before it
/// advertises or clears host offers on `adopted`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct Rebind {
    pub(crate) withdrawn: Option<SeatId>,
    pub(crate) adopted: Option<SeatId>,
}

impl fmt::Debug for SelectionBridge {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("SelectionBridge")
            .field("seat", &self.seat)
            .field("host", &self.host.is_some())
            .field("offers", &self.offers)
            .finish()
    }
}
