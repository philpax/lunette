//! The capture worker thread and the handle the frame thread holds.
//!
//! The worker owns the source and the idle inhibitor and runs the controller
//! independently of the Lua frame, so the toggle and every automatic release
//! work while the frame is stalled. The frame thread reports each frame and
//! drains what the worker delivered.

use std::{
    collections::VecDeque,
    fmt, io,
    sync::{
        Arc,
        mpsc::{self, Receiver, RecvTimeoutError, SyncSender, TrySendError},
    },
    thread::{self, JoinHandle},
    time::{Duration, Instant},
};

use parking_lot::Mutex;
use tracing::{debug, info, warn};

use crate::input_capture::{
    controller::{Controller, Effect, Input, SourceInfo},
    event::{CapturedEvent, HeldInputs},
    heartbeat::{Heartbeat, WORKER_TIMEOUT},
    inhibition::InhibitionThread,
    source::{CaptureSource, IdleInhibitor, Reporter, SourceError, SourceErrorKind, SourceReport},
    state::{
        Availability, CaptureChange, CaptureState, Delivery, EndReason, HostReport, Presence,
        SourceKind, Toggle,
    },
};

/// How many reports the worker's inbox holds before a reading thread waits.
const INBOX_CAPACITY: usize = 1024;

/// How many input events the frame thread's queue holds. Motion and wheel
/// coalesce, so this bounds presses and releases, and a frame that stops
/// reading fills it only after the stall watchdog would have released.
const DELIVERY_CAPACITY: usize = 4096;

/// How often the worker wakes to check the stall watchdog.
const TICK: Duration = Duration::from_millis(100);

/// What reaches the worker's inbox.
#[derive(Debug)]
pub(crate) enum Message {
    Source(SourceReport),
    Host(HostReport),
    Start,
    Stop,
    Frame(Presence),
    SetToggle(Option<Toggle>),
    Shutdown,
}

/// Creates the inbox before the source, because a source starts reporting as
/// soon as it opens. The reporter carries the worker's heartbeat, which the
/// worker beats once it runs.
#[must_use]
pub fn channel() -> (Reporter, Inbox) {
    channel_with(Heartbeat::new(Instant::now(), WORKER_TIMEOUT))
}

/// [`channel`] with a heartbeat a test controls.
pub(crate) fn channel_with(heartbeat: Heartbeat) -> (Reporter, Inbox) {
    let (sender, receiver) = mpsc::sync_channel(INBOX_CAPACITY);
    (
        Reporter::new(sender.clone(), heartbeat.clone()),
        Inbox {
            sender,
            receiver,
            heartbeat,
        },
    )
}

/// The receiving end of the worker's inbox, handed to [`CaptureHandle::spawn`].
pub struct Inbox {
    sender: SyncSender<Message>,
    receiver: Receiver<Message>,
    heartbeat: Heartbeat,
}

impl fmt::Debug for Inbox {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Inbox").finish_non_exhaustive()
    }
}

/// The time the worker reads, so tests can stall the frame without waiting.
pub trait Clock: Send {
    fn now(&self) -> Instant;
}

/// The monotonic clock.
#[derive(Clone, Copy, Debug, Default)]
pub struct SystemClock;

impl Clock for SystemClock {
    fn now(&self) -> Instant {
        Instant::now()
    }
}

/// Everything the worker runs with.
pub struct WorkerConfig {
    pub inbox: Inbox,
    /// The source in use, or `None` when [`Availability::source`] is `None`.
    pub source: Option<Box<dyn CaptureSource>>,
    pub availability: Availability,
    pub inhibitor: Box<dyn IdleInhibitor>,
    pub clock: Box<dyn Clock>,
    pub toggle: Option<Toggle>,
}

impl fmt::Debug for WorkerConfig {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("WorkerConfig")
            .field("availability", &self.availability)
            .field("toggle", &self.toggle)
            .finish_non_exhaustive()
    }
}

