//! Linux-only: the devices the evdev source has open, shared by the reading
//! thread, which adds, reads, and removes them, and the capture worker, which
//! grabs and releases them.
//!
//! One lock covers the table, and neither thread blocks while it holds it:
//! device reads are non-blocking, and the reading thread sends its reports
//! after letting go. A grab and a device's arrival are therefore ordered, so a
//! device that arrives while capture is active is grabbed on arrival, and each
//! event is tagged with the grab its device had when the event was read.

use std::{
    collections::{BTreeMap, BTreeSet},
    sync::Arc,
};

use tracing::{debug, info, warn};

use crate::input_capture::{
    event::{CapturedEvent, Held},
    linux::evdev::{
        capabilities::KeyBits,
        device::{Device, DeviceError, Opened, RawEvent},
        hotplug::NodeName,
        translate::{Step, Translator},
    },
    source::{Grab, SourceError, SourceErrorKind, SourceReport},
    state::Locks,
};

/// Names one open device for as long as it is open. A node name returns
/// when a device is replugged, so the key is what a stale wake-up cannot
/// confuse with a later device.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub(crate) struct DeviceKey(u64);

impl DeviceKey {
    /// The key as a token in the reading thread's wait.
    pub(crate) const fn get(self) -> u64 {
        self.0
    }

    /// The key a token in the reading thread's wait names.
    pub(crate) const fn from_token(token: u64) -> Self {
        Self(token)
    }
}

/// What reading a device found.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Read {
    Done,
    /// The device is gone, or failed so that it cannot be read again; the
    /// reading thread removes it.
    Gone,
}

/// A device the table no longer holds.
#[derive(Debug)]
pub(crate) struct Removed<D> {
    pub(crate) node: NodeName,
    pub(crate) device: D,
}

#[derive(Debug)]
pub(crate) struct Table<D> {
    entries: BTreeMap<DeviceKey, Entry<D>>,
    next: u64,
    /// Whether capture holds the devices: a grab succeeded and no release
    /// followed.
    active: bool,
    /// Why the reading thread stopped. Nothing reads a grabbed device after
    /// that, so a grab is refused with this error.
    closed: Option<SourceError>,
    /// Buffers reused across reads.
    events: Vec<RawEvent>,
    translated: Vec<CapturedEvent>,
}

impl<D: Device> Table<D> {
    pub(crate) fn new() -> Self {
        Self {
            entries: BTreeMap::new(),
            next: 0,
            active: false,
            closed: None,
            events: Vec::new(),
            translated: Vec::new(),
        }
    }

    pub(crate) fn contains(&self, node: &NodeName) -> bool {
        self.entries.values().any(|entry| entry.node == *node)
    }

    pub(crate) fn device(&self, key: DeviceKey) -> Option<&D> {
        self.entries.get(&key).map(|entry| &entry.device)
    }

    /// Adds a capturable device, and grabs it while capture is active.
    pub(crate) fn insert(&mut self, node: NodeName, opened: Opened<D>) -> DeviceKey {
        let key = DeviceKey(self.next);
        self.next += 1;
        let mut entry = Entry {
            node,
            name: opened.info.identity.name,
            translator: Translator::new(&opened.info.capabilities, opened.info.held),
            device: opened.device,
            grab: GrabState::Free,
            busy_logged: false,
            reopen: false,
        };
        if self.active {
            entry.join_capture();
        }
        self.entries.insert(key, entry);
        key
    }

    /// Removes a device, and reports the releases of whatever its stream shows
    /// held, because an unplugged device's final events cannot be read.
    pub(crate) fn remove(
        &mut self,
        key: DeviceKey,
        reports: &mut Vec<SourceReport>,
    ) -> Option<Removed<D>> {
        let mut entry = self.entries.remove(&key)?;
        self.translated.clear();
        entry
            .translator
            .resync(&KeyBits::EMPTY, &mut self.translated);
        let captured = entry.grab == GrabState::Grabbed;
        reports.extend(self.translated.drain(..).map(|event| tag(event, captured)));
        Some(Removed {
            node: entry.node,
            device: entry.device,
        })
    }

    pub(crate) fn remove_node(
        &mut self,
        node: &NodeName,
        reports: &mut Vec<SourceReport>,
    ) -> Option<(DeviceKey, Removed<D>)> {
        let key = self
            .entries
            .iter()
            .find_map(|(key, entry)| (entry.node == *node).then_some(*key))?;
        self.remove(key, reports).map(|removed| (key, removed))
    }

    /// Removes every device that has gone without the reading thread noticing,
    /// which happens when the directory's change queue overflows.
    pub(crate) fn prune(
        &mut self,
        reports: &mut Vec<SourceReport>,
    ) -> Vec<(DeviceKey, Removed<D>)> {
        let gone: Vec<DeviceKey> = self
            .entries
            .iter_mut()
            .filter_map(|(key, entry)| {
                matches!(entry.device.held(), Err(DeviceError::Gone)).then_some(*key)
            })
            .collect();
        gone.into_iter()
            .filter_map(|key| self.remove(key, reports).map(|removed| (key, removed)))
            .collect()
    }

