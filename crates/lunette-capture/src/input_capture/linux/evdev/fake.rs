//! Linux-only: a fake device directory, fake devices, and a fake wait, so the
//! evdev source's grab, hotplug, and reading logic runs without a device.
//!
//! A fake device follows the kernel's grab rules: a second grab of a grabbed
//! device is refused as busy, releasing a device that is not grabbed is an
//! error, and closing the handle that holds the grab releases it.

use std::{
    collections::{BTreeMap, VecDeque},
    io,
    sync::Arc,
    time::{Duration, Instant},
};

use parking_lot::{Condvar, Mutex, MutexGuard};

use crate::{
    hid::{
        evdev::{EV_KEY, EV_REL, EV_SW, EV_SYN, REL_X, REL_Y, SYN_DROPPED, SYN_REPORT},
        identity::{BUS_USB, BUS_VIRTUAL, DeviceIdentity, Product, VENDOR},
    },
    input_capture::{
        linux::evdev::{
            capabilities::{Capabilities, EventBits, KeyBits, RelBits},
            device::{Device, DeviceError, DeviceInfo, Opened, RawEvent},
            hotplug::NodeName,
            reader::{Platform, Ready, Waker},
            table::DeviceKey,
        },
        state::Locks,
    },
};

/// How long a test waits for the reading thread before it fails.
const PATIENCE: Duration = Duration::from_secs(10);

#[derive(Debug, Default)]
pub(crate) struct FakeDeviceState {
    /// Whether another process holds the device's grab.
    pub(crate) busy: bool,
    pub(crate) grabbed: bool,
    pub(crate) gone: bool,
    /// Whether a grab fails with an error other than busy.
    pub(crate) broken: bool,
    /// How many grabs succeeded.
    pub(crate) grabs: usize,
    /// A key the user presses just as the next grab succeeds.
    pub(crate) press_on_grab: Option<u16>,
    /// Whether releasing the grab fails with an error other than unplugged.
    pub(crate) stuck: bool,
    /// How many handles closed while they held the grab.
    pub(crate) closed_grabbed: usize,
    pub(crate) held: KeyBits,
    /// The lock keys whose LEDs are lit.
    pub(crate) locks: Locks,
    pub(crate) pending: VecDeque<RawEvent>,
}

/// A device whose state a test shares.
///
/// The table holds a clone as its open handle. A clone holds no grab, and a
/// handle that holds the grab releases it when it drops, as closing a
/// descriptor does.
#[derive(Debug, Default)]
pub(crate) struct FakeDevice {
    state: Arc<Mutex<FakeDeviceState>>,
    holds_grab: bool,
}

impl Clone for FakeDevice {
    fn clone(&self) -> Self {
        Self {
            state: Arc::clone(&self.state),
            holds_grab: false,
        }
    }
}

impl Drop for FakeDevice {
    fn drop(&mut self) {
        if self.holds_grab {
            let mut state = self.state();
            state.grabbed = false;
            state.closed_grabbed += 1;
        }
    }
}

impl FakeDevice {
    pub(crate) fn state(&self) -> MutexGuard<'_, FakeDeviceState> {
        self.state.lock()
    }

    pub(crate) fn grabbed(&self) -> bool {
        self.state().grabbed
    }

    /// Queues events for the next read and moves the held keys as the kernel
    /// does.
    pub(crate) fn emit(&self, events: &[RawEvent]) {
        let mut state = self.state();
        for event in events {
            if event.kind == EV_KEY && event.value != 2 {
                state.held.set(event.code, event.value == 1);
            }
        }
        state.pending.extend(events.iter().copied());
    }

    fn same(&self, other: &Self) -> bool {
        Arc::ptr_eq(&self.state, &other.state)
    }
}

impl Device for FakeDevice {
    fn grab(&mut self) -> Result<(), DeviceError> {
        let mut state = self.state();
        if state.gone {
            return Err(DeviceError::Gone);
        }
        if state.broken {
            return Err(DeviceError::Io(io::Error::from_raw_os_error(libc::EIO)));
        }
        if state.busy || state.grabbed {
            return Err(DeviceError::Busy);
        }
        state.grabbed = true;
        state.grabs += 1;
        if let Some(code) = state.press_on_grab.take() {
            state.held.set(code, true);
        }
        drop(state);
        self.holds_grab = true;
        Ok(())
    }

    fn ungrab(&mut self) -> Result<(), DeviceError> {
        let mut state = self.state();
        if state.gone {
            return Err(DeviceError::Gone);
        }
        if !state.grabbed {
            return Err(DeviceError::Io(io::Error::from_raw_os_error(libc::EINVAL)));
        }
        if state.stuck {
            return Err(DeviceError::Io(io::Error::from_raw_os_error(libc::EIO)));
        }
        state.grabbed = false;
        drop(state);
        self.holds_grab = false;
        Ok(())
    }

