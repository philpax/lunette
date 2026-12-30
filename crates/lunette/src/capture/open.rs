//! Starts host input capture over the platform's sources.
//!
//! On Linux, the evdev source is tried first and the InputCapture portal
//! second, beside the host-session watcher and the D-Bus idle inhibitor. On
//! Windows, the Raw Input and hook source opens with the execution-state
//! inhibitor, and the source itself reports the host session. Starting capture
//! starts its worker alone: the worker opens a source when a start is
//! requested, or when the configuration asks it to listen.

use std::{io, sync::Arc};

use lunette_capture::input_capture::{
    Activation, CaptureHandle, CaptureSource, HostCondition, IdleInhibitor, InjectionHold, Opened,
    Opener, Purpose, Refused, Reporter, SystemClock, Unavailable, WorkerConfig,
};
use tracing::info;
#[cfg(target_os = "linux")]
use {
    lunette_capture::input_capture::{
        DbusInhibitor, EvdevConfig, EvdevSource, HostSessionWatcher, SessionConfig, portal,
    },
    std::path::PathBuf,
    tracing::warn,
};

/// What the entry point resolves from the environment for capture.
#[derive(Clone, Debug, Default)]
pub struct CaptureConfig {
    /// logind's identifier for the session lunette runs in, `XDG_SESSION_ID`.
    pub session_id: Option<String>,
}

/// Starts the capture worker, which opens nothing yet. It releases what
/// `injection` holds as capture ends.
///
/// # Errors
///
/// The operating system's error when a thread cannot be created.
pub fn start(
    config: CaptureConfig,
    injection: Arc<dyn InjectionHold>,
) -> io::Result<CaptureHandle> {
    let opener: Opener = Arc::new(move |reporter, purpose| open(&config, reporter, purpose));
    #[cfg(target_os = "linux")]
    let inhibitor: Box<dyn IdleInhibitor> = Box::new(DbusInhibitor::new());
    #[cfg(windows)]
    let inhibitor: Box<dyn IdleInhibitor> =
        Box::new(lunette_capture::input_capture::WindowsInhibitor);
    CaptureHandle::spawn(WorkerConfig {
        opener,
        inhibitor,
        injection,
        clock: Box::new(SystemClock),
    })
}

/// The directory the evdev source reads its devices from.
#[cfg(target_os = "linux")]
const INPUT_DEVICES: &str = "/dev/input";

#[cfg(target_os = "linux")]
fn open(config: &CaptureConfig, reporter: Reporter, purpose: Purpose) -> Result<Opened, Refused> {
    let mut guards: Vec<Box<dyn Send>> = Vec::new();
    let session = SessionConfig {
        session_id: config.session_id.clone(),
    };
    let host = match HostSessionWatcher::spawn(reporter.clone(), session) {
        Ok((watcher, host)) => {
            guards.push(Box::new(watcher));
            host
        }
        Err(error) => {
            warn!(
                %error,
                "input capture: the host session is not watched, so a lock, session switch, or sleep does not release capture"
            );
            HostCondition::default()
        }
    };
    let source = first_available(
        purpose,
        host,
        [
            Candidate {
                activation: Activation::Request,
                open: &|| {
                    let config = EvdevConfig {
                        directory: PathBuf::from(INPUT_DEVICES),
                    };
                    Ok(Box::new(EvdevSource::open(reporter.clone(), config)?))
                },
            },
            Candidate {
                activation: Activation::Barrier,
                open: &|| Ok(Box::new(portal::open(reporter.clone())?)),
            },
        ],
    )?;
    Ok(Opened {
        source,
        host,
        guards,
    })
}

#[cfg(windows)]
fn open(_config: &CaptureConfig, reporter: Reporter, purpose: Purpose) -> Result<Opened, Refused> {
    use lunette_capture::input_capture::WindowsSource;

    let source = first_available(
        purpose,
        WindowsSource::host_condition(),
        [Candidate {
            activation: Activation::Request,
            open: &|| Ok(Box::new(WindowsSource::open(reporter.clone())?)),
        }],
    )?;
    Ok(Opened {
        source,
        // Read again, because the source reports only what changes from now on.
        host: WindowsSource::host_condition(),
        guards: Vec::new(),
    })
}

