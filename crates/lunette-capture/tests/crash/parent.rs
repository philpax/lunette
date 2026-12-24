//! The tests, each of which starts a child and watches its pipe.

use std::{
    env,
    ffi::c_int,
    io::{self, Read, Write},
    os::{
        fd::{AsRawFd, OwnedFd},
        unix::{net::UnixStream, process::ExitStatusExt},
    },
    process::{Child, ChildStderr, ChildStdout, Command, ExitStatus, Stdio},
    thread,
    time::{Duration, Instant},
};

use libtest_mimic::{Failed, Trial};
use lunette_capture::crash::FATAL_SIGNALS;

use crate::child::{Case, FAULT_ADDRESS};

/// How long a child has for each step before the test fails.
const PATIENCE: Duration = Duration::from_secs(10);

pub fn trials() -> Vec<Trial> {
    let mut trials: Vec<Trial> = FATAL_SIGNALS
        .into_iter()
        .map(|signal| {
            trial(
                &format!("signal_{signal}_closes_the_device_and_then_reaches_its_handler"),
                move || a_raised_signal(signal),
            )
        })
        .collect();
    trials.extend([
        trial(
            "a_fault_keeps_its_address_for_the_handler_that_was_there",
            a_fault,
        ),
        trial(
            "a_stack_overflow_closes_the_device_and_is_still_reported",
            an_overflow,
        ),
        trial(
            "a_signal_that_nothing_handled_still_ends_the_process",
            an_unhandled_signal,
        ),
        trial(
            "a_device_that_was_let_go_stays_open_in_a_crash",
            a_device_let_go,
        ),
        trial(
            "a_handler_that_hands_the_signal_back_does_not_loop",
            a_circle,
        ),
    ]);
    trials
}

fn trial(name: &str, run: impl FnOnce() -> Result<(), String> + Send + 'static) -> Trial {
    Trial::test(name, move || run().map_err(Failed::from))
}

fn a_raised_signal(signal: c_int) -> Result<(), String> {
    let mut crash = Crash::start(Case::Raise(signal))?;
    let (reported, _) = crash.reported()?;
    check(reported == signal, "the handler receives the signal")?;
    check(
        crash.device_returned()?,
        "the device is back while the process lives",
    )?;
    crash.ends_by(signal)
}

fn a_fault() -> Result<(), String> {
    let mut crash = Crash::start(Case::Fault)?;
    check(
        crash.reported()? == (libc::SIGSEGV, FAULT_ADDRESS),
        "the handler receives the fault with its address",
    )?;
    check(
        crash.device_returned()?,
        "the device is back while the process lives",
    )?;
    crash.ends_by(libc::SIGSEGV)
}

fn an_overflow() -> Result<(), String> {
    let mut crash = Crash::start(Case::Overflow)?;
    // The Rust runtime recognised the overflow, reported it, and aborted.
    let (reported, _) = crash.reported()?;
    check(reported == libc::SIGABRT, "the runtime aborts")?;
    check(
        crash.device_returned()?,
        "the device is back while the process lives",
    )?;
    crash.ends_by(libc::SIGABRT)?;
    let mut message = String::new();
    crash
        .errors
        .read_to_string(&mut message)
        .map_err(|error| error.to_string())?;
    check(message.contains("overflowed its stack"), &message)
}

fn an_unhandled_signal() -> Result<(), String> {
    Crash::start(Case::RaiseUnhandled(libc::SIGABRT))?.ends_by(libc::SIGABRT)
}

fn a_device_let_go() -> Result<(), String> {
    let mut crash = Crash::start(Case::RaiseAfterLettingGo(libc::SIGABRT))?;
    crash.reported()?;
    check(
        !crash.device_closed()?,
        "a descriptor that nothing registers stays open",
    )?;
    crash.ends_by(libc::SIGABRT)
}

fn a_circle() -> Result<(), String> {
    Crash::start(Case::RaiseInACircle(libc::SIGABRT))?.ends_by(libc::SIGABRT)
}

fn check(holds: bool, what: &str) -> Result<(), String> {
    if holds {
        Ok(())
    } else {
        Err(format!("not so: {what}"))
    }
}

/// A child that crashes. Dropping it kills one that did not.
struct Crash {
    process: Child,
    control: UnixStream,
    device: ChildStdout,
    errors: ChildStderr,
}

impl Crash {
    fn start(case: Case) -> Result<Self, String> {
        Self::spawn(case).map_err(|error| format!("the child could not start: {error}"))
    }

    fn spawn(case: Case) -> io::Result<Self> {
        let (control, childs) = UnixStream::pair()?;
        control.set_read_timeout(Some(PATIENCE))?;
        let mut process = Command::new(env::current_exe()?)
            .args(case.arguments())
            .stdin(OwnedFd::from(childs))
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()?;
        let missing = || io::Error::other("the child has no pipe");
        Ok(Self {
            device: process.stdout.take().ok_or_else(missing)?,
            errors: process.stderr.take().ok_or_else(missing)?,
            process,
            control,
        })
    }

    /// The signal and the address that the child's own handler received. The
    /// child then lives until [`Crash::ends_by`] answers it.
    fn reported(&mut self) -> Result<(c_int, usize), String> {
        let mut report = [0; 16];
        self.control
            .read_exact(&mut report)
            .map_err(|error| format!("the child's handler never ran: {error}"))?;
        let (signal, address) = report.split_at(8);
        let number = |bytes: &[u8]| bytes.try_into().map(i64::from_ne_bytes).unwrap_or_default();
        Ok((number(signal) as c_int, number(address) as usize))
    }

    /// Whether the device closes while the child lives. The child has closed it
    /// already, but another test's child holds a copy between its fork and its
    /// exec when the tests share a process.
    fn device_returned(&mut self) -> Result<bool, String> {
        self.device_closes_within(PATIENCE)
    }

    /// Whether the device is closed now.
    fn device_closed(&mut self) -> Result<bool, String> {
        self.device_closes_within(Duration::ZERO)
    }

    fn device_closes_within(&mut self, patience: Duration) -> Result<bool, String> {
        if let Ok(Some(status)) = self.process.try_wait() {
            return Err(format!("the child is gone already: {status}"));
        }
        let mut waited = libc::pollfd {
            fd: self.device.as_raw_fd(),
            events: libc::POLLIN,
            revents: 0,
        };
        let timeout = c_int::try_from(patience.as_millis()).unwrap_or(c_int::MAX);
        // SAFETY: one live entry.
        let ready = unsafe { libc::poll(&raw mut waited, 1, timeout) };
        if ready < 0 {
            return Err(io::Error::last_os_error().to_string());
        }
        Ok(waited.revents & libc::POLLHUP != 0)
    }

    /// Lets the child go on, and checks that the signal ends it.
    fn ends_by(&mut self, signal: c_int) -> Result<(), String> {
        // A child whose handler does not wait may be gone already.
        let _ = self.control.write_all(&[1]);
        let status = self.wait()?;
        check(
            status.signal() == Some(signal),
            &format!("signal {signal} ends the child, which had {status}"),
        )
    }

    fn wait(&mut self) -> Result<ExitStatus, String> {
        let deadline = Instant::now() + PATIENCE;
        while Instant::now() < deadline {
            match self.process.try_wait() {
                Ok(Some(status)) => return Ok(status),
                Ok(None) => thread::yield_now(),
                Err(error) => return Err(error.to_string()),
            }
        }
        Err("the child never ended".to_owned())
    }
}

impl Drop for Crash {
    fn drop(&mut self) {
        let _ = self.process.kill();
        let _ = self.process.wait();
    }
}
