//! Opens the platform's capture sources, for [`crate::capture::LazyCapture`].
//!
//! On Linux, the evdev source is tried first and the InputCapture portal
//! second, beside the host-session watcher and the D-Bus idle inhibitor. On
//! Windows, the Raw Input and hook source opens with the execution-state
//! inhibitor, and the source itself reports the host session.

use std::io;

use lunette_capture::input_capture::{
    Availability, CaptureHandle, CaptureSource, IdleInhibitor, Inbox, SystemClock, Toggle,
    Unavailable, WorkerConfig, channel,
};
use tracing::{info, warn};
#[cfg(target_os = "linux")]
use {
    lunette_capture::input_capture::{
        DbusInhibitor, EvdevConfig, EvdevSource, HostSessionWatcher, SessionConfig, portal,
    },
    std::path::PathBuf,
};

use crate::capture::lazy::{CaptureOpener, OpenedCapture};

/// What the entry point resolves from the environment for capture.
#[derive(Clone, Debug, Default)]
pub struct CaptureConfig {
    /// logind's identifier for the session lunette runs in, `XDG_SESSION_ID`.
    pub session_id: Option<String>,
}

/// The directory the evdev source reads its devices from.
#[cfg(target_os = "linux")]
const INPUT_DEVICES: &str = "/dev/input";

/// An opener for this platform's sources.
pub fn opener(config: CaptureConfig) -> CaptureOpener {
    Box::new(move |toggle| open(&config, toggle))
}

#[cfg(target_os = "linux")]
fn open(config: &CaptureConfig, toggle: Option<Toggle>) -> io::Result<OpenedCapture> {
    let (reporter, inbox) = channel();
    let mut unavailable: Vec<Unavailable> = Vec::new();
    let evdev = EvdevSource::open(
        reporter.clone(),
        EvdevConfig {
            directory: PathBuf::from(INPUT_DEVICES),
        },
    );
    let source: Option<Box<dyn CaptureSource>> = match evdev {
        Ok(source) => Some(Box::new(source)),
        Err(error) => {
            unavailable.push(error.into());
            match portal::open(reporter.clone()) {
                Ok(source) => Some(Box::new(source)),
                Err(error) => {
                    unavailable.push(error.into());
                    None
                }
            }
        }
    };

    let mut guards: Vec<Box<dyn Send>> = Vec::new();
    match HostSessionWatcher::spawn(
        reporter,
        SessionConfig {
            session_id: config.session_id.clone(),
        },
    ) {
        Ok(watcher) => guards.push(Box::new(watcher)),
        Err(error) => warn!(
            %error,
            "input capture: the host session is not watched, so a lock, session switch, or sleep does not release capture"
        ),
    }

    let handle = spawn(
        inbox,
        source,
        unavailable,
        Box::new(DbusInhibitor::new()),
        toggle,
    )?;
    Ok(OpenedCapture { handle, guards })
}

#[cfg(windows)]
fn open(_config: &CaptureConfig, toggle: Option<Toggle>) -> io::Result<OpenedCapture> {
    use lunette_capture::input_capture::{WindowsInhibitor, WindowsSource};

    let (reporter, inbox) = channel();
    let mut unavailable = Vec::new();
    let source: Option<Box<dyn CaptureSource>> = match WindowsSource::open(reporter) {
        Ok(source) => Some(Box::new(source)),
        Err(error) => {
            unavailable.push(error.into());
            None
        }
    };
    let handle = spawn(
        inbox,
        source,
        unavailable,
        Box::new(WindowsInhibitor::default()),
        toggle,
    )?;
    Ok(OpenedCapture {
        handle,
        guards: Vec::new(),
    })
}

/// Starts the worker over whichever source opened, and logs the outcome.
fn spawn(
    inbox: Inbox,
    source: Option<Box<dyn CaptureSource>>,
    unavailable: Vec<Unavailable>,
    inhibitor: Box<dyn IdleInhibitor>,
    toggle: Option<Toggle>,
) -> io::Result<CaptureHandle> {
    for reason in &unavailable {
        info!("input capture: {reason}");
    }
    let availability = Availability {
        source: source
            .as_ref()
            .map(|source| (source.kind(), source.activation())),
        unavailable,
    };
    match availability.source {
        Some((kind, _)) => info!(source = kind.as_str(), "input capture is available"),
        None => warn!("input capture: no source works on this host, so capture is unavailable"),
    }
    CaptureHandle::spawn(WorkerConfig {
        inbox,
        source,
        availability,
        inhibitor,
        clock: Box::new(SystemClock),
        toggle,
    })
}