/// Opens one source, or says why it cannot capture on this host.
type OpenSource<'a> = &'a dyn Fn() -> Result<Box<dyn CaptureSource>, Unavailable>;

/// A source to try, and what activates it, which decides whether it can listen
/// before it opens.
struct Candidate<'a> {
    activation: Activation,
    open: OpenSource<'a>,
}

/// Opens the first source that works. A host that refuses the start is
/// refused before any source opens, so a locked host reads no device and
/// shows no permission dialog. To listen, only a source that reads the keyboard
/// before capture starts will do, so a barrier's source stays closed: it would
/// show its permission dialog at startup and start capture at a stray crossing.
fn first_available<const N: usize>(
    purpose: Purpose,
    host: HostCondition,
    sources: [Candidate<'_>; N],
) -> Result<Box<dyn CaptureSource>, Refused> {
    if purpose == Purpose::Start
        && let Some(refusal) = host.refusal()
    {
        return Err(refusal.into());
    }
    let mut unavailable = Vec::new();
    for candidate in sources {
        if purpose == Purpose::Listen && candidate.activation == Activation::Barrier {
            continue;
        }
        match (candidate.open)() {
            Ok(source) => return Ok(source),
            Err(error) => {
                info!("input capture: {error}");
                unavailable.push(error);
            }
        }
    }
    Err(Refused::unavailable(unavailable))
}

#[cfg(test)]
mod tests {
    use std::cell::Cell;

    use lunette_capture::input_capture::{Refusal, SourceKind};
    use pretty_assertions::assert_eq;

    use super::*;

    const LOCKED: HostCondition = HostCondition {
        locked: true,
        inactive: false,
    };

    fn missing(source: SourceKind) -> Unavailable {
        Unavailable {
            source,
            reason: "it is missing".to_owned(),
        }
    }

    /// A source that takes the devices when asked, as evdev does.
    fn asked<'a>(open: OpenSource<'a>) -> Candidate<'a> {
        Candidate {
            activation: Activation::Request,
            open,
        }
    }

    #[test]
    fn listening_opens_no_source_that_waits_at_a_barrier() {
        let portal = Cell::new(false);
        let answer = first_available(
            Purpose::Listen,
            HostCondition::default(),
            [
                asked(&|| Err(missing(SourceKind::Evdev))),
                Candidate {
                    activation: Activation::Barrier,
                    open: &|| {
                        portal.set(true);
                        Err(missing(SourceKind::Portal))
                    },
                },
            ],
        );
        assert_eq!(
            answer.err(),
            Some(Refused::unavailable(vec![missing(SourceKind::Evdev)]))
        );
        assert!(!portal.get());
    }

    #[test]
    fn a_locked_or_inactive_host_refuses_a_start_before_any_source_opens() {
        let opened = Cell::new(0);
        let open = || {
            opened.set(opened.get() + 1);
            Err(missing(SourceKind::Evdev))
        };
        let inactive = HostCondition {
            locked: false,
            inactive: true,
        };
        for (host, refusal) in [(LOCKED, Refusal::Locked), (inactive, Refusal::Inactive)] {
            let answer = first_available(Purpose::Start, host, [asked(&open)]);
            assert_eq!(answer.err(), Some(refusal.into()));
        }
        assert_eq!(opened.get(), 0);

        // Listening outlasts the lock, and the worker refuses a start under it.
        assert!(first_available(Purpose::Listen, LOCKED, [asked(&open)]).is_err());
        assert_eq!(opened.get(), 1);
    }

    #[test]
    fn a_host_without_a_source_names_why_each_cannot_capture_in_order() {
        let answer = first_available(
            Purpose::Start,
            HostCondition::default(),
            [
                asked(&|| Err(missing(SourceKind::Evdev))),
                Candidate {
                    activation: Activation::Barrier,
                    open: &|| Err(missing(SourceKind::Portal)),
                },
            ],
        );
        assert_eq!(
            answer.err(),
            Some(Refused::unavailable(vec![
                missing(SourceKind::Evdev),
                missing(SourceKind::Portal),
            ]))
        );
    }
}
