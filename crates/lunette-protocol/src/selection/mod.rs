//! Linux-only: the vocabulary and seam of clipboard and primary-selection
//! bridging between the compositor and the host desktop.
//!
//! [`HostSelectionSource`] opens the host connection. The compositor drives the
//! resulting [`HostSelection`] and receives [`HostEvent`]s through a bounded
//! queue. Selection content never crosses this boundary: a transfer passes the
//! file descriptor between the processes that own the bytes, and a rejected
//! request returns its descriptor to the caller.
//!
//! MIME types compare byte for byte, and no encoding is substituted.

mod host;

use std::{
    fmt,
    num::NonZeroU64,
    os::fd::OwnedFd,
    sync::{
        Arc,
        atomic::{AtomicU64, Ordering},
    },
};

use lunette_luau::closed_set;

#[cfg(any(test, feature = "test-fakes"))]
pub use crate::selection::host::{FakeHost, FakeHostSource, HostCall};
pub use crate::selection::host::{
    HostEvent, HostEvents, HostSelection, HostSelectionSource, HostStartError, RejectReason,
    Rejected,
};

closed_set! {
    /// Identifies a seat's clipboard or primary selection.
    #[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
    pub enum SelectionKind {
        /// What an explicit copy puts on the clipboard.
        Clipboard = "clipboard",
        /// What selecting text puts on the middle-click selection.
        Primary = "primary",
    }
}

impl SelectionKind {
    /// The kind's position in a two-element array indexed by kind, such as a
    /// bridge's per-kind offers.
    #[must_use]
    pub const fn index(self) -> usize {
        match self {
            Self::Clipboard => 0,
            Self::Primary => 1,
        }
    }
}

/// A MIME type advertised by a selection source.
///
/// The selection protocols require MIME types to compare byte for byte.
#[derive(Clone, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct MimeType(String);

impl MimeType {
    /// Rejects an empty MIME type or one with surrounding whitespace.
    ///
    /// Later requests compare the stored value byte for byte with the advertised
    /// value.
    #[must_use]
    pub fn new(name: impl Into<String>) -> Option<Self> {
        let name = name.into();
        (!name.is_empty() && name.trim().len() == name.len()).then_some(Self(name))
    }

    #[must_use]
    pub fn as_str(&self) -> &str {
        &self.0
    }

    #[must_use]
    pub fn into_string(self) -> String {
        self.0
    }
}

impl fmt::Display for MimeType {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.0)
    }
}

/// Identifies the host offer used for a transfer.
///
/// The bridge compares this identifier with the current offer before sending a
/// descriptor, so a client-held offer cannot read a replacement selection.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct OfferId(NonZeroU64);

impl OfferId {
    #[must_use]
    pub const fn get(self) -> u64 {
        self.0.get()
    }
}

impl fmt::Display for OfferId {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "offer {}", self.0)
    }
}

/// Mints [`OfferId`] values from a monotonic counter.
#[derive(Debug)]
pub struct OfferCounter(AtomicU64);

impl OfferCounter {
    #[must_use]
    pub const fn new() -> Self {
        Self(AtomicU64::new(1))
    }

    /// Returns the next identifier, saturating at the maximum value.
    ///
    /// Wrapping would allow an old offer to compare equal to a later offer.
    pub fn next(&self) -> OfferId {
        let raw = self.0.fetch_add(1, Ordering::Relaxed);
        match NonZeroU64::new(raw) {
            Some(raw) => OfferId(raw),
            None => {
                self.0.store(u64::MAX, Ordering::Relaxed);
                OfferId(NonZeroU64::MAX)
            }
        }
    }
}

impl Default for OfferCounter {
    fn default() -> Self {
        Self::new()
    }
}

/// A host offer re-advertised to lunette clients.
///
/// Smithay stores this value as selection user data. A later receive request
/// supplies the same value, allowing the bridge to reject a replaced offer.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct HostOffer {
    pub kind: SelectionKind,
    pub offer: OfferId,
    /// The host-advertised MIME list, preserving its order and spelling.
    pub mimes: Arc<[MimeType]>,
}

impl HostOffer {
    /// The MIME list as the strings a selection source advertises.
    #[must_use]
    pub fn mime_strings(&self) -> Vec<String> {
        self.mimes
            .iter()
            .map(|mime| mime.as_str().to_owned())
            .collect()
    }

    /// Whether this offer carries a type, by exact match.
    #[must_use]
    pub fn carries(&self, mime: &str) -> bool {
        self.mimes.iter().any(|carried| carried.as_str() == mime)
    }
}

/// A host-selection read request with its destination descriptor.
///
/// `pipe` remains owned by this request until [`HostSelection::read`] accepts it.
/// A rejected request returns the complete value in [`Rejected`], so the caller
/// closes the descriptor by dropping the request.
#[derive(Debug)]
pub struct HostRead {
    pub kind: SelectionKind,
    pub offer: OfferId,
    pub mime: MimeType,
    pub pipe: OwnedFd,
}

#[cfg(test)]
#[expect(
    clippy::expect_used,
    reason = "a failed expectation is how a test reports a failure; the ban is on production code"
)]
mod tests {
    use pretty_assertions::assert_eq;

    use super::*;

    #[test]
    fn a_mime_type_rejects_what_no_source_could_be_asked_for() {
        assert_eq!(MimeType::new(""), None);
        assert_eq!(MimeType::new("   "), None);
        assert_eq!(
            MimeType::new("text/plain").map(MimeType::into_string),
            Some("text/plain".to_owned())
        );
    }

    #[test]
    fn a_mime_type_is_matched_byte_for_byte() {
        let held = HostOffer {
            kind: SelectionKind::Clipboard,
            offer: OfferCounter::new().next(),
            mimes: [MimeType::new("UTF8_STRING").expect("a non-empty mime type")].into(),
        };

        assert!(held.carries("UTF8_STRING"));
        assert!(!held.carries("utf8_string"));
    }

    #[test]
    fn offer_identifiers_never_repeat() {
        let counter = OfferCounter::new();
        let issued: Vec<OfferId> = (0..8).map(|_| counter.next()).collect();

        for pair in issued.windows(2) {
            assert!(
                pair[1] > pair[0],
                "{:?} did not advance past {:?}",
                pair[1],
                pair[0]
            );
        }
    }
}
