//! Windows-only: the capture source, its shared state, and the forwarding thread.

use std::{
    collections::BTreeSet,
    error, fmt, io,
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
        mpsc::{self, Receiver},
    },
    thread::{self, JoinHandle},
    time::Instant,
};

use ::windows::{
    Win32::UI::Input::KeyboardAndMouse::{
        GetAsyncKeyState, GetKeyState, MAPVK_VK_TO_VSC_EX, MapVirtualKeyW, VK_CAPITAL, VK_NUMLOCK,
    },
    core::Error as WinError,
};
use parking_lot::Mutex;
use tracing::{debug, warn};

use crate::input_capture::{
    event::{ButtonCode, Held},
    heartbeat::Heartbeat,
    hook_stream::{HookGrab, HookKey, HookStream, Item, Output, key_code},
    hook_watch::Device,
    source::{CaptureSource, Grab, Reporter, SourceError, SourceErrorKind, SourceReport},
    state::{Activation, EndReason, HostCondition, Locks, SourceKind, Unavailable},
    windows::{desktop, thread::HookThread},
};

/// How many items the hook thread's queue holds. The forwarding thread drains
/// it as fast as the worker accepts reports, so it fills only while the worker
/// stalls, and a full queue ends capture.
const QUEUE_CAPACITY: usize = 4096;

/// Whether a Windows source is open in this process. Raw Input registers one
/// window per device class for the whole process, so a second source would
/// take the first one's input.
static OPEN: AtomicBool = AtomicBool::new(false);

/// Captures the mouse and keyboard with low-level hooks and Raw Input.
///
/// Dropping it stops both of its threads and removes the hooks.
pub struct WindowsSource {
    shared: Arc<Shared>,
    hook_thread: HookThread,
    forwarder: Option<JoinHandle<()>>,
}

impl WindowsSource {
    /// Starts the hook thread and the forwarding thread, which report input
    /// through `reporter` from then on.
    ///
    /// # Errors
    ///
    /// [`WindowsUnavailable`] when another Windows source is open in this
    /// process, or when Windows refuses the window, the Raw Input
    /// registration, a hook, or a thread.
    pub fn open(reporter: Reporter) -> Result<Self, WindowsUnavailable> {
        if OPEN.swap(true, Ordering::SeqCst) {
            return Err(WindowsUnavailable::new(UnavailableKind::AlreadyOpen));
        }
        Self::start(reporter).inspect_err(|_| OPEN.store(false, Ordering::SeqCst))
    }

    /// Whether the host session is locked or disconnected now.
    #[must_use]
    pub fn host_condition() -> HostCondition {
        desktop::host_condition()
    }

    fn start(reporter: Reporter) -> Result<Self, WindowsUnavailable> {
        let shared = Arc::new(Shared::new(reporter.heartbeat()));
        let (sender, receiver) = mpsc::sync_channel(QUEUE_CAPACITY);
        let mut hook_thread = HookThread::spawn(Arc::clone(&shared), sender)?;
        let forwarder = {
            let shared = Arc::clone(&shared);
            let hook_thread = hook_thread.id();
            thread::Builder::new()
                .name("lunette-capture-forward".to_owned())
                .spawn(move || forward(&receiver, &reporter, &shared, hook_thread))
        };
        match forwarder {
            Ok(forwarder) => Ok(Self {
                shared,
                hook_thread,
                forwarder: Some(forwarder),
            }),
            Err(error) => {
                let _ = hook_thread.stop();
                Err(WindowsUnavailable::new(UnavailableKind::Thread {
                    thread: "forwarding thread",
                    error,
                }))
            }
        }
    }
}

impl CaptureSource for WindowsSource {
    fn kind(&self) -> SourceKind {
        SourceKind::Windows
    }

    fn activation(&self) -> Activation {
        Activation::Request
    }

    fn grab(&mut self) -> Result<Grab, SourceError> {
        if let Some(failure) = self.shared.failure() {
            return Err(SourceError::with_source(
                SourceErrorKind::Hooks,
                Arc::new(failure),
            ));
        }
        // Nothing is swallowed while something is held, so a press the user
        // makes while a start waits reaches the host.
        if let Some(held) = inputs_down() {
            return Ok(Grab::Held(held));
        }
        // Swallowing starts before the second check, so a press after the
        // check is captured. A press before it reaches the host and shows
        // below, and one that races the check has its release passed to the
        // host.
        self.shared.grab();
        if let Some(held) = inputs_down() {
            self.shared.release();
            return Ok(Grab::Held(held));
        }
        Ok(Grab::Grabbed(locks()))
    }

    fn release(&mut self) {
        self.shared.release();
    }
}

impl Drop for WindowsSource {
    fn drop(&mut self) {
        self.shared.release();
        // The hook thread's exit drops its end of the queue, which ends the
        // forwarding thread once it has delivered what was queued. A hook
        // thread that could not be stopped keeps the queue open, so the
        // forwarding thread is left to the process's exit as well.
        let stopped = self.hook_thread.stop();
        if let Some(forwarder) = self.forwarder.take()
            && stopped
            && forwarder.join().is_err()
        {
            warn!("input capture: the Windows forwarding thread panicked");
        }
        OPEN.store(false, Ordering::SeqCst);
    }
}