    /// Grabs every device. A device another process holds is left to it.
    ///
    /// While any device shows a key or button held, nothing is grabbed and
    /// the answer is [`Grab::Held`], so a press the user makes while a start
    /// waits reaches the host. If a press races the grab, every device is
    /// released again with the same answer.
    pub(crate) fn grab(&mut self) -> Result<Grab, SourceError> {
        if let Some(error) = &self.closed {
            return Err(error.clone());
        }
        if self.active {
            return Ok(Grab::Grabbed(self.locks()));
        }
        let held = self.held(|_| true);
        if !held.is_empty() {
            return Ok(Grab::Held(held));
        }
        let mut failure = None;
        for entry in self.entries.values_mut() {
            match entry.device.grab() {
                Ok(()) => entry.grab = GrabState::Grabbed,
                Err(DeviceError::Busy) => entry.busy(),
                // The reading thread removes it when it reads the removal.
                Err(DeviceError::Gone) => {}
                Err(error) => {
                    warn!(device = %entry.name, node = %entry.node, "input capture could not grab a device: {error}");
                    entry.grab = GrabState::Failed;
                    if failure.is_none() {
                        failure = Some((entry.name.clone(), error));
                    }
                }
            }
        }
        let mut raced = false;
        for entry in self.entries.values_mut() {
            if entry.grab != GrabState::Grabbed {
                continue;
            }
            match entry.device.held() {
                Ok(keys) => raced |= !keys.capturable().is_empty(),
                // Closing the descriptor drops the grab.
                Err(DeviceError::Gone) => entry.grab = GrabState::Free,
                Err(error) => {
                    warn!(device = %entry.name, node = %entry.node, "input capture could not read the held keys, so it leaves the device to the host: {error}");
                    entry.release();
                    entry.grab = GrabState::Failed;
                    if failure.is_none() {
                        failure = Some((entry.name.clone(), error));
                    }
                }
            }
        }
        if raced {
            let held = self.held(|entry| entry.grab == GrabState::Grabbed);
            self.release();
            return Ok(Grab::Held(held));
        }
        if !self
            .entries
            .values()
            .any(|entry| entry.grab == GrabState::Grabbed)
        {
            let error = self.nothing_grabbed(failure);
            self.release();
            return Err(error);
        }
        self.active = true;
        Ok(Grab::Grabbed(self.locks()))
    }

    /// The keys and buttons that the chosen devices show held now, in order.
    /// A device that cannot answer is left to the grab, which reports it.
    fn held(&mut self, chosen: impl Fn(&Entry<D>) -> bool) -> Vec<Held> {
        let mut held = BTreeSet::new();
        for entry in self.entries.values_mut().filter(|entry| chosen(entry)) {
            if let Ok(keys) = entry.device.held() {
                held.extend(keys.codes().filter_map(Held::from_code));
            }
        }
        held.into_iter().collect()
    }

    /// The lock keys that any grabbed device shows on. The host lights every
    /// keyboard's LEDs alike, and a mouse has none.
    fn locks(&mut self) -> Locks {
        let mut on = Locks::default();
        for entry in self.entries.values_mut() {
            if entry.grab != GrabState::Grabbed {
                continue;
            }
            match entry.device.locks() {
                Ok(locks) => {
                    on.caps |= locks.caps;
                    on.num |= locks.num;
                }
                Err(error) => {
                    debug!(device = %entry.name, node = %entry.node, "input capture could not read the lock keys: {error}");
                }
            }
        }
        on
    }

    /// Returns every device to the host. Idempotent.
    ///
    /// A device that refuses to let go is marked for the reading thread to
    /// close and open again, because closing its descriptor drops the grab;
    /// [`Table::needs_reopen`] tells the caller to wake that thread.
    pub(crate) fn release(&mut self) {
        self.active = false;
        for entry in self.entries.values_mut() {
            entry.release();
        }
    }

    /// Whether capture holds the devices.
    pub(crate) const fn is_active(&self) -> bool {
        self.active
    }

    /// Whether a device that refused to let go waits to be opened again.
    pub(crate) fn needs_reopen(&self) -> bool {
        self.entries.values().any(|entry| entry.reopen)
    }

    /// Removes each device that refused to let go, reporting the releases of
    /// what its stream shows held, so the reading thread can close it, which
    /// drops its grab, and open its node again.
    pub(crate) fn take_reopens(
        &mut self,
        reports: &mut Vec<SourceReport>,
    ) -> Vec<(DeviceKey, Removed<D>)> {
        let stuck: Vec<DeviceKey> = self
            .entries
            .iter()
            .filter_map(|(key, entry)| entry.reopen.then_some(*key))
            .collect();
        stuck
            .into_iter()
            .filter_map(|key| self.remove(key, reports).map(|removed| (key, removed)))
            .collect()
    }

    /// Releases every device and refuses later grabs with `error`, because
    /// the reading thread has stopped. A device that refused to let go is
    /// dropped, since no thread is left to open it again, and closing it
    /// drops its grab.
    pub(crate) fn close(&mut self, error: SourceError) {
        self.release();
        self.entries.retain(|_, entry| !entry.reopen);
        self.closed.get_or_insert(error);
    }

