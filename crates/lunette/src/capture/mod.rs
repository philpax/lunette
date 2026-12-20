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

use std::{cell::RefCell, collections::VecDeque, fmt, ptr, rc::Rc};

use lunette_capture::input_capture::{
    Activation, Availability, CaptureChange, CaptureHandle, CaptureState, Delivery, Presence,
    SourceKind, Toggle, Unavailable,
};
use lunette_lovr::raw;

pub use crate::capture::conf::ToggleSetting;
use crate::capture::translate::{CaptureKeyboard, CapturedInput};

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

/// Capture on a host where no worker runs, because no source could open or
/// the worker thread could not start. Every start is refused as unavailable.
#[derive(Debug)]
pub struct NoCapture {
    availability: Availability,
    refused: RefCell<Vec<Delivery>>,
}

impl NoCapture {
    #[must_use]
    pub fn new(unavailable: Vec<Unavailable>) -> Self {
        Self {
            availability: Availability {
                source: None,
                unavailable,
            },
            refused: RefCell::default(),
        }
    }
}

impl CaptureControl for NoCapture {
    fn availability(&self) -> Availability {
        self.availability.clone()
    }

    fn request_start(&self) {
        self.refused
            .borrow_mut()
            .push(Delivery::Changed(CaptureChange::Refused {
                reason: lunette_capture::input_capture::Refusal::Unavailable,
            }));
    }

    fn request_stop(&self) {}

    fn set_toggle(&self, _toggle: Option<Toggle>) {}

    fn frame(&self, _presence: Presence) {}

    fn drain(&self) -> Vec<Delivery> {
        std::mem::take(&mut self.refused.borrow_mut())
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
    /// The source in use, from the availability until a change names one.
    source: Option<SourceKind>,
    activation: Option<Activation>,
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
        let availability = control.availability();
        Self {
            view: RefCell::new(View {
                state: CaptureState::Inactive,
                source: availability.source.map(|(kind, _)| kind),
                activation: availability.source.map(|(_, activation)| activation),
                toggle: ToggleSetting::DEFAULT,
                keyboard: CaptureKeyboard::default(),
                inputs: VecDeque::new(),
            }),
            control,
        }
    }

    pub(crate) fn status(&self) -> Status {
        let view = self.view.borrow();
        Status {
            state: view.state,
            source: view.source,
            activation: view.activation,
            unavailable: self.control.availability().unavailable,
        }
    }

    /// Whether host injection is refused: while portal capture is active, the
    /// host compositor sends every device's input to lunette, lunette's own
    /// injection included, so injected input would return to capture.
    pub(crate) fn blocks_host_injection(&self) -> bool {
        let view = self.view.borrow();
        view.state == CaptureState::Active && view.source == Some(SourceKind::Portal)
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

    /// Reports the frame and takes what capture delivered.
    pub(crate) fn pump(&self, presence: Presence) -> Vec<Delivery> {
        self.control.frame(presence);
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
                true
            }
            CaptureChange::Refused { .. } => false,
        }
    }
}

/// The XR session's presence this frame. With no session, lunette runs in the
/// desktop simulator, where capture neither refuses nor releases on visibility.
#[must_use]
pub fn presence() -> Presence {
    // SAFETY: both calls read the headset module's state on the frame thread,
    // and its operations table is never null; `lovrHeadsetIsVisible` accepts a
    // null pointer for the main session's visibility it would otherwise write.
    unsafe {
        if raw::lovrHeadsetGetSessionGeneration() == 0 {
            Presence::Simulator
        } else if raw::lovrHeadsetIsVisible(ptr::null_mut()) {
            Presence::Visible
        } else {
            Presence::Hidden
        }
    }
}
