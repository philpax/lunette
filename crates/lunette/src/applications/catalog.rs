//! Keeps the latest finished scan, and runs scans on a thread of its own.

use std::{
    convert::Infallible,
    io,
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
        mpsc::{self, Receiver, RecvTimeoutError, SyncSender},
    },
    thread::{self, JoinHandle},
    time::{Duration, Instant},
};

use parking_lot::Mutex;
use tracing::warn;

use crate::applications::{
    Application, Environment,
    environment::ScanSettings,
    scan::{Filesystem, SystemFilesystem, scan},
};

/// The host's applications, as the latest finished scan found them.
///
/// Dropping the catalog stops its thread.
#[derive(Debug)]
pub struct ApplicationCatalog {
    latest: Arc<Mutex<Latest>>,
    /// Holds one request. Dropping it ends the thread.
    requests: Option<SyncSender<()>>,
    cancelled: Arc<AtomicBool>,
    /// Disconnects when the thread returns, which gives the join a time limit.
    exited: Receiver<Infallible>,
    worker: Option<JoinHandle<()>>,
}

/// A list older than this is scanned again, so a new install appears without a restart.
const STALE_AFTER: Duration = Duration::from_secs(5);

/// How long shutdown waits for a scan. One stuck on a hung mount is abandoned to the process's exit.
const SHUTDOWN_WAIT: Duration = Duration::from_millis(500);

#[derive(Debug, Default)]
struct Latest {
    applications: Arc<Vec<Application>>,
    finished: Option<Instant>,
    scanning: bool,
}

impl ApplicationCatalog {
    /// Starts the thread and its first scan.
    ///
    /// # Errors
    ///
    /// If the thread cannot be started.
    pub fn start(environment: &Environment) -> io::Result<Self> {
        Self::with_filesystem(SystemFilesystem, environment)
    }

    pub(crate) fn with_filesystem(
        filesystem: impl Filesystem + Send + 'static,
        environment: &Environment,
    ) -> io::Result<Self> {
        let settings = ScanSettings::new(environment);
        let latest = Arc::new(Mutex::new(Latest::default()));
        let cancelled = Arc::new(AtomicBool::new(false));
        let (requests, receiver) = mpsc::sync_channel(1);
        let (exit, exited) = mpsc::channel::<Infallible>();

        let worker = thread::Builder::new()
            .name("lunette-applications".to_owned())
            .spawn({
                let latest = Arc::clone(&latest);
                let cancelled = Arc::clone(&cancelled);
                move || {
                    let _exit = exit;
                    while receiver.recv().is_ok() {
                        let applications = Arc::new(scan(&filesystem, &settings, &cancelled));
                        *latest.lock() = Latest {
                            applications,
                            finished: Some(Instant::now()),
                            scanning: false,
                        };
                    }
                }
            })?;

        let catalog = Self {
            latest,
            requests: Some(requests),
            cancelled,
            exited,
            worker: Some(worker),
        };
        catalog.latest_at(Instant::now());
        Ok(catalog)
    }

    /// The latest finished scan, empty before the first one. Never waits for a scan.
    pub(crate) fn latest(&self) -> Vec<Application> {
        self.latest_at(Instant::now()).as_ref().clone()
    }

    /// Answers the latest scan, and asks for another when that one is stale at `now`.
    fn latest_at(&self, now: Instant) -> Arc<Vec<Application>> {
        let mut latest = self.latest.lock();
        let stale = latest
            .finished
            .is_none_or(|finished| now.saturating_duration_since(finished) > STALE_AFTER);
        if stale
            && !latest.scanning
            && let Some(requests) = &self.requests
        {
            latest.scanning = requests.try_send(()).is_ok();
        }
        Arc::clone(&latest.applications)
    }
}

impl Drop for ApplicationCatalog {
    fn drop(&mut self) {
        self.cancelled.store(true, Ordering::Relaxed);
        drop(self.requests.take());
        if self.exited.recv_timeout(SHUTDOWN_WAIT) == Err(RecvTimeoutError::Timeout) {
            warn!("applications: a scan did not stop in time, so its thread is left behind");
        } else if let Some(worker) = self.worker.take()
            && worker.join().is_err()
        {
            warn!("applications: the scanner thread panicked");
        }
    }
}

#[cfg(test)]
#[expect(
    clippy::expect_used,
    reason = "a failed expectation is how a test reports a failure; the ban is on production code"
)]
mod tests {
    use pretty_assertions::assert_eq;

    use super::*;
    use crate::applications::fake::FakeFilesystem;

    /// Asks as of `now` until a list of `count` applications is published.
    fn wait_for(catalog: &ApplicationCatalog, now: impl Fn() -> Instant, count: usize) {
        let deadline = Instant::now() + Duration::from_secs(10);
        while catalog.latest_at(now()).len() != count {
            assert!(Instant::now() < deadline, "no list of {count} appeared");
            thread::yield_now();
        }
    }

    #[test]
    fn a_stale_list_is_answered_at_once_and_scanned_again() {
        let filesystem =
            FakeFilesystem::default().application("/data/applications/a.desktop", "a", "");
        let environment = Environment {
            data_home: Some("/data".into()),
            data_dirs: Some("/none".into()),
            ..Environment::default()
        };
        let catalog = ApplicationCatalog::with_filesystem(filesystem.clone(), &environment)
            .expect("the thread starts");
        wait_for(&catalog, Instant::now, 1);

        let _ = filesystem.application("/data/applications/b.desktop", "b", "");
        let finished = catalog.latest.lock().finished.expect("a scan finished");
        assert_eq!(catalog.latest_at(finished + STALE_AFTER).len(), 1);
        assert!(!catalog.latest.lock().scanning, "the list is not stale yet");

        let later = finished + STALE_AFTER + Duration::from_millis(1);
        assert_eq!(catalog.latest_at(later).len(), 1, "the old list, at once");
        wait_for(&catalog, Instant::now, 2);
    }
}
