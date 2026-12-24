//! Linux-only: the reading thread's real outside world. An epoll set waits on
//! every open device, on an inotify watch of the device directory, and on an
//! eventfd the source wakes the thread through.

use std::{
    ffi::CString,
    fs::{self, File},
    io::{self, Read, Write},
    os::{
        fd::{AsFd, AsRawFd, FromRawFd, OwnedFd},
        unix::ffi::OsStrExt,
    },
    path::{Path, PathBuf},
    sync::Arc,
    time::Duration,
};

use tracing::warn;

use crate::input_capture::linux::evdev::{
    device::{EventDevice, Opened},
    hotplug::{self, NodeName, WATCH_MASK},
    reader::{Platform, Ready, Waker},
    table::DeviceKey,
    unavailable::EvdevUnavailable,
};

pub(crate) struct System {
    directory: PathBuf,
    epoll: OwnedFd,
    inotify: File,
    wake: Arc<File>,
    events: Vec<libc::epoll_event>,
    changes: Vec<hotplug::NodeChange>,
}

impl System {
    /// Creates the wait and watches the directory. The watch starts before the
    /// first scan, so a device that appears between the two is not missed.
    pub(crate) fn new(directory: &Path) -> Result<Self, EvdevUnavailable> {
        let setup = |operation: &'static str| {
            move |source: io::Error| EvdevUnavailable::setup(directory, operation, source)
        };

        // SAFETY: `epoll_create1` takes a flag and returns a new descriptor or
        // -1.
        let epoll = owned(unsafe { libc::epoll_create1(libc::EPOLL_CLOEXEC) })
            .map_err(setup("create an epoll instance"))?;
        // SAFETY: `eventfd` takes an initial value and flags and returns a new
        // descriptor or -1.
        let wake = owned(unsafe { libc::eventfd(0, libc::EFD_CLOEXEC | libc::EFD_NONBLOCK) })
            .map_err(setup("create an eventfd"))?;
        // SAFETY: `inotify_init1` takes flags and returns a new descriptor or
        // -1.
        let inotify = owned(unsafe { libc::inotify_init1(libc::IN_CLOEXEC | libc::IN_NONBLOCK) })
            .map_err(setup("create an inotify instance"))?;

        let path = CString::new(directory.as_os_str().as_bytes()).map_err(|_| {
            EvdevUnavailable::directory(
                directory,
                "watch",
                io::Error::new(io::ErrorKind::InvalidInput, "the path contains a nul byte"),
            )
        })?;
        // SAFETY: the descriptor is open, and `path` is a nul-terminated
        // string that outlives the call.
        let watch =
            unsafe { libc::inotify_add_watch(inotify.as_raw_fd(), path.as_ptr(), WATCH_MASK) };
        if watch < 0 {
            return Err(EvdevUnavailable::directory(
                directory,
                "watch",
                io::Error::last_os_error(),
            ));
        }

        let system = Self {
            directory: directory.to_owned(),
            epoll,
            inotify: File::from(inotify),
            wake: Arc::new(File::from(wake)),
            events: vec![libc::epoll_event { events: 0, u64: 0 }; WAIT_EVENTS],
            changes: Vec::new(),
        };
        system
            .control(libc::EPOLL_CTL_ADD, system.wake.as_raw_fd(), WAKE)
            .map_err(setup("wait on the eventfd"))?;
        system
            .control(libc::EPOLL_CTL_ADD, system.inotify.as_raw_fd(), NODES)
            .map_err(setup("wait on the inotify instance"))?;
        Ok(system)
    }

    fn control(&self, operation: libc::c_int, fd: libc::c_int, token: u64) -> io::Result<()> {
        let mut event = libc::epoll_event {
            events: libc::EPOLLIN as u32,
            u64: token,
        };
        // SAFETY: both descriptors are open for the duration of the call, and
        // `event` is a live local the kernel reads.
        let answer =
            unsafe { libc::epoll_ctl(self.epoll.as_raw_fd(), operation, fd, &raw mut event) };
        if answer < 0 {
            return Err(io::Error::last_os_error());
        }
        Ok(())
    }

    /// Appends the directory's changes, reading until the queue is empty.
    fn read_changes(&mut self, ready: &mut Vec<Ready>) -> io::Result<()> {
        let mut buffer = [0_u8; CHANGE_BYTES];
        loop {
            match self.inotify.read(&mut buffer) {
                Ok(0) => return Ok(()),
                Ok(count) => {
                    hotplug::parse(&buffer[..count], &mut self.changes);
                    ready.extend(self.changes.drain(..).map(Ready::Node));
                }
                Err(error) if error.kind() == io::ErrorKind::Interrupted => {}
                Err(error) if error.kind() == io::ErrorKind::WouldBlock => return Ok(()),
                Err(error) => return Err(error),
            }
        }
    }

    fn drain_wake(&self) -> io::Result<()> {
        let mut counter = [0_u8; 8];
        match (&*self.wake).read(&mut counter) {
            Ok(_) => Ok(()),
            Err(error)
                if matches!(
                    error.kind(),
                    io::ErrorKind::WouldBlock | io::ErrorKind::Interrupted
                ) =>
            {
                Ok(())
            }
            Err(error) => Err(error),
        }
    }
}

