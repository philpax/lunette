//! Linux-only: handles termination signals with `sigaction`.
//!
//! Turns the first Ctrl+C, `SIGTERM`, or `SIGHUP` into LÖVR's quit event, so
//! the session saves its state as it does when the user quits from the menu.
//! The second of the same signal ends the process at once, so a session that
//! hangs can still be stopped from a terminal.

use std::{
    io, mem, ptr,
    sync::atomic::{AtomicBool, Ordering},
};

use lunette_lovr::raw::{
    DisplayType_DISPLAY_WINDOW, Event, EventType_EVENT_QUIT, QuitEvent, lovrEventPush,
};
use tracing::{info, warn};

const SIGNALS: [libc::c_int; 3] = [libc::SIGINT, libc::SIGTERM, libc::SIGHUP];

static REQUESTED: AtomicBool = AtomicBool::new(false);

extern "C" fn request(_signal: libc::c_int) {
    REQUESTED.store(true, Ordering::Relaxed);
}

/// Handles the termination signals from here on.
///
/// A signal that the process was started to ignore, as `nohup` does with `SIGHUP`, stays ignored.
/// Spawned applications start with the default handling, because `exec` resets handlers.
pub(crate) fn install() {
    for signal in SIGNALS {
        if let Err(error) = handle(signal) {
            warn!("signals: could not handle signal {signal}: {error}; it ends lunette unsaved");
        }
    }
}

fn handle(signal: libc::c_int) -> io::Result<()> {
    // SAFETY: zero is valid for every field of `sigaction`, and `sigemptyset` initialises the mask.
    let mut action: libc::sigaction = unsafe { mem::zeroed() };
    let handler: extern "C" fn(libc::c_int) = request;
    action.sa_sigaction = handler as libc::sighandler_t;
    // The first signal restores the default action, which the second then takes.
    action.sa_flags = libc::SA_RESTART | libc::SA_RESETHAND;
    // SAFETY: both structures are live for the calls, and the handler only stores to an atomic, which is
    // async-signal-safe.
    unsafe {
        libc::sigemptyset(&raw mut action.sa_mask);
        let mut current: libc::sigaction = mem::zeroed();
        if libc::sigaction(signal, ptr::null(), &raw mut current) != 0 {
            return Err(io::Error::last_os_error());
        }
        if current.sa_sigaction == libc::SIG_IGN {
            return Ok(());
        }
        if libc::sigaction(signal, &raw const action, ptr::null_mut()) != 0 {
            return Err(io::Error::last_os_error());
        }
    }
    Ok(())
}

/// Pushes a quit event for a signal that arrived since the last call.
///
/// # Safety
///
/// LÖVR's event module is initialised, and the caller is on the thread that polls its events.
pub(crate) unsafe fn deliver() {
    if !REQUESTED.swap(false, Ordering::Relaxed) {
        return;
    }
    info!("a signal asked lunette to stop; the session is quitting");
    // SAFETY: zero is a valid event, and construction overwrites the quit fields.
    let mut event: Event = unsafe { mem::zeroed() };
    event.type_ = EventType_EVENT_QUIT;
    event.data.quit = QuitEvent {
        status: 0,
        display: DisplayType_DISPLAY_WINDOW,
    };
    // SAFETY: the caller guarantees an initialised event module, and the event holds no pointers.
    unsafe { lovrEventPush(event) };
}
