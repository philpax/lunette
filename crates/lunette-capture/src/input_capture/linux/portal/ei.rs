//! Linux-only: the production [`EiStream`], a libei receiver context over the
//! socket the portal hands back, through `reis`.
//!
//! The handshake runs on the thread that opens the source, bounded so startup
//! cannot hang. The event converter is not `Send`, so the portal thread builds
//! it from the finished handshake.

use std::{
    io,
    os::{
        fd::{AsRawFd, RawFd},
        unix::net::UnixStream,
    },
    time::{Duration, Instant},
};

use reis::{
    Interface, PendingRequestResult,
    ei::{self, button::ButtonState, handshake::ContextType, keyboard::KeyState},
    event::{DeviceCapability, EiEvent, EiEventConverter},
    handshake::{EiHandshaker, HandshakeResp},
};
use tracing::{debug, warn};

use crate::input_capture::linux::{
    clock::MonotonicTime,
    portal::{
        error::EiError,
        input::{EiInput, EiStream, RawInput},
        wait,
    },
};

/// The name the compositor sees for lunette's EI client.
const CLIENT_NAME: &str = "lunette";

/// A connection that finished the handshake.
pub(crate) struct Handshaken {
    context: ei::Context,
    response: HandshakeResp,
}

/// Performs the receiver handshake on the socket from `ConnectToEIS`, within
/// `timeout`.
pub(crate) fn handshake(socket: UnixStream, timeout: Duration) -> Result<Handshaken, EiError> {
    let context = ei::Context::new(socket).map_err(EiError::Io)?;
    let mut handshaker = EiHandshaker::new(CLIENT_NAME, ContextType::Receiver);
    let deadline = Instant::now() + timeout;
    loop {
        while let Some(pending) = context.pending_event() {
            let event = match pending {
                PendingRequestResult::Request(event) => event,
                PendingRequestResult::ParseError(error) => {
                    return Err(EiError::Protocol(error.to_string()));
                }
                PendingRequestResult::InvalidObject(id) => {
                    return Err(EiError::Protocol(format!(
                        "an event for unknown object {id}"
                    )));
                }
            };
            match handshaker.handle_event(event) {
                Ok(Some(response)) => return Ok(Handshaken { context, response }),
                Ok(None) => {}
                Err(error) => return Err(EiError::Protocol(error.to_string())),
            }
        }
        let remaining = deadline.saturating_duration_since(Instant::now());
        if remaining.is_zero() {
            return Err(EiError::TimedOut(timeout));
        }
        wait::readable([context.as_raw_fd()], remaining).map_err(EiError::Io)?;
        match context.read() {
            Ok(_) => {}
            Err(error) if error.kind() == io::ErrorKind::UnexpectedEof => {
                return Err(EiError::Closed);
            }
            Err(error) => return Err(EiError::Io(error)),
        }
    }
}

/// The EIS connection after the handshake.
pub(crate) struct ReisStream {
    context: ei::Context,
    converter: EiEventConverter,
    /// Whether the connection ended, after which nothing more is read.
    ended: bool,
}

impl ReisStream {
    pub(crate) fn new(handshaken: Handshaken) -> Self {
        let Handshaken { context, response } = handshaken;
        Self {
            converter: EiEventConverter::new(&context, response),
            context,
            ended: false,
        }
    }

    pub(crate) fn fd(&self) -> RawFd {
        self.context.as_raw_fd()
    }

