//! Linux-only: gives the host its input back when lunette crashes.
//!
//! The kernel drops an evdev grab, removes a uinput device, and closes a
//! socket once the last descriptor closes. A process that dumps core keeps its
//! descriptors until the dump is written, which can take many seconds, and
//! every thread that could release capture is already stopped. A handler for
//! the signals that dump core therefore closes the registered descriptors
//! first, then hands the signal to the handler it replaced.
//!
//! The handler reads atomics and makes system calls only, because a signal can
//! arrive while any lock is held. It runs on the thread's alternate signal
//! stack, which the Rust runtime gives every thread it starts, so it also runs
//! when a stack overflows.

use std::{
    ffi::{c_int, c_void},
    fs::File,
    mem,
    os::fd::{AsRawFd, RawFd},
    ptr,
    sync::atomic::{AtomicI32, AtomicPtr, Ordering},
};

use parking_lot::Mutex;
use tracing::warn;

/// What the host gets back when a descriptor closes, in the order a crash
/// closes them: the host sees injected keys released before the devices that
/// the user types on return.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Returns {
    /// Host injection's devices, which release what they hold as they go.
    Injection,
    /// Devices or a portal session that capture withholds from the host.
    Capture,
}

/// Has a crash close a descriptor for as long as this lives.
///
/// The owner drops it before the descriptor closes, so that a crash never
/// closes a later descriptor with the same number.
#[derive(Debug)]
pub struct CloseOnCrash {
    slot: Option<&'static AtomicI32>,
}

impl CloseOnCrash {
    /// Registers an open descriptor, and puts the crash handler in front of
    /// whatever handles the fatal signals now.
    #[must_use]
    pub fn new(fd: RawFd, returns: Returns) -> Self {
        install();
        let slots: &'static [AtomicI32] = match returns {
            Returns::Injection => &INJECTION,
            Returns::Capture => &CAPTURE,
        };
        let slot = slots.iter().find(|slot| {
            slot.compare_exchange(EMPTY, fd, Ordering::AcqRel, Ordering::Relaxed)
                .is_ok()
        });
        if slot.is_none() {
            warn!(
                "crash handler: too many input devices are open, so the host gets one of them back only once a crashed lunette has exited"
            );
        }
        Self { slot }
    }
}

impl Drop for CloseOnCrash {
    fn drop(&mut self) {
        if let Some(slot) = self.slot {
            slot.store(EMPTY, Ordering::Release);
        }
    }
}

/// An open file that a crash closes.
#[derive(Debug)]
pub struct CrashClosedFile {
    // Dropped before the file, as `CloseOnCrash` asks.
    _registration: CloseOnCrash,
    file: File,
}

impl CrashClosedFile {
    #[must_use]
    pub fn new(file: File, returns: Returns) -> Self {
        Self {
            _registration: CloseOnCrash::new(file.as_raw_fd(), returns),
            file,
        }
    }

    #[must_use]
    pub const fn file(&self) -> &File {
        &self.file
    }
}

/// Every signal whose default action dumps core.
pub const FATAL_SIGNALS: [c_int; 10] = [
    libc::SIGQUIT,
    libc::SIGILL,
    libc::SIGTRAP,
    libc::SIGABRT,
    libc::SIGBUS,
    libc::SIGFPE,
    libc::SIGSEGV,
    libc::SIGXCPU,
    libc::SIGXFSZ,
    libc::SIGSYS,
];

/// A slot that names no descriptor.
const EMPTY: RawFd = -1;

/// Three uinput devices, or one Wayland connection, with room for a provider
/// that opens while the last one closes.
static INJECTION: [AtomicI32; 8] = [const { AtomicI32::new(EMPTY) }; 8];

/// One slot for each open event device. A desktop has a few dozen at most.
static CAPTURE: [AtomicI32; 128] = [const { AtomicI32::new(EMPTY) }; 128];

/// What handled each of [`FATAL_SIGNALS`] before this handler, or null once
/// the handler has put it back.
static PREVIOUS: [AtomicPtr<libc::sigaction>; FATAL_SIGNALS.len()] =
    [const { AtomicPtr::new(ptr::null_mut()) }; FATAL_SIGNALS.len()];

/// Serialises installation, which the handler never does.
static INSTALLING: Mutex<()> = Mutex::new(());