impl fmt::Debug for WindowsSource {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("WindowsSource")
            .field("grabbed", &self.shared.grabbed())
            .finish_non_exhaustive()
    }
}

/// Why the Windows source could not open.
#[derive(Debug)]
pub struct WindowsUnavailable {
    kind: UnavailableKind,
}

/// What kind of failure a [`WindowsUnavailable`] is.
#[derive(Debug)]
pub(crate) enum UnavailableKind {
    /// Another Windows source is open in this process.
    AlreadyOpen,
    /// The operating system refused to create one of the source's threads.
    Thread {
        thread: &'static str,
        error: io::Error,
    },
    /// The hook thread ended before it reported whether it started.
    HookThreadStopped,
    /// This process's integrity level could not be read.
    Integrity,
    /// The hook thread's desktop could not be read.
    Desktop,
    /// Windows refused a step of the hook thread's setup, such as its window,
    /// the Raw Input registration, or a hook.
    Refused { step: &'static str, error: WinError },
}

impl WindowsUnavailable {
    pub(crate) const fn new(kind: UnavailableKind) -> Self {
        Self { kind }
    }

    pub(crate) const fn refused(step: &'static str, error: WinError) -> Self {
        Self::new(UnavailableKind::Refused { step, error })
    }

    /// The reason without the subsystem prefix, as the capture API reports it
    /// beside the source's name.
    #[must_use]
    pub fn reason(&self) -> String {
        match &self.kind {
            UnavailableKind::AlreadyOpen => {
                "another Windows capture source is open in this process".to_owned()
            }
            UnavailableKind::Thread { thread, error } => {
                format!("the {thread} could not start: {error}")
            }
            UnavailableKind::HookThreadStopped => {
                "the hook thread stopped before it started".to_owned()
            }
            UnavailableKind::Integrity => {
                "could not read this process's integrity level".to_owned()
            }
            UnavailableKind::Desktop => "could not read the hook thread's desktop".to_owned(),
            UnavailableKind::Refused { step, error } => format!("Windows refused {step}: {error}"),
        }
    }
}

impl fmt::Display for WindowsUnavailable {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "windows input capture: {}", self.reason())
    }
}

impl error::Error for WindowsUnavailable {
    fn source(&self) -> Option<&(dyn error::Error + 'static)> {
        match &self.kind {
            UnavailableKind::Thread { error, .. } => Some(error),
            UnavailableKind::Refused { error, .. } => Some(error),
            UnavailableKind::AlreadyOpen
            | UnavailableKind::HookThreadStopped
            | UnavailableKind::Integrity
            | UnavailableKind::Desktop => None,
        }
    }
}

impl From<WindowsUnavailable> for Unavailable {
    fn from(unavailable: WindowsUnavailable) -> Self {
        Self {
            source: SourceKind::Windows,
            reason: unavailable.reason(),
        }
    }
}

/// Why the hooks stopped capturing after the source opened.
#[derive(Clone, Debug)]
pub(crate) enum HookFailure {
    /// Windows refused to install a hook again after it removed the hook.
    Reinstall { device: Device, error: WinError },
    /// The hook thread could not read its messages, so its hooks are gone.
    Messages(WinError),
}

impl fmt::Display for HookFailure {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Reinstall { device, error } => write!(
                f,
                "windows input capture: Windows refused to install the {} hook again: {error}",
                device.hook_name()
            ),
            Self::Messages(error) => {
                write!(
                    f,
                    "windows input capture: the hook thread could not read its messages: {error}"
                )
            }
        }
    }
}

impl error::Error for HookFailure {
    fn source(&self) -> Option<&(dyn error::Error + 'static)> {
        match self {
            Self::Reinstall { error, .. } | Self::Messages(error) => Some(error),
        }
    }
}

/// The state the worker, the hook thread, and the forwarding thread share.
#[derive(Debug)]
pub(crate) struct Shared {
    /// Whether the hooks swallow input.
    grab: HookGrab,
    /// Set when the hook thread could not queue an item.
    overflowed: AtomicBool,
    /// Why the source can no longer capture, once it cannot.
    failure: Mutex<Option<HookFailure>>,
}

impl Shared {
    fn new(worker: Heartbeat) -> Self {
        Self {
            grab: HookGrab::new(worker),
            overflowed: AtomicBool::new(false),
            failure: Mutex::new(None),
        }
    }

    pub(crate) fn grabbed(&self) -> bool {
        self.grab.grabbed()
    }

    /// Whether the hooks swallow input, which a worker that stopped
    /// responding ends, as [`HookGrab::swallowing`] decides. The hook
    /// procedure asks on every event.
    pub(crate) fn swallowing(&self) -> bool {
        self.grab.swallowing(Instant::now())
    }

    fn take_took_back(&self) -> bool {
        self.grab.take_took_back()
    }

