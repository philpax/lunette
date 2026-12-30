//! Windows-only: the hook thread, which owns the message-only window and the
//! hooks and pumps their messages.
//!
//! Windows calls a low-level hook procedure on the thread that installed it,
//! while that thread waits for messages, and delivers Raw Input, session,
//! power, and window-event notifications to the same thread. Each handler
//! copies what it received into the queue and returns, so the thread is back
//! in `GetMessageW` at once. The thread also wakes on a timer to notice a
//! change of the input desktop or of the foreground window's integrity level
//! that no notification reported.

use std::{
    cell::RefCell,
    mem::size_of,
    sync::{
        Arc,
        mpsc::{self, SyncSender, TrySendError},
    },
    thread::{self, JoinHandle},
    time::{Duration, Instant},
};

use ::windows::{
    Win32::{
        Foundation::{
            ERROR_CLASS_ALREADY_EXISTS, HANDLE, HINSTANCE, HWND, LPARAM, LRESULT, WPARAM,
        },
        System::{
            LibraryLoader::GetModuleHandleW,
            Power::{
                HPOWERNOTIFY, RegisterSuspendResumeNotification,
                UnregisterSuspendResumeNotification,
            },
            RemoteDesktop::{
                NOTIFY_FOR_THIS_SESSION, WTSRegisterSessionNotification,
                WTSUnRegisterSessionNotification,
            },
            Threading::GetCurrentThreadId,
        },
        UI::{
            Accessibility::{HWINEVENTHOOK, SetWinEventHook, UnhookWinEvent},
            WindowsAndMessaging::{
                CreateWindowExW, DEVICE_NOTIFY_WINDOW_HANDLE, DefWindowProcW, DestroyWindow,
                DispatchMessageW, EVENT_SYSTEM_DESKTOPSWITCH, EVENT_SYSTEM_FOREGROUND, GetMessageW,
                HWND_MESSAGE, MSG, PBT_APMSUSPEND, PostThreadMessageW, RegisterClassExW, SetTimer,
                UnregisterClassW, WINDOW_EX_STYLE, WINDOW_STYLE, WINEVENT_OUTOFCONTEXT, WM_APP,
                WM_INPUT, WM_POWERBROADCAST, WM_TIMER, WM_WTSSESSION_CHANGE, WNDCLASSEXW,
                WTS_CONSOLE_CONNECT, WTS_CONSOLE_DISCONNECT, WTS_REMOTE_CONNECT,
                WTS_REMOTE_DISCONNECT, WTS_SESSION_LOCK, WTS_SESSION_UNLOCK,
            },
        },
    },
    core::{Error as WinError, PCWSTR, w},
};
use tracing::{error, info, warn};

use crate::input_capture::{
    hook_stream::Item,
    hook_watch::Device,
    state::HostReport,
    windows::{
        desktop,
        hooks::{self, Installed},
        raw::{self, RawRegistration, Registration},
        source::{HookFailure, Shared, UnavailableKind, WindowsUnavailable},
    },
};

/// How often the hook thread wakes while no input arrives. It decides hook
/// loss on input as well, so this bounds only the decisions during silence
/// and the delay before a missed desktop or foreground change is noticed.
const TICK: Duration = Duration::from_millis(100);

/// The thread message that asks the hook thread to install a hook again. Its
/// `WPARAM` names the device.
const WM_REINSTALL: u32 = WM_APP + 1;

/// The thread message that ends the hook thread's message loop.
const WM_STOP: u32 = WM_APP + 2;

/// How often and how far apart [`HookThread::stop`] retries posting its stop
/// message while the thread's message queue is full.
const POST_ATTEMPTS: u32 = 100;
const POST_RETRY: Duration = Duration::from_millis(10);

const CLASS: PCWSTR = w!("lunette-input-capture");

/// The running hook thread.
pub(crate) struct HookThread {
    id: u32,
    handle: Option<JoinHandle<()>>,
}

