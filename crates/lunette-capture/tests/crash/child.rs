//! The process that crashes. Its standard input is a socket to the parent, and
//! its standard output is the pipe that stands in for a device.

use std::{
    env,
    ffi::{c_int, c_void},
    hint, mem, process, ptr,
    sync::atomic::{AtomicPtr, Ordering},
    thread,
};

use lunette_capture::crash::{CloseOnCrash, FATAL_SIGNALS, Returns};

/// How the child crashes.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Case {
    /// Raises the signal.
    Raise(c_int),
    /// Raises the signal with nothing but the default action before the crash
    /// handler.
    RaiseUnhandled(c_int),
    /// Writes to [`FAULT_ADDRESS`].
    Fault,
    /// Overflows the stack of a thread.
    Overflow,
    /// Raises the signal after letting go of the device.
    RaiseAfterLettingGo(c_int),
    /// Raises the signal with a handler in front that hands it back to the
    /// crash handler.
    RaiseInACircle(c_int),
}

/// Where [`Case::Fault`] writes, which no process maps.
pub const FAULT_ADDRESS: usize = 0x10;

/// The argument that makes this binary a child.
const CHILD: &str = "--child";

/// The descriptor of the parent's socket.
const PARENT: c_int = 0;

/// The descriptor of the pipe that stands in for a device.
const DEVICE: c_int = 1;

impl Case {
    pub fn arguments(self) -> [String; 3] {
        let (name, signal) = match self {
            Self::Raise(signal) => ("raise", signal),
            Self::RaiseUnhandled(signal) => ("raise-unhandled", signal),
            Self::Fault => ("fault", 0),
            Self::Overflow => ("overflow", 0),
            Self::RaiseAfterLettingGo(signal) => ("raise-after-letting-go", signal),
            Self::RaiseInACircle(signal) => ("raise-in-a-circle", signal),
        };
        [CHILD.to_owned(), name.to_owned(), signal.to_string()]
    }
}

/// The case this process was started for, if it is a child.
pub fn requested() -> Option<Case> {
    let mut arguments = env::args().skip(1);
    if arguments.next()? != CHILD {
        return None;
    }
    let name = arguments.next()?;
    let signal = arguments.next()?.parse().ok()?;
    Some(match name.as_str() {
        "raise" => Case::Raise(signal),
        "raise-unhandled" => Case::RaiseUnhandled(signal),
        "fault" => Case::Fault,
        "overflow" => Case::Overflow,
        "raise-after-letting-go" => Case::RaiseAfterLettingGo(signal),
        "raise-in-a-circle" => Case::RaiseInACircle(signal),
        other => panic!("no case is named {other}"),
    })
}

pub fn run(case: Case) -> ! {
    leave_no_core();
    match case {
        Case::RaiseUnhandled(_) => {}
        // The Rust runtime's handler reports the overflow and then aborts.
        Case::Overflow => {
            handle(libc::SIGABRT, wait_for_parent);
        }
        _ => {
            for signal in FATAL_SIGNALS {
                handle(signal, wait_for_parent);
            }
        }
    }
    let device = CloseOnCrash::new(DEVICE, Returns::Capture);
    match case {
        Case::Raise(signal) | Case::RaiseUnhandled(signal) => raise(signal),
        Case::Fault => {
            // SAFETY: deliberately not: the write faults, which is the test.
            unsafe { ptr::write_volatile(FAULT_ADDRESS as *mut u8, 1) };
        }
        Case::Overflow => {
            let _ = thread::spawn(|| {
                shrink_alternate_stack();
                recurse(0)
            })
            .join();
        }
        Case::RaiseAfterLettingGo(signal) => {
            drop(device);
            raise(signal);
        }
        Case::RaiseInACircle(signal) => {
            let replaced = Box::new(handle(signal, hand_back));
            REPLACED.store(Box::into_raw(replaced), Ordering::Release);
            let _in_front_again = CloseOnCrash::new(DEVICE, Returns::Injection);
            raise(signal);
        }
    }
    process::exit(0);
}

