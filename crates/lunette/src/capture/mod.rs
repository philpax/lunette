//! The frame thread's side of host input capture.
//!
//! The capture worker in `lunette-capture` owns the devices, the native chord,
//! and every release. This module reports each frame's XR presence to it,
//! keeps the capture state Lua reads, and translates captured input into
//! LÖVR's key, text, and mouse callbacks, which reach the frame dispatch tagged
//! with their source. `docs/development/native/host-desktop.md#input-capture`
//! specifies capture, and `lua/lunette-contracts/docs/input.md#frame-dispatch`
//! the source tagging.

pub(crate) mod bindings;
pub mod conf;
pub(crate) mod desktop_keys;
mod keys;
pub(crate) mod translate;

mod open;

use std::{cell::RefCell, collections::VecDeque, fmt, ptr, rc::Rc};

use lunette_capture::{
    hid::identity::InjectionGrab,
    input_capture::{
        CaptureChange, CaptureHandle, CaptureSettings, CaptureState, Delivery, Presence,
        SourceKind, Unavailable, Waiting,
    },
};
use lunette_lovr::raw;
use tracing::warn;

pub use crate::capture::open::{CaptureConfig, start};
use crate::capture::translate::{CaptureKeyboard, CapturedInput};

/// What the frame thread asks of capture, so tests can stand in for the worker.
pub trait CaptureControl: fmt::Debug {
    fn request_start(&self);
    fn request_stop(&self);
    fn configure(&self, settings: CaptureSettings);
    /// Reports a frame and the XR session's presence.
    fn frame(&self, presence: Presence);
    /// Everything delivered since the last drain, in order.
    fn drain(&self) -> Vec<Delivery>;
}

impl CaptureControl for CaptureHandle {
    fn request_start(&self) {
        Self::request_start(self);
    }

    fn request_stop(&self) {
        Self::request_stop(self);
    }

    fn configure(&self, settings: CaptureSettings) {
        Self::configure(self, settings);
    }

    fn frame(&self, presence: Presence) {
        Self::frame(self, presence);
    }

    fn drain(&self) -> Vec<Delivery> {
        Self::drain(self)
    }
}

/// Capture with no worker, for tests that do not exercise capture. It answers
/// nothing.
#[cfg(test)]
#[derive(Debug)]
pub struct NoCapture;

#[cfg(test)]
impl CaptureControl for NoCapture {
    fn request_start(&self) {}

    fn request_stop(&self) {}

    fn configure(&self, _settings: CaptureSettings) {}

    fn frame(&self, _presence: Presence) {}

    fn drain(&self) -> Vec<Delivery> {
        Vec::new()
    }
}

/// Capture as the main Lua state sees it: the reported state, the settings that
/// `conf.luau` set, and the captured input waiting for dispatch.
#[derive(Debug)]
pub struct CaptureSession {
    control: Rc<dyn CaptureControl>,
    view: RefCell<View>,
}

#[derive(Debug, Default)]
struct View {
    status: Status,
    /// Whether another process grabbed host injection's devices when capture
    /// last started.
    injection: InjectionGrab,
    settings: CaptureSettings,
    keyboard: CaptureKeyboard,
    inputs: VecDeque<CapturedInput>,
}

/// What `lunette.inputCapture()` answers.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub(crate) struct Status {
    pub state: CaptureState,
    /// What a pending start waits for.
    pub waiting: Option<Waiting>,
    /// The source that captures, while capture is active.
    pub source: Option<SourceKind>,
    /// Why each source could not capture, when that refused the last start.
    pub unavailable: Vec<Unavailable>,
    /// Whether a source reads the keyboard while capture is off, so that the
    /// chord starts capture.
    pub listening: bool,
}

impl CaptureSession {
    #[must_use]
    pub fn new(control: Rc<dyn CaptureControl>) -> Self {
        Self {
            view: RefCell::default(),
            control,
        }
    }

    pub(crate) fn status(&self) -> Status {
        self.view.borrow().status.clone()
    }

    /// Whether capture holds the devices, as the last frame boundary left it.
    pub(crate) fn active(&self) -> bool {
        self.view.borrow().status.state == CaptureState::Active
    }

    /// Whether host injection is refused, because injected input would return
    /// to capture rather than reach the host desktop.
    pub(crate) fn blocks_host_injection(&self) -> bool {
        self.host_refusal().is_some()
    }

