//! Linux-only: the evdev source's reading thread, and the [`Platform`] seam it
//! reaches the device directory, the device nodes, and its wait through.
//!
//! The thread waits on every device, on the directory's changes, and on a
//! wake from the source. It reads and translates a ready device's events under
//! the table's lock and reports them after letting go, opens and classifies a
//! node that appears, and drops a device that leaves. It exits when the source
//! stops it, when the worker stops taking reports, or when its wait fails,
//! which it reports as the end of capture. On every exit, including a panic,
//! it releases the devices and closes the table to later grabs, so no device
//! stays withheld with nothing reading it.
//!
//! The thread also watches the worker's heartbeat, at least every quarter of a
//! second and while it waits for room in a full inbox. A worker that stops
//! responding while capture holds the devices gets them taken back: the
//! thread releases them and reports the end of capture, which the worker
//! reads if it recovers.

use std::{
    collections::BTreeSet,
    error, fmt, io,
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
    thread,
    time::Duration,
};

use parking_lot::Mutex;
use tracing::{debug, warn};

use crate::input_capture::{
    linux::{
        clock::ClockReference,
        evdev::{
            device::{Device, Opened},
            hotplug::{NodeChange, NodeName},
            selection::{self, Selection},
            table::{DeviceKey, Read, Table},
            unavailable::ScanOutcome,
        },
    },
    source::{Reporter, SourceError, SourceErrorKind, SourceReport, Unsent},
    state::EndReason,
};

/// The reading thread's outside world.
pub(crate) trait Platform: Send + 'static {
    type Device: Device;
    type Waker: Waker;

    /// What another thread wakes the reading thread's wait through.
    fn waker(&self) -> Self::Waker;

    /// The event nodes the directory holds now, in name order.
    fn scan(&mut self) -> io::Result<Vec<NodeName>>;

    /// Opens a node and reads what its device reports about itself.
    fn open(&mut self, node: &NodeName) -> io::Result<Opened<Self::Device>>;

    /// Includes a device in the wait.
    fn watch(&mut self, key: DeviceKey, device: &Self::Device) -> io::Result<()>;

    /// Removes a device from the wait, before it closes.
    fn unwatch(&mut self, key: DeviceKey, device: &Self::Device);

    /// Blocks until a device, the directory, or a wake is ready, or until
    /// `timeout` passes, and appends what is ready. Appends nothing when the
    /// timeout passed or a signal interrupted the wait.
    fn wait(&mut self, ready: &mut Vec<Ready>, timeout: Duration) -> io::Result<()>;
}

/// Wakes the reading thread's wait from another thread.
pub(crate) trait Waker: Send + 'static {
    fn wake(&self);
}

/// Something the reading thread's wait found ready.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) enum Ready {
    /// The source woke the thread.
    Control,
    Device(DeviceKey),
    Node(NodeChange),
}

/// What the source and the reading thread share.
#[derive(Debug)]
pub(crate) struct Shared<D> {
    pub(crate) table: Mutex<Table<D>>,
    /// Set by the source before it wakes the thread to stop it.
    pub(crate) stopping: AtomicBool,
}

impl<D: Device> Shared<D> {
    pub(crate) fn new() -> Self {
        Self {
            table: Mutex::new(Table::new()),
            stopping: AtomicBool::new(false),
        }
    }

    pub(crate) fn stop(&self) {
        self.stopping.store(true, Ordering::Release);
    }

    fn stopping(&self) -> bool {
        self.stopping.load(Ordering::Acquire)
    }
}

pub(crate) struct Reader<P: Platform> {
    platform: P,
    shared: Arc<Shared<P::Device>>,
    reporter: Reporter,
    /// Nodes whose devices capture leaves to the host. An attribute change does
    /// not make such a device capturable, so the node is not opened again
    /// until it is removed.
    ignored: BTreeSet<NodeName>,
    reports: Vec<SourceReport>,
    /// Whether the thread took the devices back from a worker that stopped
    /// responding, and has yet to report it.
    took_back: bool,
    finished: bool,
}

/// How often the reading thread checks the worker's heartbeat while nothing
/// else wakes it.
const HEARTBEAT_CHECK: Duration = Duration::from_millis(250);

/// How long the reading thread waits for room in a full inbox before it
/// checks the worker's heartbeat and its stop flag again.
const SEND_RETRY: Duration = Duration::from_millis(20);

/// What the end of capture reports when the reading thread took the devices
/// back.
const TOOK_BACK: &str =
    "the capture worker stopped responding, so the evdev source returned the devices to the host";