/// Keeps the host's core dump handler out of the tests. The kernel starts no
/// handler for a process whose limit is one byte.
fn leave_no_core() {
    let mut limit = libc::rlimit {
        rlim_cur: 0,
        rlim_max: 0,
    };
    // SAFETY: both calls read or write the live local.
    unsafe {
        libc::getrlimit(libc::RLIMIT_CORE, &raw mut limit);
        limit.rlim_cur = limit.rlim_max.min(1);
        libc::setrlimit(libc::RLIMIT_CORE, &raw const limit);
    }
}

/// The room for the handlers of an overflow beside their signal frames. They
/// need about 700 bytes in a debug build, and 1100 if the crash handler runs
/// again for the abort.
const HANDLER_ROOM: usize = 900;

/// Leaves the thread's handlers little more than they need. The Rust runtime
/// makes an alternate stack of one size for most processors, although their
/// signal frames differ, so a handler that uses too much would fail only on
/// some.
fn shrink_alternate_stack() {
    // SAFETY: the calls read or write live locals, and the smaller stack lies
    // within the one that the runtime made and keeps until the thread ends.
    unsafe {
        let frame = libc::getauxval(libc::AT_MINSIGSTKSZ) as usize;
        let mut stack: libc::stack_t = mem::zeroed();
        libc::sigaltstack(ptr::null(), &raw mut stack);
        stack.ss_size = stack.ss_size.min(2 * frame + HANDLER_ROOM);
        assert_eq!(
            libc::sigaltstack(&raw const stack, ptr::null_mut()),
            0,
            "the thread takes the smaller alternate stack"
        );
    }
}

type Handler = extern "C" fn(c_int, *mut libc::siginfo_t, *mut c_void);

/// Handles a signal, and answers what handled it before.
fn handle(signal: c_int, handler: Handler) -> libc::sigaction {
    // SAFETY: a zeroed action is valid, and the handler has the signature that
    // `SA_SIGINFO` asks for.
    unsafe {
        let mut action: libc::sigaction = mem::zeroed();
        let mut replaced: libc::sigaction = mem::zeroed();
        action.sa_sigaction = handler as libc::sighandler_t;
        action.sa_flags = libc::SA_SIGINFO | libc::SA_ONSTACK;
        libc::sigaction(signal, &raw const action, &raw mut replaced);
        replaced
    }
}

fn raise(signal: c_int) {
    // SAFETY: raising a signal has no memory effects of its own.
    unsafe { libc::raise(signal) };
}

/// Tells the parent the signal and its address, waits for its answer, and ends
/// the process by the signal.
extern "C" fn wait_for_parent(signal: c_int, info: *mut libc::siginfo_t, _: *mut c_void) {
    // SAFETY: the kernel passes a valid `info`, the buffers are live locals,
    // and every call is async-signal-safe.
    unsafe {
        let report = [i64::from(signal), (*info).si_addr() as i64];
        libc::write(PARENT, report.as_ptr().cast(), mem::size_of_val(&report));
        let mut answer = 0_u8;
        libc::read(PARENT, (&raw mut answer).cast(), 1);
        libc::signal(signal, libc::SIG_DFL);
        libc::raise(signal);
    }
}

/// What [`hand_back`] replaced: the crash handler.
static REPLACED: AtomicPtr<libc::sigaction> = AtomicPtr::new(ptr::null_mut());

/// Chains to the handler it replaced, as a library that installs its own
/// after the crash handler does.
extern "C" fn hand_back(signal: c_int, _: *mut libc::siginfo_t, _: *mut c_void) {
    // SAFETY: the action is never freed.
    unsafe { libc::sigaction(signal, REPLACED.load(Ordering::Acquire), ptr::null_mut()) };
    raise(signal);
}

fn recurse(depth: u64) -> u64 {
    let frame = hint::black_box([depth; 512]);
    if depth == u64::MAX {
        return frame[0];
    }
    recurse(depth + 1) + frame[1]
}
