//! Windows-only: what lunette's injection holds down on the desktop.
//!
//! `SendInput` keeps no record of who pressed a key, and the desktop has one
//! keyboard and one pointer, so the record is one per process. The frame
//! thread presses and releases through it, and the capture worker releases
//! everything through it as capture ends, so neither releases a key twice.

use std::{collections::BTreeSet, sync::Arc};

use ::windows::core::Result;
use parking_lot::{Mutex, MutexGuard};
use tracing::warn;

use crate::{
    hid::InjectionGate,
    input_capture::{INJECTION_PATIENCE, InjectionHold},
    windows::input::{Button, ScanCode, send_button_release, send_key_release},
};

/// The keys and buttons whose press lunette sent and whose release it has not.
#[derive(Debug)]
pub(super) struct Held {
    pub(super) keys: BTreeSet<ScanCode>,
    pub(super) buttons: BTreeSet<Button>,
}

static GATE: InjectionGate = InjectionGate::new();

static HELD: Mutex<Held> = Mutex::new(Held {
    keys: BTreeSet::new(),
    buttons: BTreeSet::new(),
});

/// What injection holds, locked for a release, which goes out whether or not
/// capture has ended.
pub(super) fn held() -> MutexGuard<'static, Held> {
    HELD.lock()
}

/// What injection holds, locked for new input, or `None` between the end of
/// capture and the end of the frame that applied it. The caller sends while it
/// holds the lock, so the worker's release comes before or after the input.
pub(super) fn open() -> Option<MutexGuard<'static, Held>> {
    let held = HELD.lock();
    GATE.is_open().then_some(held)
}

/// The desktop's injection, as the capture worker and the frame loop reach it.
#[derive(Clone, Copy, Debug, Default)]
pub struct DesktopInjection;

impl DesktopInjection {
    #[must_use]
    pub fn shared() -> Arc<dyn InjectionHold> {
        Arc::new(Self)
    }

    /// The frame thread has read everything that capture delivered before it
    /// ended, so input reaches the desktop again once this frame is over.
    pub fn capture_end_applied(self) {
        GATE.end_applied();
    }

    /// The frame has sent its input.
    pub fn frame_ended(self) {
        GATE.frame_ended();
    }
}

impl InjectionHold for DesktopInjection {
    fn release(&self) {
        GATE.close();
        let Some(mut held) = HELD.try_lock_for(INJECTION_PATIENCE) else {
            warn!(
                "host input: the frame thread is inside a call to Windows, so injected keys stay held until it returns"
            );
            return;
        };
        for button in std::mem::take(&mut held.buttons) {
            report(send_button_release(button));
        }
        for key in std::mem::take(&mut held.keys) {
            report(send_key_release(key));
        }
    }
}

fn report(sent: Result<()>) {
    if let Err(error) = sent {
        warn!(%error, "host input: Windows refused to release injected input as capture ended");
    }
}
