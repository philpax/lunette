//! Windows-only: what the desktop withholds from the source, which is the
//! input of a foreground window at a higher integrity level and the input of
//! another desktop.
//!
//! User Interface Privilege Isolation withholds input from the hooks and Raw
//! Input of a process below the foreground window's integrity level, so the
//! hook-loss comparison excludes that input. The secure desktop, which hosts
//! Ctrl+Alt+Del, the lock screen, and elevation prompts, receives input that
//! no hook on the user's desktop sees.

use std::{
    ffi::c_void,
    mem::size_of,
    os::windows::io::{AsRawHandle, FromRawHandle, OwnedHandle},
};

use ::windows::{
    Win32::{
        Foundation::HANDLE,
        Security::{
            GetSidSubAuthority, GetSidSubAuthorityCount, GetTokenInformation,
            TOKEN_MANDATORY_LABEL, TOKEN_QUERY, TokenIntegrityLevel,
        },
        System::{
            RemoteDesktop::{
                WTS_CURRENT_SESSION, WTS_SESSIONSTATE_LOCK, WTSActive, WTSFreeMemory, WTSINFOEXW,
                WTSQuerySessionInformationW, WTSSessionInfoEx,
            },
            StationsAndDesktops::{
                CloseDesktop, DESKTOP_CONTROL_FLAGS, DESKTOP_READOBJECTS, GetThreadDesktop,
                GetUserObjectInformationW, OpenInputDesktop, UOI_NAME,
            },
            Threading::{
                GetCurrentProcess, GetCurrentThreadId, OpenProcess, OpenProcessToken,
                PROCESS_QUERY_LIMITED_INFORMATION,
            },
        },
        UI::WindowsAndMessaging::{GetForegroundWindow, GetWindowThreadProcessId},
    },
    core::PWSTR,
};
use tracing::warn;

use crate::input_capture::state::HostCondition;

/// This process's integrity level, as the relative identifier of its
/// mandatory label.
pub(crate) fn own_integrity() -> Option<u32> {
    // SAFETY: the pseudo-handle of the current process needs no closing.
    token_integrity(unsafe { GetCurrentProcess() })
}

/// Whether the foreground window belongs to a process above `own` integrity
/// level. A process that refuses even a limited query counts as above, which
/// only excludes its input from the hook-loss comparison.
pub(crate) fn foreground_above(own: u32) -> bool {
    // SAFETY: queries the foreground window without retaining it.
    let window = unsafe { GetForegroundWindow() };
    if window.is_invalid() {
        return false;
    }
    let mut process = 0;
    // SAFETY: writes the owning process's identifier into `process`.
    unsafe { GetWindowThreadProcessId(window, Some(&raw mut process)) };
    if process == 0 || process == std::process::id() {
        return false;
    }
    // SAFETY: a limited query, whose handle is closed when it drops.
    let handle = unsafe { OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, process) };
    let Ok(handle) = handle else {
        return true;
    };
    // SAFETY: OpenProcess returned an open handle that nothing else owns.
    let handle = unsafe { OwnedHandle::from_raw_handle(handle.0) };
    token_integrity(HANDLE(handle.as_raw_handle())).is_none_or(|level| level > own)
}

fn token_integrity(process: HANDLE) -> Option<u32> {
    let mut token = HANDLE::default();
    // SAFETY: writes the token handle, which is closed when it drops.
    unsafe { OpenProcessToken(process, TOKEN_QUERY, &raw mut token) }.ok()?;
    // SAFETY: OpenProcessToken returned an open handle that nothing else owns.
    let token = unsafe { OwnedHandle::from_raw_handle(token.0) };
    let token = HANDLE(token.as_raw_handle());
    let mut length = 0;
    // SAFETY: a size query, which writes only `length`.
    let _ = unsafe { GetTokenInformation(token, TokenIntegrityLevel, None, 0, &raw mut length) };
    let bytes = usize::try_from(length).ok()?;
    if bytes < size_of::<TOKEN_MANDATORY_LABEL>() {
        return None;
    }
    // Words rather than bytes, so the label's pointer is aligned.
    let mut buffer = vec![0_u64; bytes.div_ceil(size_of::<u64>())];
    // SAFETY: the buffer holds at least `length` bytes.
    unsafe {
        GetTokenInformation(
            token,
            TokenIntegrityLevel,
            Some(buffer.as_mut_ptr().cast::<c_void>()),
            length,
            &raw mut length,
        )
    }
    .ok()?;
    // SAFETY: Windows wrote a TOKEN_MANDATORY_LABEL at the start of the
    // aligned buffer, and its SID points into the same buffer, which lives
    // until the end of this function.
    unsafe {
        let label = &*buffer.as_ptr().cast::<TOKEN_MANDATORY_LABEL>();
        let sid = label.Label.Sid;
        let count = *GetSidSubAuthorityCount(sid);
        let last = u32::from(count.checked_sub(1)?);
        Some(*GetSidSubAuthority(sid, last))
    }
}