/// The frame thread's side of capture.
///
/// Dropping it stops the worker, which releases the devices. A worker that
/// dies cannot deliver the end of capture, so the handle delivers it: the
/// releases of every key and button delivered as held, then an end with the
/// failed reason.
pub struct CaptureHandle {
    inbox: SyncSender<Message>,
    deliveries: Arc<DeliveryQueue>,
    availability: Availability,
    told: Mutex<Told>,
    thread: Option<JoinHandle<()>>,
}

/// What the handle delivered to the frame thread, so it can end capture for a
/// worker that died.
#[derive(Debug, Default)]
struct Told {
    state: CaptureState,
    source: Option<SourceKind>,
    /// What the frame thread was told is held.
    held: HeldInputs,
    /// Whether the worker's inbox closed. A drain then ends capture, once
    /// what the worker delivered before it died has been applied.
    worker_died: bool,
}

/// What the end of capture reports when the worker died.
const WORKER_DIED: &str = "the capture worker stopped";

impl Told {
    fn apply(&mut self, delivery: &Delivery) {
        match delivery {
            Delivery::Input(event) => {
                self.held.apply(event);
            }
            Delivery::Changed(change) => {
                self.state = change.state();
                match change {
                    CaptureChange::Pending { source }
                    | CaptureChange::Started { source }
                    | CaptureChange::Ended { source, .. } => self.source = Some(*source),
                    CaptureChange::Refused { .. } | CaptureChange::Unchanged { .. } => {}
                }
            }
        }
    }

    /// The deliveries that end capture for a worker that died, once: the end
    /// leaves the state inactive, which nothing changes afterwards.
    fn end_for_dead_worker(&mut self) -> Vec<Delivery> {
        if !self.worker_died || self.state == CaptureState::Inactive {
            return Vec::new();
        }
        let Some(source) = self.source else {
            return Vec::new();
        };
        let mut ending: Vec<Delivery> = self
            .held
            .releases()
            .into_iter()
            .map(Delivery::Input)
            .collect();
        ending.push(Delivery::Changed(CaptureChange::Ended {
            source,
            reason: EndReason::Failed,
            detail: Some(WORKER_DIED.to_owned()),
        }));
        for delivery in &ending {
            self.apply(delivery);
        }
        ending
    }
}

impl CaptureHandle {
    /// Starts the worker thread.
    ///
    /// # Errors
    ///
    /// The operating system's error when the thread cannot be created.
    pub fn spawn(config: WorkerConfig) -> std::io::Result<Self> {
        let sender = config.inbox.sender.clone();
        let availability = config.availability.clone();
        let (worker, receiver, deliveries) = Worker::new(config)?;
        let thread = thread::Builder::new()
            .name("lunette-input-capture".to_owned())
            .spawn(move || worker.run(receiver))?;
        Ok(Self {
            inbox: sender,
            deliveries,
            availability,
            told: Mutex::new(Told::default()),
            thread: Some(thread),
        })
    }

    pub fn availability(&self) -> &Availability {
        &self.availability
    }

    /// Asks capture to start. The answer arrives as a [`CaptureChange`].
    pub fn request_start(&self) {
        self.send(Message::Start);
    }

    /// Asks capture to end. The answer arrives as a [`CaptureChange`].
    pub fn request_stop(&self) {
        self.send(Message::Stop);
    }

    /// Replaces the toggle, which the frame thread reads from the configuration
    /// at startup.
    pub fn set_toggle(&self, toggle: Option<Toggle>) {
        self.send(Message::SetToggle(toggle));
    }

    /// Reports a frame. A full inbox skips the report, because the next frame
    /// reports again and the worker is busy with input meanwhile.
    pub fn frame(&self, presence: Presence) {
        match self.inbox.try_send(Message::Frame(presence)) {
            Ok(()) | Err(TrySendError::Full(_)) => {}
            Err(TrySendError::Disconnected(_)) => self.worker_died(),
        }
    }

