//! The capture worker's heartbeat, which the sources read so that a worker
//! that stops responding cannot hold the user's input.
//!
//! The worker beats each time it takes a message or wakes for its watchdog.
//! A source that finds the heartbeat stale while it withholds the devices
//! returns them to the host, and reports the end of capture for the worker to
//! read if it recovers. Death needs no heartbeat: the worker's inbox closes,
//! which every source already notices.

use std::{
    sync::{
        Arc,
        atomic::{AtomicU64, Ordering},
    },
    time::{Duration, Instant},
};

/// How long the worker may go without beating before the sources take it for
/// hung. The worker wakes at least every tenth of a second, so only a worker
/// stuck in one call goes this long.
pub const WORKER_TIMEOUT: Duration = Duration::from_secs(2);

/// When the worker last beat, shared between the worker and the sources.
#[derive(Clone, Debug)]
pub struct Heartbeat(Arc<Beat>);

#[derive(Debug)]
struct Beat {
    origin: Instant,
    /// Nanoseconds from `origin` to the last beat.
    last: AtomicU64,
    timeout: Duration,
}

impl Heartbeat {
    /// A heartbeat that last beat at `now`, and goes stale `timeout` after a
    /// beat.
    pub(crate) fn new(now: Instant, timeout: Duration) -> Self {
        Self(Arc::new(Beat {
            origin: now,
            last: AtomicU64::new(0),
            timeout,
        }))
    }

    /// Records that the worker is responding at `now`.
    pub(crate) fn beat(&self, now: Instant) {
        let since = now.saturating_duration_since(self.0.origin);
        let nanos = u64::try_from(since.as_nanos()).unwrap_or(u64::MAX);
        self.0.last.fetch_max(nanos, Ordering::AcqRel);
    }

    /// Whether the worker has not beaten for the timeout at `now`.
    pub(crate) fn stale(&self, now: Instant) -> bool {
        let last = self.0.origin + Duration::from_nanos(self.0.last.load(Ordering::Acquire));
        now.saturating_duration_since(last) >= self.0.timeout
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_heartbeat_goes_stale_a_timeout_after_its_last_beat() {
        let start = Instant::now();
        let heartbeat = Heartbeat::new(start, WORKER_TIMEOUT);
        assert!(!heartbeat.stale(start + WORKER_TIMEOUT - Duration::from_millis(1)));
        assert!(heartbeat.stale(start + WORKER_TIMEOUT));

        heartbeat.beat(start + Duration::from_secs(5));
        assert!(!heartbeat.stale(start + Duration::from_secs(6)));
        assert!(heartbeat.stale(start + Duration::from_secs(7)));
    }

    #[test]
    fn a_late_beat_never_moves_the_heartbeat_back() {
        let start = Instant::now();
        let heartbeat = Heartbeat::new(start, WORKER_TIMEOUT);
        heartbeat.beat(start + Duration::from_secs(5));
        heartbeat.beat(start + Duration::from_secs(1));
        assert!(!heartbeat.stale(start + Duration::from_secs(6)));
    }

    #[test]
    fn clones_share_one_heartbeat() {
        let start = Instant::now();
        let heartbeat = Heartbeat::new(start, WORKER_TIMEOUT);
        let seen = heartbeat.clone();
        heartbeat.beat(start + Duration::from_secs(10));
        assert!(!seen.stale(start + Duration::from_secs(11)));
    }
}
