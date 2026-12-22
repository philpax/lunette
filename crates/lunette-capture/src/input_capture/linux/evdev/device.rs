//! Linux-only: event device I/O, behind the [`Device`] seam that the source's
//! grab, hotplug, and reading logic is tested through.

use std::{
    error,
    ffi::c_int,
    fmt,
    fs::OpenOptions,
    io::{self, Read},
    mem::offset_of,
    os::{
        fd::{AsFd, AsRawFd, BorrowedFd, RawFd},
        unix::fs::OpenOptionsExt,
    },
    path::Path,
    ptr,
};

use crate::{
    crash::{CrashClosedFile, Returns},
    hid::{
        evdev::{
            EV_ABS, EV_KEY, EV_REL, EVIOCGID, EVIOCGRAB, IntRequest, LED_CAPSL, LED_NUML,
            ReadRequest, eviocgbit, eviocgkey, eviocgled, eviocgname, eviocgphys,
        },
        identity::DeviceIdentity,
    },
    input_capture::{
        linux::evdev::capabilities::{AbsBits, Capabilities, EventBits, KeyBits, LedBits, RelBits},
        state::Locks,
    },
};

/// One `input_event`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct RawEvent {
    pub(crate) kind: u16,
    pub(crate) code: u16,
    pub(crate) value: i32,
}

/// An open event device.
pub(crate) trait Device: Send + 'static {
    /// Withholds the device's events from every other reader.
    fn grab(&mut self) -> Result<(), DeviceError>;

    /// Returns the device's events to the other readers.
    fn ungrab(&mut self) -> Result<(), DeviceError>;

    /// The keys and buttons held now.
    fn held(&mut self) -> Result<KeyBits, DeviceError>;

    /// The lock keys whose LEDs are lit now.
    fn locks(&mut self) -> Result<Locks, DeviceError>;

    /// Appends the events available without blocking, at most one buffer's
    /// worth. The reading thread waits level-triggered, so it is woken again
    /// while more remain.
    fn read(&mut self, events: &mut Vec<RawEvent>) -> Result<(), DeviceError>;
}

/// What an event device reports about itself when it opens.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct DeviceInfo {
    pub(crate) identity: DeviceIdentity,
    pub(crate) capabilities: Capabilities,
    /// The keys and buttons held when the device opened.
    pub(crate) held: KeyBits,
}

/// A device that has just opened, with what it reported.
#[derive(Debug)]
pub(crate) struct Opened<D> {
    pub(crate) device: D,
    pub(crate) info: DeviceInfo,
}

/// Why a device operation failed.
#[derive(Debug)]
pub(crate) enum DeviceError {
    /// Another reader holds the device's grab.
    Busy,
    /// The device was unplugged.
    Gone,
    Io(io::Error),
}

impl DeviceError {
    fn from_io(error: io::Error) -> Self {
        match error.raw_os_error() {
            Some(libc::EBUSY) => Self::Busy,
            Some(libc::ENODEV) => Self::Gone,
            _ => Self::Io(error),
        }
    }
}

impl fmt::Display for DeviceError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Busy => f.write_str("event device: another reader holds its grab"),
            Self::Gone => f.write_str("event device: unplugged"),
            Self::Io(error) => write!(f, "event device: {error}"),
        }
    }
}

impl error::Error for DeviceError {
    fn source(&self) -> Option<&(dyn error::Error + 'static)> {
        match self {
            Self::Io(error) => Some(error),
            Self::Busy | Self::Gone => None,
        }
    }
}

/// An event node open for reading. A crash closes it, which drops its grab.
#[derive(Debug)]
pub(crate) struct EventDevice {
    file: CrashClosedFile,
}

impl EventDevice {
    /// Opens a node read-only and non-blocking, and reads what the device
    /// reports about itself. The standard library opens every file close-on-exec, so a child
    /// process does not inherit the device or its grab.
    pub(crate) fn open(path: &Path) -> io::Result<Opened<Self>> {
        let file = OpenOptions::new()
            .read(true)
            .custom_flags(libc::O_NONBLOCK)
            .open(path)?;
        let device = Self {
            file: CrashClosedFile::new(file, Returns::Capture),
        };
        let info = device.info()?;
        Ok(Opened { device, info })
    }

    fn info(&self) -> io::Result<DeviceInfo> {
        let mut name = [0_u8; NAME_BYTES];
        self.read_request(eviocgname(), &mut name)?;
        // The kernel truncates a longer name without its terminator.
        let name = name.split(|byte| *byte == 0).next().unwrap_or_default();

        let mut id = libc::input_id {
            bustype: 0,
            vendor: 0,
            product: 0,
            version: 0,
        };
        self.read_request(EVIOCGID, &mut id)?;

        let mut phys = [0_u8; NAME_BYTES];
        match self.read_request(eviocgphys(), &mut phys) {
            Ok(()) => {}
            // The device reports no physical path.
            Err(error) if error.raw_os_error() == Some(libc::ENOENT) => {}
            Err(error) => return Err(error),
        }
        let phys = phys.split(|byte| *byte == 0).next().unwrap_or_default();

        let mut capabilities = Capabilities::default();
        self.read_request::<EventBits>(eviocgbit(0), &mut capabilities.events)?;
        self.read_request::<KeyBits>(eviocgbit(EV_KEY), &mut capabilities.keys)?;
        self.read_request::<RelBits>(eviocgbit(EV_REL), &mut capabilities.relative)?;
        self.read_request::<AbsBits>(eviocgbit(EV_ABS), &mut capabilities.absolute)?;

        let mut held = KeyBits::EMPTY;
        self.read_request(eviocgkey(), &mut held)?;

        Ok(DeviceInfo {
            identity: DeviceIdentity {
                name: String::from_utf8_lossy(name).into_owned(),
                phys: String::from_utf8_lossy(phys).into_owned(),
                bustype: id.bustype,
                vendor: id.vendor,
                product: id.product,
            },
            capabilities,
            held,
        })
    }

