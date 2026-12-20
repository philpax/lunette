//! Windows-only: the Raw Input registration and the reading of its reports.
//!
//! Raw Input supplies relative mouse motion, which the low-level mouse hook
//! cannot, and a second account of every input that the hook-loss comparison
//! checks the hooks against. `RIDEV_INPUTSINK` delivers it while another
//! application is in the foreground.

use std::{ffi::c_void, mem::size_of};

use ::windows::{
    Win32::{
        Foundation::{HANDLE, HWND, LPARAM},
        UI::{
            Input::{
                GetRawInputData, GetRegisteredRawInputDevices, HRAWINPUT, MOUSE_MOVE_ABSOLUTE,
                MOUSE_VIRTUAL_DESKTOP, RAWINPUT, RAWINPUTDEVICE, RAWINPUTDEVICE_FLAGS,
                RAWINPUTHEADER, RAWMOUSE, RID_INPUT, RIDEV_INPUTSINK, RIDEV_REMOVE,
                RIM_TYPEKEYBOARD, RIM_TYPEMOUSE, RegisterRawInputDevices,
            },
            WindowsAndMessaging::{
                GetSystemMetrics, SM_CXSCREEN, SM_CXVIRTUALSCREEN, SM_CYSCREEN, SM_CYVIRTUALSCREEN,
                SM_XVIRTUALSCREEN, SM_YVIRTUALSCREEN,
            },
        },
    },
    core::Result as WinResult,
};

use crate::input_capture::{hook_stream::RawMotion, hook_watch::Device};

/// The HID usage page of generic desktop controls.
const GENERIC_DESKTOP: u16 = 0x01;
/// The HID usages of a mouse and a keyboard on that page.
const MOUSE: u16 = 0x02;
const KEYBOARD: u16 = 0x06;

/// The largest absolute coordinate Raw Input reports.
const ABSOLUTE_EXTENT: f64 = 65535.0;

/// How many registrations [`registrations`] reads; the process makes a few.
const MAX_REGISTRATIONS: usize = 16;

const fn usage(device: Device) -> u16 {
    match device {
        Device::Keyboard => KEYBOARD,
        Device::Mouse => MOUSE,
    }
}

fn device_entry(device: Device, flags: RAWINPUTDEVICE_FLAGS, target: HWND) -> RAWINPUTDEVICE {
    RAWINPUTDEVICE {
        usUsagePage: GENERIC_DESKTOP,
        usUsage: usage(device),
        dwFlags: flags,
        hwndTarget: target,
    }
}

fn entry_size() -> u32 {
    u32::try_from(size_of::<RAWINPUTDEVICE>()).unwrap_or(u32::MAX)
}

/// The source's registration for both devices, which it removes when it
/// drops, unless another window in the process holds it by then.
pub(crate) struct RawRegistration(HWND);

impl RawRegistration {
    pub(crate) fn register(hwnd: HWND) -> WinResult<Self> {
        let devices = [Device::Keyboard, Device::Mouse]
            .map(|device| device_entry(device, RIDEV_INPUTSINK, hwnd));
        // SAFETY: the entries name this thread's window, which outlives them.
        unsafe { RegisterRawInputDevices(&devices, entry_size()) }?;
        Ok(Self(hwnd))
    }
}

impl Drop for RawRegistration {
    fn drop(&mut self) {
        let Some(registrations) = registrations(self.0) else {
            return;
        };
        let ours: Vec<_> = [Device::Keyboard, Device::Mouse]
            .into_iter()
            .zip(registrations)
            .filter(|(_, registration)| *registration == Registration::Ours)
            .map(|(device, _)| device_entry(device, RIDEV_REMOVE, HWND::default()))
            .collect();
        if !ours.is_empty() {
            // SAFETY: removal entries carry no window.
            let _ = unsafe { RegisterRawInputDevices(&ours, entry_size()) };
        }
    }
}

/// Registers one device for this window again.
pub(crate) fn register(hwnd: HWND, device: Device) -> WinResult<()> {
    let entry = [device_entry(device, RIDEV_INPUTSINK, hwnd)];
    // SAFETY: the entry names this thread's window, which outlives it.
    unsafe { RegisterRawInputDevices(&entry, entry_size()) }
}

/// Who holds a device's Raw Input registration in this process.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Registration {
    Ours,
    Missing,
    /// Another window, or the registration lost its input sink.
    Elsewhere,
}