    /// Everything delivered since the last drain, in order, and the end of
    /// capture once the worker has died.
    pub fn drain(&self) -> Vec<Delivery> {
        if self.thread.as_ref().is_some_and(JoinHandle::is_finished) {
            self.worker_died();
        }
        let mut deliveries = self.deliveries.drain();
        let mut told = self.told.lock();
        for delivery in &deliveries {
            told.apply(delivery);
        }
        deliveries.extend(told.end_for_dead_worker());
        deliveries
    }

    fn send(&self, message: Message) {
        if self.inbox.send(message).is_err() {
            self.worker_died();
        }
    }

    /// Notes that the worker's inbox closed, so a drain ends capture.
    fn worker_died(&self) {
        let mut told = self.told.lock();
        if !told.worker_died {
            warn!(
                "input capture: the worker has stopped, so capture ends and nothing starts it again"
            );
            told.worker_died = true;
        }
    }
}

impl Drop for CaptureHandle {
    fn drop(&mut self) {
        // The thread releases the devices on its way out.
        let _ = self.inbox.send(Message::Shutdown);
        if let Some(thread) = self.thread.take()
            && thread.join().is_err()
        {
            warn!("input capture: the worker thread panicked");
        }
    }
}

impl fmt::Debug for CaptureHandle {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("CaptureHandle")
            .field("availability", &self.availability)
            .finish_non_exhaustive()
    }
}

/// The worker's state: the controller and the things its effects act on.
pub(crate) struct Worker {
    controller: Controller,
    source: Option<Box<dyn CaptureSource>>,
    inhibition: InhibitionThread,
    heartbeat: Heartbeat,
    clock: Box<dyn Clock>,
    deliveries: Arc<DeliveryQueue>,
}

impl Worker {
    /// The worker over `config`, with the idle inhibitor's thread started.
    ///
    /// # Errors
    ///
    /// The operating system's error when the inhibitor's thread cannot be
    /// created.
    pub(crate) fn new(
        config: WorkerConfig,
    ) -> io::Result<(Self, Receiver<Message>, Arc<DeliveryQueue>)> {
        let info = config.source.as_ref().map(|source| SourceInfo {
            kind: source.kind(),
            activation: source.activation(),
        });
        let deliveries = Arc::new(DeliveryQueue::new(DELIVERY_CAPACITY));
        let now = config.clock.now();
        config.inbox.heartbeat.beat(now);
        Ok((
            Self {
                controller: Controller::new(info, config.toggle, now),
                source: config.source,
                inhibition: InhibitionThread::spawn(config.inhibitor)?,
                heartbeat: config.inbox.heartbeat,
                clock: config.clock,
                deliveries: Arc::clone(&deliveries),
            },
            config.inbox.receiver,
            deliveries,
        ))
    }

    fn run(mut self, receiver: Receiver<Message>) {
        loop {
            self.heartbeat.beat(self.clock.now());
            match receiver.recv_timeout(TICK) {
                Ok(Message::Shutdown) | Err(RecvTimeoutError::Disconnected) => break,
                Ok(message) => self.handle(message),
                Err(RecvTimeoutError::Timeout) => self.step(Input::Tick),
            }
        }
        self.shutdown();
        // The inbox closes before the source drops, so a reading thread that
        // waits for room in it fails its send and exits, and a source that
        // joins its threads on drop cannot wait on it forever.
        drop(receiver);
    }

    /// Handles one inbox message, then checks the watchdog, because a stream
    /// of input never lets the receive time out.
    pub(crate) fn handle(&mut self, message: Message) {
        let input = match message {
            Message::Source(report) => Input::Source(report),
            Message::Host(report) => Input::Host(report),
            Message::Start => Input::Start,
            Message::Stop => Input::Stop,
            Message::Frame(presence) => Input::Frame(presence),
            Message::SetToggle(toggle) => Input::SetToggle(toggle),
            Message::Shutdown => return self.shutdown(),
        };
        self.step(input);
        self.step(Input::Tick);
    }