    fn convert(&self, event: EiEvent) -> Option<EiInput> {
        match event {
            EiEvent::SeatAdded(added) => {
                added.seat.bind_capabilities(
                    DeviceCapability::Pointer
                        | DeviceCapability::Button
                        | DeviceCapability::Scroll
                        | DeviceCapability::Keyboard,
                );
                if let Err(error) = self.context.flush() {
                    warn!("input capture: binding the EI seat's devices failed: {error}");
                }
                None
            }
            EiEvent::DeviceAdded(added) => {
                debug!(
                    name = added.device.name().unwrap_or_default(),
                    "input capture: the compositor added an EI device"
                );
                None
            }
            EiEvent::DeviceRemoved(removed) => Some(EiInput::DeviceRemoved {
                device: device_id(removed.device.device()),
            }),
            EiEvent::DeviceStartEmulating(started) => {
                debug!(
                    sequence = started.sequence,
                    "input capture: an EI device started emulating"
                );
                Some(EiInput::StartEmulating {
                    device: device_id(started.device.device()),
                })
            }
            EiEvent::DeviceStopEmulating(stopped) => Some(EiInput::StopEmulating {
                device: device_id(stopped.device.device()),
            }),
            EiEvent::KeyboardKey(key) => Some(input(
                RawInput::Key {
                    key: key.key,
                    pressed: key.state == KeyState::Press,
                },
                key.time,
            )),
            EiEvent::Button(button) => Some(input(
                RawInput::Button {
                    button: button.button,
                    pressed: button.state == ButtonState::Press,
                },
                button.time,
            )),
            EiEvent::PointerMotion(motion) => Some(input(
                RawInput::Motion {
                    dx: motion.dx,
                    dy: motion.dy,
                },
                motion.time,
            )),
            EiEvent::ScrollDiscrete(scroll) => Some(input(
                RawInput::ScrollDiscrete {
                    dx: scroll.discrete_dx,
                    dy: scroll.discrete_dy,
                },
                scroll.time,
            )),
            EiEvent::ScrollDelta(scroll) => Some(input(
                RawInput::ScrollSmooth {
                    dx: scroll.dx,
                    dy: scroll.dy,
                },
                scroll.time,
            )),
            EiEvent::Disconnected(disconnected) => Some(EiInput::Disconnected {
                detail: format!(
                    "the compositor disconnected lunette ({:?}{})",
                    disconnected.reason,
                    disconnected
                        .explanation
                        .map(|explanation| format!(": {explanation}"))
                        .unwrap_or_default()
                ),
            }),
            // Absolute motion and touch are never bound, and lunette reads
            // neither modifiers nor keymaps: EI keys are evdev codes.
            EiEvent::SeatRemoved(_)
            | EiEvent::DevicePaused(_)
            | EiEvent::DeviceResumed(_)
            | EiEvent::KeyboardModifiers(_)
            | EiEvent::Frame(_)
            | EiEvent::PointerMotionAbsolute(_)
            | EiEvent::ScrollStop(_)
            | EiEvent::ScrollCancel(_)
            | EiEvent::TouchDown(_)
            | EiEvent::TouchUp(_)
            | EiEvent::TouchMotion(_)
            | EiEvent::TouchCancel(_)
            | EiEvent::TextKeysym(_)
            | EiEvent::TextUtf8(_) => None,
        }
    }
}

impl EiStream for ReisStream {
    fn read(&mut self) -> Vec<EiInput> {
        let mut inputs = Vec::new();
        if self.ended {
            return inputs;
        }
        // What arrived before a failed read is still handled first.
        let failure = match self.context.read() {
            Ok(_) => None,
            Err(error) if error.kind() == io::ErrorKind::UnexpectedEof => {
                Some("the compositor closed the connection".to_owned())
            }
            Err(error) => Some(error.to_string()),
        };
        let mut broken = None;
        while let Some(pending) = self.context.pending_event() {
            match pending {
                PendingRequestResult::Request(event) => {
                    if let Err(error) = self.converter.handle_event(event) {
                        broken = Some(format!("the compositor broke the protocol: {error}"));
                        break;
                    }
                }
                PendingRequestResult::ParseError(error) => {
                    broken = Some(format!("the compositor broke the protocol: {error}"));
                    break;
                }
                // An event for an object lunette has already destroyed.
                PendingRequestResult::InvalidObject(_) => {}
            }
        }
        while let Some(event) = self.converter.next_event() {
            inputs.extend(self.convert(event));
        }
        if let Some(detail) = broken.or(failure) {
            self.ended = true;
            inputs.push(EiInput::Disconnected { detail });
        }
        inputs
    }
}

/// An input event with its frame's stamp, which libei gives in microseconds of
/// `CLOCK_MONOTONIC`.
fn input(raw: RawInput, micros: u64) -> EiInput {
    EiInput::Input {
        raw,
        time: MonotonicTime::new(Duration::from_micros(micros)),
    }
}

/// The EI object id of a device, unique within the connection.
fn device_id(device: &ei::Device) -> u64 {
    device.as_object().id()
}