/// Puts the handler in front of each fatal signal's current one. Runs for each
/// registration, because a library can install a handler of its own after an
/// earlier one.
fn install() {
    let _installing = INSTALLING.lock();
    for (signal, previous) in FATAL_SIGNALS.into_iter().zip(&PREVIOUS) {
        // SAFETY: `sigaction` is plain data, for which zeroes are a valid
        // value: the default action with no flags and an empty mask.
        let mut current: libc::sigaction = unsafe { mem::zeroed() };
        // SAFETY: a null action only reads the current one, into a live local.
        let answer = unsafe { libc::sigaction(signal, ptr::null(), &raw mut current) };
        // A process that ignores the signal survives it, so there is nothing
        // to give back.
        if answer < 0
            || current.sa_sigaction == handler_address()
            || current.sa_sigaction == libc::SIG_IGN
        {
            continue;
        }
        // Never freed, because the handler can read it at any moment. Only
        // another library's handler makes a second one.
        previous.store(Box::into_raw(Box::new(current)), Ordering::Release);

        // SAFETY: as above.
        let mut ours: libc::sigaction = unsafe { mem::zeroed() };
        ours.sa_sigaction = handler_address();
        ours.sa_flags = libc::SA_SIGINFO | libc::SA_ONSTACK;
        // SAFETY: both calls read and write live locals, and `on_fatal_signal`
        // has the signature that `SA_SIGINFO` asks for.
        let answer = unsafe {
            libc::sigfillset(&raw mut ours.sa_mask);
            libc::sigaction(signal, &raw const ours, ptr::null_mut())
        };
        if answer < 0 {
            warn!(
                signal,
                "crash handler: could not be installed, so the host gets its input back only once a crashed lunette has exited"
            );
        }
    }
}

fn handler_address() -> libc::sighandler_t {
    on_fatal_signal as extern "C" fn(c_int, *mut libc::siginfo_t, *mut c_void) as libc::sighandler_t
}

/// Closes every registered descriptor, puts the previous handlers back, and
/// sends the signal again for the one it had. The signal stays blocked until
/// this returns, so the previous handler starts from the interrupted
/// instruction with the original signal information, as if this one had never
/// run.
extern "C" fn on_fatal_signal(signal: c_int, info: *mut libc::siginfo_t, _context: *mut c_void) {
    for slot in INJECTION.iter().chain(&CAPTURE) {
        // Left in the slot, so a second thread that crashes meanwhile closes
        // what this one has not reached rather than ending the process early.
        let fd = slot.load(Ordering::Acquire);
        if fd != EMPTY {
            // SAFETY: closing a descriptor touches no memory. Its owner never
            // uses it again, because the process ends.
            unsafe { libc::close(fd) };
        }
    }

    // Every signal gets its previous handler back, because nothing is left to
    // close. The Rust runtime reports a stack overflow and then aborts, all on
    // an alternate stack that barely holds two signal frames, so this handler
    // must not run again for the abort.
    for (fatal, previous) in FATAL_SIGNALS.into_iter().zip(&PREVIOUS) {
        // SAFETY: `sigaction` is async-signal-safe, and it reads and writes
        // live locals. `previous` is null or points to an action that is never
        // freed, and a zeroed action is the default one.
        unsafe {
            let mut current: libc::sigaction = mem::zeroed();
            libc::sigaction(fatal, ptr::null(), &raw mut current);
            // A library's handler in front of this one stays, and can still
            // hand its signal back here.
            if fatal != signal && current.sa_sigaction != handler_address() {
                continue;
            }
            // Taken once, so a previous handler that itself hands the signal
            // back here meets the default action rather than a loop.
            let previous = previous.swap(ptr::null_mut(), Ordering::AcqRel);
            let action = if previous.is_null() {
                mem::zeroed()
            } else {
                *previous
            };
            libc::sigaction(fatal, &raw const action, ptr::null_mut());
        }
    }
    // SAFETY: both calls are async-signal-safe, and `info` is what the kernel
    // passed for this signal.
    unsafe {
        // `raise` would replace the fault address that the Rust runtime
        // recognises a stack overflow by.
        let sent = libc::syscall(
            libc::SYS_rt_tgsigqueueinfo,
            libc::getpid(),
            libc::gettid(),
            signal,
            info,
        );
        if sent < 0 {
            libc::raise(signal);
        }
    }
}