    /// Reads a device's available events and reports them, captured when the
    /// device is grabbed and observed otherwise. While capture is active, a device left to the host because
    /// another process held it or because a key was held joins capture once
    /// its stream shows nothing held.
    pub(crate) fn read(&mut self, key: DeviceKey, reports: &mut Vec<SourceReport>) -> Read {
        let Self {
            entries,
            active,
            events,
            translated,
            ..
        } = self;
        let Some(entry) = entries.get_mut(&key) else {
            return Read::Done;
        };
        events.clear();
        translated.clear();
        let mut outcome = match entry.device.read(events) {
            Ok(()) => Read::Done,
            Err(DeviceError::Gone) => Read::Gone,
            Err(error) => {
                warn!(device = %entry.name, node = %entry.node, "input capture stops reading a device: {error}");
                Read::Gone
            }
        };
        for event in events.iter() {
            if entry.translator.push(*event, translated) == Step::Resync {
                match entry.device.held() {
                    Ok(held) => entry.translator.resync(&held, translated),
                    Err(DeviceError::Gone) => outcome = Read::Gone,
                    Err(error) => {
                        warn!(device = %entry.name, node = %entry.node, "input capture lost events and could not read the held keys: {error}");
                    }
                }
            }
        }
        let captured = entry.grab == GrabState::Grabbed;
        reports.extend(translated.drain(..).map(|event| tag(event, captured)));
        if outcome == Read::Done
            && *active
            && matches!(entry.grab, GrabState::Busy | GrabState::Waiting)
            && entry.translator.idle()
        {
            entry.join_capture();
        }
        outcome
    }

    /// Why no device was grabbed, given the first device that failed.
    fn nothing_grabbed(&self, failure: Option<(String, DeviceError)>) -> SourceError {
        if let Some((device, error)) = failure {
            return SourceError::with_source(SourceErrorKind::Device { device }, Arc::new(error));
        }
        if !self.entries.is_empty()
            && self
                .entries
                .values()
                .all(|entry| entry.grab == GrabState::Busy)
        {
            return SourceError::new(SourceErrorKind::Busy);
        }
        SourceError::new(SourceErrorKind::NoDevice)
    }
}

const fn tag(event: CapturedEvent, captured: bool) -> SourceReport {
    if captured {
        SourceReport::Captured(event)
    } else {
        SourceReport::Observed(event)
    }
}

/// Where one device's input goes.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum GrabState {
    /// The host receives it, and capture observes it.
    Free,
    /// Capture withholds it from the host.
    Grabbed,
    /// Another process, such as a key remapper, holds the device's grab.
    Busy,
    /// Capture is active, but a key or button was held when the device would
    /// have joined it.
    Waiting,
    /// The grab failed for another reason, so the device stays with the host.
    Failed,
}

#[derive(Debug)]
struct Entry<D> {
    node: NodeName,
    /// The device's name, for the log.
    name: String,
    device: D,
    translator: Translator,
    grab: GrabState,
    /// Whether the refusal of this device's grab was logged.
    busy_logged: bool,
    /// Whether the device refused to release its grab, so it waits to be
    /// closed and opened again.
    reopen: bool,
}

impl<D: Device> Entry<D> {
    /// Grabs the device while capture is active, and lets go again if a key or
    /// button is held, so the host keeps no press whose release it never sees.
    fn join_capture(&mut self) {
        match self.device.grab() {
            Ok(()) => match self.device.held() {
                Ok(held) if held.capturable().is_empty() => self.grab = GrabState::Grabbed,
                Ok(_) => {
                    self.ungrab();
                    self.grab = GrabState::Waiting;
                }
                Err(DeviceError::Gone) => self.grab = GrabState::Free,
                Err(error) => {
                    warn!(device = %self.name, node = %self.node, "input capture could not read the held keys, so it leaves the device to the host: {error}");
                    self.ungrab();
                    self.grab = GrabState::Failed;
                }
            },
            Err(DeviceError::Busy) => self.busy(),
            Err(DeviceError::Gone) => {}
            Err(error) => {
                warn!(device = %self.name, node = %self.node, "input capture could not grab a device: {error}");
                self.grab = GrabState::Failed;
            }
        }
    }

    fn busy(&mut self) {
        self.grab = GrabState::Busy;
        if !self.busy_logged {
            self.busy_logged = true;
            info!(
                device = %self.name,
                node = %self.node,
                "another process, such as a key remapper, grabs this device, so input capture leaves it to that process"
            );
        }
    }

    fn release(&mut self) {
        if self.grab == GrabState::Grabbed {
            self.ungrab();
        }
        self.grab = GrabState::Free;
    }

    fn ungrab(&mut self) {
        match self.device.ungrab() {
            Ok(()) | Err(DeviceError::Gone) => {}
            Err(error) => {
                warn!(device = %self.name, node = %self.node, "input capture could not release a device, so it closes the device and opens it again: {error}");
                self.reopen = true;
            }
        }
    }
}

#[cfg(test)]
mod tests;