    fn step(&mut self, input: Input) {
        let now = self.clock.now();
        let mut pending = VecDeque::from([input]);
        while let Some(input) = pending.pop_front() {
            for effect in self.controller.step(input, now) {
                match effect {
                    Effect::Grab => pending.push_back(Input::Grabbed(match &mut self.source {
                        Some(source) => source.grab(),
                        None => Err(SourceError::new(SourceErrorKind::NoSource)),
                    })),
                    Effect::Release => {
                        if let Some(source) = &mut self.source {
                            source.release();
                        }
                    }
                    Effect::Inhibit(inhibit) => self.inhibition.set(inhibit),
                    Effect::Deliver(delivery) => {
                        if let Delivery::Changed(change) = &delivery {
                            log_change(change);
                        }
                        if !self.deliveries.push(delivery) {
                            pending.push_back(Input::Overflow);
                        }
                    }
                }
            }
        }
    }

    /// Releases the devices on the way out, without delivering anything: the
    /// frame thread is no longer reading.
    fn shutdown(&mut self) {
        if let Some(source) = &mut self.source {
            source.release();
        }
        self.inhibition.set(false);
    }
}

fn log_change(change: &CaptureChange) {
    match change {
        CaptureChange::Pending { source } => {
            info!(
                source = source.as_str(),
                "input capture waits for every key and button to be released"
            );
        }
        CaptureChange::Started { source } => {
            info!(source = source.as_str(), "input capture started");
        }
        CaptureChange::Ended {
            source,
            reason,
            detail,
        } => info!(
            source = source.as_str(),
            reason = reason.as_str(),
            detail = detail.as_deref().unwrap_or(""),
            "input capture ended"
        ),
        CaptureChange::Refused { reason } => {
            info!(reason = reason.as_str(), "input capture refused to start");
        }
        CaptureChange::Unchanged { state, .. } => {
            debug!(
                state = state.as_str(),
                "input capture was already in the state a request asked for"
            );
        }
    }
}

/// The deliveries waiting for the frame thread.
///
/// Consecutive motion and consecutive wheel turns merge into the last queued
/// one, so a frame that falls behind sees the same total movement in fewer
/// events. Changes and releases are always accepted, because dropping either
/// would strand the frame thread's view of capture or leave a key held.
pub(crate) struct DeliveryQueue {
    items: Mutex<VecDeque<Delivery>>,
    capacity: usize,
}

impl DeliveryQueue {
    pub(crate) fn new(capacity: usize) -> Self {
        Self {
            items: Mutex::new(VecDeque::new()),
            capacity,
        }
    }

    /// Queues a delivery and answers false when the queue is full and the
    /// delivery was refused.
    pub(crate) fn push(&self, delivery: Delivery) -> bool {
        let mut items = self.items.lock();
        if let (Some(Delivery::Input(last)), Delivery::Input(next)) = (items.back_mut(), &delivery)
            && coalesce(last, next)
        {
            return true;
        }
        let essential = match &delivery {
            Delivery::Changed(_) => true,
            Delivery::Input(event) => event.is_release(),
        };
        if !essential && items.len() >= self.capacity {
            return false;
        }
        items.push_back(delivery);
        true
    }

    pub(crate) fn drain(&self) -> Vec<Delivery> {
        self.items.lock().drain(..).collect()
    }
}

/// Merges `next` into `last` when both are motion or both are wheel turns.
fn coalesce(last: &mut CapturedEvent, next: &CapturedEvent) -> bool {
    match (last, next) {
        (
            CapturedEvent::Motion { dx, dy },
            CapturedEvent::Motion {
                dx: next_dx,
                dy: next_dy,
            },
        )
        | (
            CapturedEvent::Wheel { dx, dy },
            CapturedEvent::Wheel {
                dx: next_dx,
                dy: next_dy,
            },
        ) => {
            *dx += next_dx;
            *dy += next_dy;
            true
        }
        _ => false,
    }
}

#[cfg(test)]
mod tests;
