//! Linux-only: the evdev capture source the worker drives.

use std::{
    fmt,
    path::{Path, PathBuf},
    sync::Arc,
    thread::{self, JoinHandle},
};

use tracing::{info, warn};

use crate::input_capture::{
    linux::evdev::{
        reader::{Platform, Reader, Shared, Waker},
        system::System,
        table::Table,
        unavailable::{self, EvdevUnavailable, ScanOutcome},
    },
    source::{CaptureSource, Grab, Reporter, SourceError},
    state::{Activation, SourceKind},
};

/// Where the evdev source finds the event devices.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct EvdevConfig {
    /// The directory holding the `event*` nodes: `/dev/input` on every Linux
    /// host. The entry point passes it, because the library reads no
    /// environment.
    pub directory: PathBuf,
}

/// The evdev capture source: reads every keyboard and mouse under the device
/// directory, and grabs each exclusively while capture is active.
///
/// Dropping it releases the devices and stops and joins its reading thread.
/// That thread waits while the worker's inbox is full, so the source is dropped
/// by the worker, which closes its inbox first, or after the
/// [`Inbox`](crate::input_capture::Inbox) is dropped.
pub struct EvdevSource {
    inner: Source<System>,
}

impl EvdevSource {
    /// Opens every event device, and starts the reading thread, which reports
    /// through `reporter` from then on.
    ///
    /// # Errors
    ///
    /// [`EvdevUnavailable`] when the directory cannot be read or watched, holds
    /// no event device, or refuses read access to the devices, or when the
    /// reading thread cannot be started. A host whose readable devices include
    /// no keyboard or mouse yet is available, because one plugged in later is
    /// captured.
    pub fn open(reporter: Reporter, config: EvdevConfig) -> Result<Self, EvdevUnavailable> {
        let platform = System::new(&config.directory)?;
        let inner = Source::start(platform, &config.directory, reporter)?;
        Ok(Self { inner })
    }
}

impl CaptureSource for EvdevSource {
    fn kind(&self) -> SourceKind {
        self.inner.kind()
    }

    fn activation(&self) -> Activation {
        self.inner.activation()
    }

    fn grab(&mut self) -> Result<Grab, SourceError> {
        self.inner.grab()
    }

    fn release(&mut self) {
        self.inner.release();
    }
}

impl fmt::Debug for EvdevSource {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("EvdevSource").finish_non_exhaustive()
    }
}

/// The source over any platform, so tests drive it with a fake one.
pub(crate) struct Source<P: Platform> {
    shared: Arc<Shared<P::Device>>,
    waker: P::Waker,
    thread: Option<JoinHandle<()>>,
}

impl<P: Platform> Source<P> {
    pub(crate) fn start(
        platform: P,
        directory: &Path,
        reporter: Reporter,
    ) -> Result<Self, EvdevUnavailable> {
        let waker = platform.waker();
        let shared = Arc::new(Shared::new());
        let mut reader = Reader::new(platform, Arc::clone(&shared), reporter);
        let outcomes = reader
            .scan()
            .map_err(|source| EvdevUnavailable::directory(directory, "read", source))?;
        let captured = outcomes
            .iter()
            .filter(|outcome| matches!(outcome, ScanOutcome::Captured))
            .count();
        unavailable::decide(directory, outcomes)?;
        let thread = thread::Builder::new()
            .name("lunette-evdev".to_owned())
            .spawn(move || reader.run())
            .map_err(|source| {
                EvdevUnavailable::setup(directory, "start the evdev reading thread", source)
            })?;
        info!(
            directory = %directory.display(),
            devices = captured,
            "input capture reads the keyboards and mice under the device directory"
        );
        Ok(Self {
            shared,
            waker,
            thread: Some(thread),
        })
    }
}

impl<P: Platform> CaptureSource for Source<P> {
    fn kind(&self) -> SourceKind {
        SourceKind::Evdev
    }

    fn activation(&self) -> Activation {
        Activation::Request
    }

    fn grab(&mut self) -> Result<Grab, SourceError> {
        let mut table = self.shared.table.lock();
        let outcome = table.grab();
        self.reopen_if_needed(&table);
        outcome
    }

    fn release(&mut self) {
        let mut table = self.shared.table.lock();
        table.release();
        self.reopen_if_needed(&table);
    }
}

impl<P: Platform> Source<P> {
    /// Wakes the reading thread to close and open again a device that
    /// refused to release its grab.
    fn reopen_if_needed(&self, table: &Table<P::Device>) {
        if table.needs_reopen() {
            self.waker.wake();
        }
    }
}

impl<P: Platform> Drop for Source<P> {
    fn drop(&mut self) {
        self.shared.table.lock().release();
        self.shared.stop();
        self.waker.wake();
        if let Some(thread) = self.thread.take()
            && thread.join().is_err()
        {
            warn!("input capture: the evdev reading thread panicked");
        }
    }
}

#[cfg(test)]
mod tests;