impl HookThread {
    /// Starts the thread and waits until its window and hooks are in place.
    pub(crate) fn spawn(
        shared: Arc<Shared>,
        sender: SyncSender<Item>,
    ) -> Result<Self, WindowsUnavailable> {
        let (ready, started) = mpsc::sync_channel(1);
        let queue = Queue { sender, shared };
        let handle = thread::Builder::new()
            .name("lunette-capture-hooks".to_owned())
            .spawn(move || run(queue, &ready))
            .map_err(|error| {
                WindowsUnavailable::new(UnavailableKind::Thread {
                    thread: "hook thread",
                    error,
                })
            })?;
        let outcome = started
            .recv()
            .unwrap_or_else(|_| Err(WindowsUnavailable::new(UnavailableKind::HookThreadStopped)));
        match outcome {
            Ok(id) => Ok(Self {
                id,
                handle: Some(handle),
            }),
            Err(error) => {
                if handle.join().is_err() {
                    warn!("input capture: the Windows hook thread panicked");
                }
                Err(error)
            }
        }
    }

    pub(crate) const fn id(&self) -> u32 {
        self.id
    }

    /// Asks the hook thread `thread` to install the device's hook again.
    pub(crate) fn reinstall(thread: u32, device: Device) {
        let device = WPARAM(match device {
            Device::Keyboard => 0,
            Device::Mouse => 1,
        });
        // SAFETY: a thread message whose parameters carry no pointer.
        if let Err(error) = unsafe { PostThreadMessageW(thread, WM_REINSTALL, device, LPARAM(0)) } {
            error!(
                "input capture: could not ask the hook thread to install its hook again: {error}"
            );
        }
    }

    /// Ends the thread, which removes the hooks, closes its window, and
    /// drops its end of the queue. Answers whether the thread has ended,
    /// which is false only when it could not be asked to. Idempotent.
    pub(crate) fn stop(&mut self) -> bool {
        let Some(handle) = self.handle.take() else {
            return true;
        };
        let posted = (0..POST_ATTEMPTS).any(|attempt| {
            if attempt > 0 {
                thread::sleep(POST_RETRY);
            }
            // SAFETY: a thread message with no payload.
            unsafe { PostThreadMessageW(self.id, WM_STOP, WPARAM(0), LPARAM(0)) }.is_ok()
                || handle.is_finished()
        });
        if !posted {
            // Joining would wait forever; the hooks end with the process.
            error!("input capture: could not stop the Windows hook thread");
            return false;
        }
        if handle.join().is_err() {
            warn!("input capture: the Windows hook thread panicked");
        }
        true
    }
}

impl Drop for HookThread {
    fn drop(&mut self) {
        let _ = self.stop();
    }
}

/// Where the hook thread puts what it receives, without ever waiting.
#[derive(Clone)]
pub(crate) struct Queue {
    sender: SyncSender<Item>,
    shared: Arc<Shared>,
}

impl Queue {
    pub(crate) fn send(&self, item: Item) {
        match self.sender.try_send(item) {
            // A disconnected queue means the forwarding thread has stopped,
            // which released capture.
            Ok(()) | Err(TrySendError::Disconnected(_)) => {}
            Err(TrySendError::Full(_)) => self.shared.overflow(),
        }
    }

    /// Whether the hooks swallow input, which a worker that stopped
    /// responding ends.
    pub(crate) fn grabbed(&self) -> bool {
        self.shared.swallowing()
    }

    pub(crate) fn shared(&self) -> &Shared {
        &self.shared
    }
}

fn run(queue: Queue, ready: &SyncSender<Result<u32, WindowsUnavailable>>) {
    let resources = match Resources::create(&queue) {
        Ok(resources) => resources,
        Err(error) => {
            let _ = ready.send(Err(error));
            return;
        }
    };
    // SAFETY: reads the calling thread's identifier.
    let _ = ready.send(Ok(unsafe { GetCurrentThreadId() }));
    pump(&queue);
    drop(resources);
}

fn pump(queue: &Queue) {
    let mut message = MSG::default();
    loop {
        // SAFETY: `message` is writable storage for one message.
        let result = unsafe { GetMessageW(&raw mut message, None, 0, 0) };
        match result.0 {
            0 => return,
            -1 => {
                let error = WinError::from_thread();
                error!(
                    "input capture: the Windows hook thread could not read its messages: {error}"
                );
                queue.shared().fail(HookFailure::Messages(error));
                return;
            }
            _ => {}
        }
        if message.hwnd.is_invalid() {
            match (message.message, message.wParam.0) {
                (WM_STOP, _) => return,
                (WM_REINSTALL, 0) => hooks::reinstall(Device::Keyboard),
                (WM_REINSTALL, 1) => hooks::reinstall(Device::Mouse),
                _ => {}
            }
            continue;
        }
        // SAFETY: dispatches a message this thread received.
        unsafe { DispatchMessageW(&raw const message) };
    }
}