/// Why the reading thread exits.
enum Exit {
    /// The source stopped it.
    Stopped,
    /// The worker stopped taking reports.
    WorkerGone,
    Failed(ReaderFailure),
}

/// How the reading thread failed.
#[derive(Debug)]
enum ReaderFailure {
    Wait(io::Error),
    Panicked,
}

impl fmt::Display for ReaderFailure {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Wait(error) => write!(
                f,
                "evdev input capture: could not wait for input devices: {error}"
            ),
            Self::Panicked => f.write_str("evdev input capture: the reading thread panicked"),
        }
    }
}

impl error::Error for ReaderFailure {
    fn source(&self) -> Option<&(dyn error::Error + 'static)> {
        match self {
            Self::Wait(error) => Some(error),
            Self::Panicked => None,
        }
    }
}

/// Whether the thread goes on after sending reports.
enum Flow {
    Continue,
    WorkerGone,
    /// The source stopped the thread while it waited for room in the inbox.
    Stopped,
}

impl Flow {
    /// How the thread exits, if it does.
    const fn exit(self) -> Option<Exit> {
        match self {
            Self::Continue => None,
            Self::WorkerGone => Some(Exit::WorkerGone),
            Self::Stopped => Some(Exit::Stopped),
        }
    }
}

impl<P: Platform> Reader<P> {
    pub(crate) fn new(platform: P, shared: Arc<Shared<P::Device>>, reporter: Reporter) -> Self {
        Self {
            platform,
            shared,
            reporter,
            ignored: BTreeSet::new(),
            reports: Vec::new(),
            took_back: false,
            finished: false,
        }
    }

    /// Opens every node in the directory, before the thread starts, and
    /// answers what each was.
    pub(crate) fn scan(&mut self) -> io::Result<Vec<ScanOutcome>> {
        let nodes = self.platform.scan()?;
        Ok(nodes.into_iter().map(|node| self.admit(node)).collect())
    }

    /// The thread's body.
    pub(crate) fn run(mut self) {
        let exit = self.serve();
        self.finish(exit);
    }

    fn serve(&mut self) -> Exit {
        let mut ready = Vec::new();
        loop {
            if let Err(error) = self.platform.wait(&mut ready, HEARTBEAT_CHECK) {
                return Exit::Failed(ReaderFailure::Wait(error));
            }
            if self.shared.stopping() {
                return Exit::Stopped;
            }
            for item in ready.drain(..) {
                let flow = match item {
                    Ready::Control => Flow::Continue,
                    Ready::Device(key) => self.read(key),
                    Ready::Node(change) => self.change(change),
                };
                if let Some(exit) = flow.exit() {
                    return exit;
                }
            }
            self.watch_worker();
            if std::mem::take(&mut self.took_back) {
                self.reports.push(SourceReport::Ended {
                    reason: EndReason::Failed,
                    detail: Some(TOOK_BACK.to_owned()),
                });
            }
            if let Some(exit) = self.reopen().exit() {
                return exit;
            }
        }
    }

    fn read(&mut self, key: DeviceKey) -> Flow {
        let clock = ClockReference::now();
        let removed = {
            let mut table = self.shared.table.lock();
            match table.read(key, &clock, &mut self.reports) {
                Read::Done => None,
                Read::Gone => table.remove(key, &clock, &mut self.reports),
            }
        };
        if let Some(removed) = removed {
            self.platform.unwatch(key, &removed.device);
            debug!(node = %removed.node, "input capture lost a device");
        }
        self.send()
    }

    fn change(&mut self, change: NodeChange) -> Flow {
        match change {
            NodeChange::Appeared(node) => {
                self.admit(node);
            }
            NodeChange::Removed(node) => {
                self.ignored.remove(&node);
                let removed = self.shared.table.lock().remove_node(
                    &node,
                    &ClockReference::now(),
                    &mut self.reports,
                );
                if let Some((key, removed)) = removed {
                    self.platform.unwatch(key, &removed.device);
                    debug!(%node, "input capture lost a device");
                }
            }
            NodeChange::Rescan => self.rescan(),
            NodeChange::Unwatched => {
                warn!(
                    "input capture no longer watches the device directory, so it does not capture devices plugged in later"
                );
            }
        }
        self.send()
    }

