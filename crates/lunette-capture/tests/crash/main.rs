//! Crashes child processes and checks what the host would get back.
//!
//! Each test starts this binary again as a child, which registers a pipe in
//! place of an input device and crashes. A handler that the child installs
//! first stands in for the core dump: it holds the process alive until the
//! parent has looked at the pipe, so a pipe that closed was closed by the
//! crash handler and not by the exit.

#[cfg(target_os = "linux")]
mod child;
#[cfg(target_os = "linux")]
mod parent;

use std::process::ExitCode;

fn main() -> ExitCode {
    #[cfg(target_os = "linux")]
    if let Some(case) = child::requested() {
        child::run(case);
    }
    #[cfg(target_os = "linux")]
    let trials = parent::trials();
    #[cfg(not(target_os = "linux"))]
    let trials = Vec::new();
    libtest_mimic::run(&libtest_mimic::Arguments::from_args(), trials).exit_code()
}
