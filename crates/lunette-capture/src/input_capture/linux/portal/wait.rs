//! Linux-only: waits until one of several descriptors can be read.

use std::{io, os::fd::RawFd, time::Duration};

/// Waits until a descriptor is readable, has hung up, or has failed, or until
/// `timeout` passes. A signal interrupting the wait counts as a wake, because
/// the caller checks its conditions again either way.
///
/// The descriptors are raw because libdbus reports its socket only as a raw
/// descriptor. A descriptor closed meanwhile reports itself invalid rather than
/// blocking the wait.
pub(crate) fn readable<const N: usize>(fds: [RawFd; N], timeout: Duration) -> io::Result<()> {
    let mut polled = fds.map(|fd| libc::pollfd {
        fd,
        events: libc::POLLIN,
        revents: 0,
    });
    let milliseconds = libc::c_int::try_from(timeout.as_millis()).unwrap_or(libc::c_int::MAX);
    // SAFETY: `polled` is an initialised array of `N` entries that outlives the
    // call, and poll only reads the descriptors' numbers.
    let ready = unsafe { libc::poll(polled.as_mut_ptr(), N as libc::nfds_t, milliseconds) };
    if ready < 0 {
        let error = io::Error::last_os_error();
        if error.kind() != io::ErrorKind::Interrupted {
            return Err(error);
        }
    }
    Ok(())
}
