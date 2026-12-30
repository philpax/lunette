//! Keeps input that capture delivered before it ended from reaching the host
//! after it.
//!
//! The capture worker releases what injection holds as capture ends, and the
//! devices go back to the host. The frame thread may still be handling presses
//! that capture delivered before then, and after a stall it has yet to read
//! them. Injecting such a press would type or click beside the user's own
//! input, so injection stays closed from the end of capture until the frame
//! that applied the end is over.

use std::sync::atomic::{AtomicU64, Ordering};

/// Whether injection reaches the host, shared by the capture worker, which
/// closes it, and the frame thread, which opens it again.
#[derive(Debug, Default)]
pub struct InjectionGate {
    /// How many times the gate has closed.
    closed: AtomicU64,
    /// Which of those the frame thread has applied the end of capture for.
    applied: AtomicU64,
    /// Which of those the gate has opened again after.
    opened: AtomicU64,
}

impl InjectionGate {
    #[must_use]
    pub const fn new() -> Self {
        Self {
            closed: AtomicU64::new(0),
            applied: AtomicU64::new(0),
            opened: AtomicU64::new(0),
        }
    }

    pub fn close(&self) {
        self.closed.fetch_add(1, Ordering::AcqRel);
    }

    #[must_use]
    pub fn is_open(&self) -> bool {
        self.opened.load(Ordering::Acquire) == self.closed.load(Ordering::Acquire)
    }

    /// The frame thread has read everything that capture delivered before it
    /// ended. The gate opens once the frame that handles it is over.
    pub fn end_applied(&self) {
        self.applied
            .store(self.closed.load(Ordering::Acquire), Ordering::Release);
    }

    /// The frame is over. A gate that closed since the frame thread last read
    /// what capture delivered stays closed.
    pub fn frame_ended(&self) {
        self.opened
            .store(self.applied.load(Ordering::Acquire), Ordering::Release);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_gate_opens_only_after_the_frame_that_applied_the_end() {
        let gate = InjectionGate::new();
        assert!(gate.is_open());

        gate.close();
        gate.frame_ended();
        assert!(!gate.is_open(), "the frame that stalled read no end");

        gate.end_applied();
        assert!(!gate.is_open(), "the frame still handles what came before");
        gate.frame_ended();
        assert!(gate.is_open());
    }

    #[test]
    fn an_end_during_the_frame_that_applied_another_keeps_the_gate_closed() {
        let gate = InjectionGate::new();
        gate.close();
        gate.end_applied();
        gate.close();
        gate.frame_ended();
        assert!(!gate.is_open());
    }
}