    /// Opens a node that is not open yet, and adds its device to the table if
    /// capture takes it.
    fn admit(&mut self, node: NodeName) -> ScanOutcome {
        if self.ignored.contains(&node) {
            return ScanOutcome::Ignored;
        }
        if self.shared.table.lock().contains(&node) {
            return ScanOutcome::Captured;
        }
        let opened = match self.platform.open(&node) {
            Ok(opened) => opened,
            // udev may not have applied the node's permissions yet; an
            // attribute change follows when it does.
            Err(error) if error.kind() == io::ErrorKind::PermissionDenied => {
                debug!(%node, "input capture cannot open a device yet: {error}");
                return ScanOutcome::Refused;
            }
            Err(error) => {
                debug!(%node, "input capture cannot open a device: {error}");
                return ScanOutcome::Failed(error);
            }
        };
        let name = opened.info.identity.name.clone();
        if let Selection::Ignore(reason) = selection::classify(&opened.info) {
            debug!(%node, device = %name, reason = reason.as_str(), "input capture leaves a device to the host");
            self.ignored.insert(node);
            return ScanOutcome::Ignored;
        }
        let mut table = self.shared.table.lock();
        let key = table.insert(node.clone(), opened);
        let watched = match table.device(key) {
            Some(device) => self.platform.watch(key, device),
            None => Ok(()),
        };
        if let Err(error) = watched {
            warn!(%node, device = %name, "input capture cannot wait on a device, so it leaves it to the host: {error}");
            table.remove(key, &ClockReference::now(), &mut self.reports);
            return ScanOutcome::Failed(error);
        }
        debug!(%node, device = %name, "input capture reads a device");
        ScanOutcome::Captured
    }

    /// Closes each device that refused to release its grab, which drops the
    /// grab with the descriptor, and opens its node again.
    fn reopen(&mut self) -> Flow {
        let stuck = self
            .shared
            .table
            .lock()
            .take_reopens(&ClockReference::now(), &mut self.reports);
        for (key, removed) in stuck {
            self.platform.unwatch(key, &removed.device);
            let node = removed.node;
            drop(removed.device);
            debug!(%node, "input capture opens a device again to drop its grab");
            self.admit(node);
        }
        self.send()
    }

    /// Reads the directory again after its change queue overflowed: drops the
    /// devices that went unnoticed, and opens the nodes that appeared.
    fn rescan(&mut self) {
        let gone = self
            .shared
            .table
            .lock()
            .prune(&ClockReference::now(), &mut self.reports);
        for (key, removed) in gone {
            self.platform.unwatch(key, &removed.device);
            debug!(node = %removed.node, "input capture lost a device");
        }
        // A node's device may have been replaced while changes were lost.
        self.ignored.clear();
        match self.platform.scan() {
            Ok(nodes) => {
                for node in nodes {
                    self.admit(node);
                }
            }
            Err(error) => warn!("input capture could not read the device directory again: {error}"),
        }
    }

    /// Sends the queued reports. While the inbox is full, it watches the
    /// worker's heartbeat and the stop flag between attempts, so a worker that
    /// stopped responding neither keeps the devices nor keeps the thread.
    fn send(&mut self) -> Flow {
        let mut reports = std::mem::take(&mut self.reports);
        for mut report in reports.drain(..) {
            loop {
                match self.reporter.try_source(report) {
                    Ok(()) => break,
                    Err(Unsent::Stopped) => return Flow::WorkerGone,
                    Err(Unsent::Full(unsent)) => {
                        if self.shared.stopping() {
                            return Flow::Stopped;
                        }
                        self.watch_worker();
                        report = unsent;
                        thread::sleep(SEND_RETRY);
                    }
                }
            }
        }
        self.reports = reports;
        Flow::Continue
    }

    /// Takes the devices back from a worker that stopped responding.
    fn watch_worker(&mut self) {
        if !self.reporter.worker_stale() {
            return;
        }
        let mut table = self.shared.table.lock();
        if table.is_active() {
            table.release();
            warn!("input capture: {TOOK_BACK}");
            self.took_back = true;
        }
    }

    /// Releases the devices and closes the table, and reports a failure as the
    /// end of capture.
    fn finish(&mut self, exit: Exit) {
        self.finished = true;
        match exit {
            Exit::Stopped | Exit::WorkerGone => {
                self.shared
                    .table
                    .lock()
                    .close(SourceError::new(SourceErrorKind::Stopped));
            }
            Exit::Failed(failure) => {
                let detail = failure.to_string();
                self.shared.table.lock().close(SourceError::with_source(
                    SourceErrorKind::ReaderFailed,
                    Arc::new(failure),
                ));
                warn!("input capture stops reading devices: {detail}");
                self.reporter.source(SourceReport::Ended {
                    reason: EndReason::Failed,
                    detail: Some(detail),
                });
            }
        }
    }
}

impl<P: Platform> Drop for Reader<P> {
    fn drop(&mut self) {
        if thread::panicking() && !self.finished {
            self.finish(Exit::Failed(ReaderFailure::Panicked));
        }
    }
}