impl Platform for System {
    type Device = EventDevice;
    type Waker = EventFdWaker;

    fn waker(&self) -> Self::Waker {
        EventFdWaker(Arc::clone(&self.wake))
    }

    fn scan(&mut self) -> io::Result<Vec<NodeName>> {
        let mut nodes = Vec::new();
        for entry in fs::read_dir(&self.directory)? {
            if let Some(node) = NodeName::parse(entry?.file_name().as_bytes()) {
                nodes.push(node);
            }
        }
        nodes.sort();
        Ok(nodes)
    }

    fn open(&mut self, node: &NodeName) -> io::Result<Opened<Self::Device>> {
        EventDevice::open(&self.directory.join(node.as_str()))
    }

    fn watch(&mut self, key: DeviceKey, device: &Self::Device) -> io::Result<()> {
        self.control(libc::EPOLL_CTL_ADD, device.as_fd().as_raw_fd(), key.get())
    }

    fn unwatch(&mut self, key: DeviceKey, device: &Self::Device) {
        if let Err(error) = self.control(libc::EPOLL_CTL_DEL, device.as_fd().as_raw_fd(), key.get())
        {
            // The descriptor closes next, which removes it from the set anyway.
            warn!("input capture could not stop waiting on a device: {error}");
        }
    }

    fn wait(&mut self, ready: &mut Vec<Ready>, timeout: Duration) -> io::Result<()> {
        let capacity = libc::c_int::try_from(self.events.len()).unwrap_or(libc::c_int::MAX);
        let timeout = libc::c_int::try_from(timeout.as_millis()).unwrap_or(libc::c_int::MAX);
        // SAFETY: the epoll descriptor is open, and `events` holds `capacity`
        // entries for the kernel to write.
        let count = unsafe {
            libc::epoll_wait(
                self.epoll.as_raw_fd(),
                self.events.as_mut_ptr(),
                capacity,
                timeout,
            )
        };
        let Ok(count) = usize::try_from(count) else {
            let error = io::Error::last_os_error();
            if error.kind() == io::ErrorKind::Interrupted {
                return Ok(());
            }
            return Err(error);
        };
        for index in 0..count.min(self.events.len()) {
            // `epoll_event` is packed on some targets, so its token is copied
            // out rather than borrowed.
            let token = self.events[index].u64;
            match token {
                WAKE => {
                    self.drain_wake()?;
                    ready.push(Ready::Control);
                }
                NODES => self.read_changes(ready)?,
                key => ready.push(Ready::Device(DeviceKey::from_token(key))),
            }
        }
        Ok(())
    }
}

/// Wakes the reading thread through its eventfd.
#[derive(Debug)]
pub(crate) struct EventFdWaker(Arc<File>);

impl Waker for EventFdWaker {
    fn wake(&self) {
        match (&*self.0).write(&1_u64.to_ne_bytes()) {
            // A full counter means a wake is already pending.
            Ok(_) => {}
            Err(error) if error.kind() == io::ErrorKind::WouldBlock => {}
            Err(error) => warn!("input capture could not wake its reading thread: {error}"),
        }
    }
}

/// The wait's token for the eventfd. Device keys count up from zero, so they
/// never reach the two reserved tokens.
const WAKE: u64 = u64::MAX;
/// The wait's token for the inotify instance.
const NODES: u64 = u64::MAX - 1;

/// How many ready descriptors one wait takes.
const WAIT_EVENTS: usize = 32;

/// Room for many changes, and at least one record with the longest name.
const CHANGE_BYTES: usize = 4096;

fn owned(fd: libc::c_int) -> io::Result<OwnedFd> {
    if fd < 0 {
        return Err(io::Error::last_os_error());
    }
    // SAFETY: the caller passes a descriptor a system call just created, which
    // nothing else owns.
    Ok(unsafe { OwnedFd::from_raw_fd(fd) })
}
