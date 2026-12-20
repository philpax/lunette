//! Windows-only: keeps the host from sleeping or blanking its displays while
//! capture withholds the input that Windows measures idleness by.

use ::windows::Win32::System::Power::{
    ES_CONTINUOUS, ES_DISPLAY_REQUIRED, ES_SYSTEM_REQUIRED, SetThreadExecutionState,
};

use crate::input_capture::source::{IdleInhibitor, InhibitError};

/// Requires the system and the display through the calling thread's
/// execution state.
///
/// The state belongs to the thread that sets it, so both methods must run on
/// one thread, which the capture worker guarantees.
#[derive(Clone, Copy, Debug, Default)]
pub struct WindowsInhibitor;

impl IdleInhibitor for WindowsInhibitor {
    fn inhibit(&mut self) -> Result<(), InhibitError> {
        // SAFETY: sets the calling thread's execution state.
        let previous = unsafe {
            SetThreadExecutionState(ES_CONTINUOUS | ES_DISPLAY_REQUIRED | ES_SYSTEM_REQUIRED)
        };
        if previous.0 == 0 {
            return Err(InhibitError {
                message: "Windows refused to require the system and the display".to_owned(),
            });
        }
        Ok(())
    }

    fn allow(&mut self) {
        // SAFETY: clears the calling thread's requirements.
        unsafe { SetThreadExecutionState(ES_CONTINUOUS) };
    }
}
