// SPDX-License-Identifier: GPL-3.0-only

//! Captures a portal's PipeWire nodes through `wlx-capture`.

use std::{fmt, num::NonZeroUsize, sync::Arc};

use lunette_capture::{
    mirror::{MonitorStream, MonitorStreams},
    portal::NodeId,
    stream::{CapturedFrame, DrmFormat, FrameQueue, Pushed, Refusal},
};
use tracing::{debug, info, warn};
use wlx_capture::{WlxCapture, frame::WlxFrame, pipewire::capture::PipewireCapture};

use crate::capture::frame::captured_frame;

/// One captured monitor, from the portal's node to the main thread's queue.
///
/// Owns the PipeWire thread: dropping this stops it and joins it.
pub struct CaptureStream {
    name: Arc<str>,
    capture: PipewireCapture<Never>,
    frames: Arc<FrameQueue<CapturedFrame>>,
}

impl CaptureStream {
    /// Connects to a PipeWire node and starts delivering frames.
    ///
    /// `formats` contains the DRM formats and modifiers the caller's importer accepts.
    #[must_use]
    pub fn start(name: impl Into<Arc<str>>, node: NodeId, formats: &[DrmFormat]) -> Self {
        let name = name.into();
        let frames = Arc::new(FrameQueue::new(QUEUE_DEPTH));

        let mut capture = PipewireCapture::new(name.clone(), node.get());
        control(&mut capture).init(formats, Delivery(Arc::clone(&frames)), deliver);

        info!(stream = %name, %node, "started a capture stream");
        Self {
            name,
            capture,
            frames,
        }
    }

    /// Returns the newest frame produced since the last call and discards older
    /// queued frames. Returns `None` when no converted frame is queued.
    #[must_use]
    pub fn latest(&self) -> Option<CapturedFrame> {
        self.frames.take_latest()
    }

    /// Stops the stream producing without releasing the portal session.
    ///
    /// Pausing hides the panel temporarily, while dropping the stream dismisses the monitor.
    pub fn pause(&mut self) {
        control(&mut self.capture).pause();
        debug!(stream = %self.name, "paused a capture stream");
    }

    /// Resumes production after [`Self::pause`] without requesting a new portal session.
    pub fn resume(&mut self) {
        control(&mut self.capture).resume();
        debug!(stream = %self.name, "resumed a capture stream");
    }
}

impl fmt::Debug for CaptureStream {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("CaptureStream")
            .field("name", &self.name)
            .finish_non_exhaustive()
    }
}

impl MonitorStream for CaptureStream {
    fn latest(&mut self) -> Option<CapturedFrame> {
        Self::latest(self)
    }

    fn pause(&mut self) {
        Self::pause(self);
    }

    fn resume(&mut self) {
        Self::resume(self);
    }
}

/// The production source, with one PipeWire stream per granted node.
///
/// Stores the importer's DRM formats, which the entry point supplies because this crate does not depend on a graphics API.
#[derive(Clone, Debug)]
pub struct PipewireStreams {
    formats: Vec<DrmFormat>,
}

impl PipewireStreams {
    #[must_use]
    pub fn new(formats: Vec<DrmFormat>) -> Self {
        Self { formats }
    }
}

impl MonitorStreams for PipewireStreams {
    fn open(&mut self, name: &str, node: NodeId) -> Option<Box<dyn MonitorStream>> {
        Some(Box::new(CaptureStream::start(name, node, &self.formats)))
    }
}

/// The number of frames held before the oldest is discarded.
///
/// Two entries cover one frame being drawn and one arriving, and a deeper queue adds only latency.
pub(crate) const QUEUE_DEPTH: NonZeroUsize = NonZeroUsize::MIN.saturating_add(1);

/// Data passed to the PipeWire callback through its user-data parameter, because the callback has a bare `fn` type.
struct Delivery(Arc<FrameQueue<CapturedFrame>>);

/// The callback's channel payload type.
///
/// Frames go to [`FrameQueue`] instead, because `WlxCapture`'s channel discards the newest frames when full.
type Never = std::convert::Infallible;

/// Selects the `WlxCapture` implementation used by a call.
///
/// `PipewireCapture<R>` implements `WlxCapture<U, R>` for every `U`, so fixing `U` avoids ambiguous method calls.
fn control(capture: &mut PipewireCapture<Never>) -> &mut impl WlxCapture<Delivery, Never> {
    capture
}

/// Converts one frame on PipeWire's callback thread.
fn deliver(delivery: &Delivery, frame: WlxFrame) -> Option<Never> {
    let queue = &delivery.0;

    match captured_frame(&frame) {
        Ok(frame) => {
            if queue.push(frame) == Pushed::DroppedOldest {
                debug!("the frame queue was full, so an undrawn frame was discarded");
            }
        }
        Err(error) => match queue.record_refusal() {
            // Warn once per stream, because a persistent refusal would warn every frame.
            Refusal::First => {
                warn!(%error, "a captured frame could not be carried to the importer")
            }
            Refusal::Again => debug!(%error, "a captured frame could not be carried again"),
        },
    }

    None
}