    /// Why host injection is refused now, if it is. While portal capture is
    /// active, the host compositor sends every device's input to lunette,
    /// lunette's own injection included. While another process, such as a key
    /// remapper, grabs injection's devices, it types their input again on a
    /// device of its own, which capture takes.
    pub(crate) fn host_refusal(&self) -> Option<String> {
        let view = self.view.borrow();
        if view.status.state != CaptureState::Active {
            return None;
        }
        if view.status.source == Some(SourceKind::Portal) {
            return Some(
                "portal capture is active, and the host compositor sends lunette's injected input \
                 back to capture rather than to the host desktop"
                    .to_owned(),
            );
        }
        match &view.injection {
            InjectionGrab::Free => None,
            InjectionGrab::Grabbed(products) => Some(format!(
                "another process, such as a key remapper, grabs {}, so lunette's injected input \
                 would return to capture rather than reach the host desktop",
                products
                    .iter()
                    .map(|product| product.name())
                    .collect::<Vec<_>>()
                    .join(", ")
            )),
        }
    }

    /// Records whether another process grabs host injection's devices, which
    /// the frame thread checks as capture starts.
    pub(crate) fn note_injection_grab(&self, grab: InjectionGrab) {
        if let InjectionGrab::Grabbed(products) = &grab {
            warn!(
                devices = ?products.iter().map(|product| product.name()).collect::<Vec<_>>(),
                "host input capture: another process, such as a key remapper, grabs lunette's injection \
                 devices, so host sinks refuse input while capture is active; configure it to leave \
                 lunette's devices alone"
            );
        }
        self.view.borrow_mut().injection = grab;
    }

    pub(crate) fn request_start(&self) {
        self.control.request_start();
    }

    pub(crate) fn request_stop(&self) {
        self.control.request_stop();
    }

    /// Applies the settings `conf.luau` set.
    pub fn configure(&self, settings: CaptureSettings) {
        self.view.borrow_mut().settings = settings.clone();
        self.control.configure(settings);
    }

    pub(crate) fn settings(&self) -> CaptureSettings {
        self.view.borrow().settings.clone()
    }

    pub(crate) fn take_input(&self) -> Option<CapturedInput> {
        self.view.borrow_mut().inputs.pop_front()
    }

    /// Drops input whose dispatch the frame boundary discarded, so a later
    /// dispatch cannot deliver it.
    pub(crate) fn clear_inputs(&self) {
        self.view.borrow_mut().inputs.clear();
    }

    /// Reports the frame and takes what capture delivered. A frame with no
    /// presence reports nothing, so a headless session never opens capture.
    pub(crate) fn pump(&self, presence: Option<Presence>) -> Vec<Delivery> {
        if let Some(presence) = presence {
            self.control.frame(presence);
        }
        self.control.drain()
    }

    /// Queues the callbacks one captured event produces and answers how many.
    pub(crate) fn queue_input(
        &self,
        event: lunette_capture::input_capture::CapturedEvent,
        text: &dyn Fn(
            lunette_capture::input_capture::KeyCode,
            &lunette_protocol::ModifierState,
        ) -> Option<String>,
    ) -> usize {
        let mut view = self.view.borrow_mut();
        let inputs = view.keyboard.translate(event, text);
        let count = inputs.len();
        view.inputs.extend(inputs);
        count
    }

    /// Records whether the chord starts capture now.
    pub(crate) fn note_listening(&self, listening: bool) {
        self.view.borrow_mut().status.listening = listening;
    }

    /// Records a change, and answers whether it ended active capture.
    pub(crate) fn apply(&self, change: &CaptureChange) -> bool {
        if matches!(change, CaptureChange::Unchanged(_)) {
            return false;
        }
        let mut view = self.view.borrow_mut();
        let mut status = Status {
            state: change.state(),
            listening: view.status.listening,
            ..Status::default()
        };
        match change {
            CaptureChange::Pending(waiting) => status.waiting = Some(*waiting),
            CaptureChange::Started { source, locks } => {
                status.source = Some(*source);
                view.keyboard = CaptureKeyboard::new(*locks);
            }
            CaptureChange::Refused(refused) => status.unavailable.clone_from(&refused.unavailable),
            CaptureChange::Ended { .. } | CaptureChange::Unchanged(_) => {}
        }
        let previous = std::mem::replace(&mut view.status, status);
        let ended = previous.state == CaptureState::Active;
        if ended {
            view.injection = InjectionGrab::Free;
        }
        ended
    }
}

/// The XR session's presence this frame, or `None` for a session with
/// neither an XR session nor a desktop window, which has no user to capture
/// input for. With a window and no XR session, lunette runs in the desktop
/// simulator, where capture neither refuses nor releases on visibility.
#[must_use]
pub fn presence() -> Option<Presence> {
    // SAFETY: the calls read the headset module's and the window's state on
    // the frame thread, and the headset's operations table is never null;
    // `lovrHeadsetIsVisible` accepts a null pointer for the main session's
    // visibility it would otherwise write.
    unsafe {
        if raw::lovrHeadsetGetSessionGeneration() != 0 {
            Some(if raw::lovrHeadsetIsVisible(ptr::null_mut()) {
                Presence::Visible
            } else {
                Presence::Hidden
            })
        } else if raw::os_window_is_open() {
            Some(Presence::Simulator)
        } else {
            None
        }
    }
}
