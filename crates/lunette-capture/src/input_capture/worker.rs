//! The capture worker thread and the handle the frame thread holds.
//!
//! The worker owns the source and the idle inhibitor and runs the controller
//! independently of the Lua frame, so the chord and every automatic release
//! work while the frame is stalled. The frame thread reports each frame and
//! drains what the worker delivered.
//!
//! The source opens and closes on threads of their own, one at a time, so a
//! permission dialog or a slow close holds up neither the frame nor a release.

use std::{
    collections::VecDeque,
    fmt, io,
    panic::{self, AssertUnwindSafe},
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
    source::{
        IdleInhibitor, InjectionHold, Opened, Opener, Purpose, Report, Reporter, SourceError,
        SourceErrorKind,
    },
    state::{CaptureChange, CaptureSettings, CaptureState, Delivery, EndReason, Presence, Refused},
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
    /// A report from the source or the watcher of one opening.
    Report {
        opening: u64,
        report: Report,
    },
    /// The opening thread's answer.
    Opened(Result<Opened, Refused>),
    Start,
    Stop,
    Frame(Presence),
    Configure(CaptureSettings),
    Shutdown,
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
    pub opener: Opener,
    pub inhibitor: Box<dyn IdleInhibitor>,
    /// What host injection holds down, which the worker releases as capture
    /// ends.
    pub injection: Arc<dyn InjectionHold>,
    pub clock: Box<dyn Clock>,
}

impl fmt::Debug for WorkerConfig {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("WorkerConfig").finish_non_exhaustive()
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
    told: Mutex<Told>,
    thread: Option<JoinHandle<()>>,
}