/// Everything the hook thread holds. The fields drop in declaration order,
/// the reverse of their creation, so every registration ends before the
/// window it targets.
struct Resources {
    _suspend: Option<SuspendNotification>,
    _session: Option<SessionNotification>,
    _events: Vec<WinEventHook>,
    _hooks: Installed,
    _raw: RawRegistration,
    _state: WindowStateGuard,
    _window: Window,
}

impl Resources {
    fn create(queue: &Queue) -> Result<Self, WindowsUnavailable> {
        let own_integrity = desktop::own_integrity()
            .ok_or_else(|| WindowsUnavailable::new(UnavailableKind::Integrity))?;
        let own_desktop = desktop::thread_desktop()
            .ok_or_else(|| WindowsUnavailable::new(UnavailableKind::Desktop))?;
        let window = Window::create()?;
        let hwnd = window.hwnd;
        let state = WindowStateGuard::install(WindowState {
            queue: queue.clone(),
            hwnd,
            own_integrity,
            own_desktop,
            withheld: false,
            on_own_desktop: true,
            displaced: [false; 2],
        });
        let raw = RawRegistration::register(hwnd)
            .map_err(|error| WindowsUnavailable::refused("the Raw Input registration", error))?;
        let hooks = hooks::install(queue.clone())?;
        // SAFETY: a timer on this thread's window, which WM_TIMER reports.
        if unsafe { SetTimer(Some(hwnd), 1, duration_ms(TICK), None) } == 0 {
            return Err(WindowsUnavailable::refused(
                "the hook thread's timer",
                WinError::from_thread(),
            ));
        }
        let events = [EVENT_SYSTEM_FOREGROUND, EVENT_SYSTEM_DESKTOPSWITCH]
            .into_iter()
            .filter_map(WinEventHook::install)
            .collect();
        let session = SessionNotification::register(hwnd);
        let suspend = SuspendNotification::register(hwnd);
        with_window(|state| state.refresh(Instant::now()));
        Ok(Self {
            _suspend: suspend,
            _session: session,
            _events: events,
            _hooks: hooks,
            _raw: raw,
            _state: state,
            _window: window,
        })
    }
}

fn duration_ms(duration: Duration) -> u32 {
    u32::try_from(duration.as_millis()).unwrap_or(u32::MAX)
}

/// The message-only window that receives Raw Input and the notifications.
struct Window {
    hwnd: HWND,
    instance: HINSTANCE,
}

impl Window {
    fn create() -> Result<Self, WindowsUnavailable> {
        // SAFETY: this executable's module handle, which needs no release.
        let instance: HINSTANCE = unsafe { GetModuleHandleW(None) }
            .map_err(|error| WindowsUnavailable::refused("the module handle", error))?
            .into();
        let class = WNDCLASSEXW {
            cbSize: u32::try_from(size_of::<WNDCLASSEXW>()).unwrap_or(u32::MAX),
            lpfnWndProc: Some(window_proc),
            hInstance: instance,
            lpszClassName: CLASS,
            ..WNDCLASSEXW::default()
        };
        // SAFETY: the class names a static procedure and a static name.
        if unsafe { RegisterClassExW(&raw const class) } == 0 {
            let error = WinError::from_thread();
            if error.code() != ERROR_CLASS_ALREADY_EXISTS.to_hresult() {
                return Err(WindowsUnavailable::refused("the window class", error));
            }
        }
        // SAFETY: a message-only window of the class registered above.
        let hwnd = unsafe {
            CreateWindowExW(
                WINDOW_EX_STYLE(0),
                CLASS,
                w!("lunette input capture"),
                WINDOW_STYLE(0),
                0,
                0,
                0,
                0,
                Some(HWND_MESSAGE),
                None,
                Some(instance),
                None,
            )
        }
        .map_err(|error| WindowsUnavailable::refused("the window", error))?;
        Ok(Self { hwnd, instance })
    }
}