    fn held(&mut self) -> Result<KeyBits, DeviceError> {
        let state = self.state();
        if state.gone {
            return Err(DeviceError::Gone);
        }
        Ok(state.held)
    }

    fn locks(&mut self) -> Result<Locks, DeviceError> {
        Ok(self.state().locks)
    }

    fn read(&mut self, events: &mut Vec<RawEvent>) -> Result<(), DeviceError> {
        let mut state = self.state();
        if state.gone {
            return Err(DeviceError::Gone);
        }
        events.extend(state.pending.drain(..));
        Ok(())
    }
}

/// An opened fake device with what it reports.
pub(crate) fn opened(device: &FakeDevice, info: &DeviceInfo) -> Opened<FakeDevice> {
    let mut info = info.clone();
    info.held = device.state().held;
    Opened {
        device: device.clone(),
        info,
    }
}

#[derive(Debug)]
enum FakeNode {
    Device {
        device: FakeDevice,
        info: Box<DeviceInfo>,
    },
    /// A node that refuses read access.
    Refuses,
}

#[derive(Debug, Default)]
struct World {
    nodes: BTreeMap<NodeName, FakeNode>,
    ready: VecDeque<Ready>,
    watched: BTreeMap<DeviceKey, FakeDevice>,
    /// How many nodes were opened, including those that refused.
    opens: usize,
    fail_wait: bool,
    /// Whether the reading thread waits with nothing ready.
    idle: bool,
    /// Whether the reading thread has dropped its platform, which it does
    /// when it exits.
    exited: bool,
}

/// The fake directory and wait a test drives, and the reading thread reads.
#[derive(Debug, Clone, Default)]
pub(crate) struct FakeHost(Arc<(Mutex<World>, Condvar)>);

impl FakeHost {
    pub(crate) fn platform(&self) -> FakePlatform {
        FakePlatform(self.clone())
    }

    /// Adds a node whose device reports `info`.
    pub(crate) fn plug(&self, node: &str, info: &DeviceInfo) -> FakeDevice {
        let device = FakeDevice::default();
        self.world().nodes.insert(
            name(node),
            FakeNode::Device {
                device: device.clone(),
                info: Box::new(info.clone()),
            },
        );
        device
    }

    pub(crate) fn refuse(&self, node: &str) {
        self.world().nodes.insert(name(node), FakeNode::Refuses);
    }

    /// Removes a node, and its device answers that it is gone.
    pub(crate) fn unplug(&self, node: &str) {
        if let Some(FakeNode::Device { device, .. }) = self.world().nodes.remove(&name(node)) {
            device.state().gone = true;
        }
    }

    pub(crate) fn ready(&self, ready: Ready) {
        let (world, changed) = &*self.0;
        world.lock().ready.push_back(ready);
        changed.notify_all();
    }

    /// Queues events on a device and wakes the reading thread for them.
    pub(crate) fn input(&self, device: &FakeDevice, events: &[RawEvent]) {
        device.emit(events);
        if let Some(key) = self.key(device) {
            self.ready(Ready::Device(key));
        }
    }

    pub(crate) fn fail_wait(&self) {
        let (world, changed) = &*self.0;
        world.lock().fail_wait = true;
        changed.notify_all();
    }

    /// The key the reading thread waits on a device under, if it waits on it.
    pub(crate) fn key(&self, device: &FakeDevice) -> Option<DeviceKey> {
        self.world()
            .watched
            .iter()
            .find_map(|(key, watched)| watched.same(device).then_some(*key))
    }

    pub(crate) fn opens(&self) -> usize {
        self.world().opens
    }

    pub(crate) fn watched(&self) -> usize {
        self.world().watched.len()
    }

    /// Waits until the reading thread has handled everything ready and waits
    /// again.
    pub(crate) fn settle(&self) {
        self.wait_until(|world| world.idle && world.ready.is_empty(), "settle");
    }

    /// Waits until the reading thread has exited.
    pub(crate) fn exited(&self) {
        self.wait_until(|world| world.exited, "exit");
    }

    fn wait_until(&self, condition: impl Fn(&World) -> bool, what: &str) {
        let (world, changed) = &*self.0;
        let deadline = Instant::now() + PATIENCE;
        let mut world = world.lock();
        while !condition(&world) {
            assert!(
                !changed.wait_until(&mut world, deadline).timed_out(),
                "the reading thread did not {what}"
            );
        }
    }

    fn world(&self) -> MutexGuard<'_, World> {
        self.0.0.lock()
    }
}

/// The reading thread's side of a [`FakeHost`].
#[derive(Debug)]
pub(crate) struct FakePlatform(FakeHost);

impl Platform for FakePlatform {
    type Device = FakeDevice;
    type Waker = FakeWaker;

    fn waker(&self) -> Self::Waker {
        FakeWaker(self.0.clone())
    }