/// Whether this process's session is locked, and whether it is disconnected
/// from both the console and a remote client. A session that does not answer
/// counts as neither, because the change notifications still report a lock.
pub(crate) fn host_condition() -> HostCondition {
    let mut buffer = PWSTR::null();
    let mut bytes = 0;
    // SAFETY: Windows allocates the answer and writes its address and size;
    // it is freed below.
    let answer = unsafe {
        WTSQuerySessionInformationW(
            None,
            WTS_CURRENT_SESSION,
            WTSSessionInfoEx,
            &raw mut buffer,
            &raw mut bytes,
        )
    };
    if let Err(error) = answer {
        warn!("input capture: Windows did not tell whether the session is locked: {error}");
        return HostCondition::default();
    }
    let whole = usize::try_from(bytes).is_ok_and(|bytes| bytes >= size_of::<WTSINFOEXW>());
    let condition = if whole {
        // SAFETY: Windows wrote a WTSINFOEXW, whose only level is 1, and its
        // allocation is aligned for any type.
        let session = unsafe { (*buffer.0.cast::<WTSINFOEXW>()).Data.WTSInfoExLevel1 };
        HostCondition {
            locked: u32::try_from(session.SessionFlags) == Ok(WTS_SESSIONSTATE_LOCK),
            inactive: session.SessionState != WTSActive,
        }
    } else {
        HostCondition::default()
    };
    // SAFETY: WTSQuerySessionInformationW allocated the buffer.
    unsafe { WTSFreeMemory(buffer.0.cast::<c_void>()) };
    condition
}

/// The name of the desktop the calling thread runs on.
pub(crate) fn thread_desktop() -> Option<Vec<u16>> {
    // SAFETY: the thread's desktop handle needs no closing.
    let desktop = unsafe { GetThreadDesktop(GetCurrentThreadId()) }.ok()?;
    object_name(HANDLE(desktop.0))
}

/// Whether the input desktop is the one named. A desktop that this process
/// cannot open, such as the secure desktop, is not.
pub(crate) fn input_desktop_is(name: &[u16]) -> bool {
    // SAFETY: opens the input desktop to read its name; it is closed below.
    let Ok(desktop) =
        (unsafe { OpenInputDesktop(DESKTOP_CONTROL_FLAGS(0), false, DESKTOP_READOBJECTS) })
    else {
        return false;
    };
    let matches = object_name(HANDLE(desktop.0)).is_some_and(|input| input == name);
    // SAFETY: this function opened the handle.
    let _ = unsafe { CloseDesktop(desktop) };
    matches
}

/// A window station's or desktop's name, without its terminating nul.
fn object_name(object: HANDLE) -> Option<Vec<u16>> {
    let mut needed = 0;
    // SAFETY: a size query, which writes only `needed`.
    let _ = unsafe { GetUserObjectInformationW(object, UOI_NAME, None, 0, Some(&raw mut needed)) };
    let units = usize::try_from(needed).ok()?.div_ceil(size_of::<u16>());
    if units == 0 {
        return None;
    }
    let mut name = vec![0_u16; units];
    // SAFETY: the buffer holds `needed` bytes.
    unsafe {
        GetUserObjectInformationW(
            object,
            UOI_NAME,
            Some(name.as_mut_ptr().cast::<c_void>()),
            needed,
            None,
        )
    }
    .ok()?;
    while name.last() == Some(&0) {
        name.pop();
    }
    Some(name)
}
