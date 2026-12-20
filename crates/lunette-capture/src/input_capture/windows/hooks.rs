//! Windows-only: the low-level keyboard and mouse hooks.
//!
//! Windows calls a hook procedure for every keyboard or mouse event before any
//! application receives it, and silently removes a hook that does not answer
//! within its timeout. A procedure here therefore only decides whether to
//! swallow the event, copies it into the queue, and returns. It allocates
//! nothing and takes no lock that another thread holds for long.
//!
//! Injected input, lunette's own included, always passes and is never
//! queued, so injection never returns to capture.

use std::{cell::RefCell, time::Instant};

use ::windows::{
    Win32::{
        Foundation::{HINSTANCE, LPARAM, LRESULT, WPARAM},
        System::LibraryLoader::GetModuleHandleW,
        UI::WindowsAndMessaging::{
            CallNextHookEx, HC_ACTION, HHOOK, KBDLLHOOKSTRUCT, LLKHF_EXTENDED, LLKHF_INJECTED,
            LLKHF_UP, LLMHF_INJECTED, MSLLHOOKSTRUCT, SetWindowsHookExW, UnhookWindowsHookEx,
            WH_KEYBOARD_LL, WH_MOUSE_LL, WINDOWS_HOOK_ID, WM_LBUTTONDOWN, WM_LBUTTONUP,
            WM_MBUTTONDOWN, WM_MBUTTONUP, WM_MOUSEHWHEEL, WM_MOUSEMOVE, WM_MOUSEWHEEL,
            WM_RBUTTONDOWN, WM_RBUTTONUP, WM_XBUTTONDOWN, WM_XBUTTONUP, XBUTTON1, XBUTTON2,
        },
    },
    core::Result as WinResult,
};
use tracing::error;

use crate::input_capture::{
    hook_stream::{HookButton, HookInput, HookKey, HostHeld, Item, WheelAxis},
    hook_watch::Device,
    windows::{source::WindowsUnavailable, thread::Queue},
};

/// What the hook procedures work with.
struct HookState {
    queue: Queue,
    held: HostHeld,
    keyboard: Option<Hook>,
    mouse: Option<Hook>,
}

thread_local! {
    static HOOKS: RefCell<Option<HookState>> = const { RefCell::new(None) };
}

/// Removes both hooks when the hook thread stops.
pub(crate) struct Installed;

impl Drop for Installed {
    fn drop(&mut self) {
        let _ = HOOKS.try_with(|cell| cell.borrow_mut().take());
    }
}

/// Installs both hooks on the calling thread, which must pump messages.
pub(crate) fn install(queue: Queue) -> Result<Installed, WindowsUnavailable> {
    let refused = |device: Device| {
        move |error| {
            WindowsUnavailable::new(format!(
                "Windows refused the {} hook: {error}",
                device.hook_name()
            ))
        }
    };
    let keyboard = Hook::install(Device::Keyboard).map_err(refused(Device::Keyboard))?;
    let mouse = Hook::install(Device::Mouse).map_err(refused(Device::Mouse))?;
    HOOKS.with(|cell| {
        *cell.borrow_mut() = Some(HookState {
            queue,
            held: HostHeld::default(),
            keyboard: Some(keyboard),
            mouse: Some(mouse),
        });
    });
    Ok(Installed)
}

/// Installs a device's hook again after Windows removed it. A failure leaves
/// the source unable to capture, which its next grab reports.
pub(crate) fn reinstall(device: Device) {
    with_hooks(|state| {
        // The hook missed the releases since Windows removed it.
        state.held.clear();
        let slot = match device {
            Device::Keyboard => &mut state.keyboard,
            Device::Mouse => &mut state.mouse,
        };
        // Removing a hook that Windows already removed fails harmlessly.
        *slot = None;
        match Hook::install(device) {
            Ok(hook) => *slot = Some(hook),
            Err(error) => {
                let failure = format!(
                    "Windows refused to install the {} hook again: {error}",
                    device.hook_name()
                );
                error!("input capture: {failure}");
                state.queue.shared().fail(failure);
            }
        }
    });
}

/// An installed low-level hook.
struct Hook(HHOOK);

impl Hook {
    fn install(device: Device) -> WinResult<Self> {
        let (id, procedure): (WINDOWS_HOOK_ID, _) = match device {
            Device::Keyboard => (WH_KEYBOARD_LL, keyboard_proc as HookProc),
            Device::Mouse => (WH_MOUSE_LL, mouse_proc as HookProc),
        };
        // SAFETY: this executable's module handle, which needs no release.
        let module: HINSTANCE = unsafe { GetModuleHandleW(None) }?.into();
        // SAFETY: a global low-level hook with a static procedure, which
        // Windows calls on this thread.
        let hook = unsafe { SetWindowsHookExW(id, Some(procedure), Some(module), 0) }?;
        Ok(Self(hook))
    }
}

impl Drop for Hook {
    fn drop(&mut self) {
        // SAFETY: this thread installed the hook.
        let _ = unsafe { UnhookWindowsHookEx(self.0) };
    }
}