    fn grab(&self) {
        self.grab.grab();
    }

    /// Stops swallowing. Idempotent.
    pub(crate) fn release(&self) {
        self.grab.release();
    }

    pub(crate) fn overflow(&self) {
        self.overflowed.store(true, Ordering::SeqCst);
    }

    fn take_overflow(&self) -> bool {
        self.overflowed.swap(false, Ordering::SeqCst)
    }

    /// Records why the source can no longer capture, and stops swallowing.
    pub(crate) fn fail(&self, failure: HookFailure) {
        self.release();
        *self.failure.lock() = Some(failure);
    }

    fn failure(&self) -> Option<HookFailure> {
        self.failure.lock().clone()
    }
}

/// The forwarding thread: converts the hook thread's items into reports and
/// sends them to the worker, which can block.
fn forward(items: &Receiver<Item>, reporter: &Reporter, shared: &Shared, hook_thread: u32) {
    let mut stream = HookStream::new();
    let mut out = Vec::new();
    while let Ok(item) = items.recv() {
        if shared.take_overflow() {
            stream.overflowed(&mut out);
        }
        if shared.take_took_back() {
            out.push(Output::End {
                reason: EndReason::Failed,
                detail: Some(
                    "the capture worker stopped responding, so the Windows source returned the input to the host"
                        .to_owned(),
                ),
            });
        }
        stream.push(item, &mut out);
        for output in out.drain(..) {
            if !deliver(output, reporter, shared, hook_thread) {
                debug!(
                    "input capture: the worker has stopped, so the Windows source stops forwarding"
                );
                shared.release();
                return;
            }
        }
    }
    // The hook thread ended. Only a failure ends it before the source drops,
    // and its hooks are gone, so capture has ended too.
    if let Some(failure) = shared.failure() {
        reporter.source(SourceReport::Ended {
            reason: EndReason::Failed,
            detail: Some(failure.to_string()),
        });
    }
}

/// Carries out one output. Answers false once the worker has stopped.
fn deliver(output: Output, reporter: &Reporter, shared: &Shared, hook_thread: u32) -> bool {
    match output {
        Output::Report(report) => reporter.source(report),
        Output::Host(report) => reporter.host(report),
        Output::End { reason, detail } => {
            // The worker releases it too, unless it has stopped responding.
            reporter.release_injection();
            shared.release();
            if reason == EndReason::HookRemoved {
                warn!(
                    detail = detail.as_deref().unwrap_or(""),
                    "input capture: Windows removed a low-level hook, so capture releases and installs it again"
                );
            }
            reporter.source(SourceReport::Ended { reason, detail })
        }
        Output::Reinstall(device) => {
            HookThread::reinstall(hook_thread, device);
            true
        }
        Output::Unmapped(key) => {
            debug!(
                vk = key.vk,
                scan = key.scan,
                extended = key.extended,
                "input capture: a key has no evdev code, so capture cannot deliver it"
            );
            true
        }
    }
}

/// The lock keys that are on, which Windows keeps in the low bit of a key's
/// state.
fn locks() -> Locks {
    // SAFETY: reads the state of a virtual-key code.
    let on = |vk: u16| unsafe { GetKeyState(i32::from(vk)) } & 1 != 0;
    Locks {
        caps: on(VK_CAPITAL.0),
        num: on(VK_NUMLOCK.0),
    }
}

/// What Windows shows down, or `None` when no key or mouse button is. The
/// list names what has an evdev code; Windows also reports keys that have
/// none, which leave it shorter or empty.
fn inputs_down() -> Option<Vec<Held>> {
    let mut any = false;
    let mut named = BTreeSet::new();
    for vk in 1..=254_u16 {
        // SAFETY: reads the asynchronous key state of a virtual-key code.
        let state = unsafe { GetAsyncKeyState(i32::from(vk)) };
        // The most significant bit is set while the key is down.
        if state < 0 {
            any = true;
            named.extend(held_of(vk));
        }
    }
    any.then(|| named.into_iter().collect())
}

/// The key or button a virtual-key code names, through the scan code Windows
/// maps it to, as the keyboard hook converts keys.
fn held_of(vk: u16) -> Option<Held> {
    let button = match vk {
        0x01 => Some(ButtonCode::LEFT),
        0x02 => Some(ButtonCode::RIGHT),
        0x04 => Some(ButtonCode::MIDDLE),
        0x05 => Some(ButtonCode::SIDE),
        0x06 => Some(ButtonCode::EXTRA),
        _ => None,
    };
    if let Some(button) = button {
        return Some(Held::Button(button));
    }
    // SAFETY: maps a virtual-key code to its scan code; no pointer is passed.
    let scan = unsafe { MapVirtualKeyW(u32::from(vk), MAPVK_VK_TO_VSC_EX) };
    if scan == 0 {
        return None;
    }
    key_code(HookKey {
        vk: u32::from(vk),
        scan: scan & 0xff,
        extended: scan & 0xff00 == 0xe000,
        up: false,
    })
    .map(Held::Key)
}
