//! Linux-only: why the evdev source cannot capture on a host, and the decision
//! from the initial scan of the device directory.

use std::{
    error, fmt, io,
    path::{Path, PathBuf},
};

use crate::input_capture::state::{SourceKind, Unavailable};

/// Why the evdev source cannot capture on this host.
#[derive(Debug)]
pub struct EvdevUnavailable {
    directory: PathBuf,
    cause: Cause,
}

#[derive(Debug)]
enum Cause {
    /// The directory could not be read or watched.
    Directory {
        operation: &'static str,
        source: io::Error,
    },
    NoNodes,
    /// Every node that could be a keyboard or a mouse refused read access.
    AccessDenied,
    /// No event node opened, for a reason other than access.
    Open(io::Error),
    /// A descriptor or the reading thread could not be created.
    Setup {
        operation: &'static str,
        source: io::Error,
    },
}

impl EvdevUnavailable {
    pub(crate) fn directory(directory: &Path, operation: &'static str, source: io::Error) -> Self {
        Self::new(directory, Cause::Directory { operation, source })
    }

    pub(crate) fn setup(directory: &Path, operation: &'static str, source: io::Error) -> Self {
        Self::new(directory, Cause::Setup { operation, source })
    }

    fn new(directory: &Path, cause: Cause) -> Self {
        Self {
            directory: directory.to_owned(),
            cause,
        }
    }

    /// The reason the capture API reports for the source.
    #[must_use]
    pub fn reason(&self) -> String {
        let directory = self.directory.display();
        match &self.cause {
            Cause::Directory { operation, source } => {
                format!("could not {operation} {directory}: {source}")
            }
            Cause::NoNodes => format!("{directory} has no event devices"),
            Cause::AccessDenied => format!(
                "lunette may not read the devices in {directory}. To allow it, run \
                 `sudo usermod -aG input $USER`, then log out and in. Every program you run can \
                 then read every keyboard and mouse"
            ),
            Cause::Open(source) => {
                format!("could not open any event device in {directory}: {source}")
            }
            Cause::Setup { operation, source } => format!("could not {operation}: {source}"),
        }
    }
}

impl From<EvdevUnavailable> for Unavailable {
    fn from(unavailable: EvdevUnavailable) -> Self {
        Self {
            source: SourceKind::Evdev,
            reason: unavailable.reason(),
        }
    }
}

impl fmt::Display for EvdevUnavailable {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "evdev input capture: {}", self.reason())
    }
}

impl error::Error for EvdevUnavailable {
    fn source(&self) -> Option<&(dyn error::Error + 'static)> {
        match &self.cause {
            Cause::Directory { source, .. } | Cause::Open(source) | Cause::Setup { source, .. } => {
                Some(source)
            }
            Cause::NoNodes | Cause::AccessDenied => None,
        }
    }
}

/// What opening one node at startup found.
#[derive(Debug)]
pub(crate) enum ScanOutcome {
    /// A device the source captures.
    Captured,
    /// A device the source leaves to the host.
    Ignored,
    /// The node refused read access.
    Refused,
    Failed(io::Error),
}

/// Decides from the initial scan whether the source is available.
///
/// A capturable device makes it available. Otherwise a refused node makes it
/// unavailable, because the keyboards and mice are presumably among the nodes
/// that refused: a host that grants access to some devices only, such as game
/// controllers, cannot capture the others either. A host whose readable
/// devices include no keyboard or mouse yet is available, because one plugged
/// in later is captured.
pub(crate) fn decide(directory: &Path, outcomes: Vec<ScanOutcome>) -> Result<(), EvdevUnavailable> {
    let mut ignored = false;
    let mut refused = false;
    let mut failure = None;
    if outcomes.is_empty() {
        return Err(EvdevUnavailable::new(directory, Cause::NoNodes));
    }
    for outcome in outcomes {
        match outcome {
            ScanOutcome::Captured => return Ok(()),
            ScanOutcome::Ignored => ignored = true,
            ScanOutcome::Refused => refused = true,
            ScanOutcome::Failed(error) => {
                failure.get_or_insert(error);
            }
        }
    }
    if refused {
        return Err(EvdevUnavailable::new(directory, Cause::AccessDenied));
    }
    match failure {
        Some(error) if !ignored => Err(EvdevUnavailable::new(directory, Cause::Open(error))),
        _ => Ok(()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn decision(outcomes: Vec<ScanOutcome>) -> Result<(), String> {
        decide(Path::new("/dev/input"), outcomes).map_err(|unavailable| unavailable.reason())
    }

    #[test]
    fn a_capturable_device_makes_the_source_available() {
        assert_eq!(
            decision(vec![
                ScanOutcome::Refused,
                ScanOutcome::Ignored,
                ScanOutcome::Captured,
            ]),
            Ok(())
        );
    }

    #[test]
    fn readable_devices_without_a_keyboard_or_mouse_leave_the_source_available() {
        assert_eq!(
            decision(vec![
                ScanOutcome::Ignored,
                ScanOutcome::Failed(io::Error::from_raw_os_error(libc::ENODEV)),
            ]),
            Ok(())
        );
    }

    #[test]
    fn refused_access_names_the_steps_that_grant_it_and_what_they_open_up() {
        let reason = decision(vec![ScanOutcome::Refused, ScanOutcome::Ignored])
            .err()
            .unwrap_or_default();
        assert!(
            reason.contains("run `sudo usermod -aG input $USER`, then log out and in"),
            "{reason}"
        );
        assert!(reason.contains("read every keyboard and mouse"), "{reason}");
    }

    #[test]
    fn a_directory_without_event_nodes_is_unavailable() {
        assert_eq!(
            decision(Vec::new()),
            Err("/dev/input has no event devices".to_owned())
        );
    }

    #[test]
    fn nodes_that_all_fail_report_the_first_failure() {
        let reason = decision(vec![
            ScanOutcome::Failed(io::Error::from_raw_os_error(libc::EIO)),
            ScanOutcome::Failed(io::Error::from_raw_os_error(libc::ENODEV)),
        ])
        .err()
        .unwrap_or_default();
        assert!(
            reason.starts_with("could not open any event device in /dev/input: "),
            "{reason}"
        );
        assert!(
            reason.contains(&io::Error::from_raw_os_error(libc::EIO).to_string()),
            "{reason}"
        );
    }

    #[test]
    fn the_api_reports_the_reason_for_the_evdev_source() {
        let unavailable = EvdevUnavailable::new(Path::new("/dev/input"), Cause::NoNodes);
        assert_eq!(
            unavailable.to_string(),
            "evdev input capture: /dev/input has no event devices"
        );
        assert_eq!(
            Unavailable::from(unavailable),
            Unavailable {
                source: SourceKind::Evdev,
                reason: "/dev/input has no event devices".to_owned(),
            }
        );
    }
}
