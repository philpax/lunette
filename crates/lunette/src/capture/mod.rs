//! The frame thread's side of host input capture.
//!
//! The capture worker in `lunette-capture` owns the devices, the native toggle,
//! and every release. This module reports each frame's XR presence to it,
//! keeps the capture state Lua reads, and translates captured input into
//! LÖVR's key, text, and mouse callbacks, which reach the frame dispatch tagged
//! with their source. `docs/development/native/host-desktop.md#input-capture`
//! specifies capture, and `lua/lunette-contracts/docs/input.md#frame-dispatch`
//! the source tagging.

pub(crate) mod bindings;
pub mod conf;
mod keys;
pub(crate) mod translate;

mod lazy;
mod open;

use std::{cell::RefCell, collections::VecDeque, fmt, ptr, rc::Rc};

use lunette_capture::{
    hid::identity::InjectionGrab,
    input_capture::{
        Activation, Availability, CaptureChange, CaptureHandle, CaptureState, Delivery, Presence,
        SourceKind, Toggle, Unavailable,
    },
};
use lunette_lovr::raw;
use tracing::warn;

use crate::capture::translate::{CaptureKeyboard, CapturedInput};
pub use crate::capture::{
    conf::ToggleSetting,
    lazy::{CaptureOpener, LazyCapture, OpenedCapture},
    open::{CaptureConfig, opener},
};

/// What the frame thread asks of capture, so tests can stand in for the worker.
pub trait CaptureControl: fmt::Debug {
    fn availability(&self) -> Availability;
    fn request_start(&self);
    fn request_stop(&self);
    fn set_toggle(&self, toggle: Option<Toggle>);
    /// Reports a frame and the XR session's presence.
    fn frame(&self, presence: Presence);
    /// Everything delivered since the last drain, in order.
    fn drain(&self) -> Vec<Delivery>;
}

impl CaptureControl for CaptureHandle {
    fn availability(&self) -> Availability {
        Self::availability(self).clone()
    }

    fn request_start(&self) {
        Self::request_start(self);
    }

    fn request_stop(&self) {
        Self::request_stop(self);
    }

    fn set_toggle(&self, toggle: Option<Toggle>) {
        Self::set_toggle(self, toggle);
    }

    fn frame(&self, presence: Presence) {
        Self::frame(self, presence);
    }

    fn drain(&self) -> Vec<Delivery> {
        Self::drain(self)
    }
}

/// Capture with no worker, for tests that do not exercise capture. Every start
/// is refused as unavailable, and every stop answered unchanged.
#[cfg(test)]
#[derive(Debug)]
pub struct NoCapture {
    availability: Availability,
    answers: RefCell<Vec<Delivery>>,
}

#[cfg(test)]
impl NoCapture {
    #[must_use]
    pub fn new(unavailable: Vec<Unavailable>) -> Self {
        Self {
            availability: Availability {
                source: None,
                unavailable,
            },
            answers: RefCell::default(),
        }
    }
}

#[cfg(test)]
impl CaptureControl for NoCapture {
    fn availability(&self) -> Availability {
        self.availability.clone()
    }

    fn request_start(&self) {
        self.answers
            .borrow_mut()
            .push(Delivery::Changed(CaptureChange::Refused {
                reason: lunette_capture::input_capture::Refusal::Unavailable,
            }));
    }

    fn request_stop(&self) {
        self.answers
            .borrow_mut()
            .push(Delivery::Changed(CaptureChange::Unchanged {
                state: CaptureState::Inactive,
                source: None,
            }));
    }

    fn set_toggle(&self, _toggle: Option<Toggle>) {}

    fn frame(&self, _presence: Presence) {}

    fn drain(&self) -> Vec<Delivery> {
        std::mem::take(&mut self.answers.borrow_mut())
    }
}

/// Capture as the main Lua state sees it: the reported state, the toggle that
/// `conf.luau` set, and the captured input waiting for dispatch.
#[derive(Debug)]
pub struct CaptureSession {
    control: Rc<dyn CaptureControl>,
    view: RefCell<View>,
}

#[derive(Debug)]
struct View {
    state: CaptureState,
    /// The source the last change named, which the availability supplies
    /// until one does.
    source: Option<SourceKind>,
    /// Whether another process grabbed host injection's devices when capture
    /// last started.
    injection: InjectionGrab,
    toggle: ToggleSetting,
    keyboard: CaptureKeyboard,
    inputs: VecDeque<CapturedInput>,
}

/// What `lunette.inputCapture()` answers.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct Status {
    pub state: CaptureState,
    pub source: Option<SourceKind>,
    pub activation: Option<Activation>,
    pub unavailable: Vec<Unavailable>,
}

impl CaptureSession {
    #[must_use]
    pub fn new(control: Rc<dyn CaptureControl>) -> Self {
        Self {
            view: RefCell::new(View {
                state: CaptureState::Inactive,
                source: None,
                injection: InjectionGrab::Free,
                toggle: ToggleSetting::DEFAULT,
                keyboard: CaptureKeyboard::default(),
                inputs: VecDeque::new(),
            }),
            control,
        }
    }

    /// The state, and the availability as of now, because capture opens its
    /// sources only once the session presents its first frame.
    pub(crate) fn status(&self) -> Status {
        let view = self.view.borrow();
        let availability = self.control.availability();
        Status {
            state: view.state,
            source: view
                .source
                .or_else(|| availability.source.map(|(kind, _)| kind)),
            activation: availability.source.map(|(_, activation)| activation),
            unavailable: availability.unavailable,
        }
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
        if view.state != CaptureState::Active {
            return None;
        }
        if view.source == Some(SourceKind::Portal) {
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

    /// Applies the toggle `conf.luau` set.
    pub fn configure(&self, setting: ToggleSetting) {
        self.view.borrow_mut().toggle = setting;
        self.control.set_toggle(setting.toggle());
    }

    pub(crate) fn toggle(&self) -> ToggleSetting {
        self.view.borrow().toggle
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
            &lunette_compositor::protocol::ModifierState,
        ) -> Option<String>,
    ) -> usize {
        let mut view = self.view.borrow_mut();
        let inputs = view.keyboard.translate(event, text);
        let count = inputs.len();
        view.inputs.extend(inputs);
        count
    }

    /// Records a change, and answers whether it ended capture.
    pub(crate) fn apply(&self, change: &CaptureChange) -> bool {
        let mut view = self.view.borrow_mut();
        view.state = change.state();
        match change {
            CaptureChange::Pending { source } => {
                view.source = Some(*source);
                false
            }
            CaptureChange::Started { source } => {
                view.source = Some(*source);
                view.keyboard.reset();
                false
            }
            CaptureChange::Ended { source, .. } => {
                view.source = Some(*source);
                view.injection = InjectionGrab::Free;
                true
            }
            CaptureChange::Refused { .. } => false,
            CaptureChange::Unchanged { source, .. } => {
                if let Some(source) = source {
                    view.source = Some(*source);
                }
                false
            }
        }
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
