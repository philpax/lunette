//! Linux-only: the bitmaps an event device reports its capabilities and its
//! held keys in.

use std::{ffi::c_ulong, fmt, ops::RangeInclusive};

use crate::{
    hid::evdev::{ABS_CNT, EV_CNT, KEY_CNT, LED_CNT, REL_CNT},
    input_capture::event::Held,
};

/// The event types a device reports.
pub(crate) type EventBits = Bits<{ words(EV_CNT) }>;
/// Key and button codes: the ones a device reports, or the ones held.
pub(crate) type KeyBits = Bits<{ words(KEY_CNT) }>;
/// The relative axes a device reports.
pub(crate) type RelBits = Bits<{ words(REL_CNT) }>;
/// The absolute axes a device reports.
pub(crate) type AbsBits = Bits<{ words(ABS_CNT) }>;

/// The LEDs lit on a device.
pub(crate) type LedBits = Bits<{ words(LED_CNT) }>;

/// What a device reports it can emit.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) struct Capabilities {
    pub(crate) events: EventBits,
    pub(crate) keys: KeyBits,
    pub(crate) relative: RelBits,
    pub(crate) absolute: AbsBits,
}

/// A kernel bitmap of `WORDS` `unsigned long`s, as `EVIOCGBIT` and `EVIOCGKEY`
/// write it.
///
/// The kernel keeps bit `n` in word `n / BITS`, in the machine's byte order, so
/// the bitmap is read as words: read as bytes, its bits would be out of place
/// on a big-endian host.
#[derive(Clone, Copy, PartialEq, Eq)]
#[repr(transparent)]
pub(crate) struct Bits<const WORDS: usize>([c_ulong; WORDS]);

impl<const WORDS: usize> Bits<WORDS> {
    pub(crate) const EMPTY: Self = Self([0; WORDS]);

    #[cfg(test)]
    pub(crate) fn from_codes(codes: impl IntoIterator<Item = u16>) -> Self {
        let mut bits = Self::EMPTY;
        for code in codes {
            bits.set(code, true);
        }
        bits
    }

    pub(crate) fn contains(&self, code: u16) -> bool {
        let (word, bit) = position(code);
        self.0.get(word).is_some_and(|word| word & bit != 0)
    }

    pub(crate) fn any_in(&self, codes: RangeInclusive<u16>) -> bool {
        codes.into_iter().any(|code| self.contains(code))
    }

    /// Sets or clears one code. A code beyond the bitmap is not one the kernel
    /// reports, so it is ignored.
    pub(crate) fn set(&mut self, code: u16, on: bool) {
        let (word, bit) = position(code);
        if let Some(word) = self.0.get_mut(word) {
            if on {
                *word |= bit;
            } else {
                *word &= !bit;
            }
        }
    }

    pub(crate) fn is_empty(&self) -> bool {
        self.0.iter().all(|word| *word == 0)
    }

    /// The codes set, in ascending order.
    pub(crate) fn codes(&self) -> impl Iterator<Item = u16> + '_ {
        (0..=u16::MAX)
            .take(WORDS * WORD_BITS)
            .filter(|code| self.contains(*code))
    }
}

impl KeyBits {
    /// The codes that capture delivers as keys or mouse buttons, without the
    /// touch, tool, and other button codes that a mouse with a touch surface
    /// or an MMO mouse also reports.
    pub(crate) fn capturable(&self) -> Self {
        let mut kept = Self::EMPTY;
        for code in self.codes().filter(|code| Held::from_code(*code).is_some()) {
            kept.set(code, true);
        }
        kept
    }
}

impl<const WORDS: usize> Default for Bits<WORDS> {
    fn default() -> Self {
        Self::EMPTY
    }
}

impl<const WORDS: usize> fmt::Debug for Bits<WORDS> {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_set().entries(self.codes()).finish()
    }
}

const WORD_BITS: usize = c_ulong::BITS as usize;

/// The words a bitmap of `count` bits takes.
const fn words(count: u16) -> usize {
    (count as usize).div_ceil(WORD_BITS)
}

/// The word that holds `code`, and the mask of its bit there.
fn position(code: u16) -> (usize, c_ulong) {
    let code = usize::from(code);
    (code / WORD_BITS, 1 << (code % WORD_BITS))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_key_bitmap_has_the_size_the_kernel_writes() {
        // `KEY_CNT` bits are 96 bytes whatever the word size.
        assert_eq!(size_of::<KeyBits>(), 96);
    }

    #[test]
    fn codes_set_and_clear_across_words() {
        let mut bits = KeyBits::from_codes([0, 30, 64, 0x110, 0x2ff]);
        assert!(bits.contains(0x110));
        assert!(bits.any_in(0x100..=0x117));
        bits.set(0x110, false);
        assert!(!bits.contains(0x110));
        assert_eq!(bits.codes().collect::<Vec<_>>(), [0, 30, 64, 0x2ff]);
        assert!(!bits.is_empty());
    }

    #[test]
    fn a_code_beyond_the_bitmap_is_never_set() {
        let mut bits = RelBits::EMPTY;
        bits.set(u16::MAX, true);
        assert!(bits.is_empty());
        assert!(!bits.contains(u16::MAX));
    }
}
