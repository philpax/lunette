//! Linux-only: the monotonic clock that evdev and libei stamp their events
//! with, and its conversion to the [`Instant`]s the capture worker reads.
//!
//! An event's own time, rather than the time the worker handles it, decides
//! how long a key was held, so a backlog in the worker cannot turn a long press
//! into a tap. [`Instant`] reads `CLOCK_MONOTONIC` on Linux, so a reading of
//! both clocks taken together relates any monotonic stamp to an `Instant`.

use std::time::{Duration, Instant};

/// A reading of `CLOCK_MONOTONIC`.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, PartialOrd, Ord)]
pub(crate) struct MonotonicTime(Duration);

impl MonotonicTime {
    pub(crate) const fn new(since_boot: Duration) -> Self {
        Self(since_boot)
    }

    /// The clock now.
    pub(crate) fn now() -> Self {
        let mut time = libc::timespec {
            tv_sec: 0,
            tv_nsec: 0,
        };
        // SAFETY: `time` is a live local the call writes. `CLOCK_MONOTONIC`
        // exists on every Linux, so the call cannot fail; a zero reading would
        // only make every stamp convert to the reading's `Instant`.
        unsafe { libc::clock_gettime(libc::CLOCK_MONOTONIC, &raw mut time) };
        Self(Duration::new(
            u64::try_from(time.tv_sec).unwrap_or(0),
            u32::try_from(time.tv_nsec).unwrap_or(0),
        ))
    }
}

/// The two clocks read together.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct ClockReference {
    instant: Instant,
    monotonic: MonotonicTime,
}

impl ClockReference {
    pub(crate) const fn new(instant: Instant, monotonic: MonotonicTime) -> Self {
        Self { instant, monotonic }
    }

    pub(crate) fn now() -> Self {
        Self::new(Instant::now(), MonotonicTime::now())
    }

    /// The `Instant` the reference was read at.
    #[cfg(test)]
    pub(crate) const fn instant(&self) -> Instant {
        self.instant
    }

    /// The monotonic reading taken with the `Instant`.
    pub(crate) const fn monotonic(&self) -> MonotonicTime {
        self.monotonic
    }

    /// The `Instant` of a stamp. A zero stamp, which a sender that sets no time
    /// gives, and a stamp after the reference, which a sender on another clock
    /// gives, both convert to the reference itself, so neither stretches or
    /// shrinks a press by more than the time the stamp took to arrive.
    pub(crate) fn instant_of(&self, stamp: MonotonicTime) -> Instant {
        if stamp.0.is_zero() {
            return self.instant;
        }
        self.instant
            .checked_sub(self.monotonic.0.saturating_sub(stamp.0))
            .unwrap_or(self.instant)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn reference() -> (ClockReference, Instant) {
        let instant = Instant::now() + Duration::from_secs(60);
        (
            ClockReference::new(instant, MonotonicTime::new(Duration::from_secs(10))),
            instant,
        )
    }

    #[test]
    fn a_stamp_converts_to_the_same_distance_before_the_reference() {
        let (reference, instant) = reference();
        assert_eq!(
            reference.instant_of(MonotonicTime::new(Duration::from_millis(9_250))),
            instant - Duration::from_millis(750)
        );
    }

    #[test]
    fn a_zero_or_later_stamp_converts_to_the_reference() {
        let (reference, instant) = reference();
        assert_eq!(reference.instant_of(MonotonicTime::default()), instant);
        assert_eq!(
            reference.instant_of(MonotonicTime::new(Duration::from_secs(11))),
            instant
        );
    }

    #[test]
    fn the_monotonic_clock_moves_forward() {
        let first = MonotonicTime::now();
        assert!(MonotonicTime::now() >= first);
        assert!(first > MonotonicTime::default());
    }
}