type HookProc = unsafe extern "system" fn(i32, WPARAM, LPARAM) -> LRESULT;

/// Runs `f` on the hook state, unless it is gone or already in use.
fn with_hooks<R>(f: impl FnOnce(&mut HookState) -> R) -> Option<R> {
    HOOKS
        .try_with(|cell| {
            let mut state = cell.try_borrow_mut().ok()?;
            state.as_mut().map(f)
        })
        .ok()
        .flatten()
}

unsafe extern "system" fn keyboard_proc(code: i32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
    if code == HC_ACTION as i32 {
        // SAFETY: for HC_ACTION, `lparam` points to the event's
        // KBDLLHOOKSTRUCT for the duration of the call.
        let event = unsafe { &*(lparam.0 as *const KBDLLHOOKSTRUCT) };
        if keyboard(event) {
            return LRESULT(1);
        }
    }
    // SAFETY: passes the event on unchanged; the hook handle is ignored.
    unsafe { CallNextHookEx(None, code, wparam, lparam) }
}

/// Queues a keyboard event and answers whether to swallow it.
fn keyboard(event: &KBDLLHOOKSTRUCT) -> bool {
    if event.flags.contains(LLKHF_INJECTED) {
        return false;
    }
    let at = Instant::now();
    let key = HookKey {
        vk: event.vkCode,
        scan: event.scanCode,
        extended: event.flags.contains(LLKHF_EXTENDED),
        up: event.flags.contains(LLKHF_UP),
    };
    with_hooks(|state| {
        let swallowed = state
            .held
            .swallows(HookInput::Key(key.vk), !key.up, state.queue.grabbed());
        state.queue.send(Item::Key { at, key, swallowed });
        swallowed
    })
    .unwrap_or(false)
}

unsafe extern "system" fn mouse_proc(code: i32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
    if code == HC_ACTION as i32
        && let Ok(message) = u32::try_from(wparam.0)
    {
        // SAFETY: for HC_ACTION, `lparam` points to the event's
        // MSLLHOOKSTRUCT for the duration of the call.
        let event = unsafe { &*(lparam.0 as *const MSLLHOOKSTRUCT) };
        if mouse(message, event) {
            return LRESULT(1);
        }
    }
    // SAFETY: passes the event on unchanged; the hook handle is ignored.
    unsafe { CallNextHookEx(None, code, wparam, lparam) }
}

/// What a mouse hook message reports.
enum MouseEvent {
    Move,
    Button(HookButton, bool),
    Wheel(WheelAxis, i16),
}

/// Queues a mouse event and answers whether to swallow it.
fn mouse(message: u32, event: &MSLLHOOKSTRUCT) -> bool {
    if event.flags & LLMHF_INJECTED != 0 {
        return false;
    }
    let Some(kind) = mouse_event(message, event.mouseData) else {
        return false;
    };
    let at = Instant::now();
    with_hooks(|state| {
        let grabbed = state.queue.grabbed();
        let (item, swallowed) = match kind {
            MouseEvent::Move => (Item::Move { at }, grabbed),
            MouseEvent::Button(button, pressed) => {
                let swallowed = state
                    .held
                    .swallows(HookInput::Button(button), pressed, grabbed);
                (
                    Item::Button {
                        at,
                        button,
                        pressed,
                        swallowed,
                    },
                    swallowed,
                )
            }
            MouseEvent::Wheel(axis, delta) => (
                Item::Wheel {
                    at,
                    axis,
                    delta,
                    swallowed: grabbed,
                },
                grabbed,
            ),
        };
        state.queue.send(item);
        swallowed
    })
    .unwrap_or(false)
}

fn mouse_event(message: u32, data: u32) -> Option<MouseEvent> {
    // The high word of `mouseData` carries the wheel delta or the X button.
    let high = (data >> 16) as u16;
    Some(match message {
        WM_MOUSEMOVE => MouseEvent::Move,
        WM_LBUTTONDOWN => MouseEvent::Button(HookButton::Left, true),
        WM_LBUTTONUP => MouseEvent::Button(HookButton::Left, false),
        WM_RBUTTONDOWN => MouseEvent::Button(HookButton::Right, true),
        WM_RBUTTONUP => MouseEvent::Button(HookButton::Right, false),
        WM_MBUTTONDOWN => MouseEvent::Button(HookButton::Middle, true),
        WM_MBUTTONUP => MouseEvent::Button(HookButton::Middle, false),
        WM_XBUTTONDOWN | WM_XBUTTONUP => {
            let button = match high {
                XBUTTON1 => HookButton::X1,
                XBUTTON2 => HookButton::X2,
                _ => return None,
            };
            MouseEvent::Button(button, message == WM_XBUTTONDOWN)
        }
        WM_MOUSEWHEEL => MouseEvent::Wheel(WheelAxis::Vertical, high as i16),
        WM_MOUSEHWHEEL => MouseEvent::Wheel(WheelAxis::Horizontal, high as i16),
        _ => return None,
    })
}