/// What the handle delivered to the frame thread, so it can end capture for a
/// worker that died.
#[derive(Debug, Default)]
struct Told {
    state: CaptureState,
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
            Delivery::Changed(change) => self.state = change.state(),
        }
    }

    /// The deliveries that end capture for a worker that died, once: the end
    /// leaves the state inactive, which nothing changes afterwards.
    fn end_for_dead_worker(&mut self) -> Vec<Delivery> {
        if !self.worker_died || self.state == CaptureState::Inactive {
            return Vec::new();
        }
        let mut ending: Vec<Delivery> = self
            .held
            .releases()
            .into_iter()
            .map(Delivery::Input)
            .collect();
        ending.push(Delivery::Changed(CaptureChange::Ended {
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
    /// Starts the worker thread, which opens no source until a start is
    /// requested or the settings ask it to listen.
    ///
    /// # Errors
    ///
    /// The operating system's error when the thread cannot be created.
    pub fn spawn(config: WorkerConfig) -> std::io::Result<Self> {
        let (worker, receiver) = Worker::new(config)?;
        let inbox = worker.sender.clone();
        let deliveries = Arc::clone(&worker.deliveries);
        let thread = thread::Builder::new()
            .name("lunette-input-capture".to_owned())
            .spawn(move || worker.run(receiver))?;
        Ok(Self {
            inbox,
            deliveries,
            told: Mutex::new(Told::default()),
            thread: Some(thread),
        })
    }

    /// Asks capture to start. The answer arrives as a [`CaptureChange`].
    pub fn request_start(&self) {
        self.send(Message::Start);
    }

    /// Asks capture to end. The answer arrives as a [`CaptureChange`].
    pub fn request_stop(&self) {
        self.send(Message::Stop);
    }

    /// Replaces the settings, which the frame thread reads from the
    /// configuration at startup.
    pub fn configure(&self, settings: CaptureSettings) {
        self.send(Message::Configure(settings));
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
        f.debug_struct("CaptureHandle").finish_non_exhaustive()
    }
}

/// The worker's state: the controller and the things its effects act on.
pub(crate) struct Worker {
    /// Before the source, so that a worker that panics releases what injection
    /// holds before it drops the source, which returns the devices.
    injection: ReleasedInjection,
    controller: Controller,
    source: Slot,
    opener: Opener,
    /// Counts the openings, so a report names the one it belongs to.
    opening: u64,
    /// The thread that closes the last source, which the next opening joins.
    closing: Option<JoinHandle<()>>,
    sender: SyncSender<Message>,
    inhibition: InhibitionThread,
    heartbeat: Heartbeat,
    clock: Box<dyn Clock>,
    pub(crate) deliveries: Arc<DeliveryQueue>,
}

/// What host injection holds, released when the worker goes.
struct ReleasedInjection(Arc<dyn InjectionHold>);

impl Drop for ReleasedInjection {
    fn drop(&mut self) {
        self.0.release();
    }
}

/// The source, as the worker holds it.
enum Slot {
    Closed,
    /// What the source reported before the opening thread handed it over.
    Opening {
        early: Vec<Report>,
    },
    Open(Opened),
}

impl Worker {
    /// The worker over `config` with its inbox, and the idle inhibitor's
    /// thread started.
    ///
    /// # Errors
    ///
    /// The operating system's error when the inhibitor's thread cannot be
    /// created.
    pub(crate) fn new(config: WorkerConfig) -> io::Result<(Self, Receiver<Message>)> {
        let (sender, receiver) = mpsc::sync_channel(INBOX_CAPACITY);
        let worker = Self {
            injection: ReleasedInjection(config.injection),
            controller: Controller::new(config.clock.now()),
            source: Slot::Closed,
            opener: config.opener,
            opening: 0,
            closing: None,
            sender,
            inhibition: InhibitionThread::spawn(config.inhibitor)?,
            heartbeat: Heartbeat::new(Instant::now(), WORKER_TIMEOUT),
            clock: config.clock,
            deliveries: Arc::new(DeliveryQueue::new(DELIVERY_CAPACITY)),
        };
        Ok((worker, receiver))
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
        match message {
            Message::Report { opening, report } => self.report(opening, report),
            Message::Opened(answer) => self.opened(answer),
            Message::Start => self.step(Input::Start),
            Message::Stop => self.step(Input::Stop),
            Message::Frame(presence) => self.step(Input::Frame(presence)),
            Message::Configure(settings) => self.step(Input::Configure(settings)),
            Message::Shutdown => return self.shutdown(),
        }
        self.step(Input::Tick);
    }

    /// Passes a report on, or keeps it until its source is handed over. A
    /// source that has closed is no longer heard.
    fn report(&mut self, opening: u64, report: Report) {
        if opening != self.opening {
            return;
        }
        match &mut self.source {
            Slot::Closed => {}
            Slot::Opening { early } => early.push(report),
            Slot::Open(_) => self.step(match report {
                Report::Source(report) => Input::Source(report),
                Report::Host(report) => Input::Host(report),
            }),
        }
    }

    fn opened(&mut self, answer: Result<Opened, Refused>) {
        let Slot::Opening { early } = std::mem::replace(&mut self.source, Slot::Closed) else {
            return;
        };
        let answer = answer.map(|opened| {
            let info = SourceInfo {
                kind: opened.source.kind(),
                activation: opened.source.activation(),
            };
            let host = opened.host;
            self.source = Slot::Open(opened);
            (info, host)
        });
        self.step(Input::Opened(answer));
        for report in early {
            self.report(self.opening, report);
        }
    }

    fn step(&mut self, input: Input) {
        let now = self.clock.now();
        let mut pending = VecDeque::from([input]);
        while let Some(input) = pending.pop_front() {
            for effect in self.controller.step(input, now) {
                match effect {
                    Effect::Open(purpose) => {
                        if let Err(error) = self.open(purpose) {
                            warn!(%error, "input capture: the thread that opens the source could not start");
                            pending.push_back(Input::Opened(Err(Refused::unavailable(Vec::new()))));
                        }
                    }
                    Effect::Close => self.close(),
                    Effect::Grab => pending.push_back(Input::Grabbed(match &mut self.source {
                        Slot::Open(opened) => opened.source.grab(),
                        Slot::Closed | Slot::Opening { .. } => {
                            Err(SourceError::new(SourceErrorKind::NoSource))
                        }
                    })),
                    Effect::ReleaseInjection => self.injection.0.release(),
                    Effect::Release => self.release(),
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

    /// Opens the source on a thread of its own, once the last one has closed.
    fn open(&mut self, purpose: Purpose) -> io::Result<()> {
        self.opening += 1;
        let reporter = Reporter::new(
            self.sender.clone(),
            self.heartbeat.clone(),
            Arc::clone(&self.injection.0),
            self.opening,
        );
        let opener = Arc::clone(&self.opener);
        let closing = self.closing.take();
        thread::Builder::new()
            .name("lunette-capture-open".to_owned())
            .spawn(move || {
                if let Some(closing) = closing
                    && closing.join().is_err()
                {
                    warn!("input capture: closing the last source panicked");
                }
                let opening = AssertUnwindSafe(|| opener(reporter.clone(), purpose));
                reporter.opened(panic::catch_unwind(opening).unwrap_or_else(|_| {
                    warn!("input capture: opening the source panicked");
                    Err(Refused::unavailable(Vec::new()))
                }));
            })?;
        self.source = Slot::Opening { early: Vec::new() };
        Ok(())
    }

    /// Closes the source on a thread of its own, because a source joins its
    /// reading threads, which may wait for room in this worker's inbox.
    fn close(&mut self) {
        if let Slot::Open(opened) = std::mem::replace(&mut self.source, Slot::Closed) {
            // A closure that no thread takes drops the source here.
            self.closing = thread::Builder::new()
                .name("lunette-capture-close".to_owned())
                .spawn(move || drop(opened))
                .inspect_err(|error| {
                    warn!(%error, "input capture: the thread that closes the source could not start");
                })
                .ok();
        }
    }

    fn release(&mut self) {
        if let Slot::Open(opened) = &mut self.source {
            opened.source.release();
        }
    }

    /// Releases the devices on the way out, without delivering anything: the
    /// frame thread is no longer reading.
    fn shutdown(&mut self) {
        self.injection.0.release();
        self.release();
        self.inhibition.set(false);
    }
}

fn log_change(change: &CaptureChange) {
    match change {
        CaptureChange::Pending(waiting) => {
            info!(waiting = waiting.as_str(), "input capture waits to start");
        }
        CaptureChange::Started { source, .. } => {
            info!(source = source.as_str(), "input capture started");
        }
        CaptureChange::Ended { reason, detail } => info!(
            reason = reason.as_str(),
            detail = detail.as_deref().unwrap_or(""),
            "input capture ended"
        ),
        CaptureChange::Refused(refused) => {
            info!(
                reason = refused.reason.as_str(),
                "input capture refused to start"
            );
        }
        CaptureChange::Unchanged(state) => debug!(
            state = state.as_str(),
            "input capture was already in the state a request asked for"
        ),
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