    fn read_request<T>(&self, request: ReadRequest<T>, result: &mut T) -> io::Result<()> {
        // SAFETY: `ReadRequest<T>` encodes `size_of::<T>()` in the request
        // number and is the only way to name one of these requests, so the
        // kernel writes at most the bytes `result` holds. Every `T` used here is
        // plain integers, for which any bytes the kernel writes are valid, and
        // the descriptor is open for the duration of the call.
        let answer = unsafe { libc::ioctl(self.raw_fd(), request.code(), ptr::from_mut(result)) };
        if answer < 0 {
            return Err(io::Error::last_os_error());
        }
        Ok(())
    }

    fn int_request(&self, request: IntRequest, value: c_int) -> Result<(), DeviceError> {
        // SAFETY: `IntRequest` is constructed only for requests that take
        // their argument by value as an `int`, and the descriptor is open for
        // the duration of the call.
        let answer = unsafe { libc::ioctl(self.raw_fd(), request.code(), value) };
        if answer < 0 {
            return Err(DeviceError::from_io(io::Error::last_os_error()));
        }
        Ok(())
    }

    fn raw_fd(&self) -> RawFd {
        self.file.file().as_raw_fd()
    }
}

impl AsFd for EventDevice {
    fn as_fd(&self) -> BorrowedFd<'_> {
        self.file.file().as_fd()
    }
}

impl Device for EventDevice {
    fn grab(&mut self) -> Result<(), DeviceError> {
        self.int_request(EVIOCGRAB, 1)
    }

    fn ungrab(&mut self) -> Result<(), DeviceError> {
        self.int_request(EVIOCGRAB, 0)
    }

    fn held(&mut self) -> Result<KeyBits, DeviceError> {
        let mut held = KeyBits::EMPTY;
        self.read_request(eviocgkey(), &mut held)
            .map_err(DeviceError::from_io)?;
        Ok(held)
    }

    fn locks(&mut self) -> Result<Locks, DeviceError> {
        let mut lit = LedBits::EMPTY;
        self.read_request(eviocgled(), &mut lit)
            .map_err(DeviceError::from_io)?;
        Ok(Locks {
            caps: lit.contains(LED_CAPSL),
            num: lit.contains(LED_NUML),
        })
    }

    fn read(&mut self, events: &mut Vec<RawEvent>) -> Result<(), DeviceError> {
        let mut bytes = [0_u8; READ_EVENTS * EVENT_BYTES];
        let mut file = self.file.file();
        loop {
            match file.read(&mut bytes) {
                // An event device never ends; a zero read means it is gone.
                Ok(0) => return Err(DeviceError::Gone),
                Ok(count) => {
                    // The kernel returns whole events.
                    let (whole, _) = bytes[..count].as_chunks::<EVENT_BYTES>();
                    events.extend(whole.iter().map(decode));
                    return Ok(());
                }
                Err(error) if error.kind() == io::ErrorKind::Interrupted => {}
                Err(error) if error.kind() == io::ErrorKind::WouldBlock => return Ok(()),
                Err(error) => return Err(DeviceError::from_io(error)),
            }
        }
    }
}

/// The name buffer every evdev client passes to `EVIOCGNAME`.
const NAME_BYTES: usize = 256;

/// How many events one read takes.
const READ_EVENTS: usize = 64;

const EVENT_BYTES: usize = size_of::<libc::input_event>();

/// Decodes one `input_event` from its bytes, reading each field at its
/// offset, because the timestamp before them differs by target.
fn decode(event: &[u8; EVENT_BYTES]) -> RawEvent {
    let field = |offset: usize, buffer: &mut [u8]| {
        buffer.copy_from_slice(&event[offset..offset + buffer.len()]);
    };
    let mut kind = [0; 2];
    let mut code = [0; 2];
    let mut value = [0; 4];
    field(offset_of!(libc::input_event, type_), &mut kind);
    field(offset_of!(libc::input_event, code), &mut code);
    field(offset_of!(libc::input_event, value), &mut value);
    RawEvent {
        kind: u16::from_ne_bytes(kind),
        code: u16::from_ne_bytes(code),
        value: i32::from_ne_bytes(value),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn an_event_decodes_from_the_bytes_the_kernel_writes() {
        let mut bytes = [0_u8; EVENT_BYTES];
        let kind = offset_of!(libc::input_event, type_);
        let code = offset_of!(libc::input_event, code);
        let value = offset_of!(libc::input_event, value);
        bytes[kind..kind + 2].copy_from_slice(&1_u16.to_ne_bytes());
        bytes[code..code + 2].copy_from_slice(&30_u16.to_ne_bytes());
        bytes[value..value + 4].copy_from_slice(&(-2_i32).to_ne_bytes());
        assert_eq!(
            decode(&bytes),
            RawEvent {
                kind: 1,
                code: 30,
                value: -2,
            }
        );
    }

    #[test]
    fn busy_and_unplugged_are_told_apart_from_other_failures() {
        assert!(matches!(
            DeviceError::from_io(io::Error::from_raw_os_error(libc::EBUSY)),
            DeviceError::Busy
        ));
        assert!(matches!(
            DeviceError::from_io(io::Error::from_raw_os_error(libc::ENODEV)),
            DeviceError::Gone
        ));
        assert!(matches!(
            DeviceError::from_io(io::Error::from_raw_os_error(libc::EIO)),
            DeviceError::Io(_)
        ));
    }
}