impl Drop for Window {
    fn drop(&mut self) {
        // SAFETY: this thread created the window and the class; failure leaves
        // them to the process's exit.
        unsafe {
            let _ = DestroyWindow(self.hwnd);
            let _ = UnregisterClassW(CLASS, Some(self.instance));
        }
    }
}

/// A window-event hook, whose callbacks arrive on this thread while it waits
/// for messages.
struct WinEventHook(HWINEVENTHOOK);

impl WinEventHook {
    fn install(event: u32) -> Option<Self> {
        // SAFETY: an out-of-context hook with a static callback.
        let hook = unsafe {
            SetWinEventHook(
                event,
                event,
                None,
                Some(win_event),
                0,
                0,
                WINEVENT_OUTOFCONTEXT,
            )
        };
        if hook.is_invalid() {
            warn!(
                event,
                "input capture: Windows refused a window-event hook, so the hook thread notices the change on its timer"
            );
            return None;
        }
        Some(Self(hook))
    }
}

impl Drop for WinEventHook {
    fn drop(&mut self) {
        // SAFETY: this thread installed the hook.
        let _ = unsafe { UnhookWinEvent(self.0) };
    }
}

/// The registration for `WM_WTSSESSION_CHANGE`.
struct SessionNotification(HWND);

impl SessionNotification {
    fn register(hwnd: HWND) -> Option<Self> {
        // SAFETY: registers this thread's window, which outlives the registration.
        match unsafe { WTSRegisterSessionNotification(hwnd, NOTIFY_FOR_THIS_SESSION) } {
            Ok(()) => Some(Self(hwnd)),
            Err(error) => {
                warn!(
                    "input capture: Windows refused session notifications, so a lock releases capture only through the secure desktop: {error}"
                );
                None
            }
        }
    }
}

impl Drop for SessionNotification {
    fn drop(&mut self) {
        // SAFETY: the window is still alive and registered.
        let _ = unsafe { WTSUnRegisterSessionNotification(self.0) };
    }
}

/// The registration for `WM_POWERBROADCAST`, which a message-only window
/// does not receive as a broadcast.
struct SuspendNotification(HPOWERNOTIFY);

impl SuspendNotification {
    fn register(hwnd: HWND) -> Option<Self> {
        // SAFETY: registers this thread's window, which outlives the registration.
        match unsafe {
            RegisterSuspendResumeNotification(HANDLE(hwnd.0), DEVICE_NOTIFY_WINDOW_HANDLE)
        } {
            Ok(handle) => Some(Self(handle)),
            Err(error) => {
                warn!(
                    "input capture: Windows refused suspend notifications, so sleep does not release capture: {error}"
                );
                None
            }
        }
    }
}

impl Drop for SuspendNotification {
    fn drop(&mut self) {
        // SAFETY: the registration is still in place.
        let _ = unsafe { UnregisterSuspendResumeNotification(self.0) };
    }
}

/// What the window procedure and the window-event callback work with.
struct WindowState {
    queue: Queue,
    hwnd: HWND,
    own_integrity: u32,
    own_desktop: Vec<u16>,
    /// Whether the foreground window's process is above this one's integrity level.
    withheld: bool,
    on_own_desktop: bool,
    /// Whether another window's Raw Input registration was reported, per
    /// device, so it is reported once.
    displaced: [bool; 2],
}

impl WindowState {
    fn raw(&self, report: raw::Report) {
        let at = Instant::now();
        self.queue.send(match report {
            raw::Report::Keyboard => Item::RawKeyboard { at },
            raw::Report::Mouse(motion) => Item::RawMouse {
                at,
                motion,
                grabbed: self.queue.grabbed(),
            },
        });
    }

    fn tick(&mut self) {
        let at = Instant::now();
        self.refresh(at);
        self.keep_registration();
        self.queue.send(Item::Tick { at });
    }

    /// Notices a change of the foreground window's integrity level and a
    /// switch of the input desktop.
    fn refresh(&mut self, at: Instant) {
        let withheld = desktop::foreground_above(self.own_integrity);
        if withheld != self.withheld {
            self.withheld = withheld;
            self.queue.send(Item::Withheld { at, withheld });
        }
        let on_own_desktop = desktop::input_desktop_is(&self.own_desktop);
        if on_own_desktop != self.on_own_desktop {
            self.on_own_desktop = on_own_desktop;
            if !on_own_desktop {
                self.queue.send(Item::SecureDesktop { at });
            }
        }
    }