    fn scan(&mut self) -> io::Result<Vec<NodeName>> {
        Ok(self.0.world().nodes.keys().cloned().collect())
    }

    fn open(&mut self, node: &NodeName) -> io::Result<Opened<Self::Device>> {
        let mut world = self.0.world();
        world.opens += 1;
        match world.nodes.get(node) {
            Some(FakeNode::Device { device, info }) => Ok(opened(device, info)),
            Some(FakeNode::Refuses) => Err(io::Error::from_raw_os_error(libc::EACCES)),
            None => Err(io::Error::from_raw_os_error(libc::ENOENT)),
        }
    }

    fn watch(&mut self, key: DeviceKey, device: &Self::Device) -> io::Result<()> {
        self.0.world().watched.insert(key, device.clone());
        Ok(())
    }

    fn unwatch(&mut self, key: DeviceKey, _device: &Self::Device) {
        self.0.world().watched.remove(&key);
    }

    fn wait(&mut self, ready: &mut Vec<Ready>, timeout: Duration) -> io::Result<()> {
        let (world, changed) = &*self.0.0;
        let mut world = world.lock();
        world.idle = true;
        changed.notify_all();
        let deadline = Instant::now() + timeout;
        while world.ready.is_empty() && !world.fail_wait {
            if changed.wait_until(&mut world, deadline).timed_out() {
                break;
            }
        }
        world.idle = false;
        if world.fail_wait {
            return Err(io::Error::from_raw_os_error(libc::EBADF));
        }
        ready.extend(world.ready.drain(..));
        Ok(())
    }
}

impl Drop for FakePlatform {
    fn drop(&mut self) {
        let (world, changed) = &*self.0.0;
        world.lock().exited = true;
        changed.notify_all();
    }
}

#[derive(Debug)]
pub(crate) struct FakeWaker(FakeHost);

impl Waker for FakeWaker {
    fn wake(&self) {
        self.0.ready(Ready::Control);
    }
}

pub(crate) fn name(node: &str) -> NodeName {
    NodeName::parse(node.as_bytes()).unwrap_or_else(|| panic!("{node} is not an event node"))
}

/// `KEY_A`.
pub(crate) const KEY_A: u16 = 30;
/// `KEY_B`.
pub(crate) const KEY_B: u16 = 48;
/// `BTN_LEFT`.
pub(crate) const BTN_LEFT: u16 = 0x110;

pub(crate) fn info(name: &str, events: &[u16], keys: &[u16], relative: &[u16]) -> DeviceInfo {
    DeviceInfo {
        identity: DeviceIdentity {
            name: name.to_owned(),
            phys: "usb-0000:00:14.0-1/input0".to_owned(),
            bustype: BUS_USB,
            vendor: 0x046d,
            product: 0xc52b,
        },
        capabilities: Capabilities {
            events: EventBits::from_codes(events.iter().copied()),
            keys: KeyBits::from_codes(keys.iter().copied()),
            relative: RelBits::from_codes(relative.iter().copied()),
            ..Capabilities::default()
        },
        held: KeyBits::EMPTY,
    }
}

pub(crate) fn keyboard() -> DeviceInfo {
    info("keyboard", &[EV_KEY], &(1..=127).collect::<Vec<_>>(), &[])
}

pub(crate) fn mouse() -> DeviceInfo {
    info(
        "mouse",
        &[EV_KEY, EV_REL],
        &[BTN_LEFT, BTN_LEFT + 1],
        &[REL_X, REL_Y],
    )
}

pub(crate) fn lid() -> DeviceInfo {
    info("Lid Switch", &[EV_SW], &[], &[])
}

/// The device a lunette instance creates for `product`.
pub(crate) fn lunette(product: Product) -> DeviceInfo {
    let mut info = match product {
        Product::Keyboard => keyboard(),
        Product::Mouse | Product::RelativeMouse => mouse(),
    };
    info.identity = DeviceIdentity {
        name: product.name().to_owned(),
        phys: product.phys().to_owned(),
        bustype: BUS_VIRTUAL,
        vendor: VENDOR,
        product: product.id(),
    };
    info
}

/// A key or button event and the report that ends its frame.
pub(crate) fn press(code: u16, pressed: bool) -> [RawEvent; 2] {
    [
        RawEvent {
            kind: EV_KEY,
            code,
            value: i32::from(pressed),
        },
        report(),
    ]
}

pub(crate) fn motion(dx: i32) -> [RawEvent; 2] {
    [
        RawEvent {
            kind: EV_REL,
            code: REL_X,
            value: dx,
        },
        report(),
    ]
}

pub(crate) fn dropped() -> RawEvent {
    RawEvent {
        kind: EV_SYN,
        code: SYN_DROPPED,
        value: 0,
    }
}

pub(crate) fn report() -> RawEvent {
    RawEvent {
        kind: EV_SYN,
        code: SYN_REPORT,
        value: 0,
    }
}
