//! Windows-only: the capture source, its shared state, and the forwarding thread.

use std::{
    error, fmt,
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
        mpsc::{self, Receiver},
    },
    thread::{self, JoinHandle},
};

use ::windows::Win32::UI::Input::KeyboardAndMouse::GetAsyncKeyState;
use parking_lot::Mutex;
use tracing::{debug, warn};

use crate::input_capture::{
    hook_stream::{HookStream, Item, Output},
    source::{CaptureSource, Grab, Reporter, SourceError, SourceReport},
    state::{Activation, EndReason, SourceKind, Unavailable},
    windows::thread::HookThread,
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
            return Err(WindowsUnavailable::new(
                "another Windows capture source is open in this process",
            ));
        }
        Self::start(reporter).inspect_err(|_| OPEN.store(false, Ordering::SeqCst))
    }

    fn start(reporter: Reporter) -> Result<Self, WindowsUnavailable> {
        let shared = Arc::new(Shared::default());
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
                Err(WindowsUnavailable::new(format!(
                    "the forwarding thread could not start: {error}"
                )))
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
            return Err(SourceError::new(failure));
        }
        // Swallowing starts before the check, so a press after the check is
        // captured. A press before it reaches the host and shows below, and
        // one that races the check has its release passed to the host.
        self.shared.grabbed.store(true, Ordering::SeqCst);
        if any_input_down() {
            self.shared.release();
            return Ok(Grab::Held);
        }
        Ok(Grab::Grabbed)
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
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct WindowsUnavailable {
    pub reason: String,
}

impl WindowsUnavailable {
    pub(crate) fn new(reason: impl Into<String>) -> Self {
        Self {
            reason: reason.into(),
        }
    }
}

impl fmt::Display for WindowsUnavailable {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "windows input capture: {}", self.reason)
    }
}

impl error::Error for WindowsUnavailable {}

impl From<WindowsUnavailable> for Unavailable {
    fn from(unavailable: WindowsUnavailable) -> Self {
        Self {
            source: SourceKind::Windows,
            reason: unavailable.reason,
        }
    }
}

/// The state the worker, the hook thread, and the forwarding thread share.
#[derive(Debug, Default)]
pub(crate) struct Shared {
    /// Whether the hooks swallow input.
    grabbed: AtomicBool,
    /// Set when the hook thread could not queue an item.
    overflowed: AtomicBool,
    /// Why the source can no longer capture, once it cannot.
    failure: Mutex<Option<String>>,
}

impl Shared {
    pub(crate) fn grabbed(&self) -> bool {
        self.grabbed.load(Ordering::SeqCst)
    }

    /// Stops swallowing. Idempotent.
    pub(crate) fn release(&self) {
        self.grabbed.store(false, Ordering::SeqCst);
    }

    pub(crate) fn overflow(&self) {
        self.overflowed.store(true, Ordering::SeqCst);
    }

    fn take_overflow(&self) -> bool {
        self.overflowed.swap(false, Ordering::SeqCst)
    }

    /// Records why the source can no longer capture, and stops swallowing.
    pub(crate) fn fail(&self, failure: String) {
        self.release();
        *self.failure.lock() = Some(failure);
    }

    fn failure(&self) -> Option<String> {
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
            detail: Some(failure),
        });
    }
}

/// Carries out one output. Answers false once the worker has stopped.
fn deliver(output: Output, reporter: &Reporter, shared: &Shared, hook_thread: u32) -> bool {
    match output {
        Output::Report(report) => reporter.source(report),
        Output::Host(report) => reporter.host(report),
        Output::End { reason, detail } => {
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

/// Whether Windows shows any key or mouse button down.
fn any_input_down() -> bool {
    (1..=254).any(|vk| {
        // SAFETY: reads the asynchronous key state of a virtual-key code.
        let state = unsafe { GetAsyncKeyState(vk) };
        // The most significant bit is set while the key is down.
        state < 0
    })
}