/// The keyboard's and the mouse's registration, or `None` when Windows did
/// not answer.
pub(crate) fn registrations(hwnd: HWND) -> Option<[Registration; 2]> {
    let mut entries = [RAWINPUTDEVICE::default(); MAX_REGISTRATIONS];
    let mut count = u32::try_from(entries.len()).ok()?;
    // SAFETY: the buffer holds `count` entries of the stated size.
    let read = unsafe {
        GetRegisteredRawInputDevices(Some(entries.as_mut_ptr()), &raw mut count, entry_size())
    };
    let read = usize::try_from(read)
        .ok()
        .filter(|&read| read <= entries.len())?;
    let entries = entries.get(..read)?;
    Some([Device::Keyboard, Device::Mouse].map(|device| {
        entries
            .iter()
            .find(|entry| entry.usUsagePage == GENERIC_DESKTOP && entry.usUsage == usage(device))
            .map_or(Registration::Missing, |entry| {
                if entry.hwndTarget == hwnd && entry.dwFlags.0 & RIDEV_INPUTSINK.0 != 0 {
                    Registration::Ours
                } else {
                    Registration::Elsewhere
                }
            })
    }))
}

/// What a Raw Input report tells the source.
#[derive(Clone, Copy, Debug, PartialEq)]
pub(crate) enum Report {
    Keyboard,
    /// A mouse report with motion, a button, or a wheel turn.
    Mouse(RawMotion),
}

/// Reads the report a `WM_INPUT` carries. Answers `None` for injected input,
/// which carries no device, and for a mouse report with nothing in it.
pub(crate) fn read(lparam: LPARAM) -> Option<Report> {
    let mut input = RAWINPUT::default();
    let mut size = u32::try_from(size_of::<RAWINPUT>()).ok()?;
    let header = u32::try_from(size_of::<RAWINPUTHEADER>()).ok()?;
    // SAFETY: the buffer is a RAWINPUT of `size` bytes, and a keyboard or
    // mouse report fits; a larger report fails rather than overruns.
    let copied = unsafe {
        GetRawInputData(
            HRAWINPUT(lparam.0 as *mut c_void),
            RID_INPUT,
            Some((&raw mut input).cast::<c_void>()),
            &raw mut size,
            header,
        )
    };
    if copied == u32::MAX || copied < header {
        return None;
    }
    let device = input.header.hDevice;
    if device.is_invalid() {
        return None;
    }
    match input.header.dwType {
        kind if kind == RIM_TYPEKEYBOARD.0 => Some(Report::Keyboard),
        // SAFETY: the header names the mouse arm of the union.
        kind if kind == RIM_TYPEMOUSE.0 => mouse(unsafe { &input.data.mouse }, device),
        _ => None,
    }
}

fn mouse(mouse: &RAWMOUSE, device: HANDLE) -> Option<Report> {
    // SAFETY: both arms of the union are plain integers.
    let buttons = unsafe { mouse.Anonymous.Anonymous.usButtonFlags };
    let motion = if mouse.usFlags.0 & MOUSE_MOVE_ABSOLUTE.0 != 0 {
        absolute(mouse, device)
    } else if mouse.lLastX != 0 || mouse.lLastY != 0 {
        RawMotion::Relative {
            dx: mouse.lLastX,
            dy: mouse.lLastY,
        }
    } else {
        RawMotion::None
    };
    (motion != RawMotion::None || buttons != 0).then_some(Report::Mouse(motion))
}

/// An absolute report's position in desktop pixels. The coordinates span the
/// virtual desktop or the primary monitor, as the report's flags say.
fn absolute(mouse: &RAWMOUSE, device: HANDLE) -> RawMotion {
    // SAFETY: reads a system metric.
    let metric = |index| f64::from(unsafe { GetSystemMetrics(index) });
    let (left, top, width, height) = if mouse.usFlags.0 & MOUSE_VIRTUAL_DESKTOP.0 != 0 {
        (
            metric(SM_XVIRTUALSCREEN),
            metric(SM_YVIRTUALSCREEN),
            metric(SM_CXVIRTUALSCREEN),
            metric(SM_CYVIRTUALSCREEN),
        )
    } else {
        (0.0, 0.0, metric(SM_CXSCREEN), metric(SM_CYSCREEN))
    };
    RawMotion::Absolute {
        device: device.0 as usize,
        x: left + f64::from(mouse.lLastX) / ABSOLUTE_EXTENT * width,
        y: top + f64::from(mouse.lLastY) / ABSOLUTE_EXTENT * height,
    }
}