    /// Registers for Raw Input again when another registration in this
    /// process removed this one. A registration that another window holds is
    /// left alone, because the process has one per device: LÖVR's desktop
    /// window holds the mouse in relative mouse mode and removes the
    /// registration when it leaves that mode.
    fn keep_registration(&mut self) {
        let Some(registrations) = raw::registrations(self.hwnd) else {
            return;
        };
        let devices = [Device::Keyboard, Device::Mouse]
            .into_iter()
            .zip(registrations);
        for ((device, registration), displaced) in devices.zip(&mut self.displaced) {
            match registration {
                Registration::Ours => *displaced = false,
                Registration::Missing => {
                    info!(?device, "input capture: registering for Raw Input again");
                    if let Err(error) = raw::register(self.hwnd, device) {
                        warn!(
                            ?device,
                            "input capture: Windows refused the Raw Input registration: {error}"
                        );
                    }
                }
                Registration::Elsewhere => {
                    if !*displaced {
                        *displaced = true;
                        warn!(
                            ?device,
                            "input capture: another window in this process holds the Raw Input registration, so captured motion and hook-loss detection stop until it lets go"
                        );
                    }
                }
            }
        }
    }
}

thread_local! {
    static WINDOW: RefCell<Option<WindowState>> = const { RefCell::new(None) };
}

/// Clears the window state when the hook thread stops.
struct WindowStateGuard;

impl WindowStateGuard {
    fn install(state: WindowState) -> Self {
        WINDOW.with(|cell| *cell.borrow_mut() = Some(state));
        Self
    }
}

impl Drop for WindowStateGuard {
    fn drop(&mut self) {
        let _ = WINDOW.try_with(|cell| cell.borrow_mut().take());
    }
}

/// Runs `f` on the window state, unless it is gone or already in use.
fn with_window(f: impl FnOnce(&mut WindowState)) {
    let _ = WINDOW.try_with(|cell| {
        if let Ok(mut state) = cell.try_borrow_mut()
            && let Some(state) = state.as_mut()
        {
            f(state);
        }
    });
}

unsafe extern "system" fn window_proc(
    hwnd: HWND,
    message: u32,
    wparam: WPARAM,
    lparam: LPARAM,
) -> LRESULT {
    match message {
        WM_INPUT => {
            if let Some(report) = raw::read(lparam) {
                with_window(|state| state.raw(report));
            }
        }
        WM_TIMER => with_window(WindowState::tick),
        WM_WTSSESSION_CHANGE => {
            if let Some(report) = session_report(wparam) {
                with_window(|state| state.queue.send(Item::Host(report)));
            }
        }
        WM_POWERBROADCAST => {
            if wparam.0 == PBT_APMSUSPEND as usize {
                with_window(|state| state.queue.send(Item::Host(HostReport::Sleeping)));
            }
            return LRESULT(1);
        }
        _ => {}
    }
    // SAFETY: passes the message to the default procedure unchanged, which
    // also frees the Raw Input buffer of a WM_INPUT.
    unsafe { DefWindowProcW(hwnd, message, wparam, lparam) }
}

/// The host report a session change makes, if any. The change overrides what
/// it changed, because the session's own answer may lag behind it.
fn session_report(change: WPARAM) -> Option<HostReport> {
    let mut condition = desktop::host_condition();
    match u32::try_from(change.0).ok()? {
        WTS_SESSION_LOCK => condition.locked = true,
        WTS_SESSION_UNLOCK => condition.locked = false,
        WTS_CONSOLE_DISCONNECT | WTS_REMOTE_DISCONNECT => condition.inactive = true,
        WTS_CONSOLE_CONNECT | WTS_REMOTE_CONNECT => condition.inactive = false,
        _ => return None,
    }
    Some(HostReport::Condition(condition))
}

unsafe extern "system" fn win_event(
    _hook: HWINEVENTHOOK,
    _event: u32,
    _window: HWND,
    _object: i32,
    _child: i32,
    _thread: u32,
    _time: u32,
) {
    with_window(|state| state.refresh(Instant::now()));
}
